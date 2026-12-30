unit uEdBuf;
{ ---------------------------------------------------------
  uEdBuf - текстовият буфер на fedit: редове, undo/redo,
  кодировки, търсене, зареждане и запис. Без никакъв екран.

  Принципи:
   - всеки ред си помни собствения край (CRLF/LF/CR), така че файл
     със смесени краища се записва байт по байт както е бил;
   - невалиден UTF-8 се чете като еднобайтова кодировка, т.е.
     непознат файл не се поврежда при запис;
   - записът е В СЪЩИЯ файл (не rename), за да оцелеят hardlink-ове,
     права и алтернативни потоци; преди това новото съдържание
     се записва в <файл>.fedit~ като застраховка.
  --------------------------------------------------------- }
{$mode objfpc}{$H+}
{$codepage UTF8}

interface

uses
  Windows, SysUtils, Misc;

type
  TPos = record
    Y, X: Integer;                  { 0-базирани; X е в UTF-16 единици }
  end;

  TEol = (eoNone, eoCRLF, eoLF, eoCR);
  TEnc = (enUTF8, enUTF8BOM, enUTF16LE, enUTF16BE, enCP1251, enMIK, enCP866);

  TEdLine = record
    S: UnicodeString;
    E: TEol;                        { последният ред винаги е eoNone }
  end;

  TEditKind = (ekOther, ekType, ekBack);

  TUndo = record
    At: TPos;
    Del, Ins: UnicodeString;
    Grp: Integer;
    Kind: TEditKind;
    CarB: TPos;                     { курсор преди промяната }
  end;
  TUndoArr = array of TUndo;

  TLoadResult = (lrOk, lrNew, lrError, lrTooBig);
  TSaveResult = (srOk, srLossy, srError);

  TEdBuf = class
  private
    FLines: array of TEdLine;
    FCount: Integer;
    FUndo, FRedo: TUndoArr;
    FUn, FRn: Integer;
    FGrp, FGrpDepth: Integer;
    FSaveAt: Integer;               { FUn при последния запис; -1 = недостижимо }
    FCrMode: Boolean;               { самотен CR е край на ред (стар Mac) }
    function  GetS(Y: Integer): UnicodeString; inline;
    function  GetE(Y: Integer): TEol; inline;
    procedure RemoveLines(I, N: Integer);
    procedure InsertLines(I, N: Integer);
    procedure RawDelete(const A, B: TPos);
    function  RawInsert(const A: TPos; const T: UnicodeString): TPos;
    function  NextEol(const T: UnicodeString; From: Integer;
                      out Len: Integer; out E: TEol): Integer;
    function  PosAfter(const A: TPos; const T: UnicodeString): TPos;
    procedure DropRedo;
    procedure DropHistory;
    procedure Push(var Arr: TUndoArr; var N: Integer; const U: TUndo);
  public
    EolDef: TEol;                   { край за новите редове }
    Enc: TEnc;
    TouchedFrom: Integer;           { най-горният променен ред (за оцветяването) }
    LastErr: DWORD;
    LastErrAt: UnicodeString;
    SafetyCopy: UnicodeString;      { <> '' ако записът се провали по средата }
    constructor Create;
    procedure Clear;
    procedure SetText(const T: UnicodeString);
    function  GetText: UnicodeString;
    function  Clamp(const P: TPos): TPos;
    function  TextOf(const A, B: TPos): UnicodeString;
    { единствената врата за промяна: маха [A,B), слага T, връща края }
    function  Edit(const A, B: TPos; const T: UnicodeString;
                   Kind: TEditKind; const Car: TPos): TPos;
    procedure BeginGroup;
    procedure EndGroup;
    procedure Seal;                 { следващото писане е нова undo стъпка }
    function  Undo(out Car: TPos): Boolean;
    function  Redo(out Car: TPos): Boolean;
    function  Modified: Boolean;
    procedure ForceModified;
    procedure SetAllEol(E: TEol);
    function  MixedEol: Boolean;
    function  EolStr: UnicodeString;
    function  NormEol(const T: UnicodeString): UnicodeString;
    function  Find(const Needle: UnicodeString; From: TPos; Fwd, CaseS, Word: Boolean;
                   out Hit: TPos): Boolean;
    { от From до края на файла, една undo стъпка; връща броя }
    function  ReplaceAll(const Needle, Repl: UnicodeString; CaseS, Word: Boolean;
                         const From, Car: TPos): Integer;
    function  LoadBytes(const R: RawByteString; Force: Boolean; ForceEnc: TEnc): Boolean;
    function  SaveBytes(out R: RawByteString): Boolean;  { False = има загуба }
    function  LoadFile(const Path: UnicodeString; Force: Boolean; ForceEnc: TEnc): TLoadResult;
    function  SaveFile(const Path: UnicodeString; AllowLossy: Boolean): TSaveResult;
    property Count: Integer read FCount;
    property Line[Y: Integer]: UnicodeString read GetS; default;
    property Eol[Y: Integer]: TEol read GetE;
  end;

const
  EncName: array[TEnc] of UnicodeString =
    ('UTF-8', 'UTF-8 BOM', 'UTF-16 LE', 'UTF-16 BE', 'CP1251', 'MIK', 'CP866');
  EolName: array[TEol] of UnicodeString = ('-', 'CRLF', 'LF', 'CR');
  MAX_FILE = 256 * 1024 * 1024;

function MkPos(Y, X: Integer): TPos; inline;
function CmpPos(const A, B: TPos): Integer;
function IsWordCh(C: WideChar): Boolean;
function ReadAllHandle(h: THandle; out R: RawByteString): Boolean;
function WriteAll(h: THandle; const R: RawByteString): Boolean;
function FileStamp(const Path: UnicodeString): Int64;   { 0 ако го няма }

implementation

const
  { CP_UTF8 е 65001; флаговете ги няма навсякъде във FPC }
  F_ERR_INVALID = $00000008;       { MB_ERR_INVALID_CHARS }
  F_WERR_INVALID = $00000080;      { WC_ERR_INVALID_CHARS }
  F_NO_BEST_FIT = $00000400;       { WC_NO_BEST_FIT_CHARS }

  { MIK: $80..$BF са А..я подред, оттам нагоре е тази таблица }
  MikHi: array[$C0..$FF] of Word = (
    $2514, $2534, $252C, $251C, $2500, $253C, $2563, $2551,
    $255A, $2554, $2569, $2566, $2560, $2550, $256C, $2510,
    $2591, $2592, $2593, $2502, $2524, $2116, $00A7, $2557,
    $255D, $2518, $250C, $2588, $2584, $258C, $2590, $2580,
    $03B1, $00DF, $0393, $03C0, $03A3, $03C3, $00B5, $03C4,
    $03A6, $0398, $03A9, $03B4, $221E, $03C6, $03B5, $2229,
    $2261, $00B1, $2265, $2264, $2320, $2321, $00F7, $2248,
    $00B0, $2219, $00B7, $221A, $207F, $00B2, $25A0, $00A0);

function MkPos(Y, X: Integer): TPos; inline;
begin
  Result.Y := Y;
  Result.X := X;
end;

function CmpPos(const A, B: TPos): Integer;
begin
  Result := A.Y - B.Y;
  if Result = 0 then Result := A.X - B.X;
end;

function IsWordCh(C: WideChar): Boolean;
begin
  case Ord(C) of
    $30..$39, $41..$5A, $5F, $61..$7A: Result := True;
    $00..$2F, $3A..$40, $5B..$5E, $60, $7B..$BF, $D7, $F7,
    $2000..$2BFF, $3000..$303F, $FF00..$FF0F: Result := False;
  else
    Result := True;
  end;
end;

{ ================= файлове ================= }

function ReadAllHandle(h: THandle; out R: RawByteString): Boolean;
const
  CHUNK = 1 shl 20;
var
  n, cap: Integer;
  got: DWORD;
begin
  Result := True;
  n := 0;
  cap := CHUNK;
  SetLength(R, cap);
  repeat
    if cap - n < CHUNK then
    begin
      if cap >= MAX_FILE + CHUNK then begin Result := False; Break; end;
      cap := cap * 2;
      SetLength(R, cap);
    end;
    got := 0;
    if not ReadFile(h, R[n + 1], CHUNK, got, nil) then
    begin
      { затворена тръба = нормален край }
      Result := GetLastError = ERROR_BROKEN_PIPE;
      Break;
    end;
    Inc(n, Integer(got));
  until got = 0;
  SetLength(R, n);
end;

function FileStamp(const Path: UnicodeString): Int64;
var
  d: TWin32FileAttributeData;
begin
  Result := 0;
  FillChar(d, SizeOf(d), 0);
  if GetFileAttributesExW(PWideChar(LP(Path)), GetFileExInfoStandard, @d) then
    Result := (Int64(d.ftLastWriteTime.dwHighDateTime) shl 32) or
              d.ftLastWriteTime.dwLowDateTime;
end;

{ ================= кодировки ================= }

function BytesToW(CP: UINT; Flags: DWORD; P: PAnsiChar; N: Integer;
                  out U: UnicodeString): Boolean;
var
  k: Integer;
begin
  U := '';
  if N <= 0 then Exit(True);
  k := MultiByteToWideChar(CP, Flags, P, N, nil, 0);
  if k <= 0 then Exit(False);
  SetLength(U, k);
  Result := MultiByteToWideChar(CP, Flags, P, N, @U[1], k) = k;
end;

{ UTF-16 LE <-> BE }
procedure SwapBytes(var U: UnicodeString);
var
  i: Integer;
begin
  for i := 1 to Length(U) do U[i] := WideChar(System.Swap(System.Word(Ord(U[i]))));
end;

function HasUtf8Bom(const R: RawByteString): Boolean;
begin
  Result := (Length(R) >= 3) and (Ord(R[1]) = $EF) and (Ord(R[2]) = $BB) and (Ord(R[3]) = $BF);
end;

{ кой еднобайтов: Windows-1251, българският MIK или руският 866 }
function GuessOneByte(const R: RawByteString): TEnc;
var
  i, n, a, b, c, f: Integer;
begin
  a := 0; b := 0; c := 0; f := 0;
  n := Length(R);
  if n > 1 shl 20 then n := 1 shl 20;
  for i := 1 to n do
    case Ord(R[i]) of
      $80..$AF: Inc(a);
      $B0..$BF: Inc(b);              { MIK: р..я }
      $E0..$EF: Inc(c);              { 866: р..я;  1251: а..п }
      $F0..$FF: Inc(f);              { 1251: р..я }
    end;
  if a + b <= c + f then Result := enCP1251
  else if b >= c then Result := enMIK
  else Result := enCP866;
end;

{ ================= TEdBuf: редове ================= }

constructor TEdBuf.Create;
begin
  inherited Create;
  Clear;
end;

procedure TEdBuf.Clear;
begin
  SetLength(FLines, 0);
  SetLength(FLines, 16);
  FCount := 1;
  FLines[0].S := '';
  FLines[0].E := eoNone;
  DropHistory;
  FGrp := 0;
  FGrpDepth := 0;
  FSaveAt := 0;
  FCrMode := False;
  EolDef := eoCRLF;
  Enc := enUTF8;
  TouchedFrom := 0;
end;

function TEdBuf.GetS(Y: Integer): UnicodeString; inline;
begin
  Result := FLines[Y].S;
end;

function TEdBuf.GetE(Y: Integer): TEol; inline;
begin
  Result := FLines[Y].E;
end;

{ Move върху записи с низове: първо пускаме старите низове, после местим
  голите указатели и нулираме опразненото, за да няма двоен refcount. }
procedure TEdBuf.RemoveLines(I, N: Integer);
var
  k: Integer;
begin
  if N <= 0 then Exit;
  for k := I to I + N - 1 do FLines[k].S := '';
  if I + N < FCount then
    Move(FLines[I + N], FLines[I], (FCount - I - N) * SizeOf(TEdLine));
  FillChar(FLines[FCount - N], N * SizeOf(TEdLine), 0);
  Dec(FCount, N);
end;

procedure TEdBuf.InsertLines(I, N: Integer);
var
  cap: Integer;
begin
  if N <= 0 then Exit;
  if FCount + N > Length(FLines) then
  begin
    cap := FCount + N;
    SetLength(FLines, cap + cap div 2 + 16);
  end;
  if I < FCount then
    Move(FLines[I], FLines[I + N], (FCount - I) * SizeOf(TEdLine));
  FillChar(FLines[I], N * SizeOf(TEdLine), 0);
  Inc(FCount, N);
end;

function TEdBuf.Clamp(const P: TPos): TPos;
begin
  Result := P;
  if Result.Y < 0 then Exit(MkPos(0, 0));
  if Result.Y >= FCount then Exit(MkPos(FCount - 1, Length(FLines[FCount - 1].S)));
  if Result.X < 0 then Result.X := 0;
  if Result.X > Length(FLines[Result.Y].S) then Result.X := Length(FLines[Result.Y].S);
end;

{ позицията (1-базирана) на следващия край на ред от From нататък; 0 = няма }
function TEdBuf.NextEol(const T: UnicodeString; From: Integer;
                        out Len: Integer; out E: TEol): Integer;
var
  i, n: Integer;
begin
  n := Length(T);
  for i := From to n do
    if T[i] = #10 then
    begin
      Len := 1; E := eoLF;
      Exit(i);
    end
    else if T[i] = #13 then
    begin
      if (i < n) and (T[i + 1] = #10) then
      begin
        Len := 2; E := eoCRLF;
        Exit(i);
      end;
      if FCrMode then
      begin
        Len := 1; E := eoCR;
        Exit(i);
      end;
    end;
  Len := 0;
  E := eoNone;
  Result := 0;
end;

function TEdBuf.PosAfter(const A: TPos; const T: UnicodeString): TPos;
var
  p, q, len: Integer;
  e: TEol;
begin
  Result := A;
  p := 1;
  repeat
    q := NextEol(T, p, len, e);
    if q = 0 then Break;
    Inc(Result.Y);
    Result.X := 0;
    p := q + len;
  until False;
  Inc(Result.X, Length(T) - p + 1);
end;

function TEdBuf.TextOf(const A, B: TPos): UnicodeString;
const
  EL: array[TEol] of Integer = (0, 2, 1, 1);
var
  y, n, k: Integer;

  procedure Put(const S: UnicodeString; From, Cnt: Integer);
  begin
    if Cnt <= 0 then Exit;
    Move(S[From], Result[n + 1], Cnt * SizeOf(WideChar));
    Inc(n, Cnt);
  end;

begin
  Result := '';
  if CmpPos(A, B) >= 0 then Exit;
  if A.Y = B.Y then Exit(Copy(FLines[A.Y].S, A.X + 1, B.X - A.X));
  k := Length(FLines[A.Y].S) - A.X + EL[FLines[A.Y].E] + B.X;
  for y := A.Y + 1 to B.Y - 1 do
    Inc(k, Length(FLines[y].S) + EL[FLines[y].E]);
  SetLength(Result, k);
  n := 0;
  for y := A.Y to B.Y do
  begin
    if y = A.Y then Put(FLines[y].S, A.X + 1, Length(FLines[y].S) - A.X)
    else if y = B.Y then begin Put(FLines[y].S, 1, B.X); Break; end
    else Put(FLines[y].S, 1, Length(FLines[y].S));
    case FLines[y].E of
      eoCRLF: Put(#13#10, 1, 2);
      eoLF:   Put(UnicodeString(#10), 1, 1);
      eoCR:   Put(UnicodeString(#13), 1, 1);
    end;
  end;
end;

procedure TEdBuf.RawDelete(const A, B: TPos);
begin
  if CmpPos(A, B) >= 0 then Exit;
  if A.Y < TouchedFrom then TouchedFrom := A.Y;
  if A.Y = B.Y then
    Delete(FLines[A.Y].S, A.X + 1, B.X - A.X)
  else
  begin
    FLines[A.Y].S := Copy(FLines[A.Y].S, 1, A.X) +
                     Copy(FLines[B.Y].S, B.X + 1, MaxInt);
    FLines[A.Y].E := FLines[B.Y].E;
    RemoveLines(A.Y + 1, B.Y - A.Y);
  end;
end;

function TEdBuf.RawInsert(const A: TPos; const T: UnicodeString): TPos;
var
  p, q, len, n, y: Integer;
  e, tailE: TEol;
  tail: UnicodeString;
begin
  Result := A;
  if T = '' then Exit;
  if A.Y < TouchedFrom then TouchedFrom := A.Y;

  { колко нови реда }
  n := 0;
  p := 1;
  repeat
    q := NextEol(T, p, len, e);
    if q = 0 then Break;
    Inc(n);
    p := q + len;
  until False;

  if n = 0 then
  begin
    Insert(T, FLines[A.Y].S, A.X + 1);
    Inc(Result.X, Length(T));
    Exit;
  end;

  tail  := Copy(FLines[A.Y].S, A.X + 1, MaxInt);
  tailE := FLines[A.Y].E;
  InsertLines(A.Y + 1, n);
  p := 1;
  y := A.Y;
  repeat
    q := NextEol(T, p, len, e);
    if q = 0 then Break;
    if y = A.Y then
      FLines[y].S := Copy(FLines[y].S, 1, A.X) + Copy(T, p, q - p)
    else
      FLines[y].S := Copy(T, p, q - p);
    FLines[y].E := e;
    Inc(y);
    p := q + len;
  until False;
  FLines[y].S := Copy(T, p, MaxInt) + tail;
  FLines[y].E := tailE;
  Result := MkPos(y, Length(T) - p + 1);
end;

{ ================= undo ================= }

procedure TEdBuf.DropRedo;
begin
  SetLength(FRedo, 0);
  FRn := 0;
end;

procedure TEdBuf.DropHistory;
begin
  SetLength(FUndo, 0);
  FUn := 0;
  DropRedo;
end;

procedure TEdBuf.Push(var Arr: TUndoArr; var N: Integer; const U: TUndo);
begin
  if N >= Length(Arr) then SetLength(Arr, N + N div 2 + 32);
  Arr[N] := U;
  Inc(N);
end;

function TEdBuf.Edit(const A, B: TPos; const T: UnicodeString;
                     Kind: TEditKind; const Car: TPos): TPos;
var
  u: TUndo;
  e: TPos;
  merge: Boolean;
begin
  u.Del := TextOf(A, B);
  if (u.Del = '') and (T = '') then Exit(A);
  if u.Del = T then Exit(PosAfter(A, T));

  RawDelete(A, B);
  Result := RawInsert(A, T);

  { нова промяна -> redo историята отпада }
  DropRedo;
  if FSaveAt > FUn then FSaveAt := -1;

  { сливане: поредно писане на дума или поредно триене = една стъпка }
  merge := False;
  if (FUn > 0) and (FGrpDepth = 0) and (Kind <> ekOther) and
     (FUndo[FUn - 1].Kind = Kind) and (FSaveAt <> FUn) then
    case Kind of
      ekType:
        if (u.Del = '') and (Length(T) > 0) and (FUndo[FUn - 1].Ins <> '') then
        begin
          e := PosAfter(FUndo[FUn - 1].At, FUndo[FUn - 1].Ins);
          merge := (CmpPos(e, A) = 0) and
            not ((FUndo[FUn - 1].Ins[Length(FUndo[FUn - 1].Ins)] <= ' ') and (T[1] > ' '));
          if merge then FUndo[FUn - 1].Ins := FUndo[FUn - 1].Ins + T;
        end;
      ekBack:
        if (T = '') and (FUndo[FUn - 1].Ins = '') then
        begin
          merge := CmpPos(FUndo[FUn - 1].At, B) = 0;
          if merge then
          begin
            FUndo[FUn - 1].Del := u.Del + FUndo[FUn - 1].Del;
            FUndo[FUn - 1].At := A;
          end;
        end;
    end;
  if merge then Exit;

  u.At := A;
  u.Ins := T;
  u.Kind := Kind;
  u.CarB := Car;
  if FGrpDepth = 0 then Inc(FGrp);
  u.Grp := FGrp;
  Push(FUndo, FUn, u);
end;

procedure TEdBuf.BeginGroup;
begin
  if FGrpDepth = 0 then Inc(FGrp);
  Inc(FGrpDepth);
end;

procedure TEdBuf.EndGroup;
begin
  if FGrpDepth > 0 then Dec(FGrpDepth);
end;

procedure TEdBuf.Seal;
begin
  if FUn > 0 then FUndo[FUn - 1].Kind := ekOther;
end;

function TEdBuf.Undo(out Car: TPos): Boolean;
var
  u: TUndo;
  g: Integer;
begin
  Car := MkPos(0, 0);
  Result := FUn > 0;
  if not Result then Exit;
  g := FUndo[FUn - 1].Grp;
  while (FUn > 0) and (FUndo[FUn - 1].Grp = g) do
  begin
    Dec(FUn);
    u := FUndo[FUn];
    FUndo[FUn] := Default(TUndo);
    RawDelete(Clamp(u.At), Clamp(PosAfter(u.At, u.Ins)));
    RawInsert(Clamp(u.At), u.Del);
    Car := Clamp(u.CarB);
    u.Kind := ekOther;
    Push(FRedo, FRn, u);
  end;
end;

function TEdBuf.Redo(out Car: TPos): Boolean;
var
  u: TUndo;
  g: Integer;
begin
  Car := MkPos(0, 0);
  Result := FRn > 0;
  if not Result then Exit;
  g := FRedo[FRn - 1].Grp;
  while (FRn > 0) and (FRedo[FRn - 1].Grp = g) do
  begin
    Dec(FRn);
    u := FRedo[FRn];
    FRedo[FRn] := Default(TUndo);
    RawDelete(Clamp(u.At), Clamp(PosAfter(u.At, u.Del)));
    Car := RawInsert(Clamp(u.At), u.Ins);
    Push(FUndo, FUn, u);
  end;
end;

function TEdBuf.Modified: Boolean;
begin
  Result := FSaveAt <> FUn;
end;

procedure TEdBuf.ForceModified;
begin
  FSaveAt := -1;
end;

{ ================= краища на редове ================= }

function TEdBuf.EolStr: UnicodeString;
begin
  case EolDef of
    eoLF: Result := #10;
    eoCR: Result := #13;
  else
    Result := #13#10;
  end;
end;

function TEdBuf.MixedEol: Boolean;
var
  y: Integer;
begin
  for y := 0 to FCount - 2 do
    if FLines[y].E <> EolDef then Exit(True);
  Result := False;
end;

{ Смяната на всички краища не минава през undo: старите стъпки носят
  старите краища, затова историята се нулира. }
procedure TEdBuf.SetAllEol(E: TEol);
var
  y: Integer;
begin
  EolDef := E;
  FCrMode := E = eoCR;
  for y := 0 to FCount - 2 do FLines[y].E := E;
  DropHistory;
  FSaveAt := -1;
end;

{ чужд текст (клипборд) -> краищата на този файл }
function TEdBuf.NormEol(const T: UnicodeString): UnicodeString;
var
  i, n, k: Integer;
  e: UnicodeString;
begin
  e := EolStr;
  n := Length(T);
  SetLength(Result, n * 2);
  k := 0;
  i := 1;
  while i <= n do
  begin
    if (T[i] = #13) or (T[i] = #10) then
    begin
      if (T[i] = #13) and (i < n) and (T[i + 1] = #10) then Inc(i);
      Inc(k); Result[k] := e[1];
      if Length(e) = 2 then begin Inc(k); Result[k] := e[2]; end;
    end
    else
    begin
      Inc(k);
      Result[k] := T[i];
    end;
    Inc(i);
  end;
  SetLength(Result, k);
end;

{ ================= търсене ================= }

function IsWholeWord(const S: UnicodeString; P, N: Integer): Boolean;
begin
  Result := ((P = 1) or not IsWordCh(S[P - 1])) and
            ((P + N > Length(S)) or not IsWordCh(S[P + N]));
end;

{ следващото съвпадение в реда от From нататък (1-базирано); 0 = няма }
function HitFrom(const Nd, S: UnicodeString; From: Integer; Word: Boolean): Integer;
begin
  Result := Pos(Nd, S, From);
  while (Result > 0) and Word and not IsWholeWord(S, Result, Length(Nd)) do
    Result := Pos(Nd, S, Result + 1);
end;

function Fold(const S: UnicodeString; CaseS: Boolean): UnicodeString;
begin
  if CaseS then Result := S else Result := Lo(S);
end;

{ Fwd: първото съвпадение с начало >= From;  назад: последното с начало < From.
  Превърта през края на файла. }
function TEdBuf.Find(const Needle: UnicodeString; From: TPos; Fwd, CaseS, Word: Boolean;
                     out Hit: TPos): Boolean;
var
  nd, s: UnicodeString;
  y, step, p, last, lim: Integer;
begin
  Result := False;
  Hit := From;
  if Needle = '' then Exit;
  nd := Fold(Needle, CaseS);
  y := From.Y;
  { +1: началният ред се гледа втори път, целият }
  for step := 0 to FCount do
  begin
    s := Fold(FLines[y].S, CaseS);
    if Fwd then
    begin
      if step = 0 then p := HitFrom(nd, s, From.X + 1, Word) else p := HitFrom(nd, s, 1, Word);
      if p > 0 then begin Hit := MkPos(y, p - 1); Exit(True); end;
      Inc(y);
      if y >= FCount then y := 0;
    end
    else
    begin
      if step = 0 then lim := From.X else lim := MaxInt;
      last := 0;
      p := HitFrom(nd, s, 1, Word);
      while (p > 0) and (p - 1 < lim) do
      begin
        last := p;
        p := HitFrom(nd, s, p + 1, Word);
      end;
      if last > 0 then begin Hit := MkPos(y, last - 1); Exit(True); end;
      Dec(y);
      if y < 0 then y := FCount - 1;
    end;
  end;
end;

function TEdBuf.ReplaceAll(const Needle, Repl: UnicodeString; CaseS, Word: Boolean;
                           const From, Car: TPos): Integer;
var
  nd, s, src, dst: UnicodeString;
  y, p, done, hits: Integer;
begin
  Result := 0;
  if Needle = '' then Exit;
  nd := Fold(Needle, CaseS);
  BeginGroup;
  try
    for y := From.Y to FCount - 1 do
    begin
      src := FLines[y].S;
      s := Fold(src, CaseS);
      if y = From.Y then p := HitFrom(nd, s, From.X + 1, Word) else p := HitFrom(nd, s, 1, Word);
      if p = 0 then Continue;
      dst := '';
      done := 1;
      hits := 0;
      while p > 0 do
      begin
        dst := dst + Copy(src, done, p - done) + Repl;
        done := p + Length(nd);
        Inc(hits);
        p := HitFrom(nd, s, done, Word);
      end;
      dst := dst + Copy(src, done, MaxInt);
      Inc(Result, hits);
      Edit(MkPos(y, 0), MkPos(y, Length(src)), dst, ekOther, Car);
    end;
  finally
    EndGroup;
  end;
end;

{ ================= текст <-> байтове ================= }

procedure TEdBuf.SetText(const T: UnicodeString);
var
  i, nCrLf, nLf, nCr: Integer;
begin
  Clear;
  nCrLf := 0; nLf := 0; nCr := 0;
  i := 1;
  while i <= Length(T) do
  begin
    if T[i] = #10 then Inc(nLf)
    else if T[i] = #13 then
      if (i < Length(T)) and (T[i + 1] = #10) then begin Inc(nCrLf); Inc(i); end
      else Inc(nCr);
    Inc(i);
  end;
  FCrMode := (nCr > 0) and (nLf = 0) and (nCrLf = 0);
  if FCrMode then EolDef := eoCR
  else if nLf > nCrLf then EolDef := eoLF
  else EolDef := eoCRLF;
  RawInsert(MkPos(0, 0), T);
  TouchedFrom := 0;
end;

function TEdBuf.GetText: UnicodeString;
begin
  Result := TextOf(MkPos(0, 0), MkPos(FCount - 1, Length(FLines[FCount - 1].S)));
end;

function TEdBuf.LoadBytes(const R: RawByteString; Force: Boolean; ForceEnc: TEnc): Boolean;
var
  u: UnicodeString;
  n, i, skip: Integer;
  en: TEnc;
begin
  Result := True;
  n := Length(R);
  skip := 0;
  u := '';

  if Force then en := ForceEnc
  else if HasUtf8Bom(R) then en := enUTF8BOM
  else if (n >= 2) and not Odd(n) and (Ord(R[1]) = $FF) and (Ord(R[2]) = $FE) then en := enUTF16LE
  else if (n >= 2) and not Odd(n) and (Ord(R[1]) = $FE) and (Ord(R[2]) = $FF) then en := enUTF16BE
  else en := enUTF8;

  if en in [enUTF8, enUTF8BOM] then
  begin
    if HasUtf8Bom(R) then
    begin
      skip := 3;
      en := enUTF8BOM;
    end
    else en := enUTF8;
    if not BytesToW(CP_UTF8, F_ERR_INVALID, PAnsiChar(R) + skip, n - skip, u) then
    begin
      if Force then Exit(False);
      skip := 0;
      en := GuessOneByte(R);
    end;
  end;

  case en of
    enUTF16LE, enUTF16BE:
      begin
        if Odd(n) then Exit(False);
        SetLength(u, n div 2);
        if n > 0 then Move(R[1], u[1], n);
        if en = enUTF16BE then SwapBytes(u);
        { BOM-ът не е част от текста; при запис винаги го връщаме }
        if (u <> '') and (u[1] = #$FEFF) then Delete(u, 1, 1);
      end;
    enCP1251: if not BytesToW(1251, 0, PAnsiChar(R), n, u) then Exit(n = 0);
    enCP866:  if not BytesToW(866, 0, PAnsiChar(R), n, u) then Exit(n = 0);
    enMIK:
      begin
        SetLength(u, n);
        for i := 1 to n do
          case Ord(R[i]) of
            $00..$7F: u[i] := WideChar(Ord(R[i]));
            $80..$BF: u[i] := WideChar($0410 + Ord(R[i]) - $80);
          else
            u[i] := WideChar(MikHi[Ord(R[i])]);
          end;
      end;
  end;

  SetText(u);
  Enc := en;
end;

function TEdBuf.SaveBytes(out R: RawByteString): Boolean;
var
  u: UnicodeString;
  i, k, n: Integer;
  w: Word;
  bad: LongBool;
  cp: UINT;
  found: Boolean;
begin
  Result := True;
  R := '';
  u := GetText;
  n := Length(u);
  case Enc of
    enUTF8, enUTF8BOM:
      begin
        if n > 0 then
        begin
          k := WideCharToMultiByte(CP_UTF8, F_WERR_INVALID, @u[1], n, nil, 0, nil, nil);
          if k <= 0 then
          begin
            Result := False;         { самотен сурогат: ще стане U+FFFD }
            k := WideCharToMultiByte(CP_UTF8, 0, @u[1], n, nil, 0, nil, nil);
          end;
          SetLength(R, k);
          WideCharToMultiByte(CP_UTF8, 0, @u[1], n, @R[1], k, nil, nil);
        end;
        if Enc = enUTF8BOM then
        begin
          k := Length(R);
          SetLength(R, k + 3);
          if k > 0 then Move(R[1], R[4], k);
          R[1] := AnsiChar($EF); R[2] := AnsiChar($BB); R[3] := AnsiChar($BF);
        end;
      end;
    enUTF16LE, enUTF16BE:
      begin
        u := WideChar($FEFF) + u;
        if Enc = enUTF16BE then SwapBytes(u);
        SetLength(R, Length(u) * 2);
        Move(u[1], R[1], Length(R));
      end;
    enCP1251, enCP866:
      if n > 0 then
      begin
        if Enc = enCP1251 then cp := 1251 else cp := 866;
        bad := False;
        k := WideCharToMultiByte(cp, F_NO_BEST_FIT, @u[1], n, nil, 0, nil, nil);
        SetLength(R, k);
        WideCharToMultiByte(cp, F_NO_BEST_FIT, @u[1], n, @R[1], k, nil, @bad);
        Result := not bad;
      end;
    enMIK:
      begin
        SetLength(R, n);
        for i := 1 to n do
        begin
          w := Ord(u[i]);
          if w < $80 then R[i] := AnsiChar(w)
          else if (w >= $0410) and (w <= $044F) then R[i] := AnsiChar($80 + w - $0410)
          else
          begin
            found := False;
            for k := $C0 to $FF do
              if MikHi[k] = w then begin R[i] := AnsiChar(k); found := True; Break; end;
            if not found then begin R[i] := '?'; Result := False; end;
          end;
        end;
      end;
  end;
end;

{ ================= диск ================= }

function TEdBuf.LoadFile(const Path: UnicodeString; Force: Boolean; ForceEnc: TEnc): TLoadResult;
var
  h: THandle;
  hi, lo: DWORD;
  r: RawByteString;
begin
  LastErr := 0;
  LastErrAt := Path;
  h := CreateFileW(PWideChar(LP(Path)), GENERIC_READ,
         FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE, nil,
         OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, 0);
  if h = INVALID_HANDLE_VALUE then
  begin
    LastErr := GetLastError;
    if LastErr = ERROR_FILE_NOT_FOUND then
    begin
      Clear;
      Exit(lrNew);
    end;
    Exit(lrError);
  end;
  hi := 0;
  lo := GetFileSize(h, @hi);
  if (hi > 0) or (lo > MAX_FILE) then
  begin
    CloseHandle(h);
    Exit(lrTooBig);
  end;
  if not ReadAllHandle(h, r) then
  begin
    LastErr := GetLastError;
    CloseHandle(h);
    Exit(lrError);
  end;
  CloseHandle(h);
  if LoadBytes(r, Force, ForceEnc) then Result := lrOk
  else Result := lrError;
end;

function WriteAll(h: THandle; const R: RawByteString): Boolean;
var
  off, n: Integer;
  put: DWORD;
begin
  off := 0;
  while off < Length(R) do
  begin
    n := Length(R) - off;
    if n > 1 shl 24 then n := 1 shl 24;
    put := 0;
    if not WriteFile(h, R[off + 1], n, put, nil) then Exit(False);
    if put = 0 then Exit(False);
    Inc(off, Integer(put));
  end;
  Result := True;
end;

function TEdBuf.SaveFile(const Path: UnicodeString; AllowLossy: Boolean): TSaveResult;
var
  r: RawByteString;
  h, ht: THandle;
  tmp: UnicodeString;
  haveTmp, ok, isNew: Boolean;
begin
  LastErr := 0;
  LastErrAt := Path;
  SafetyCopy := '';
  if not SaveBytes(r) and not AllowLossy then Exit(srLossy);

  { отваряме целта ПРЕДИ да пипнем каквото и да е: ако е само за четене
    или заключена, спираме тук и нищо не се е променило }
  isNew := False;
  h := CreateFileW(PWideChar(LP(Path)), GENERIC_WRITE, FILE_SHARE_READ, nil,
                   OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, 0);
  if (h = INVALID_HANDLE_VALUE) and (GetLastError = ERROR_FILE_NOT_FOUND) then
  begin
    isNew := True;
    h := CreateFileW(PWideChar(LP(Path)), GENERIC_WRITE, FILE_SHARE_READ, nil,
                     CREATE_NEW, FILE_ATTRIBUTE_NORMAL, 0);
  end;
  if h = INVALID_HANDLE_VALUE then
  begin
    LastErr := GetLastError;
    Exit(srError);
  end;

  { застраховка: пълното ново съдържание до файла. CREATE_NEW, за да не
    затрием чужд или останал от предишен провал файл. }
  haveTmp := False;
  tmp := Path + '.fedit~';
  if not isNew then
  begin
    ht := CreateFileW(PWideChar(LP(tmp)), GENERIC_WRITE, 0, nil,
                      CREATE_NEW, FILE_ATTRIBUTE_NORMAL, 0);
    if ht <> INVALID_HANDLE_VALUE then
    begin
      ok := WriteAll(ht, r) and FlushFileBuffers(ht);
      if not ok then LastErr := GetLastError;
      CloseHandle(ht);
      if not ok then
      begin
        { няма място: оригиналът още е непокътнат }
        DeleteFileW(PWideChar(LP(tmp)));
        CloseHandle(h);
        Exit(srError);
      end;
      haveTmp := True;
    end;
  end;

  ok := WriteAll(h, r) and SetEndOfFile(h);
  if ok then ok := FlushFileBuffers(h);
  if not ok then LastErr := GetLastError;
  CloseHandle(h);
  if not ok then
  begin
    if haveTmp then SafetyCopy := tmp;
    Exit(srError);
  end;
  if haveTmp then DeleteFileW(PWideChar(LP(tmp)));
  Seal;
  FSaveAt := FUn;
  Result := srOk;
end;

end.

program fedit;
{ ---------------------------------------------------------
  fedit - конзолен текстов редактор за Шило.
  Суров Win32 console API през uScreen; само системни
  DLL (kernel32/user32/shell32). Не иска admin.

    fpc -Twin64 -O2 -Fu..\common fedit.pas     (или -Twin32)

  Употреба: fedit [файл][:ред] [/r]
            dir | fedit            чете от тръба
    :ред    отвори на този ред (fedit main.pas:120)
    /r      само за четене

  Работи върху отделен екранен буфер: при изход в конзолата
  е точно това, което е било преди това.

  Затворен с X прозорец: незаписаното отива в <файл>.fedit-rescue
  и се предлага при следващото отваряне.
  --------------------------------------------------------- }
{$mode objfpc}{$H+}
{$codepage UTF8}
{$APPTYPE CONSOLE}

uses
  Windows, SysUtils, Misc, uScreen, uEdBuf;

{ ================= Win32, което го няма в RTL-а ================= }

function CreateConsoleScreenBuffer_(acc, share: DWORD; sa: Pointer; flags: DWORD;
  data: Pointer): THandle; stdcall; external 'kernel32.dll' name 'CreateConsoleScreenBuffer';
function SetConsoleTitleW_(p: PWideChar): LongBool; stdcall;
  external 'kernel32.dll' name 'SetConsoleTitleW';

type
  PPW = ^PWideChar;
function CommandLineToArgvW_(p: PWideChar; out n: LongInt): PPW; stdcall;
  external 'shell32.dll' name 'CommandLineToArgvW';

{ ================= вход ================= }

type
  TInKind = (ikNone, ikKey, ikChar, ikMouse, ikResize);
  TIn = record
    Kind: TInKind;
    VK: Word;
    Ch: WideChar;
    Ctrl, Alt, Shift: Boolean;
    MX, MY: Integer;
    Btn, Dbl, Move: Boolean;        { ляв бутон долу / двоен клик / движение }
    Wheel: Integer;                 { -1 нагоре, +1 надолу }
  end;

const
  WHEELED = 4;                      { MOUSE_WHEELED }

var
  hConIn : THandle;
  AltTap : Boolean = False;         { Alt е натиснат и нищо друго след него }
  { държи го главната нишка винаги, освен докато чака клавиш: само тогава
    буферът е цял и друга нишка може да го запише }
  Busy : TRTLCriticalSection;

procedure SaveRescue; forward;

function InputPending: Boolean;
var
  recs: array[0..15] of TInputRecord;
  got, i: DWORD;
begin
  Result := False;
  got := 0;
  if not PeekConsoleInputW(hConIn, recs[0], 16, got) then Exit;
  if got > 0 then
    for i := 0 to got - 1 do
      if (recs[i].EventType = KEY_EVENT) and recs[i].Event.KeyEvent.bKeyDown then
        case recs[i].Event.KeyEvent.wVirtualKeyCode of
          VK_SHIFT, VK_CONTROL, VK_MENU, VK_CAPITAL: ;
        else
          Exit(True);
        end;
end;

procedure ReadIn(out E: TIn);
var
  rec: TInputRecord;
  got, cks: DWORD;
  wc: WideChar;
  vk: Word;
  altGr, ok: Boolean;
begin
  E := Default(TIn);
  repeat
    got := 0;
    LeaveCriticalSection(Busy);
    ok := ReadConsoleInputW(hConIn, rec, 1, got);
    EnterCriticalSection(Busy);
    if not ok then
    begin
      { конзолата я няма -> няма кого да питаме }
      SaveRescue;
      Halt(1);
    end;
    if got = 0 then Continue;
    case rec.EventType of
      WINDOW_BUFFER_SIZE_EVENT:
        begin E.Kind := ikResize; Exit; end;

      _MOUSE_EVENT:
        begin
          if rec.Event.MouseEvent.dwButtonState <> 0 then AltTap := False;
          E.Kind := ikMouse;
          E.MX := rec.Event.MouseEvent.dwMousePosition.X;
          E.MY := rec.Event.MouseEvent.dwMousePosition.Y;
          { движение без бутон не ни интересува }
          if (rec.Event.MouseEvent.dwEventFlags = MOUSE_MOVED) and
             ((rec.Event.MouseEvent.dwButtonState and 1) = 0) then Continue;
          cks := rec.Event.MouseEvent.dwControlKeyState;
          E.Shift := (cks and SHIFT_PRESSED) <> 0;
          E.Btn := (rec.Event.MouseEvent.dwButtonState and 1) <> 0;
          E.Move := (rec.Event.MouseEvent.dwEventFlags and MOUSE_MOVED) <> 0;
          E.Dbl := (rec.Event.MouseEvent.dwEventFlags and DOUBLE_CLICK) <> 0;
          if (rec.Event.MouseEvent.dwEventFlags and WHEELED) <> 0 then
          begin
            E.Btn := False;
            if (rec.Event.MouseEvent.dwButtonState and $80000000) <> 0 then E.Wheel := 1
            else E.Wheel := -1;
          end;
          Exit;
        end;

      KEY_EVENT:
        begin
          vk := rec.Event.KeyEvent.wVirtualKeyCode;
          wc := WideChar(rec.Event.KeyEvent.UnicodeChar);
          if not rec.Event.KeyEvent.bKeyDown then
          begin
            { Alt+цифри, а и поставяне на знаци извън подредбата:
              символът пристига с отпускането на Alt }
            if (vk = VK_MENU) and (wc >= ' ') then
            begin
              E.Kind := ikChar;
              E.Ch := wc;
              AltTap := False;
              Exit;
            end;
            { самотен Alt = отвори менюто }
            if (vk = VK_MENU) and AltTap then
            begin
              AltTap := False;
              E.Kind := ikKey;
              E.VK := VK_MENU;
              Exit;
            end;
            Continue;
          end;
          cks := rec.Event.KeyEvent.dwControlKeyState;
          E.Ctrl  := (cks and (LEFT_CTRL_PRESSED or RIGHT_CTRL_PRESSED)) <> 0;
          E.Alt   := (cks and (LEFT_ALT_PRESSED or RIGHT_ALT_PRESSED)) <> 0;
          E.Shift := (cks and SHIFT_PRESSED) <> 0;
          E.VK := vk;
          AltTap := (vk = VK_MENU) and not E.Ctrl and not E.Shift;
          altGr := E.Ctrl and E.Alt and (wc >= ' ');
          case vk of
            VK_SHIFT, VK_CONTROL, VK_MENU, VK_CAPITAL, VK_NUMLOCK, VK_SCROLL,
            VK_LWIN, VK_RWIN, VK_APPS: Continue;
            VK_BACK, VK_TAB, VK_RETURN, VK_ESCAPE, VK_PRIOR..VK_DOWN,
            VK_INSERT, VK_DELETE, VK_F1..VK_F12:
              begin E.Kind := ikKey; Exit; end;
          end;
          if altGr or ((wc >= ' ') and (wc <> #127) and not E.Ctrl and not E.Alt) then
          begin
            E.Kind := ikChar;
            E.Ch := wc;
            E.Ctrl := False;
            E.Alt := False;
            Exit;
          end;
          { поставен текст може да дойде с голи знаци без VK }
          if (vk = 0) and ((wc = #13) or (wc = #10) or (wc = #9)) then
          begin
            E.Kind := ikKey;
            if wc = #9 then E.VK := VK_TAB else E.VK := VK_RETURN;
            Exit;
          end;
          { Ctrl+буква: по VK, не по знак, за да работи и на кирилица }
          if E.Ctrl or E.Alt then
          begin
            E.Kind := ikKey;
            E.Ch := wc;
            Exit;
          end;
        end;
    end;
  until False;
end;

{ ================= оцветяване ================= }

type
  TLang = (laNone, laPas, laC, laHash, laIni, laBat);
  TTok = (tkText, tkKey, tkStr, tkNum, tkCom, tkDir);
  TTokArr = array of TTok;

const
  PasKeys: UnicodeString = ' absolute and array as asm begin case class const constructor ' +
    'destructor dispose div do downto else end except exit external file finalization ' +
    'finally for forward function goto if implementation in inherited initialization ' +
    'inline interface is label library mod nil not object of on operator or out overload ' +
    'override packed private procedure program property protected public published raise ' +
    'record repeat result set shl shr stdcall string then threadvar to try type unit ' +
    'until uses var virtual while with xor ';
  CKeys: UnicodeString = ' async auto await bool break case catch char class const continue ' +
    'default delete do double else enum export extern false finally float fn for func ' +
    'function if impl import in int interface let long match mut namespace new null ' +
    'nullptr package private protected public pub return short signed sizeof static ' +
    'struct super switch template this throw trait true try type typedef typename ' +
    'union unsigned use using var virtual void volatile while ';
  HashKeys: UnicodeString = ' and as break case catch class continue def do done elif else ' +
    'esac except false fi finally for foreach from function if import in is lambda local ' +
    'none not or param pass raise return self switch then throw true try while with yield ';
  BatKeys: UnicodeString = ' call cd copy del dir do echo else errorlevel exist exit for goto if ' +
    'in md mkdir move not nul off on pause rd ren rmdir set setlocal endlocal shift start type ';

function LangOf(const Path: UnicodeString): TLang;
var
  e: UnicodeString;
begin
  e := Lo(ExtractFileExt(Path));
  case string(e) of
    '.pas', '.pp', '.lpr', '.dpr', '.inc', '.dpk': Result := laPas;
    '.c', '.h', '.cpp', '.hpp', '.cc', '.cs', '.java', '.js', '.ts', '.rs', '.go',
    '.json', '.css', '.php', '.kt', '.swift': Result := laC;
    '.py', '.ps1', '.psm1', '.sh', '.yml', '.yaml', '.toml', '.menu', '.pl', '.rb': Result := laHash;
    '.ini', '.cfg', '.conf', '.inf', '.reg', '.asm': Result := laIni;
    '.bat', '.cmd': Result := laBat;
  else
    Result := laNone;
  end;
end;

{ Един ред; St е състоянието от предишния: 0 нищо, 1 скоби, 2 скоба-звезда,
  3 наклонена-звезда. Връща състоянието за следващия. }
function Lex(const S: UnicodeString; St: Byte; La: TLang; var T: TTokArr; Want: Boolean): Byte;
var
  i, j, n: Integer;
  q: WideChar;
  w: UnicodeString;
  k: Boolean;

  procedure Mark(A, B: Integer; Tk: TTok);
  var z: Integer;
  begin
    if not Want then Exit;
    if B > n then B := n;
    for z := A to B do T[z - 1] := Tk;
  end;

  { коментар до затварящия знак; i застава след него }
  procedure Block(From: Integer; State: Byte; Tk: TTok);
  var e, len: Integer;
  begin
    case State of
      1: begin e := Pos(UnicodeString('}'), S, i); len := 1; end;
      2: begin e := Pos(UnicodeString('*)'), S, i); len := 2; end;
    else
      begin e := Pos(UnicodeString('*/'), S, i); len := 2; end;
    end;
    if e = 0 then
    begin
      Mark(From, n, Tk);
      i := n + 1;
      St := State;
    end
    else
    begin
      Mark(From, e + len - 1, Tk);
      i := e + len;
      St := 0;
    end;
  end;

  function At(P: Integer): WideChar;
  begin
    if P <= n then Result := S[P] else Result := #0;
  end;

begin
  n := Length(S);
  if Want then
  begin
    SetLength(T, n);
    if n > 0 then FillChar(T[0], n * SizeOf(TTok), 0);
  end;
  if La = laNone then Exit(0);
  i := 1;
  if St <> 0 then Block(1, St, tkCom);
  { без многоредови коментари няма какво да се помни }
  if not Want and not (La in [laPas, laC]) then Exit(0);

  while i <= n do
  begin
    q := S[i];
    case La of
      laPas:
        begin
          if q = '{' then
          begin
            j := i; Inc(i);
            if At(i) = '$' then Block(j, 1, tkDir) else Block(j, 1, tkCom);
            Continue;
          end;
          if (q = '(') and (At(i + 1) = '*') then
          begin j := i; Inc(i, 2); Block(j, 2, tkCom); Continue; end;
          if (q = '/') and (At(i + 1) = '/') then begin Mark(i, n, tkCom); Break; end;
        end;
      laC:
        begin
          if (q = '/') and (At(i + 1) = '*') then
          begin j := i; Inc(i, 2); Block(j, 3, tkCom); Continue; end;
          if (q = '/') and (At(i + 1) = '/') then begin Mark(i, n, tkCom); Break; end;
          if (q = '#') and (Trim(Copy(S, 1, i - 1)) = '') then
          begin
            j := i + 1;
            while (j <= n) and IsWordCh(S[j]) do Inc(j);
            Mark(i, j - 1, tkDir); i := j; Continue;
          end;
        end;
      laHash:
        if (q = '#') and ((i = 1) or (S[i - 1] <= ' ')) then begin Mark(i, n, tkCom); Break; end;
      laIni:
        begin
          if (q = ';') or ((q = '#') and (Trim(Copy(S, 1, i - 1)) = '')) then
          begin Mark(i, n, tkCom); Break; end;
          if (q = '[') and (Trim(Copy(S, 1, i - 1)) = '') then
          begin
            j := Pos(UnicodeString(']'), S, i);
            if j > 0 then begin Mark(i, j, tkKey); i := j + 1; Continue; end;
          end;
        end;
      laBat:
        if Trim(Copy(S, 1, i - 1)) = '' then
        begin
          w := Lo(Copy(S, i, 4));
          if (Copy(w, 1, 2) = '::') or (w = 'rem ') or (w = 'rem') then
          begin Mark(i, n, tkCom); Break; end;
          if q = ':' then begin Mark(i, n, tkDir); Break; end;
        end;
    end;

    { низове }
    if (q = '''') or ((q = '"') and (La <> laPas)) or ((q = '`') and (La = laC)) then
    begin
      if (q = '''') and (La in [laIni, laBat]) then begin Inc(i); Continue; end;
      j := i + 1;
      while (j <= n) and (S[j] <> q) do
      begin
        if (S[j] = '\') and (La = laC) then Inc(j);
        Inc(j);
      end;
      Mark(i, j, tkStr);
      i := j + 1;
      Continue;
    end;

    if IsWordCh(q) then
    begin
      j := i;
      while (j <= n) and IsWordCh(S[j]) do Inc(j);
      if Want then
        if (q >= '0') and (q <= '9') then Mark(i, j - 1, tkNum)
        else if j - i <= 16 then
        begin
          w := Copy(S, i, j - i);
          k := False;
          case La of
            laPas:  k := Pos(' ' + Lo(w) + ' ', PasKeys) > 0;
            laC:    k := Pos(' ' + w + ' ', CKeys) > 0;
            laHash: k := Pos(' ' + Lo(w) + ' ', HashKeys) > 0;
            laBat:  k := Pos(' ' + Lo(w) + ' ', BatKeys) > 0;
          end;
          if k then Mark(i, j - 1, tkKey);
        end;
      i := j;
      Continue;
    end;
    if (La = laPas) and ((q = '$') or (q = '#')) then
    begin
      j := i + 1;
      while (j <= n) and IsWordCh(S[j]) do Inc(j);
      if j > i + 1 then Mark(i, j - 1, tkNum);
      i := j;
      Continue;
    end;
    Inc(i);
  end;
  Result := St;
end;

{ ================= състояние ================= }

const
  TABW = 4;

var
  B: TEdBuf;
  FilePath: UnicodeString = '';
  Lang: TLang = laNone;
  ReadOnly: Boolean = False;
  Stamp: Int64 = 0;                 { време на файла при последното четене/запис }
  Cur, Anc: TPos;                   { курсор и котва; равни = няма избор }
  WantCol: Integer = -1;            { желана колона при движение нагоре/надолу }
  TopY: Integer = 0;
  LeftC: Integer = 0;
  Running: Boolean = True;
  Msg: UnicodeString = '';          { еднократно съобщение в статуса }
  MsgBad: Boolean = False;
  ShowNums: Boolean = True;
  UseTabs: Boolean = False;
  IndentW: Integer = 2;
  Needle: UnicodeString = '';
  ReplW: UnicodeString = '';
  CaseS: Boolean = False;
  WholeW: Boolean = False;
  HState: array of Byte;            { състояние в НАЧАЛОТО на всеки ред }
  HValid: Integer = 0;              { колко от тях са верни }
  hOldOut, hScr: THandle;
  StX: array[0..3] of Integer;      { начала на полетата в статуса; [3] = край }
  Dragging: Boolean = False;
  DragBar: Boolean = False;

function I2S(I: Int64): UnicodeString;
begin
  Result := UnicodeString(IntToStr(I));
end;

function MinI(A, C: Integer): Integer; inline;
begin
  if A < C then Result := A else Result := C;
end;

function MaxI(A, C: Integer): Integer; inline;
begin
  if A > C then Result := A else Result := C;
end;

procedure Say(const S: UnicodeString; Bad: Boolean = False);
begin
  Msg := S;
  MsgBad := Bad;
end;

function ErrText(Code: DWORD): UnicodeString;
begin
  case Code of
    ERROR_ACCESS_DENIED:     Result := 'достъпът е отказан (само за четене или иска admin)';
    ERROR_SHARING_VIOLATION: Result := 'друга програма го държи (виж с fhandle)';
    ERROR_PATH_NOT_FOUND:    Result := 'няма такава папка';
    ERROR_DISK_FULL, ERROR_HANDLE_DISK_FULL: Result := 'дискът е пълен';
    ERROR_INVALID_NAME:      Result := 'невалидно име';
  else
    Result := 'грешка ' + I2S(Code);
  end;
end;

{ ================= колони (табове, широки знаци, сурогати) ================= }

function IsWide(C: WideChar): Boolean; inline;
begin
  case Ord(C) of
    $1100..$115F, $2E80..$303E, $3041..$A4CF, $AC00..$D7A3,
    $F900..$FAFF, $FE30..$FE6F, $FF00..$FF60, $FFE0..$FFE6: Result := True;
  else
    Result := False;
  end;
end;

function IsHi(C: WideChar): Boolean; inline;
begin
  Result := (Ord(C) and $FC00) = $D800;
end;

function IsLo(C: WideChar): Boolean; inline;
begin
  Result := (Ord(C) and $FC00) = $DC00;
end;

function CellW(const S: UnicodeString; I, Col: Integer): Integer; inline;
begin
  if S[I] = #9 then Result := TABW - Col mod TABW
  else if S[I] < #$1100 then Result := 1
  else if IsWide(S[I]) then Result := 2
  else if IsLo(S[I]) and (I > 1) and IsHi(S[I - 1]) then Result := 0
  else Result := 1;
end;

function ColOf(const S: UnicodeString; X: Integer): Integer;
var
  i: Integer;
begin
  Result := 0;
  for i := 1 to MinI(X, Length(S)) do Inc(Result, CellW(S, i, Result));
end;

function XOf(const S: UnicodeString; Col: Integer): Integer;
var
  i, c, w: Integer;
begin
  c := 0;
  for i := 1 to Length(S) do
  begin
    w := CellW(S, i, c);
    { кликът в дясната половина на таб отива след него }
    if c + (w + 1) div 2 > Col then Exit(i - 1);
    Inc(c, w);
  end;
  Result := Length(S);
end;

function SnapX(const S: UnicodeString; X: Integer): Integer;
begin
  Result := X;
  if (X > 0) and (X < Length(S)) and IsLo(S[X + 1]) and IsHi(S[X]) then Dec(Result);
end;

{ ================= избор ================= }

function HasSel: Boolean;
begin
  Result := CmpPos(Cur, Anc) <> 0;
end;

procedure SelRange(out A, C: TPos);
begin
  if CmpPos(Cur, Anc) <= 0 then begin A := Cur; C := Anc; end
  else begin A := Anc; C := Cur; end;
end;

{ ================= рисуване ================= }

function TextTop: Integer; inline;
begin
  Result := 1;
end;

function TextRows: Integer;
begin
  Result := ScrH - 2;                { меню горе, статус долу }
  if Result < 1 then Result := 1;
end;

function Gutter: Integer;
begin
  if not ShowNums then Exit(0);
  Result := MaxI(4, Length(I2S(B.Count))) + 1;
  if Result > ScrW div 3 then Result := 0;
end;

function TextCols: Integer;
begin
  Result := MaxI(1, ScrW - Gutter - 1);      { последната колона е плъзгачът }
end;

function StateAt(Y: Integer): Byte;
var
  dummy: TTokArr;
begin
  if Lang = laNone then Exit(0);
  if B.TouchedFrom < MaxInt then
  begin
    HValid := MinI(HValid, B.TouchedFrom + 1);
    B.TouchedFrom := MaxInt;
  end;
  if Length(HState) < B.Count + 1 then SetLength(HState, B.Count + B.Count div 2 + 64);
  if HValid < 1 then
  begin
    HState[0] := 0;
    HValid := 1;
  end;
  dummy := nil;
  while HValid <= Y do
  begin
    HState[HValid] := Lex(B[HValid - 1], HState[HValid - 1], Lang, dummy, False);
    Inc(HValid);
  end;
  Result := HState[Y];
end;

function TokAttr(T: TTok): Word;
begin
  case T of
    tkKey: Result := Attr(clWhite, clBlack);
    tkStr: Result := Attr(clLtCyan, clBlack);
    tkNum: Result := Attr(clLtMag, clBlack);
    tkCom: Result := Attr(clGreen, clBlack);
    tkDir: Result := Attr(clYellow, clBlack);
  else
    Result := Attr(clLtGray, clBlack);
  end;
end;

procedure DrawLine(Row: Integer);
const
  LEAD = $100;  TRAIL = $200;       { COMMON_LVB_*_BYTE за широките знаци }
var
  y, g, sx, i, c, w, k, right, hs, he: Integer;
  s, low, nd, num: UnicodeString;
  t: TTokArr;
  a, sa: Word;
  p0, p1: TPos;
  sel: Boolean;
  ch: WideChar;
begin
  y := TopY + Row;
  g := Gutter;
  sx := TextTop + Row;
  right := TextCols;
  if y >= B.Count then Exit;
  s := B[y];
  if g > 0 then
  begin
    num := I2S(y + 1);
    if y = Cur.Y then a := Attr(clYellow, clBlack) else a := Attr(clDkGray, clBlack);
    PutStr(g - 1 - Length(num), sx, num, a);
  end;
  t := nil;
  Lex(s, StateAt(y), Lang, t, True);
  SelRange(p0, p1);
  sa := Attr(clBlack, clCyan);

  { съвпаденията с търсеното светят }
  hs := MaxInt; he := 0;
  nd := '';
  if Needle <> '' then
  begin
    if CaseS then begin nd := Needle; low := s; end
    else begin nd := Lo(Needle); low := Lo(s); end;
    hs := Pos(nd, low);
    if hs = 0 then hs := MaxInt else he := hs + Length(nd);
  end;

  c := 0;
  for i := 1 to Length(s) do
  begin
    w := CellW(s, i, c);
    if (hs <> MaxInt) and (i >= he) then
    begin
      hs := Pos(nd, low, he);
      if hs = 0 then hs := MaxInt else he := hs + Length(nd);
    end;
    if c - LeftC >= right then Break;
    if c + w > LeftC then
    begin
      a := TokAttr(t[i - 1]);
      if (i >= hs) and (i < he) then a := Attr(clBlack, clBrown);
      sel := ((y > p0.Y) or ((y = p0.Y) and (i - 1 >= p0.X))) and
             ((y < p1.Y) or ((y = p1.Y) and (i - 1 < p1.X)));
      if sel then a := sa;
      ch := s[i];
      if ch = #9 then
      begin
        for k := 0 to w - 1 do
          if (c + k >= LeftC) and (c + k - LeftC < right) then PutCh(g + c + k - LeftC, sx, ' ', a);
      end
      else if w = 2 then
      begin
        if (c >= LeftC) and (c + 1 - LeftC < right) then
        begin
          PutCh(g + c - LeftC, sx, ch, a or LEAD);
          PutCh(g + c + 1 - LeftC, sx, ch, a or TRAIL);
        end;
      end
      else if w = 1 then
      begin
        { управляващи знаци и двойки извън BMP: видим заместител }
        if (ch < ' ') or ((ch >= #$7F) and (ch < #$A0)) or IsHi(ch) or IsLo(ch) or (ch = #$FEFF) then
        begin
          ch := #$00BF;
          if not sel then a := Attr(clLtRed, clBlack);
        end;
        PutCh(g + c - LeftC, sx, ch, a);
      end;
    end;
    Inc(c, w);
  end;
  { избраният край на ред се вижда като една клетка }
  if (y >= p0.Y) and (y < p1.Y) and (c >= LeftC) and (c - LeftC < right) then
    PutCh(g + c - LeftC, sx, ' ', sa);
  if c - LeftC > right then PutCh(ScrW - 2, sx, #$00BB, Attr(clYellow, clBlack));
end;

{ ---- менюта: данни ---- }

type
  TCmd = (cmNone, cmSep, cmMenu, cmNew, cmOpen, cmSave, cmSaveAs, cmExit,
          cmUndo, cmRedo, cmCut, cmCopy, cmPaste, cmAll, cmDup, cmDelLine, cmUp, cmDown,
          cmFind, cmNext, cmPrev, cmReplace, cmGoto, cmCase, cmWord,
          cmNums, cmReread, cmEnc, cmEol, cmIndent, cmHelp);
  TMItem = record
    M: Integer;                     { в кое меню }
    T, K: UnicodeString;            { & пред буквата за бърз избор }
    C: TCmd;
  end;

const
  MENU_N = 5;
  MTitle: array[0..MENU_N - 1] of UnicodeString =
    ('&Файл', '&Редакция', '&Търсене', '&Изглед', '&Помощ');
  MLatin: array[0..MENU_N - 1] of WideChar = ('F', 'E', 'S', 'V', 'H');
  MItems: array[0..32] of TMItem = (
    (M: 0; T: '&Нов файл';              K: 'Ctrl+N';       C: cmNew),
    (M: 0; T: '&Отвори…';               K: 'Ctrl+O';       C: cmOpen),
    (M: 0; T: '&Запиши';                K: 'Ctrl+S';       C: cmSave),
    (M: 0; T: 'Запиши &като…';          K: 'Shift+F2';     C: cmSaveAs),
    (M: 0; T: '';                       K: '';             C: cmSep),
    (M: 0; T: '&Изход';                 K: 'Ctrl+Q';       C: cmExit),
    (M: 1; T: '&Върни';                 K: 'Ctrl+Z';       C: cmUndo),
    (M: 1; T: '&Повтори';               K: 'Ctrl+Y';       C: cmRedo),
    (M: 1; T: '';                       K: '';             C: cmSep),
    (M: 1; T: '&Изрежи';                K: 'Ctrl+X';       C: cmCut),
    (M: 1; T: '&Копирай';               K: 'Ctrl+C';       C: cmCopy),
    (M: 1; T: 'Поста&ви';               K: 'Ctrl+V';       C: cmPaste),
    (M: 1; T: 'Избери вси&чко';         K: 'Ctrl+A';       C: cmAll),
    (M: 1; T: '';                       K: '';             C: cmSep),
    (M: 1; T: '&Дублирай реда';         K: 'Ctrl+D';       C: cmDup),
    (M: 1; T: 'Изтри&й реда';           K: 'Ctrl+K';       C: cmDelLine),
    (M: 1; T: 'Премести на&горе';       K: 'Alt+↑';        C: cmUp),
    (M: 1; T: 'Премести на&долу';       K: 'Alt+↓';        C: cmDown),
    (M: 2; T: '&Търси…';                K: 'Ctrl+F';       C: cmFind),
    (M: 2; T: '&Следващо';              K: 'F3';           C: cmNext),
    (M: 2; T: '&Предишно';              K: 'Shift+F3';     C: cmPrev),
    (M: 2; T: '&Замени…';               K: 'Ctrl+H';       C: cmReplace),
    (M: 2; T: '&Иди на ред…';           K: 'Ctrl+G';       C: cmGoto),
    (M: 2; T: '';                       K: '';             C: cmSep),
    (M: 2; T: '&Главни/малки букви';    K: 'Alt+C';        C: cmCase),
    (M: 2; T: 'Само &цели думи';        K: 'Alt+W';        C: cmWord),
    (M: 3; T: '&Номера на редовете';    K: 'F9';           C: cmNums),
    (M: 3; T: '';                       K: '';             C: cmSep),
    (M: 3; T: '&Прочети пак като…';     K: 'F6';           C: cmReread),
    (M: 3; T: '&Кодировка за запис…';   K: 'Shift+F6';     C: cmEnc),
    (M: 3; T: 'К&рай на ред CRLF/LF';   K: 'F7';           C: cmEol),
    (M: 3; T: '&Отстъп: 2, 4 или таб';  K: 'F8';           C: cmIndent),
    (M: 4; T: '&Клавиши';               K: 'F1';           C: cmHelp));

  UNDERL = $8000;                   { COMMON_LVB_UNDERSCORE }

{ цветовете на обвивката на едно място }
function aBar: Word; inline;   begin Result := Attr(clWhite, clBlue); end;
function aBox: Word; inline;   begin Result := Attr(clWhite, clDkGray); end;
function aHot: Word; inline;   begin Result := Attr(clBlack, clGreen); end;
function aField: Word; inline; begin Result := Attr(clWhite, clBlack); end;

{ низ с & пред подчертаната буква; връща ширината }
function PutHot(X, Y: Integer; const S: UnicodeString; A: Word): Integer;
var
  i: Integer;
  hot: Boolean;
begin
  Result := 0;
  hot := False;
  for i := 1 to Length(S) do
    if S[i] = '&' then hot := True
    else
    begin
      if hot then PutCh(X + Result, Y, S[i], A or UNDERL) else PutCh(X + Result, Y, S[i], A);
      hot := False;
      Inc(Result);
    end;
end;

function HotOf(const S: UnicodeString): WideChar;
var
  p: Integer;
begin
  p := Pos(UnicodeString('&'), S);
  if p = 0 then Exit(#0);
  Result := Lo(S[p + 1])[1];
end;

function MenuX(M: Integer): Integer;
var
  i: Integer;
begin
  Result := 0;
  for i := 0 to M - 1 do Inc(Result, Length(MTitle[i]) + 1);  { -& +2 интервала }
end;

{ кое меню е на колона X; -1 ако никое }
function MenuAt(X: Integer): Integer;
var
  i: Integer;
begin
  for i := 0 to MENU_N - 1 do
    if (X >= MenuX(i)) and (X < MenuX(i + 1)) then Exit(i);
  Result := -1;
end;

{ Alt+буква: по кирилската буква или по латинския клавиш }
function MenuByKey(const E: TIn): Integer;
var
  i: Integer;
begin
  if E.Ch >= ' ' then
    for i := 0 to MENU_N - 1 do
      if Lo(E.Ch)[1] = HotOf(MTitle[i]) then Exit(i);
  for i := 0 to MENU_N - 1 do
    if E.VK = Ord(MLatin[i]) then Exit(i);
  Result := -1;
end;

procedure DrawMenuBar(Open: Integer);
var
  i, x: Integer;
  a: Word;
begin
  FillRect(0, 0, ScrW - 1, 0, ' ', aBar);
  for i := 0 to MENU_N - 1 do
  begin
    x := MenuX(i);
    if i = Open then a := aBox else a := aBar;
    FillRect(x, 0, MenuX(i + 1) - 1, 0, ' ', a);
    PutHot(x + 1, 0, MTitle[i], a);
  end;
end;

{ плътна кутия с рамка една клетка навътре }
procedure Panel(X, Y, W, H: Integer; const Title: UnicodeString);
begin
  FillRect(X, Y, X + W - 1, Y + H - 1, ' ', aBox);
  Box(X, Y, X + W - 1, Y + H - 1, aBox);
  if Title <> '' then PutStr(X + 2, Y, ' ' + Copy(Title, 1, W - 6) + ' ', aBox);
end;

procedure DrawChrome;
var
  a: Word;
  s, l: UnicodeString;
  y, h, th, ty, i, x: Integer;
  p0, p1: TPos;
  f: array[0..2] of UnicodeString;
begin
  DrawMenuBar(-1);
  y := ScrH - 1;
  for i := 0 to 3 do StX[i] := -1;
  if Msg <> '' then
  begin
    if MsgBad then a := Attr(clWhite, clRed) else a := aBar;
    FillRect(0, y, ScrW - 1, y, ' ', a);
    PutStr(1, y, Copy(Msg, 1, ScrW - 2), a);
  end
  else
  begin
    a := aBar;
    FillRect(0, y, ScrW - 1, y, ' ', a);
    f[0] := EolName[B.EolDef];
    f[1] := EncName[B.Enc];
    if UseTabs then f[2] := 'Табове' else f[2] := 'Интервали:' + I2S(IndentW);
    x := 1;
    for i := 0 to 2 do
    begin
      StX[i] := x;
      PutStr(x, y, '[' + f[i] + ']', a);
      Inc(x, Length(f[i]) + 4);
    end;
    StX[3] := x;
    s := I2S(Cur.Y + 1) + ':' + I2S(ColOf(B[Cur.Y], Cur.X) + 1);
    if HasSel then
    begin
      SelRange(p0, p1);
      if p0.Y = p1.Y then s := s + '  избрани ' + I2S(p1.X - p0.X)
      else s := s + '  избрани ' + I2S(p1.Y - p0.Y + 1) + ' реда';
    end;
    PutStr(x, y, s, a);
    Inc(x, Length(s) + 2);
    if FilePath = '' then l := 'Без име' else l := FilePath;
    if ReadOnly then l := l + ' (само за четене)';
    if B.Modified then l := '• ' + l;
    h := ScrW - x - 3;
    { пълният път не се събира -> само името }
    if (Length(l) > h) and (FilePath <> '') then
    begin
      l := ExtractFileName(FilePath);
      if B.Modified then l := '• ' + l;
    end;
    if Length(l) <= h then PutStr(ScrW - Length(l) - 3, y, '[' + l + ']', a);
  end;

  { плъзгач }
  h := TextRows;
  for y := 0 to h - 1 do PutCh(ScrW - 1, TextTop + y, #$2591, Attr(clDkGray, clBlack));
  if B.Count > h then
  begin
    th := MaxI(1, Int64(h) * h div B.Count);
    ty := Int64(TopY) * (h - th) div MaxI(1, B.Count - h);
    if ty > h - th then ty := h - th;
    for y := ty to ty + th - 1 do
      PutCh(ScrW - 1, TextTop + y, #$2588, Attr(clCyan, clBlack));
  end;
end;

procedure Draw;
var
  r: Integer;
begin
  ScrClear(Attr(clLtGray, clBlack));
  for r := 0 to TextRows - 1 do DrawLine(r);
  DrawChrome;
end;

procedure PlaceCaret;
var
  x, y: Integer;
begin
  x := ColOf(B[Cur.Y], Cur.X) - LeftC;
  y := Cur.Y - TopY;
  if (y >= 0) and (y < TextRows) and (x >= 0) and (x < TextCols) then
  begin
    GotoXY(Gutter + x, TextTop + y);
    ShowCursor(True);
  end
  else ShowCursor(False);
end;

procedure Reveal;
var
  c, w: Integer;
begin
  if Cur.Y < TopY then TopY := Cur.Y;
  if Cur.Y >= TopY + TextRows then TopY := Cur.Y - TextRows + 1;
  if TopY < 0 then TopY := 0;
  c := ColOf(B[Cur.Y], Cur.X);
  w := TextCols;
  if c < LeftC then LeftC := MaxI(0, c - w div 4);
  if c >= LeftC + w - 1 then LeftC := c - w + 1 + MinI(w div 4, 20);
  if (LeftC > 0) and (c < w - 1) then LeftC := 0;
end;

{ след скок: редът да е в средата, не залепен за ръба }
procedure Center;
begin
  if (Cur.Y < TopY) or (Cur.Y >= TopY + TextRows) then
    TopY := MaxI(0, Cur.Y - TextRows div 2);
end;

procedure Paint;
begin
  Draw;
  Flush;
  PlaceCaret;
end;

{ превъртане с граници }
procedure ScrollTo(Y: Integer);
begin
  TopY := MaxI(0, MinI(B.Count - TextRows, Y));
end;

procedure DoResize;
var
  c: TCoord;
begin
  ScrSync;
  { буферът = прозореца, иначе старата конзола оставя скрол }
  c.X := ScrW;
  c.Y := ScrH;
  SetConsoleScreenBufferSize(GetStdHandle(STD_OUTPUT_HANDLE), c);
end;

{ ================= подкани в статус реда ================= }

function FindOpts: UnicodeString;
begin
  Result := '';
  if CaseS then Result := Result + ' [Аа]';
  if WholeW then Result := Result + ' [цяла дума]';
end;

function ClipGet(out S: UnicodeString): Boolean; forward;

{ за едноредовите полета: ако E е „постави“, дава първия ред от клипборда }
function PastedLine(const E: TIn; out S: UnicodeString): Boolean;
var
  i: Integer;
begin
  S := '';
  Result := ((E.Ctrl and (E.VK = Ord('V'))) or (E.Shift and (E.VK = VK_INSERT))) and ClipGet(S);
  for i := 1 to Length(S) do
    if S[i] < ' ' then
    begin
      SetLength(S, i - 1);
      Break;
    end;
end;

{ общото за прозорчетата: показва нарисуваното и чака събитие }
procedure ReadModal(out E: TIn);
begin
  Flush;
  ShowCursor(False);
  ReadIn(E);
  if E.Kind = ikResize then DoResize;
end;

function Clicked(const E: TIn): Boolean;
begin
  Result := (E.Kind = ikMouse) and E.Btn and not E.Move;
end;

{ фон на ред от списък; връща цвета за текста му }
function ListRow(X, Y, W: Integer; Selected: Boolean): Word;
begin
  if Selected then Result := aHot else Result := aBox;
  FillRect(X, Y, X + W - 1, Y, ' ', Result);
end;

{ FindMode: показва и сменя режимите на търсене с Alt+C / Alt+W }
function Ask(const Title: UnicodeString; var V: UnicodeString; FindMode: Boolean = False): Boolean;
var
  E: TIn;
  x, off, w, px: Integer;
  fresh: Boolean;
  s: UnicodeString;
  a: Word;
  Prompt, Hint, t: UnicodeString;
begin
  x := Length(V);
  off := 0;
  { първият знак замества старата стойност; подсказана папка се допълва }
  fresh := (V <> '') and (V[Length(V)] <> '\');
  Hint := '';
  Result := False;
  repeat
    Msg := '';
    if not InputPending then
    begin
      Draw;
      a := Attr(clWhite, clBlue);
      FillRect(0, ScrH - 1, ScrW - 1, ScrH - 1, ' ', a);
      Prompt := Title;
      if FindMode then
      begin
        Prompt := Prompt + FindOpts;
        Hint := 'Alt+C регистър  Alt+W дума';
      end;
      Prompt := Prompt + ':';
      px := Length(Prompt) + 2;
      PutStr(1, ScrH - 1, Prompt, Attr(clYellow, clBlue));
      w := MaxI(5, ScrW - px - 2);
      if x < off then off := x;
      if x - off >= w then off := x - w + 1;
      s := Copy(V, off + 1, w);
      if fresh then PutStr(px, ScrH - 1, s, Attr(clBlack, clCyan))
      else PutStr(px, ScrH - 1, s, a);
      if (Hint <> '') and (Length(V) + px + Length(Hint) + 3 < ScrW) then
        PutStr(ScrW - Length(Hint) - 1, ScrH - 1, Hint, Attr(clLtGray, clBlue));
      Flush;
      GotoXY(px + x - off, ScrH - 1);
      ShowCursor(True);
    end;
    ReadIn(E);
    case E.Kind of
      ikResize: DoResize;
      ikChar:
        begin
          if fresh then begin V := ''; x := 0; end;
          fresh := False;
          Insert(E.Ch, V, x + 1);
          Inc(x);
        end;
      ikKey:
        begin
          case E.VK of
            VK_ESCAPE: Exit(False);
            VK_RETURN: Exit(True);
            VK_LEFT:   if x > 0 then Dec(x);
            VK_RIGHT:  if x < Length(V) then Inc(x);
            VK_HOME:   x := 0;
            VK_END:    x := Length(V);
            VK_BACK:
              if fresh then begin V := ''; x := 0; end
              else if x > 0 then begin Delete(V, x, 1); Dec(x); end;
            VK_DELETE:
              if fresh then begin V := ''; x := 0; end
              else Delete(V, x + 1, 1);
          else
            if FindMode and E.Alt and (E.VK = Ord('C')) then begin CaseS := not CaseS; Continue; end;
            if FindMode and E.Alt and (E.VK = Ord('W')) then begin WholeW := not WholeW; Continue; end;
            if PastedLine(E, t) then
            begin
              if fresh then begin V := ''; x := 0; end;
              Insert(t, V, x + 1);
              Inc(x, Length(t));
            end;
          end;
          fresh := False;
        end;
    end;
  until False;
end;

{ прозорче с бутони; връща 'y', 'n' или #27 }
function Confirm(const Q: UnicodeString; WithNo: Boolean): WideChar;
const
  Lb: array[0..2] of UnicodeString = ('&Да', '&Не', '&Отказ');
  Rs: array[0..2] of WideChar = ('y', 'n', #27);
var
  E: TIn;
  bt: array[0..2] of Integer;       { кои бутони }
  bx: array[0..2] of Integer;
  n, i, w, x, y, cx, sel: Integer;
  a: Word;
begin
  bt[0] := 0;
  if WithNo then begin bt[1] := 1; bt[2] := 2; n := 3; end
  else begin bt[1] := 2; bt[2] := 2; n := 2; end;
  { при опасен въпрос (само Да/Отказ) Enter не бива да значи „да“ }
  if WithNo then sel := 0 else sel := 1;
  Msg := '';
  repeat
    Draw;
    w := MinI(MaxI(Length(Q) + 6, 40), ScrW);
    x := (ScrW - w) div 2;
    y := MaxI(1, ScrH div 2 - 4);
    Panel(x, y, w, 7, 'fedit');
    PutStr(x + 3, y + 2, Copy(Q, 1, w - 5), aBox);
    cx := x + 3;
    for i := 0 to n - 1 do
    begin
      bx[i] := cx;
      if i = sel then a := aHot else a := aBox;
      PutStr(cx, y + 4, '[ ', a);
      Inc(cx, 2 + PutHot(cx + 2, y + 4, Lb[bt[i]], a));
      PutStr(cx, y + 4, ' ]', a);
      Inc(cx, 4);
    end;
    ReadModal(E);
    case E.Kind of
      ikKey:
        case E.VK of
          VK_RETURN: Exit(Rs[bt[sel]]);
          VK_ESCAPE: Exit(#27);
          VK_LEFT:   sel := (sel + n - 1) mod n;
          VK_RIGHT, VK_TAB: sel := (sel + 1) mod n;
        end;
      ikChar:
        case E.Ch of
          'y', 'Y', 'д', 'Д': Exit('y');
          'n', 'N', 'н', 'Н': if WithNo then Exit('n') else Exit(#27);
          'о', 'О': Exit(#27);
        end;
      ikMouse:
        if Clicked(E) and (E.MY = y + 4) then
          for i := 0 to n - 1 do
            if (E.MX >= bx[i]) and (E.MX < bx[i] + Length(Lb[bt[i]]) + 3) then Exit(Rs[bt[i]]);
    end;
  until False;
end;

{ малък списък за избор; -1 = отказ }
function Pick(const Title: UnicodeString; const It: array of UnicodeString; Sel: Integer): Integer;
var
  E: TIn;
  i, w, h, x, y: Integer;
  a: Word;
begin
  Msg := '';
  repeat
    Draw;
    w := Length(Title) + 8;
    for i := 0 to High(It) do w := MaxI(w, Length(It[i]) + 8);
    h := Length(It) + 2;
    x := (ScrW - w) div 2;
    y := MaxI(1, (ScrH - h) div 2);
    Panel(x, y, w, h, Title);
    for i := 0 to High(It) do
    begin
      a := ListRow(x + 1, y + 1 + i, w - 2, i = Sel);
      PutStr(x + 3, y + 1 + i, It[i], a);
    end;
    ReadModal(E);
    case E.Kind of
      ikKey:
        case E.VK of
          VK_RETURN: Exit(Sel);
          VK_ESCAPE: Exit(-1);
          VK_UP:   Sel := (Sel + Length(It) - 1) mod Length(It);
          VK_DOWN: Sel := (Sel + 1) mod Length(It);
        end;
      ikMouse:
        if Clicked(E) then
        begin
          if (E.MX < x) or (E.MX >= x + w) or (E.MY < y) or (E.MY >= y + h) then Exit(-1);
          i := E.MY - y - 1;
          if (i >= 0) and (i <= High(It)) then Exit(i);
        end;
    end;
  until False;
end;

procedure Help;
const
  H: array[0..21] of UnicodeString = (
    'Ctrl+S  F2         запиши          Shift+F2   запиши като',
    'Ctrl+O             отвори          Ctrl+N     нов файл',
    'Ctrl+Q             изход           F10  Alt   меню',
    '',
    'Ctrl+Z / Ctrl+Y    назад / напред',
    'Ctrl+C / X / V     копирай / изрежи / постави',
    '                   без избор C и X взимат целия ред',
    'Shift+стрелки      избор           Ctrl+A     всичко',
    'Ctrl+стрелки       по думи         Ctrl+Home/End  начало/край',
    '',
    'Ctrl+F  F3         търси           Shift+F3   назад',
    'Ctrl+H  F4         замени          Ctrl+G  F5 иди на ред',
    'Alt+C  Alt+W       регистър / цяла дума при търсене',
    '',
    'Ctrl+D             дублирай реда   Ctrl+K     изтрий реда',
    'Alt+↑ / Alt+↓      премести реда   Tab/Shift+Tab  отстъп на избора',
    '',
    'F6                 прочети пак в друга кодировка',
    'Shift+F6           смени кодировката за запис',
    'F7                 CRLF / LF за целия файл',
    'F8                 таб или интервали',
    'F9                 номера на редовете');
var
  E: TIn;
  w, x, y, i: Integer;
  a: Word;
begin
  repeat
    Msg := '';
    Draw;
    w := 72;
    if w > ScrW - 1 then w := ScrW - 1;
    x := (ScrW - w) div 2;
    y := MaxI(0, (ScrH - Length(H) - 2) div 2);
    a := aBox;
    Panel(x, y, w, Length(H) + 2, 'Клавиши');
    for i := 0 to High(H) do PutStr(x + 2, y + 1 + i, Copy(H[i], 1, w - 3), a);
    PutStr(x + 2, y + Length(H) + 1, ' Esc затвори ', aHot);
    ReadModal(E);
  until (E.Kind in [ikKey, ikChar]) or Clicked(E);
end;

{ ================= клипборд ================= }

{ друга програма може да го държи за миг }
function ClipOpen: Boolean;
var
  i: Integer;
begin
  for i := 1 to 10 do
  begin
    if OpenClipboard(0) then Exit(True);
    Sleep(20);
  end;
  Result := False;
end;

function ClipSet(const S: UnicodeString): Boolean;
var
  h: HGLOBAL;
  bytes: SizeInt;
begin
  Result := ClipOpen;
  if not Result then Exit;
  EmptyClipboard;
  bytes := (Length(S) + 1) * SizeOf(WideChar);
  h := GlobalAlloc(GMEM_MOVEABLE, bytes);
  Result := h <> 0;
  if Result then
  begin
    Move(PWideChar(S)^, GlobalLock(h)^, bytes);
    GlobalUnlock(h);
    Result := SetClipboardData(CF_UNICODETEXT, h) <> 0;
    if not Result then GlobalFree(h);
  end;
  CloseClipboard;
end;

function ClipGet(out S: UnicodeString): Boolean;
var
  h: THandle;
begin
  S := '';
  Result := ClipOpen;
  if not Result then Exit;
  h := GetClipboardData(CF_UNICODETEXT);
  Result := h <> 0;
  if Result then
  begin
    S := UnicodeString(PWideChar(GlobalLock(h)));
    GlobalUnlock(h);
  end;
  CloseClipboard;
end;

{ ================= редактиране ================= }

function CanEdit: Boolean;
begin
  Result := not ReadOnly;
  if ReadOnly then Say('Отворен е само за четене', True);
end;

procedure SetCur(const P: TPos; Extend: Boolean);
begin
  Cur := B.Clamp(P);
  Cur.X := SnapX(B[Cur.Y], Cur.X);
  if not Extend then Anc := Cur;
end;

procedure Put(const T: UnicodeString; Kind: TEditKind);
var
  a, c: TPos;
begin
  if not CanEdit then Exit;
  SelRange(a, c);
  if CmpPos(a, c) <> 0 then Kind := ekOther;
  SetCur(B.Edit(a, c, T, Kind, Cur), False);
end;

{ колко празни знака има в началото на реда }
function LeadLen(const S: UnicodeString): Integer;
begin
  Result := 0;
  while (Result < Length(S)) and ((S[Result + 1] = ' ') or (S[Result + 1] = #9)) do Inc(Result);
end;

procedure DoEnter;
var
  s: UnicodeString;
  n: Integer;
  a, c: TPos;
begin
  SelRange(a, c);
  s := B[a.Y];
  n := 0;
  { автоотстъп, но не и насред поставяне: там текстът си носи своя }
  if not InputPending then n := MinI(a.X, LeadLen(s));
  Put(B.EolStr + Copy(s, 1, n), ekOther);
end;

function PrevPos(const P: TPos): TPos;
begin
  Result := P;
  if P.X > 0 then Result.X := SnapX(B[P.Y], P.X - 1)
  else if P.Y > 0 then Result := MkPos(P.Y - 1, Length(B[P.Y - 1]));
end;

function NextPos(const P: TPos): TPos;
var
  s: UnicodeString;
begin
  Result := P;
  s := B[P.Y];
  if P.X < Length(s) then
  begin
    Inc(Result.X);
    if (Result.X < Length(s)) and IsHi(s[Result.X]) and IsLo(s[Result.X + 1]) then Inc(Result.X);
  end
  else if P.Y < B.Count - 1 then Result := MkPos(P.Y + 1, 0);
end;

function Cls(C: WideChar): Integer;
begin
  if C <= ' ' then Result := 0
  else if IsWordCh(C) then Result := 1
  else Result := 2;
end;

function WordLeft(const P: TPos): TPos;
var
  s: UnicodeString;
  k: Integer;
begin
  if P.X = 0 then Exit(PrevPos(P));
  Result := P;
  s := B[P.Y];
  while (Result.X > 0) and (Cls(s[Result.X]) = 0) do Dec(Result.X);
  if Result.X = 0 then Exit;
  k := Cls(s[Result.X]);
  while (Result.X > 0) and (Cls(s[Result.X]) = k) do Dec(Result.X);
end;

function WordRight(const P: TPos): TPos;
var
  s: UnicodeString;
  k: Integer;
begin
  s := B[P.Y];
  if P.X >= Length(s) then Exit(NextPos(P));
  Result := P;
  k := Cls(s[Result.X + 1]);
  if k <> 0 then
    while (Result.X < Length(s)) and (Cls(s[Result.X + 1]) = k) do Inc(Result.X);
  while (Result.X < Length(s)) and (Cls(s[Result.X + 1]) = 0) do Inc(Result.X);
end;

procedure DelTo(const P: TPos; Kind: TEditKind);
var
  a, c: TPos;
begin
  if not CanEdit then Exit;
  if HasSel then begin Put('', ekOther); Exit; end;
  if CmpPos(P, Cur) < 0 then begin a := P; c := Cur; end
  else begin a := Cur; c := P; end;
  SetCur(B.Edit(a, c, '', Kind, Cur), False);
end;

{ редовете, засегнати от избора; крайният не се брои, ако изборът спира в началото му }
procedure SelLines(out Y0, Y1: Integer);
var
  a, c: TPos;
begin
  SelRange(a, c);
  Y0 := a.Y;
  Y1 := c.Y;
  if (Y1 > Y0) and (c.X = 0) then Dec(Y1);
end;

function IndentStr: UnicodeString;
begin
  if UseTabs then Result := #9 else Result := UnicodeString(StringOfChar(' ', IndentW));
end;

procedure DoTab(Back: Boolean);
var
  y, y0, y1, n, dc, da, col: Integer;
  s: UnicodeString;
begin
  if not CanEdit then Exit;
  SelLines(y0, y1);
  if not Back and (Cur.Y = Anc.Y) then
  begin
    if UseTabs then Put(#9, ekType)
    else
    begin
      col := ColOf(B[Cur.Y], MinI(Cur.X, Anc.X));
      Put(UnicodeString(StringOfChar(' ', IndentW - col mod IndentW)), ekType);
    end;
    Exit;
  end;
  dc := 0; da := 0;
  B.BeginGroup;
  for y := y0 to y1 do
  begin
    s := B[y];
    if not Back then
    begin
      if s = '' then Continue;
      n := Length(IndentStr);
      B.Edit(MkPos(y, 0), MkPos(y, 0), IndentStr, ekOther, Cur);
    end
    else
    begin
      n := 0;
      if (s <> '') and (s[1] = #9) then n := 1
      else while (n < IndentW) and (n < Length(s)) and (s[n + 1] = ' ') do Inc(n);
      if n = 0 then Continue;
      B.Edit(MkPos(y, 0), MkPos(y, n), '', ekOther, Cur);
      n := -n;
    end;
    if y = Cur.Y then dc := n;
    if y = Anc.Y then da := n;
  end;
  B.EndGroup;
  if (Cur.X > 0) or (Cur.Y <= y1) then Cur.X := MaxI(0, Cur.X + dc);
  if (Anc.X > 0) or (Anc.Y <= y1) then Anc.X := MaxI(0, Anc.X + da);
end;

procedure DoDup;
var
  p: TPos;
  s: UnicodeString;
begin
  if not CanEdit then Exit;
  p := Cur;
  s := B[p.Y];
  B.Edit(MkPos(p.Y, Length(s)), MkPos(p.Y, Length(s)), B.EolStr + s, ekOther, Cur);
  SetCur(MkPos(p.Y + 1, p.X), False);
end;

procedure LineSpan(Y0, Y1: Integer; out A, C: TPos);
begin
  if Y1 < B.Count - 1 then begin A := MkPos(Y0, 0); C := MkPos(Y1 + 1, 0); end
  else if Y0 > 0 then
  begin
    A := MkPos(Y0 - 1, Length(B[Y0 - 1]));
    C := MkPos(Y1, Length(B[Y1]));
  end
  else begin A := MkPos(0, 0); C := MkPos(Y1, Length(B[Y1])); end;
end;

procedure DoDelLine;
var
  y0, y1, x: Integer;
  a, c: TPos;
begin
  if not CanEdit then Exit;
  SelLines(y0, y1);
  LineSpan(y0, y1, a, c);
  x := Cur.X;
  B.Edit(a, c, '', ekOther, Cur);
  SetCur(MkPos(MinI(y0, B.Count - 1), x), False);
end;

{ размяна на блока със съседния ред: сменяме само текста, краищата си остават }
procedure DoMoveLine(D: Integer);
var
  y0, y1, a, c, y: Integer;
  t: UnicodeString;
begin
  if not CanEdit then Exit;
  SelLines(y0, y1);
  if (y0 + D < 0) or (y1 + D >= B.Count) then Exit;
  if D < 0 then begin a := y0 - 1; c := y1; end
  else begin a := y0; c := y1 + 1; end;
  if D > 0 then
  begin
    t := B[c];
    for y := y0 to y1 do t := t + B.EolStr + B[y];
  end
  else
  begin
    t := '';
    for y := y0 to y1 do t := t + B[y] + B.EolStr;
    t := t + B[a];
  end;
  B.Edit(MkPos(a, 0), MkPos(c, Length(B[c])), t, ekOther, Cur);
  Inc(Cur.Y, D);
  Inc(Anc.Y, D);
  Cur := B.Clamp(Cur);
  Anc := B.Clamp(Anc);
end;

procedure DoCopy(Cut: Boolean);
var
  a, c: TPos;
  s: UnicodeString;
begin
  if Cut and not CanEdit then Exit;
  if HasSel then
  begin
    SelRange(a, c);
    s := B.TextOf(a, c);
  end
  else s := B[Cur.Y] + #13#10;
  { нула в текста би отрязала клипборда по средата }
  if Pos(UnicodeString(#0), s) > 0 then
  begin
    Say('Изборът съдържа нулев знак, клипбордът не го носи', True);
    Exit;
  end;
  if not ClipSet(s) then
  begin
    Say('Клипбордът е зает, не е копирано', True);
    Exit;
  end;
  if Cut then
    if HasSel then Put('', ekOther) else DoDelLine;
end;

procedure DoPaste;
var
  s: UnicodeString;
begin
  if not CanEdit then Exit;
  if ClipGet(s) and (s <> '') then Put(B.NormEol(s), ekOther)
  else Say('В клипборда няма текст');
end;

{ ================= търсене / замяна ================= }

procedure FindNext(Fwd: Boolean);
var
  a, c, h: TPos;
begin
  SelRange(a, c);
  if Fwd then a := c;
  if not B.Find(Needle, a, Fwd, CaseS, WholeW, h) then
  begin
    Say('Няма „' + Needle + '“' + FindOpts);
    Exit;
  end;
  if Fwd and (CmpPos(h, a) < 0) then Say('Превъртях през края на файла');
  if not Fwd and (CmpPos(h, a) >= 0) then Say('Превъртях през началото на файла');
  Anc := h;
  Cur := MkPos(h.Y, h.X + Length(Needle));
  Center;
end;

{ пита какво да се търси (избраното на един ред е предложението) и застава
  в началото на избора, за да се намери и самото то }
function AskNeedle(const Title: UnicodeString): Boolean;
var
  a, c: TPos;
  v: UnicodeString;
begin
  SelRange(a, c);
  v := Needle;
  if HasSel and (a.Y = c.Y) then v := B.TextOf(a, c);
  Result := Ask(Title, v, True) and (v <> '');
  if not Result then Exit;
  Needle := v;
  Cur := a;
  Anc := a;
end;

procedure DoFind;
begin
  if AskNeedle('Търси') then FindNext(True);
end;

procedure DoReplace;
var
  r: UnicodeString;
  n: Integer;
  start, h: TPos;
  E: TIn;
  done: Boolean;
begin
  if not CanEdit then Exit;
  if not AskNeedle('Замени') then Exit;
  r := ReplW;
  if not Ask('С', r) then Exit;
  ReplW := r;
  n := 0;
  start := Cur;
  done := False;
  while not done do
  begin
    { само напред до края: иначе замяна „а“ с „аа“ не свършва }
    if not B.Find(Needle, start, True, CaseS, WholeW, h) or (CmpPos(h, start) < 0) then Break;
    Anc := h;
    Cur := MkPos(h.Y, h.X + Length(Needle));
    Center;
    Reveal;
    repeat
      Say('Замени?  [Enter/д] да  [н] прескочи  [в] всички до края  [Esc] стига');
      Paint;
      ReadIn(E);
      if E.Kind = ikResize then DoResize;
      if E.Kind = ikKey then
        if E.VK = VK_ESCAPE then begin done := True; Break; end
        else if E.VK = VK_RETURN then E.Ch := 'y';
      case E.Ch of
        'y', 'Y', 'д', 'Д':
          begin
            Put(ReplW, ekOther);
            start := Cur;
            Inc(n);
            Break;
          end;
        'n', 'N', 'н', 'Н': begin start := Cur; Break; end;
        'a', 'A', 'в', 'В':
          begin
            { от това място до края, като една undo стъпка }
            Inc(n, B.ReplaceAll(Needle, ReplW, CaseS, WholeW, h, Cur));
            SetCur(h, False);
            done := True;
            Break;
          end;
      end;
    until False;
  end;
  Anc := Cur;
  Center;
  if n = 0 then Say('Нищо не е заменено') else Say('Заменени: ' + I2S(n));
end;

procedure DoGoto;
var
  v: UnicodeString;
  n, code: Integer;
begin
  v := '';
  if not Ask('Ред (1-' + I2S(B.Count) + ')', v) then Exit;
  Val(string(Trim(v)), n, code);
  if code <> 0 then Exit;
  SetCur(MkPos(MaxI(0, MinI(n, B.Count) - 1), 0), False);
  Center;
end;

{ ================= файл ================= }

procedure GuessIndent;
var
  y, tabs, two, four, n: Integer;
  s: UnicodeString;
begin
  tabs := 0; two := 0; four := 0;
  for y := 0 to MinI(B.Count, 2000) - 1 do
  begin
    s := B[y];
    if s = '' then Continue;
    if s[1] = #9 then Inc(tabs)
    else
    begin
      n := LeadLen(s);
      if (n > 0) and (n < Length(s)) then
        if n mod 4 = 0 then Inc(four) else if n mod 4 = 2 then Inc(two);
    end;
  end;
  UseTabs := (tabs > two + four) or
             (Lo(ExtractFileExt(FilePath)) = '.menu');   { shilo.menu иска табове }
  if (four > 0) and (two = 0) then IndentW := 4 else IndentW := 2;
end;

procedure ResetView;
begin
  Cur := MkPos(0, 0);
  Anc := Cur;
  TopY := 0;
  LeftC := 0;
  HValid := 0;
  Lang := LangOf(FilePath);
  GuessIndent;
end;

procedure Retitle;
var
  s: UnicodeString;
begin
  if FilePath = '' then s := 'fedit' else s := ExtractFileName(FilePath) + ' - fedit';
  SetConsoleTitleW_(PWideChar(s));
end;

function FullPath(const P: UnicodeString): UnicodeString;
var
  buf: UnicodeString;
  n: DWORD;
  fp: PWideChar;
begin
  Result := P;
  if P = '' then Exit;
  SetLength(buf, 32768);
  fp := nil;
  n := GetFullPathNameW(PWideChar(P), 32768, PWideChar(buf), fp);
  if (n > 0) and (n < 32768) then Result := Copy(buf, 1, n);
end;

{ ---- спасяване при затворен прозорец ---- }

var
  RescueUsed: UnicodeString = '';   { от кой спасен файл е текстът в момента }
  Rescued: Boolean = False;
  evClose, evSaved: THandle;

function TempDir: UnicodeString;
var
  t: array[0..MAX_PATH] of WideChar;
begin
  t[0] := #0;
  GetTempPathW(MAX_PATH, @t[0]);
  Result := UnicodeString(PWideChar(@t[0]));
end;

{ Where = 0: до самия файл; 1: в %TEMP%, ако там не може да се пише }
function RescueName(Where, N: Integer): UnicodeString;
var
  i: Integer;
  h: LongWord;
  p: UnicodeString;
begin
  if FilePath = '' then Result := TempDir + 'fedit-untitled.fedit-rescue'
  else if Where = 0 then Result := FilePath + '.fedit-rescue'
  else
  begin
    p := Lo(FilePath);                { в %TEMP% различаваме еднаквите имена по пътя }
    h := 2166136261;
    for i := 1 to Length(p) do h := LongWord(QWord(h xor Ord(p[i])) * 16777619);
    Result := TempDir + ExtractFileName(FilePath) + '-' +
              UnicodeString(IntToHex(h, 8)) + '.fedit-rescue';
  end;
  if N > 0 then Result := Result + I2S(N);
end;

procedure DropRescue;
begin
  if RescueUsed <> '' then DeleteFileW(PWideChar(LP(RescueUsed)));
  RescueUsed := '';
end;

{ Вика се, когато процесът умира и няма кого да питаме. UTF-16 поема всичко,
  дори каквото кодировката на файла не може. }
procedure SaveRescue;
var
  r: RawByteString;
  h: THandle;
  w, n: Integer;
  ok: Boolean;
  name: UnicodeString;
begin
  if Rescued or (B = nil) or not B.Modified then Exit;
  Rescued := True;
  B.Enc := enUTF16LE;
  B.SaveBytes(r);
  for w := 0 to 1 do
    for n := 0 to 9 do                { чуждо или още непоискано спасено не се трие }
    begin
      name := RescueName(w, n);
      h := CreateFileW(PWideChar(LP(name)), GENERIC_WRITE, 0, nil, CREATE_NEW,
                       FILE_ATTRIBUTE_NORMAL, 0);
      if h = INVALID_HANDLE_VALUE then
        if GetLastError = ERROR_FILE_EXISTS then Continue else Break;
      ok := WriteAll(h, r) and FlushFileBuffers(h);
      CloseHandle(h);
      if ok then
      begin
        DropRescue;                   { текстът от стария е вече в новия }
        Exit;
      end;
      DeleteFileW(PWideChar(LP(name)));
      Break;
    end;
end;

{ Windows вика OnConsole в чужда нишка, непозната на RTL-а. Затова тя само
  дава знак, а записва тази тук. }
function RescueThread(P: Pointer): PtrInt;
begin
  Result := 0;
  WaitForSingleObject(evClose, INFINITE);
  EnterCriticalSection(Busy);
  try
    SaveRescue;
  except
  end;
  SetEvent(evSaved);
  { Busy остава наше: след това процесът свършва }
end;

function OnConsole(Ev: DWORD): LongBool; stdcall;
begin
  Result := True;                     { Ctrl+Break не убива редактора }
  if Ev < CTRL_CLOSE_EVENT then Exit;
  SetEvent(evClose);
  WaitForSingleObject(evSaved, 20000);
end;

procedure OfferRescue;
var
  w, n: Integer;
  name, q: UnicodeString;
  nb: TEdBuf;
begin
  if ReadOnly then Exit;
  name := '';
  for w := 1 downto 0 do
    for n := 0 to 9 do
      if FileStamp(RescueName(w, n)) <> 0 then
        if (name = '') or (FileStamp(RescueName(w, n)) > FileStamp(name)) then name := RescueName(w, n);
  if name = '' then Exit;
  q := 'Има незаписан текст от затворен прозорец. Да го заредя ли?';
  if (Stamp <> 0) and (Stamp > FileStamp(name)) then
    q := 'Има незаписан текст, но файлът е променян след него. Да го заредя ли?';
  case Confirm(q, True) of
    'y': ;
    'n': begin DeleteFileW(PWideChar(LP(name))); Exit; end;
  else
    Exit;                             { остава за друг път }
  end;
  nb := TEdBuf.Create;
  if nb.LoadFile(name, True, enUTF16LE) <> lrOk then
  begin
    nb.Free;
    Say('Не мога да го прочета: ' + name, True);
    Exit;
  end;
  nb.Enc := B.Enc;
  nb.ForceModified;
  B.Free;
  B := nb;
  RescueUsed := name;
  ResetView;
  Say('Зареден е незаписаният текст. Ctrl+S го записва във файла');
end;

function OpenPath(const P: UnicodeString): Boolean;
var
  nb: TEdBuf;
  r: TLoadResult;
  full: UnicodeString;
  at: DWORD;
begin
  Result := False;
  full := FullPath(P);
  at := GetFileAttributesW(PWideChar(LP(full)));
  if PathIsDir(full) then
  begin
    Say('Това е папка: ' + full, True);
    Exit;
  end;
  { зареждаме в нов буфер: при грешка текущият текст остава }
  nb := TEdBuf.Create;
  r := nb.LoadFile(full, False, enUTF8);
  if r in [lrError, lrTooBig] then
  begin
    if r = lrTooBig then Say('Над 256 MB, твърде голям за редактор', True)
    else Say('Не мога да го отворя: ' + ErrText(nb.LastErr), True);
    nb.Free;
    Exit;
  end;
  B.Free;
  B := nb;
  DropRescue;
  FilePath := full;
  Stamp := FileStamp(full);
  ResetView;
  Retitle;
  if r = lrNew then Say('Нов файл')
  else if B.MixedEol then Say('Смесени краища на редове; запазват се, F7 ги изравнява')
  else if (at <> $FFFFFFFF) and ((at and FILE_ATTRIBUTE_READONLY) <> 0) then
    Say('Файлът е с атрибут „само за четене“, записът ще откаже');
  OfferRescue;
  Result := True;
end;

function SaveTo(const P: UnicodeString): Boolean;
var
  r: TSaveResult;
  now: Int64;
begin
  Result := False;
  now := FileStamp(P);
  if Lo(P) = Lo(FilePath) then
  begin
    if (now <> Stamp) and (now <> 0) then
      if Confirm('Файлът е променен от друга програма. Да го презапиша ли?', False) <> 'y' then Exit;
  end
  else if now <> 0 then
    if Confirm('Файлът вече съществува. Да го презапиша ли?', False) <> 'y' then Exit;
  r := B.SaveFile(P, False);
  if r = srLossy then
  begin
    if Confirm('Има знаци извън ' + EncName[B.Enc] + ', ще станат „?“. Да запиша ли така?', False) <> 'y' then
    begin
      Say('Не е записан. Shift+F6 сменя кодировката', True);
      Exit;
    end;
    r := B.SaveFile(P, True);
  end;
  if r <> srOk then
  begin
    if B.SafetyCopy <> '' then
      Say('ЗАПИСЪТ СЕ ПРОВАЛИ (' + ErrText(B.LastErr) + '). Пълно копие: ' + B.SafetyCopy, True)
    else
      Say('Не е записан: ' + ErrText(B.LastErr), True);
    Exit;
  end;
  if FilePath <> P then
  begin
    FilePath := P;
    Lang := LangOf(P);
    HValid := 0;
    Retitle;
  end;
  Stamp := FileStamp(P);
  DropRescue;
  Say('Записан: ' + I2S(B.Count) + ' реда, ' + EncName[B.Enc]);
  Result := True;
end;

{ ---- прозорец за избор на файл ---- }

type
  TEntry = record
    N: UnicodeString;
    D: Boolean;
    Sz: Int64;
  end;
  TEntries = array of TEntry;

function EntryLess(const P, Q: TEntry): Boolean;
begin
  if P.D <> Q.D then Exit(P.D);
  if (P.N = '..') or (Q.N = '..') then Exit((P.N = '..') and (Q.N <> '..'));
  Result := Lo(P.N) < Lo(Q.N);
end;

procedure SortEntries(var L: TEntries; Lo, Hi: Integer);
var
  i, j: Integer;
  m, t: TEntry;
begin
  while Lo < Hi do
  begin
    i := Lo; j := Hi;
    m := L[(Lo + Hi) div 2];
    repeat
      while EntryLess(L[i], m) do Inc(i);
      while EntryLess(m, L[j]) do Dec(j);
      if i <= j then
      begin
        t := L[i]; L[i] := L[j]; L[j] := t;
        Inc(i); Dec(j);
      end;
    until i > j;
    if j - Lo < Hi - i then begin SortEntries(L, Lo, j); Lo := i; end
    else begin SortEntries(L, i, Hi); Hi := j; end;
  end;
end;

{ False = папката не се чете; L остава каквато е била }
function ReadFolder(const Dir: UnicodeString; var L: TEntries): Boolean;
var
  h: THandle;
  fd: TWin32FindDataW;
  n: Integer;
  nm: UnicodeString;
begin
  h := FindFirstFileW(PWideChar(LP(Dir + '*')), fd);
  if h = INVALID_HANDLE_VALUE then
    { празен корен на диск: няма дори „.“ }
    if GetLastError = ERROR_FILE_NOT_FOUND then begin SetLength(L, 0); Exit(True); end
    else Exit(False);
  SetLength(L, 0);
  n := 0;
  repeat
    nm := UnicodeString(PWideChar(@fd.cFileName[0]));
    if (nm = '.') or ((nm = '..') and (Length(Dir) <= 3)) then Continue;
    if n >= Length(L) then SetLength(L, n * 2 + 64);
    L[n].N := nm;
    L[n].D := (fd.dwFileAttributes and FILE_ATTRIBUTE_DIRECTORY) <> 0;
    L[n].Sz := (Int64(fd.nFileSizeHigh) shl 32) or fd.nFileSizeLow;
    Inc(n);
  until not FindNextFileW(h, fd);
  Windows.FindClose(h);
  SetLength(L, n);
  SortEntries(L, 0, n - 1);
  Result := True;
end;

{ V: начална стойност и резултат (пълен път) }
function FileDialog(const Title: UnicodeString; ForSave: Boolean; var V: UnicodeString): Boolean;
var
  E: TIn;
  L: TEntries;
  dir, name, t, full, err: UnicodeString;
  sel, top, rows, w, h, x, y, i, k, fw: Integer;
  a: Word;
  fresh, go, inList: Boolean;       { inList: последно е избирано от списъка, не писано }

  procedure Enter(const D: UnicodeString; const From: UnicodeString);
  var
    nd: UnicodeString;
    z: Integer;
  begin
    nd := FullPath(D);
    if (nd <> '') and (nd[Length(nd)] <> '\') then nd := nd + '\';
    if not ReadFolder(nd, L) then
    begin
      err := 'Папката не се отваря: ' + ErrText(GetLastError);
      Exit;
    end;
    dir := nd;
    inList := False;
    sel := 0;
    top := 0;
    { при качване нагоре заставаме на папката, от която идваме }
    for z := 0 to High(L) do
      if L[z].N = From then begin sel := z; Break; end;
    if not ForSave then name := '';
  end;

  procedure Up;
  var
    d: UnicodeString;
  begin
    if Length(dir) <= 3 then Exit;
    d := Copy(dir, 1, Length(dir) - 1);
    Enter(ExtractFilePath(d), ExtractFileName(d));
  end;

  procedure Choose(I: Integer);
  begin
    if (I < 0) or (I > High(L)) then Exit;
    sel := I;
    inList := True;
    if not L[I].D then begin name := L[I].N; fresh := True; end
    else if not ForSave then name := '';
  end;

begin
  Result := False;
  Msg := '';
  L := nil;
  dir := '';
  err := '';
  inList := False;
  name := ExtractFileName(V);
  t := name;
  Enter(ExtractFilePath(V), t);
  if dir = '' then Enter('.', t);
  if ForSave then name := t;
  fresh := name <> '';
  rows := 1; x := 0; y := 0; w := 0;
  repeat
    if not InputPending then
    begin
      Draw;
      w := MinI(72, ScrW - 2);
      h := MaxI(9, MinI(ScrH - 3, 24));
      x := (ScrW - w) div 2;
      y := MaxI(1, (ScrH - h) div 2);
      rows := h - 7;
      Panel(x, y, w, h, Title);
      t := dir;
      if Length(t) > w - 6 then t := '…' + Copy(t, Length(t) - w + 8, MaxInt);
      PutStr(x + 3, y + 1, t, aBox);
      fw := w - 11;
      PutStr(x + 3, y + 2, 'Име:', aBox);
      FillRect(x + 8, y + 2, x + 8 + fw - 1, y + 2, ' ', aField);
      t := name;
      if Length(t) > fw - 1 then t := Copy(t, Length(t) - fw + 2, MaxInt);
      if fresh and (t <> '') then a := Attr(clBlack, clLtGray) else a := aField;
      PutStr(x + 8, y + 2, t, a);
      if sel > High(L) then sel := High(L);
      if sel < 0 then sel := 0;
      if sel < top then top := sel;
      if sel >= top + rows then top := sel - rows + 1;
      for i := 0 to rows - 1 do
      begin
        k := top + i;
        if k > High(L) then Break;
        a := ListRow(x + 2, y + 4 + i, w - 4, k = sel);
        if L[k].D then PutStr(x + 3, y + 4 + i, Copy(L[k].N + '\', 1, w - 6), a)
        else
        begin
          PutStr(x + 3, y + 4 + i, Copy(L[k].N, 1, w - 18), a);
          PutStr(x + w - 4 - Length(I2S(L[k].Sz)), y + 4 + i, I2S(L[k].Sz), a);
        end;
      end;
      if err <> '' then PutStr(x + 3, y + h - 2, Copy(err, 1, w - 5), Attr(clWhite, clRed))
      else PutStr(x + 3, y + h - 2,
        Copy('Enter избор   Backspace нагоре   Esc отказ   D:\ друг диск', 1, w - 5), Attr(clBlack, clDkGray));
      Flush;
      GotoXY(x + 8 + MinI(Length(name), fw - 1), y + 2);
      ShowCursor(True);
    end;
    ReadIn(E);
    go := False;
    if E.Kind in [ikKey, ikChar] then err := '';
    case E.Kind of
      ikResize: DoResize;
      ikChar:
        begin
          if fresh then name := '';
          fresh := False;
          inList := False;
          name := name + E.Ch;
          { писането води и списъка }
          for i := 0 to High(L) do
            if Pos(Lo(name), Lo(L[i].N)) = 1 then begin sel := i; Break; end;
        end;
      ikKey:
        case E.VK of
          VK_ESCAPE: Exit;
          VK_RETURN: go := True;
          VK_UP:     Choose(MaxI(0, sel - 1));
          VK_DOWN:   Choose(MinI(High(L), sel + 1));
          VK_PRIOR:  Choose(MaxI(0, sel - rows));
          VK_NEXT:   Choose(MinI(High(L), sel + rows));
          VK_HOME:   Choose(0);
          VK_END:    Choose(High(L));
          VK_BACK:
            if (name = '') or (inList and (sel <= High(L)) and L[sel].D) then Up
            else if fresh then begin name := ''; fresh := False; end
            else SetLength(name, Length(name) - 1);
        else
          if PastedLine(E, t) then
          begin
            { „Копирай като път“ в Explorer слага кавички }
            if (Length(t) > 1) and (t[1] = '"') and (t[Length(t)] = '"') then t := Copy(t, 2, Length(t) - 2);
            if fresh then name := '';
            fresh := False;
            name := name + t;
          end;
        end;
      ikMouse:
        if E.Wheel <> 0 then Choose(MaxI(0, MinI(High(L), sel + E.Wheel * 3)))
        else if Clicked(E) and (E.MX > x) and (E.MX < x + w - 1) and
                (E.MY >= y + 4) and (E.MY < y + 4 + rows) then
        begin
          k := top + E.MY - y - 4;
          if k <= High(L) then
          begin
            Choose(k);
            go := E.Dbl;
          end;
        end;
    end;
    if go then
    begin
      t := Trim(name);
      if (t = '') or (inList and (sel <= High(L)) and L[sel].D) then
      begin
        if sel > High(L) then Continue;
        if L[sel].N = '..' then begin Up; Continue; end;
        t := L[sel].N;
      end;
      if (t[1] = '\') or ((Length(t) > 1) and (t[2] = ':')) then full := FullPath(t)
      else full := FullPath(dir + t);
      if PathIsDir(full) then
      begin
        Enter(full, '');
        if ForSave and not inList and (t = Trim(name)) then name := '';
        Continue;
      end;
      V := full;
      Exit(True);
    end;
  until False;
end;

function DoSaveAs: Boolean;
var
  v: UnicodeString;
begin
  v := FilePath;
  Result := False;
  if not FileDialog('Запиши като', True, v) then Exit;
  Result := SaveTo(v);
  if Result then ReadOnly := False;
end;

function DoSave: Boolean;
begin
  if (FilePath = '') or ReadOnly then Result := DoSaveAs
  else Result := SaveTo(FilePath);
end;

{ True = може да се продължи (записано, отказано от промените или чисто) }
function LeaveOk: Boolean;
begin
  if not B.Modified then Exit(True);
  case Confirm('Има незаписани промени. Да запиша ли?', True) of
    'y': Result := DoSave;
    'n': begin DropRescue; Result := True; end;
  else
    Result := False;
  end;
end;

procedure DoOpen;
var
  v: UnicodeString;
begin
  if not LeaveOk then Exit;
  v := ExtractFilePath(FilePath);
  if not FileDialog('Отвори файл', False, v) then Exit;
  if OpenPath(v) then ReadOnly := False;
end;

procedure DoNew;
begin
  if not LeaveOk then Exit;
  B.Clear;
  FilePath := '';
  Stamp := 0;
  ReadOnly := False;
  ResetView;
  Retitle;
end;

procedure DoEncoding(ForSave: Boolean);
var
  k: Integer;
  nb: TEdBuf;
  p: TPos;
begin
  if ForSave then
  begin
    if not CanEdit then Exit;
    k := Pick('Кодировка за запис', EncName, Ord(B.Enc));
    if (k < 0) or (TEnc(k) = B.Enc) then Exit;
    B.Enc := TEnc(k);
    B.ForceModified;
    Exit;
  end;
  if (FilePath = '') or (Stamp = 0) then
  begin
    Say('Файлът още не е на диска, няма какво да се препрочете');
    Exit;
  end;
  if B.Modified then
  begin
    Say('Препрочитането би загубило промените: първо запиши', True);
    Exit;
  end;
  k := Pick('Прочети пак като', EncName, Ord(B.Enc));
  if k < 0 then Exit;
  nb := TEdBuf.Create;
  if nb.LoadFile(FilePath, True, TEnc(k)) <> lrOk then
  begin
    nb.Free;
    Say('Файлът не е валиден ' + EncName[TEnc(k)], True);
    Exit;
  end;
  B.Free;
  B := nb;
  HValid := 0;
  p := Cur;
  SetCur(p, False);
  Stamp := FileStamp(FilePath);
  Say('Прочетен като ' + EncName[B.Enc]);
end;

procedure DoEolToggle;
begin
  if not CanEdit then Exit;
  if B.MixedEol then B.SetAllEol(B.EolDef)
  else if B.EolDef = eoCRLF then B.SetAllEol(eoLF)
  else B.SetAllEol(eoCRLF);
  Say('Край на ред: ' + EolName[B.EolDef] + ' навсякъде (undo историята е нулирана)');
end;

{ ================= клавиши ================= }

procedure MoveV(D: Integer; Ext: Boolean);
var
  y: Integer;
begin
  if WantCol < 0 then WantCol := ColOf(B[Cur.Y], Cur.X);
  y := Cur.Y + D;
  if y < 0 then begin SetCur(MkPos(0, 0), Ext); Exit; end;
  if y >= B.Count then begin SetCur(MkPos(B.Count - 1, MaxInt), Ext); Exit; end;
  SetCur(MkPos(y, XOf(B[y], WantCol)), Ext);
end;

procedure DoHome(Ext: Boolean);
var
  n: Integer;
begin
  n := LeadLen(B[Cur.Y]);
  if Cur.X = n then n := 0;
  SetCur(MkPos(Cur.Y, n), Ext);
end;

procedure SelectAll;
begin
  Anc := MkPos(0, 0);
  Cur := MkPos(B.Count - 1, Length(B[B.Count - 1]));
end;

procedure DoUndo(Back: Boolean);
var
  p: TPos;
  ok: Boolean;
begin
  if not CanEdit then Exit;
  if Back then ok := B.Undo(p) else ok := B.Redo(p);
  if ok then SetCur(p, False)
  else if Back then Say('Няма какво да върна')
  else Say('Няма какво да повторя');
end;

procedure CycleIndent;
begin
  if UseTabs then begin UseTabs := False; IndentW := 2; end
  else if IndentW = 2 then IndentW := 4
  else UseTabs := True;
  if UseTabs then Say('Tab вмъква таб') else Say('Tab вмъква ' + I2S(IndentW) + ' интервала');
end;

procedure RunMenu(M: Integer); forward;

{ единственото място, където командите се изпълняват: клавишите, менюто и
  полетата в статуса идват тук }
procedure Exec(C: TCmd);
begin
  case C of
    cmMenu:    RunMenu(0);
    cmNew:     DoNew;
    cmOpen:    DoOpen;
    cmSave:    DoSave;
    cmSaveAs:  DoSaveAs;
    cmExit:    if LeaveOk then Running := False;
    cmUndo:    DoUndo(True);
    cmRedo:    DoUndo(False);
    cmCut:     DoCopy(True);
    cmCopy:    DoCopy(False);
    cmPaste:   DoPaste;
    cmAll:     SelectAll;
    cmDup:     DoDup;
    cmDelLine: DoDelLine;
    cmUp:      DoMoveLine(-1);
    cmDown:    DoMoveLine(1);
    cmFind:    DoFind;
    cmNext, cmPrev:
      if Needle = '' then DoFind else FindNext(C = cmNext);
    cmReplace: DoReplace;
    cmGoto:    DoGoto;
    cmCase:
      begin
        CaseS := not CaseS;
        if CaseS then Say('Търсене: различава главни и малки')
        else Say('Търсене: без разлика главни/малки');
      end;
    cmWord:
      begin
        WholeW := not WholeW;
        if WholeW then Say('Търсене: само цели думи') else Say('Търсене: и части от думи');
      end;
    cmNums:    ShowNums := not ShowNums;
    cmReread:  DoEncoding(False);
    cmEnc:     DoEncoding(True);
    cmEol:     DoEolToggle;
    cmIndent:  CycleIndent;
    cmHelp:    Help;
  end;
  WantCol := -1;
end;

{ клавиш -> команда; cmNone, ако не е команда }
function KeyCmd(const E: TIn): TCmd;
const
  FPlain: array[1..10] of TCmd = (cmHelp, cmSave, cmNext, cmReplace, cmGoto,
    cmReread, cmEol, cmIndent, cmNums, cmMenu);
begin
  Result := cmNone;
  case E.VK of
    VK_MENU: Result := cmMenu;
    VK_F1..VK_F10:
      begin
        Result := FPlain[E.VK - VK_F1 + 1];
        if E.Shift then
          case Result of
            cmSave:   Result := cmSaveAs;
            cmNext:   Result := cmPrev;
            cmReread: Result := cmEnc;
          end;
      end;
    VK_UP:     if E.Alt then Result := cmUp;
    VK_DOWN:   if E.Alt then Result := cmDown;
    VK_DELETE: if E.Shift then Result := cmCut;
    VK_INSERT: if E.Shift then Result := cmPaste else if E.Ctrl then Result := cmCopy;
  else
    if E.Ctrl and not E.Alt then
      case Chr(E.VK and $FF) of
        'A': Result := cmAll;
        'C': Result := cmCopy;
        'X': Result := cmCut;
        'V': Result := cmPaste;
        'Z': if E.Shift then Result := cmRedo else Result := cmUndo;
        'Y': Result := cmRedo;
        'S': if E.Shift then Result := cmSaveAs else Result := cmSave;
        'O': Result := cmOpen;
        'N': Result := cmNew;
        'Q': Result := cmExit;
        'F': Result := cmFind;
        'H', 'R': Result := cmReplace;
        'G': Result := cmGoto;
        'D': Result := cmDup;
        'K': Result := cmDelLine;
      end
    else if E.Alt and (MenuByKey(E) < 0) then
      case Chr(E.VK and $FF) of
        'C': Result := cmCase;
        'W': Result := cmWord;
      end;
  end;
end;

procedure HandleKey(const E: TIn);
var
  vert: Boolean;
  p: TPos;
  c: TCmd;
begin
  c := KeyCmd(E);
  if c <> cmNone then
  begin
    Exec(c);
    Exit;
  end;
  vert := False;
  case E.VK of
    VK_UP:
      if E.Ctrl then begin TopY := MaxI(0, TopY - 1); if Cur.Y >= TopY + TextRows then MoveV(-1, False); end
      else begin MoveV(-1, E.Shift); vert := True; end;
    VK_DOWN:
      if E.Ctrl then begin TopY := MinI(B.Count - 1, TopY + 1); if Cur.Y < TopY then MoveV(1, False); end
      else begin MoveV(1, E.Shift); vert := True; end;
    VK_PRIOR:
      begin
        TopY := MaxI(0, TopY - TextRows + 1);
        MoveV(-(TextRows - 1), E.Shift); vert := True;
      end;
    VK_NEXT:
      begin
        ScrollTo(TopY + TextRows - 1);
        MoveV(TextRows - 1, E.Shift); vert := True;
      end;
    VK_LEFT:
      if E.Ctrl then SetCur(WordLeft(Cur), E.Shift)
      else if HasSel and not E.Shift then begin SelRange(p, Cur); Cur := p; Anc := p; end
      else SetCur(PrevPos(Cur), E.Shift);
    VK_RIGHT:
      if E.Ctrl then SetCur(WordRight(Cur), E.Shift)
      else if HasSel and not E.Shift then begin SelRange(p, Cur); Anc := Cur; end
      else SetCur(NextPos(Cur), E.Shift);
    VK_HOME:
      if E.Ctrl then SetCur(MkPos(0, 0), E.Shift) else DoHome(E.Shift);
    VK_END:
      if E.Ctrl then SetCur(MkPos(B.Count - 1, MaxInt), E.Shift)
      else SetCur(MkPos(Cur.Y, MaxInt), E.Shift);
    VK_RETURN: DoEnter;
    VK_TAB:    DoTab(E.Shift);
    VK_ESCAPE: begin Anc := Cur; Needle := ''; end;
    VK_BACK:
      if E.Ctrl then DelTo(WordLeft(Cur), ekOther) else DelTo(PrevPos(Cur), ekBack);
    VK_DELETE:
      if E.Ctrl then DelTo(WordRight(Cur), ekOther)
      else DelTo(NextPos(Cur), ekOther);
  else
    if E.Alt and (MenuByKey(E) >= 0) then RunMenu(MenuByKey(E));
  end;
  if not vert then WantCol := -1;
end;

procedure RunMenu(M: Integer);
var
  E: TIn;
  idx: array of Integer;
  i, n, sel, x, w, z: Integer;
  a: Word;
  on_: Boolean;

  procedure Load;
  var
    q: Integer;
  begin
    n := 0;
    SetLength(idx, Length(MItems));
    w := 0;
    for q := 0 to High(MItems) do
      if MItems[q].M = M then
      begin
        idx[n] := q;
        Inc(n);
        w := MaxI(w, Length(MItems[q].T) + Length(MItems[q].K) + 8);
      end;
    sel := 0;
    x := MaxI(0, MinI(MenuX(M), ScrW - w));
  end;

  procedure Step(D: Integer);
  begin
    repeat sel := (sel + D + n) mod n until MItems[idx[sel]].C <> cmSep;
  end;

begin
  Msg := '';
  idx := nil;
  Load;
  repeat
    Draw;
    DrawMenuBar(M);
    Panel(x, 1, w, n + 2, '');
    for i := 0 to n - 1 do
      if MItems[idx[i]].C = cmSep then HLine(x + 1, 2 + i, w - 2, aBox)
      else
      begin
        a := ListRow(x + 1, 2 + i, w - 2, i = sel);
        case MItems[idx[i]].C of
          cmNums: on_ := ShowNums;
          cmCase: on_ := CaseS;
          cmWord: on_ := WholeW;
        else
          on_ := False;
        end;
        if on_ then PutCh(x + 2, 2 + i, #$221A, a);
        PutHot(x + 4, 2 + i, MItems[idx[i]].T, a);
        PutStr(x + w - 3 - Length(MItems[idx[i]].K), 2 + i, MItems[idx[i]].K, a);
      end;
    ReadModal(E);
    case E.Kind of
      ikResize: Load;
      ikChar:
        for i := 0 to n - 1 do
          if (MItems[idx[i]].C <> cmSep) and (HotOf(MItems[idx[i]].T) = Lo(E.Ch)[1]) then
          begin
            Exec(MItems[idx[i]].C);
            Exit;
          end;
      ikKey:
        case E.VK of
          VK_ESCAPE, VK_MENU, VK_F10: Exit;
          VK_LEFT:  begin M := (M + MENU_N - 1) mod MENU_N; Load; end;
          VK_RIGHT: begin M := (M + 1) mod MENU_N; Load; end;
          VK_UP:    Step(-1);
          VK_DOWN:  Step(1);
          VK_HOME:  sel := 0;
          VK_END:   sel := n - 1;
          VK_RETURN: begin Exec(MItems[idx[sel]].C); Exit; end;
        else
          if E.Alt and (MenuByKey(E) >= 0) then begin M := MenuByKey(E); Load; end;
        end;
      ikMouse:
        if Clicked(E) then
          if E.MY = 0 then
          begin
            z := MenuAt(E.MX);
            if (z < 0) or (z = M) then Exit;
            M := z;
            Load;
          end
          else if (E.MX >= x) and (E.MX < x + w) and (E.MY <= n + 2) then
          begin
            i := E.MY - 2;
            if (i >= 0) and (i < n) and (MItems[idx[i]].C <> cmSep) then
            begin
              Exec(MItems[idx[i]].C);
              Exit;
            end;
          end
          else Exit;
    end;
  until False;
end;

procedure SelectWord;
var
  s: UnicodeString;
  a, c, k: Integer;
begin
  s := B[Cur.Y];
  if s = '' then Exit;
  a := MinI(Cur.X, Length(s) - 1);
  k := Cls(s[a + 1]);
  c := a + 1;
  while (a > 0) and (Cls(s[a]) = k) do Dec(a);
  while (c < Length(s)) and (Cls(s[c + 1]) = k) do Inc(c);
  Anc := MkPos(Cur.Y, a);
  Cur := MkPos(Cur.Y, c);
end;

{ връща False, ако няма нужда от превъртане към курсора }
function HandleMouse(const E: TIn): Boolean;
var
  y, i: Integer;
begin
  Result := False;
  if E.Wheel <> 0 then
  begin
    ScrollTo(TopY + E.Wheel * 3);
    Exit;
  end;
  if not E.Btn then begin Dragging := False; DragBar := False; Exit; end;

  if DragBar or (not Dragging and not E.Move and (E.MX = ScrW - 1) and
     (E.MY >= TextTop) and (E.MY < TextTop + TextRows)) then
  begin
    DragBar := True;
    ScrollTo(Int64(B.Count) * (E.MY - TextTop) div TextRows);
    Exit;
  end;

  if not Dragging then
  begin
    if E.Move then Exit;
    if E.MY = 0 then
    begin
      i := MenuAt(E.MX);
      if i >= 0 then RunMenu(i);
      Exit(True);
    end;
    if E.MY = ScrH - 1 then
    begin
      { полетата в статуса са бутони }
      if (StX[0] >= 0) and (E.MX >= StX[0]) then
        if E.MX < StX[1] then Exec(cmEol)
        else if E.MX < StX[2] then Exec(cmEnc)
        else if E.MX < StX[3] then Exec(cmIndent);
      Exit(True);
    end;
    if (E.MY < TextTop) or (E.MY >= TextTop + TextRows) then Exit;
  end;

  y := MaxI(0, MinI(B.Count - 1, TopY + E.MY - TextTop));
  SetCur(MkPos(y, XOf(B[y], MaxI(0, E.MX - Gutter) + LeftC)), Dragging or E.Shift);
  WantCol := -1;
  if E.Dbl then SelectWord else Dragging := True;
  Result := True;
end;

{ ================= старт ================= }

procedure Usage;
begin
  ConOut('fedit - конзолен текстов редактор (Шило)'#13#10#13#10 +
       '  fedit [файл][:ред] [/r]'#13#10 +
       '  dir | fedit             чете от тръба'#13#10#13#10 +
       '    :ред   отвори на този ред'#13#10 +
       '    /r     само за четене'#13#10#13#10 +
       'F1 вътре показва клавишите.'#13#10);
end;

procedure Die(const S: UnicodeString);
begin
  ConLn(S);
  Halt(1);
end;

{ аргументите през W API: ParamStr на FPC минава през ANSI и губи знаци }
function GetArgs: UnicodeString;
var
  argc: LongInt;
  argv: PPW;
  i: Integer;
  a: UnicodeString;
begin
  Result := '';
  argc := 0;
  argv := CommandLineToArgvW_(GetCommandLineW, argc);
  if argv = nil then Exit;
  for i := 1 to argc - 1 do
  begin
    a := UnicodeString(argv[i]);
    if (a = '/?') or (a = '-?') or (a = '--help') then begin Usage; Halt(0); end;
    if (a = '/r') or (a = '/R') then ReadOnly := True
    else if Result = '' then Result := a;
  end;
  LocalFree(HLOCAL(argv));
end;

procedure SplitLine(var P: UnicodeString; out Ln: Integer);
var
  i, code: Integer;
begin
  Ln := 0;
  { съществуващ файл или поток (файл:поток) има предимство }
  if GetFileAttributesW(PWideChar(P)) <> $FFFFFFFF then Exit;
  i := Length(P);
  while (i > 0) and (P[i] >= '0') and (P[i] <= '9') do Dec(i);
  if (i > 2) and (i < Length(P)) and (P[i] = ':') then
  begin
    Val(string(Copy(P, i + 1, 9)), Ln, code);
    if code <> 0 then Ln := 0;
    P := Copy(P, 1, i - 1);
  end;
end;

var
  arg: UnicodeString;
  startLine: Integer;
  piped: Boolean;
  raw: RawByteString;
  mode: DWORD;
  E: TIn;
  c: TCoord;
  info: TConsoleScreenBufferInfo;
  follow: Boolean;
begin
  ConInit;
  InitCriticalSection(Busy);
  EnterCriticalSection(Busy);
  arg := GetArgs;
  SplitLine(arg, startLine);
  B := TEdBuf.Create;

  { вход от тръба: прочитаме я цялата, после клавиатурата е CONIN$ }
  hConIn := GetStdHandle(STD_INPUT_HANDLE);
  piped := not GetConsoleMode(hConIn, @mode);
  if piped then
  begin
    raw := '';
    if (hConIn <> 0) and (hConIn <> INVALID_HANDLE_VALUE) then ReadAllHandle(hConIn, raw);
    hConIn := CreateFileW('CONIN$', GENERIC_READ or GENERIC_WRITE,
                FILE_SHARE_READ or FILE_SHARE_WRITE, nil, OPEN_EXISTING, 0, 0);
    if hConIn = INVALID_HANDLE_VALUE then Die('fedit: няма конзола.');
    SetStdHandle(STD_INPUT_HANDLE, hConIn);
    piped := (arg = '') and (raw <> '');
  end;

  { отделен екранен буфер; uScreen рисува върху каквото е STD_OUTPUT }
  hOldOut := CreateFileW('CONOUT$', GENERIC_READ or GENERIC_WRITE,
               FILE_SHARE_READ or FILE_SHARE_WRITE, nil, OPEN_EXISTING, 0, 0);
  if not GetConsoleScreenBufferInfo(hOldOut, info) then Die('fedit: няма конзола.');
  hScr := CreateConsoleScreenBuffer_(GENERIC_READ or GENERIC_WRITE,
            FILE_SHARE_READ or FILE_SHARE_WRITE, nil, 1, nil);
  if hScr = INVALID_HANDLE_VALUE then Die('fedit: не мога да отворя екранен буфер.');
  c.X := info.srWindow.Right - info.srWindow.Left + 1;
  c.Y := info.srWindow.Bottom - info.srWindow.Top + 1;
  SetConsoleScreenBufferSize(hScr, c);
  SetConsoleActiveScreenBuffer(hScr);
  SetStdHandle(STD_OUTPUT_HANDLE, hScr);

  if not ScrInit then
  begin
    SetConsoleActiveScreenBuffer(hOldOut);
    Die('fedit: не мога да инициализирам конзолата.');
  end;

  evClose := CreateEventW(nil, True, False, nil);
  evSaved := CreateEventW(nil, True, False, nil);
  BeginThread(@RescueThread);
  SetConsoleCtrlHandler(@OnConsole, True);

  try
    if arg <> '' then
    begin
      if OpenPath(arg) and (startLine > 0) then
      begin
        SetCur(MkPos(MinI(startLine, B.Count) - 1, 0), False);
        Center;
      end;
    end
    else
    begin
      if piped then
      begin
        B.LoadBytes(raw, False, enUTF8);
        B.ForceModified;
        Say('Прочетено от тръба: ' + I2S(B.Count) + ' реда');
      end;
      ResetView;
      Retitle;
      if not piped then OfferRescue;
    end;

    follow := True;
    while Running do
    begin
      { при поставяне не рисуваме за всеки знак }
      if not InputPending then
      begin
        if follow then Reveal;
        Paint;
      end;
      ReadIn(E);
      if (E.Kind = ikKey) or (E.Kind = ikChar) or ((E.Kind = ikMouse) and (E.Btn and not E.Move)) then
        Msg := '';
      case E.Kind of
        ikResize: begin DoResize; follow := True; end;
        ikChar:
          begin
            Put(UnicodeString(E.Ch), ekType);
            WantCol := -1;
            follow := True;
          end;
        ikKey:
          begin
            HandleKey(E);
            follow := not (E.Ctrl and ((E.VK = VK_UP) or (E.VK = VK_DOWN)));
          end;
        ikMouse: follow := HandleMouse(E);
      end;
    end;
  finally
    ScrDone;
    SetConsoleActiveScreenBuffer(hOldOut);
    SetStdHandle(STD_OUTPUT_HANDLE, hOldOut);
    CloseHandle(hScr);
    B.Free;
  end;
end.

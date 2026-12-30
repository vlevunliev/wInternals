unit mzmerge;
{ Слива два ZIP архива в трети: старият, после новият. Данните се пренасят
  байт по байт, без разгъване, затова не иска парола и не губи нищо.
  Запис със същото име (без разлика главни/малки) се взема от новия.

  Не поема архиви и резултати с ZIP64 (над 4 GB или над 65534 файла), делени и
  такива с данни отпред (SFX): отказва с обяснение и не пипа нищо. }
{$mode objfpc}{$H+}
{$codepage UTF8}

interface

function MergeZip(const OldZip, NewZip, OutZip: String; out Why: String): Boolean;

{ Име от архив. Бит 11 = UTF-8; без него кодовата страница се познава. }
function DecodeName(raw: RawByteString; Flag, MadeBy: LongWord): UnicodeString;

implementation

uses
  Windows, SysUtils, Classes, Misc, ntmft;

type
  TArc = record
    h: HANDLE;
    cdPos, cdSize: Int64;
    count: Integer;
    cd: RawByteString;
    comment: RawByteString;
  end;

const
  SIG_CD   = $02014B50;
  SIG_EOCD = $06054B50;

function DecodeName(raw: RawByteString; Flag, MadeBy: LongWord): UnicodeString;
var
  cp: UINT;
begin
  if raw = '' then Exit('');
  // Info-ZIP под Linux пише UTF-8, без да вдигне бита. Кирилица в 866/1251 на
  // практика никога не е валиден UTF-8.
  if ((Flag and $0800) <> 0) or
     (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, PAnsiChar(raw), Length(raw), nil, 0) > 0) then
    cp := CP_UTF8
  else if MadeBy = 45 then cp := GetACP          // стар mz
  else cp := GetOEMCP;
  SetCodePage(raw, cp, False);
  Result := UnicodeString(raw);
end;

function OpenArc(const Name: String; out A: TArc; out Why: String): Boolean;
var
  sz: LARGE_INTEGER;
  tail: RawByteString;
  n, i: Integer;
  p: PByte;
begin
  Result := False;
  A := Default(TArc);
  A.h := CreateFileW(PWideChar(UnicodeString(Name)), GENERIC_READ, FILE_SHARE_READ, nil,
           OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, 0);
  if A.h = INVALID_HANDLE_VALUE then
  begin
    Why := 'cannot read ' + Name;
    Exit;
  end;
  sz.LowPart := GetFileSize(A.h, @sz.HighPart);

  // EOCD е накрая, следван от коментар до 64 KB
  n := 65535 + 22;
  if sz.QuadPart < n then n := sz.QuadPart;
  Why := Name + ' is not a ZIP archive';
  if n < 22 then Exit;
  SetLength(tail, n);
  if not ReadAt(A.h, sz.QuadPart - n, @tail[1], n) then Exit;
  i := n - 21;
  while i >= 1 do
  begin
    p := @tail[i];
    if (PDWORD(p)^ = SIG_EOCD) and (i + 21 + PWord(p + 20)^ = n) then Break;
    Dec(i);
  end;
  if i < 1 then Exit;

  A.count  := PWord(p + 10)^;
  A.cdSize := PDWORD(p + 12)^;
  A.cdPos  := PDWORD(p + 16)^;
  SetString(A.comment, PAnsiChar(p + 22), PWord(p + 20)^);
  Why := Name + ' is a ZIP64 or multi-part archive; make a new one instead';
  if (A.count = $FFFF) or (A.cdSize = $FFFFFFFF) or (A.cdPos = $FFFFFFFF) or
     (PDWORD(p + 4)^ <> 0) then Exit;
  Why := Name + ' has extra data before or after the archive; make a new one instead';
  if A.cdPos + A.cdSize <> sz.QuadPart - n + i - 1 then Exit;

  SetLength(A.cd, A.cdSize);
  Why := 'cannot read ' + Name;
  if A.cdSize > 0 then
    if not ReadAt(A.h, A.cdPos, @A.cd[1], DWORD(A.cdSize)) then Exit;
  Why := '';
  Result := True;
end;

{ Следващият запис от централния списък; Pos е 1-базирана и се мести. }
function NextEntry(const cd: RawByteString; var Pos: Integer; out Rec: RawByteString;
  out Key: UnicodeString): Boolean;
var
  p: PByte;
  len: Integer;
  nm: RawByteString;
begin
  Result := False;
  if Pos + 45 > Length(cd) then Exit;
  p := @cd[Pos];
  if PDWORD(p)^ <> SIG_CD then Exit;
  len := 46 + PWord(p + 28)^ + PWord(p + 30)^ + PWord(p + 32)^;
  if Pos + len - 1 > Length(cd) then Exit;
  Rec := Copy(cd, Pos, len);
  nm := Copy(cd, Pos + 46, PWord(p + 28)^);
  Key := Lo(StringReplace(DecodeName(nm, PWord(p + 8)^, PWord(p + 4)^), '\', '/', [rfReplaceAll]));
  Inc(Pos, len);
  Result := True;
end;

function MergeZip(const OldZip, NewZip, OutZip: String; out Why: String): Boolean;
var
  A, B: TArc;
  hOut: HANDLE;
  buf: Pointer;
  outCd, rec: RawByteString;
  key: UnicodeString;
  fresh: TStringList;
  i, idx, total, n: Integer;
  eocd: array[0..21] of Byte;

  function Put(p: Pointer; len: DWORD): Boolean;
  var
    wr: DWORD;
  begin
    Result := (len = 0) or (WriteFile(hOut, p^, len, wr, nil) and (wr = len));
  end;

  function CopyData(const X: TArc): Boolean;
  var
    pos: Int64;
    len: DWORD;
  begin
    pos := 0;
    while pos < X.cdPos do
    begin
      len := 1 shl 20;
      if X.cdPos - pos < len then len := X.cdPos - pos;
      if not ReadAt(X.h, pos, buf, len) or not Put(buf, len) then Exit(False);
      Inc(pos, len);
    end;
    Result := True;
  end;

begin
  Result := False;
  A := Default(TArc); B := Default(TArc);
  A.h := INVALID_HANDLE_VALUE; B.h := INVALID_HANDLE_VALUE;
  hOut := INVALID_HANDLE_VALUE;
  buf := GetMem(1 shl 20);
  fresh := TStringList.Create;
  fresh.Sorted := True;
  fresh.Duplicates := dupIgnore;
  try
    if not OpenArc(OldZip, A, Why) or not OpenArc(NewZip, B, Why) then Exit;

    i := 1; n := 0;
    while NextEntry(B.cd, i, rec, key) do begin fresh.Add(UTF8Encode(key)); Inc(n); end;
    Why := 'the new part is damaged';
    if n <> B.count then Exit;

    outCd := '';
    total := 0; n := 0;
    i := 1;
    while NextEntry(A.cd, i, rec, key) do
    begin
      Inc(n);
      if fresh.Find(UTF8Encode(key), idx) then Continue;       // заменен от новия
      outCd := outCd + rec;
      Inc(total);
    end;
    Why := OldZip + ' has a damaged file list';
    if n <> A.count then Exit;

    i := 1;
    while NextEntry(B.cd, i, rec, key) do
    begin
      // новите данни идват след старите: отместването се мести
      if (PDWORD(@rec[43])^ = $FFFFFFFF) or (PDWORD(@rec[21])^ = $FFFFFFFF) or
         (PDWORD(@rec[25])^ = $FFFFFFFF) or (PDWORD(@rec[43])^ + A.cdPos >= $FFFFFFFF) then
      begin
        Why := 'the result would exceed 4 GB; make a new archive instead';
        Exit;
      end;
      PDWORD(@rec[43])^ := DWORD(PDWORD(@rec[43])^ + A.cdPos);
      outCd := outCd + rec;
      Inc(total);
    end;
    Why := 'the result would exceed 4 GB or 65534 files; make a new archive instead';
    if (total >= $FFFF) or (A.cdPos + B.cdPos + Length(outCd) >= $FFFFFFFF) then Exit;

    hOut := CreateFileW(PWideChar(UnicodeString(OutZip)), GENERIC_WRITE, 0, nil,
              CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, 0);
    Why := 'cannot create ' + OutZip;
    if hOut = INVALID_HANDLE_VALUE then Exit;

    FillChar(eocd, SizeOf(eocd), 0);
    PDWORD(@eocd[0])^  := SIG_EOCD;
    PWord(@eocd[8])^   := total;
    PWord(@eocd[10])^  := total;
    PDWORD(@eocd[12])^ := Length(outCd);
    PDWORD(@eocd[16])^ := DWORD(A.cdPos + B.cdPos);
    PWord(@eocd[20])^  := Length(A.comment);
    Why := 'write error (disk full?)';
    Result := CopyData(A) and CopyData(B) and Put(PAnsiChar(outCd), Length(outCd)) and
              Put(@eocd, SizeOf(eocd)) and Put(PAnsiChar(A.comment), Length(A.comment)) and
              FlushFileBuffers(hOut);
    if Result then Why := '';
  finally
    if A.h <> INVALID_HANDLE_VALUE then CloseHandle(A.h);
    if B.h <> INVALID_HANDLE_VALUE then CloseHandle(B.h);
    if hOut <> INVALID_HANDLE_VALUE then CloseHandle(hOut);
    fresh.Free;
    FreeMem(buf);
  end;
end;

end.

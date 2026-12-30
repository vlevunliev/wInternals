program fpf;
{ Prefetch четец. Разгъва MAM/Xpress-Huffman обвивката (Win8+), парсва записа и
  показва: кое е бягало, кога за последно, колко пъти, и кои файлове е пипнало
  при старта. Вграденият decompressor е RtlDecompressBufferEx от ntdll - същият
  се ползва после за WOF разгъване и hiberfile.

  Употреба:
    fpf                 - таблото: цялата %SystemRoot%\Prefetch, по последно бягане
    fpf <файл.pf>       - подробно за един запис (+ списък пипнати файлове)
    fpf <файл.pf> /raw  - изхвърли разгънатия .pf на диск (dump.bin) за оглед

  Иска admin (папката Prefetch е заключена за листване).

  Формат: целя v30/31 (Win10/11). Стабилни offset-и: име ($10), хеш ($4C),
  секция C - пипнати файлове ($64 offset / $68 размер), последно бягане ($80).
  По-чувствителни (свери при първи тест срещу PECmd): масив 8 last-run времена
  от $80, брой стартирания на $D0. }
{$mode objfpc}{$H+}
{$codepage UTF8}
{$APPTYPE CONSOLE}

uses
  Windows, SysUtils, misc;

const
  COMPRESSION_FORMAT_XPRESS_HUFF = 4;
  SIG_SCCA = $41434353;                       // 'SCCA'

function RtlGetCompressionWorkSpaceSize(Format: Word;
  var CompressBufferWorkSpaceSize, CompressFragmentWorkSpaceSize: DWORD): LongInt;
  stdcall; external 'ntdll.dll';
function RtlDecompressBufferEx(Format: Word; UncompressedBuffer: PByte;
  UncompressedBufferSize: DWORD; CompressedBuffer: PByte;
  CompressedBufferSize: DWORD; var FinalUncompressedSize: DWORD;
  WorkSpace: Pointer): LongInt; stdcall; external 'ntdll.dll';

type
  TPf = record
    ok: Boolean;
    exe: UnicodeString;
    hash: DWORD;
    runCount: DWORD;
    lastRun: TFileTime;
    ver: DWORD;
  end;

{ ---- чете цял файл в буфер ------------------------------------------------- }
function ReadWholeFile(const path: UnicodeString; out buf: PByte;
  out size: DWORD): Boolean;
var h: HANDLE; hi, lo, rd: DWORD;
begin
  Result := False; buf := nil; size := 0;
  h := CreateFileW(PWideChar(LP(path)), GENERIC_READ,
         FILE_SHARE_READ or FILE_SHARE_WRITE, nil, OPEN_EXISTING, 0, 0);
  if h = INVALID_HANDLE_VALUE then Exit;
  hi := 0; lo := GetFileSize(h, @hi);
  if (lo = INVALID_FILE_SIZE) or (hi <> 0) or (lo = 0) then begin CloseHandle(h); Exit; end;
  buf := GetMem(lo);
  if (not ReadFile(h, buf^, lo, rd, nil)) or (rd <> lo) then
  begin FreeMem(buf); buf := nil; CloseHandle(h); Exit; end;
  CloseHandle(h); size := lo; Result := True;
end;

{ ---- MAM/Xpress-Huffman разгъване ----------------------------------------- }
function MamDecompress(inBuf: PByte; inSize: DWORD; out outBuf: PByte;
  out outSize: DWORD): Boolean;
var unc, final, wsA, wsB: DWORD; ws: Pointer; st: LongInt;
begin
  Result := False; outBuf := nil; outSize := 0;
  if (inSize < 8) or (inBuf[0] <> Ord('M')) or (inBuf[1] <> Ord('A'))
     or (inBuf[2] <> Ord('M')) then Exit;
  unc := PDWORD(inBuf + 4)^;
  if (unc = 0) or (unc > 128 * 1024 * 1024) then Exit;       // здрав разум
  if RtlGetCompressionWorkSpaceSize(COMPRESSION_FORMAT_XPRESS_HUFF, wsA, wsB) <> 0 then Exit;
  ws := GetMem(wsA);
  outBuf := GetMem(unc);
  final := 0;
  st := RtlDecompressBufferEx(COMPRESSION_FORMAT_XPRESS_HUFF, outBuf, unc,
          inBuf + 8, inSize - 8, final, ws);
  FreeMem(ws);
  if st <> 0 then begin FreeMem(outBuf); outBuf := nil; Exit; end;
  outSize := final; Result := True;
end;

{ ---- разгъва (ако трябва) и връща сурово .pf съдържание -------------------- }
function LoadRaw(const path: UnicodeString; out work: PByte; out workSize: DWORD;
  out ownWork: Boolean): Boolean;
var raw: PByte; rawSize: DWORD;
begin
  Result := False; work := nil; workSize := 0; ownWork := False;
  if not ReadWholeFile(path, raw, rawSize) then Exit;
  if (rawSize >= 3) and (raw[0] = Ord('M')) and (raw[1] = Ord('A'))
     and (raw[2] = Ord('M')) then
  begin
    if not MamDecompress(raw, rawSize, work, workSize) then
    begin FreeMem(raw); Exit; end;
    FreeMem(raw); ownWork := True;
  end
  else
  begin
    work := raw; workSize := rawSize; ownWork := True;    // вече суров (старо)
  end;
  Result := True;
end;

function ReadWStr(p: PByte; maxBytes: Integer): UnicodeString;
var w: PWideChar; n: Integer;
begin
  w := PWideChar(p); n := 0;
  while (n < maxBytes div 2) and (w[n] <> #0) do Inc(n);
  SetString(Result, w, n);
end;

function FmtFT(const ft: TFileTime): UnicodeString;
var lft: TFileTime; stm: TSystemTime;
begin
  if (ft.dwLowDateTime = 0) and (ft.dwHighDateTime = 0) then Exit('никога');
  if not FileTimeToLocalFileTime(ft, lft) then lft := ft;
  if not FileTimeToSystemTime(lft, stm) then Exit('?');
  Result := UnicodeString(Format('%.4d-%.2d-%.2d %.2d:%.2d:%.2d',
    [stm.wYear, stm.wMonth, stm.wDay, stm.wHour, stm.wMinute, stm.wSecond]));
end;

function FTToU64(const ft: TFileTime): QWord;
begin
  Result := (QWord(ft.dwHighDateTime) shl 32) or ft.dwLowDateTime;
end;

{ ---- парсва основните полета (за таблото и за подробния изглед) ------------ }
function ParsePf(const path: UnicodeString): TPf;
var work: PByte; workSize: DWORD; ownWork: Boolean;
begin
  FillChar(Result, SizeOf(Result), 0);
  if not LoadRaw(path, work, workSize, ownWork) then Exit;
  try
    if workSize < $E0 then Exit;
    if PDWORD(work + 4)^ <> SIG_SCCA then Exit;
    Result.ver      := PDWORD(work)^;
    Result.exe      := ReadWStr(work + $10, 60);
    Result.hash     := PDWORD(work + $4C)^;
    Result.lastRun  := PFileTime(work + $80)^;
    Result.runCount := PDWORD(work + $C8)^;
    Result.ok := True;
  finally
    if ownWork and (work <> nil) then FreeMem(work);
  end;
end;

{ ---- подробен изглед на един .pf ------------------------------------------ }
procedure DumpOne(const path: UnicodeString; dumpRaw: Boolean);
var
  work: PByte; workSize: DWORD; ownWork: Boolean;
  secCoff, secCsize, nVol, runCount, i, cnt: DWORD;
  ver, hash: DWORD; exe, name: UnicodeString;
  lastRun: TFileTime;
  p, endp: PWideChar;
  hf: HANDLE; wr: DWORD;
begin
  if not LoadRaw(path, work, workSize, ownWork) then
  begin ConLn('Не мога да прочета/разгъна: ' + path); Exit; end;
  try
    if (workSize < $E0) or (PDWORD(work + 4)^ <> SIG_SCCA) then
    begin ConLn('Не е валиден Prefetch запис (липсва SCCA).'); Exit; end;

    ver      := PDWORD(work)^;
    exe      := ReadWStr(work + $10, 60);
    hash     := PDWORD(work + $4C)^;
    secCoff  := PDWORD(work + $64)^;
    secCsize := PDWORD(work + $68)^;
    nVol     := PDWORD(work + $70)^;
    lastRun  := PFileTime(work + $80)^;
    runCount := PDWORD(work + $C8)^;

    ConLn('Запис:        ' + path);
    ConLn('Изпълнимо:    ' + exe);
    ConLn('Хеш:          ' + UnicodeString(Format('%.8X', [hash])));
    ConLn('Формат вер.:  ' + UnicodeString(IntToStr(ver)));
    ConLn('Последно:     ' + FmtFT(lastRun));
    ConLn('Стартирания:  ' + UnicodeString(IntToStr(runCount)));
    ConLn('Томове:       ' + UnicodeString(IntToStr(nVol)));

    if dumpRaw then
    begin
      hf := CreateFileW(PWideChar(LP('dump.bin')), GENERIC_WRITE, 0, nil,
              CREATE_ALWAYS, 0, 0);
      if hf <> INVALID_HANDLE_VALUE then
      begin
        WriteFile(hf, work^, workSize, wr, nil); CloseHandle(hf);
        ConLn('Разгънат .pf -> dump.bin (' + UnicodeString(IntToStr(workSize)) + ' B)');
      end;
    end;

    // секция C: пипнати файлове (UTF-16 низове, разделени с нули)
    if (secCoff = 0) or (secCoff + secCsize > workSize) then
    begin ConLn(''); ConLn('Секцията с файлове е извън обхват - пропускам.'); Exit; end;

    ConLn('');
    ConLn('Пипнати файлове при старта:');
    p    := PWideChar(work + secCoff);
    endp := PWideChar(work + secCoff + secCsize);
    cnt := 0;
    while PtrUInt(p) < PtrUInt(endp) do
    begin
      name := UnicodeString(WideString(p));
      if name <> '' then begin ConLn('  ' + name); Inc(cnt); end;
      Inc(p, System.Length(name) + 1);
      if name = '' then Break;
    end;
    ConLn('');
    ConLn(UnicodeString(IntToStr(cnt)) + ' файла.');
  finally
    if ownWork and (work <> nil) then FreeMem(work);
  end;
end;

{ ---- таблото: цялата Prefetch папка --------------------------------------- }
procedure Board;
var
  winDir: array[0..MAX_PATH] of WideChar;
  dir, mask: UnicodeString;
  fd: TWin32FindDataW;
  h: HANDLE;
  items: array of TPf;
  paths: array of UnicodeString;
  n, i, j: Integer;
  tmp: TPf; tmpP: UnicodeString;
begin
  GetWindowsDirectoryW(winDir, MAX_PATH);
  dir  := UnicodeString(winDir) + '\Prefetch\';
  mask := dir + '*.pf';

  h := FindFirstFileW(PWideChar(mask), fd);
  if h = INVALID_HANDLE_VALUE then
  begin
    ConLn('Не мога да листна ' + dir + ' (трябва admin; грешка ' +
          UnicodeString(IntToStr(GetLastError)) + ').');
    Exit;
  end;

  n := 0; SetLength(items, 0); SetLength(paths, 0);
  repeat
    if (fd.dwFileAttributes and FILE_ATTRIBUTE_DIRECTORY) = 0 then
    begin
      SetLength(items, n + 1); SetLength(paths, n + 1);
      paths[n] := dir + UnicodeString(fd.cFileName);
      items[n] := ParsePf(paths[n]);
      Inc(n);
    end;
  until not FindNextFileW(h, fd);
  Windows.FindClose(h);

  // сортирай по последно бягане, низходящо (insertion sort)
  for i := 1 to n - 1 do
  begin
    tmp := items[i]; tmpP := paths[i]; j := i - 1;
    while (j >= 0) and (FTToU64(items[j].lastRun) < FTToU64(tmp.lastRun)) do
    begin items[j+1] := items[j]; paths[j+1] := paths[j]; Dec(j); end;
    items[j+1] := tmp; paths[j+1] := tmpP;
  end;

  ConLn('Последно бягане       Пъти  Изпълнимо');
  ConLn('-------------------   ----  --------------------------------');
  for i := 0 to n - 1 do
    if items[i].ok then
      ConLn(FmtFT(items[i].lastRun) + '   ' +
            UnicodeString(Format('%4d', [items[i].runCount])) + '  ' +
            items[i].exe);
  ConLn('');
  ConLn(UnicodeString(IntToStr(n)) + ' записа в Prefetch.');
end;

var
  a1, a2: UnicodeString;
  dumpRaw: Boolean = False;
begin
  ConInit;
  a1 := ''; a2 := '';
  if ParamCount >= 1 then a1 := UnicodeString(ParamStr(1));
  if ParamCount >= 2 then a2 := UnicodeString(ParamStr(2));
  if SameText(string(a2), '/raw') then dumpRaw := True;

  if a1 = '' then
    Board
  else
    DumpOne(UnicodeString(ExpandFileName(string(a1))), dumpRaw);
end.

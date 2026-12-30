program fwof;
{ WOF (Windows Overlay Filter) четец - "compact /exe" системната компресия.
  WOF-компресиран файл пази оригинала sparse и слага компресираните данни в
  ADS поток "WofCompressedData", нарязан на чънкове и смачкан с Xpress-Huffman
  (или LZX). Reparse точката с таг WOF казва кой алгоритъм.

  fwof чете reparse точката за алгоритъма, отваря WofCompressedData потока,
  парсва чънк таблицата и разгъва всеки чънк със същия decompressor като fpf.
  Прозрачно четене на файла връща вече разгънатото (филтърът го прави), затова
  сравнение по хеш валидира разгъването.

  Употреба:
    fwof <файл>            - само отчет: алгоритъм, размери, коефициент, чънкове
    fwof <файл> <out.bin>  - + разгъни и запиши (свери хеша с оригинала)

  Граници: LZX чънковете (algorithm 1) искат WIM LZX decompressor, който ntdll
  не излага просто - засичат се и се предупреждава. XPRESS 4K/8K/16K са пълни. }
{$mode objfpc}{$H+}
{$codepage UTF8}
{$APPTYPE CONSOLE}

uses
  Windows, SysUtils, misc;

const
  COMPRESSION_FORMAT_XPRESS_HUFF = 4;
  IO_REPARSE_TAG_WOF             = DWORD($80000017);
  FSCTL_GET_REPARSE_POINT        = $000900A8;
  FSCTL_GET_EXTERNAL_BACKING     = $90310;
  MAX_REPARSE                    = 16384;
  FILE_FLAG_OPEN_REPARSE_POINT   = $00200000;

  // FILE_PROVIDER_COMPRESSION_*
  ALG_XPRESS4K  = 0;
  ALG_LZX       = 1;
  ALG_XPRESS8K  = 2;
  ALG_XPRESS16K = 3;

function RtlGetCompressionWorkSpaceSize(Format: Word;
  var CompressBufferWorkSpaceSize, CompressFragmentWorkSpaceSize: DWORD): LongInt;
  stdcall; external 'ntdll.dll';
function RtlDecompressBufferEx(Format: Word; UncompressedBuffer: PByte;
  UncompressedBufferSize: DWORD; CompressedBuffer: PByte;
  CompressedBufferSize: DWORD; var FinalUncompressedSize: DWORD;
  WorkSpace: Pointer): LongInt; stdcall; external 'ntdll.dll';
function GetFileSizeEx(hFile: HANDLE; var lpFileSize: LARGE_INTEGER): BOOL;
  stdcall; external 'kernel32.dll';

var
  gWs: Pointer = nil;
  gErr: DWORD = 0;

function AlgName(a: DWORD): UnicodeString;
begin
  case a of
    ALG_XPRESS4K:  Result := 'XPRESS 4K';
    ALG_LZX:       Result := 'LZX 32K';
    ALG_XPRESS8K:  Result := 'XPRESS 8K';
    ALG_XPRESS16K: Result := 'XPRESS 16K';
  else             Result := 'непознат (' + UnicodeString(IntToStr(a)) + ')';
  end;
end;

function ChunkSize(a: DWORD): DWORD;
begin
  case a of
    ALG_XPRESS4K:  Result := 4096;
    ALG_LZX:       Result := 32768;
    ALG_XPRESS8K:  Result := 8192;
    ALG_XPRESS16K: Result := 16384;
  else             Result := 0;
  end;
end;

{ ---- взима WOF алгоритъма през документирания FSCTL_GET_EXTERNAL_BACKING --- }
function GetWofAlg(const path: UnicodeString; out alg: DWORD): Boolean;
var
  h: HANDLE; buf: array[0..63] of Byte; ret: DWORD; provider: DWORD;
begin
  Result := False; alg := 0;
  h := CreateFileW(PWideChar(LP(path)), GENERIC_READ,
         FILE_SHARE_READ or FILE_SHARE_WRITE, nil, OPEN_EXISTING,
         FILE_FLAG_BACKUP_SEMANTICS, 0);
  if h = INVALID_HANDLE_VALUE then Exit;
  try
    FillChar(buf, SizeOf(buf), 0);
    // изходът: WOF_EXTERNAL_INFO{ Version(4) Provider(4) }
    //          FILE_PROVIDER_EXTERNAL_INFO_V1{ Version(4) Algorithm(4) Flags(4) }
    if not DeviceIoControl(h, FSCTL_GET_EXTERNAL_BACKING, nil, 0, @buf, SizeOf(buf),
         ret, nil) then Exit;           // ERROR_INVALID_FUNCTION => не е WOF
    provider := PDWORD(@buf[$04])^;      // 2 = FILE_PROVIDER
    if provider <> 2 then Exit;
    alg := PDWORD(@buf[$0C])^;           // Algorithm
    Result := True;
  finally
    CloseHandle(h);
  end;
end;

function LogicalSize(const path: UnicodeString; out sz: Int64): Boolean;
var h: HANDLE; li: LARGE_INTEGER;
begin
  Result := False; sz := 0;
  h := CreateFileW(PWideChar(LP(path)), 0,
         FILE_SHARE_READ or FILE_SHARE_WRITE, nil, OPEN_EXISTING,
         FILE_FLAG_BACKUP_SEMANTICS, 0);
  if h = INVALID_HANDLE_VALUE then Exit;
  if GetFileSizeEx(h, li) then begin sz := li.QuadPart; Result := True; end;
  CloseHandle(h);
end;

{ ---- чете цял обикновен файл (суровия поток, издърпан от fraw) ------------- }
function ReadRawFile(const p: UnicodeString; out buf: PByte; out size: Int64): Boolean;
var h: HANDLE; li: LARGE_INTEGER; rd: DWORD;
begin
  Result := False; buf := nil; size := 0;
  h := CreateFileW(PWideChar(LP(p)), GENERIC_READ,
         FILE_SHARE_READ or FILE_SHARE_WRITE, nil, OPEN_EXISTING, 0, 0);
  if h = INVALID_HANDLE_VALUE then begin gErr := GetLastError; Exit; end;
  try
    if not GetFileSizeEx(h, li) then begin gErr := GetLastError; Exit; end;
    size := li.QuadPart;
    if (size <= 0) or (size > 512*1024*1024) then begin gErr := $FFFFFFFF; Exit; end;
    buf := GetMem(size);
    if (not ReadFile(h, buf^, DWORD(size), rd, nil)) or (rd <> size) then
    begin gErr := GetLastError; FreeMem(buf); buf := nil; Exit; end;
    Result := True;
  finally
    CloseHandle(h);
  end;
end;

{ ---- чете цял WofCompressedData поток (пряко - блокира се от филтъра) ------- }
function ReadStream(const path: UnicodeString; out buf: PByte;
  out size: Int64): Boolean;
var h: HANDLE; li: LARGE_INTEGER; rd: DWORD; sp: UnicodeString;
begin
  Result := False; buf := nil; size := 0;
  sp := path + ':WofCompressedData:$DATA';
  h := CreateFileW(PWideChar(LP(sp)), GENERIC_READ,
         FILE_SHARE_READ or FILE_SHARE_WRITE, nil, OPEN_EXISTING, 0, 0);
  if h = INVALID_HANDLE_VALUE then begin gErr := GetLastError; Exit; end;
  try
    if not GetFileSizeEx(h, li) then begin gErr := GetLastError; Exit; end;
    size := li.QuadPart;
    if (size <= 0) or (size > 512*1024*1024) then begin gErr := $FFFFFFFF; Exit; end;
    buf := GetMem(size);
    if (not ReadFile(h, buf^, DWORD(size), rd, nil)) or (rd <> size) then
    begin gErr := GetLastError; FreeMem(buf); buf := nil; Exit; end;
    Result := True;
  finally
    CloseHandle(h);
  end;
end;

{ ---- разгъва един чънк (или копира ако е складиран суров) ------------------ }
function Chunk(src: PByte; clen: DWORD; dst: PByte; outExpected: DWORD): Boolean;
var final: DWORD; st: LongInt;
begin
  if clen = outExpected then                    // несвиваем чънк -> суров
  begin Move(src^, dst^, clen); Exit(True); end;
  final := 0;
  st := RtlDecompressBufferEx(COMPRESSION_FORMAT_XPRESS_HUFF, dst, outExpected,
          src, clen, final, gWs);
  Result := (st = 0) and (final = outExpected);
end;

var
  path, outPath: UnicodeString;
  alg: DWORD; logical, physical: Int64;
  cs: DWORD;                                     // chunk size
  comp: PByte; compSize: Int64;
  nChunks, entrySize: Int64;
  tableBytes, dataBase: Int64;
  wsA, wsB: DWORD;
  i: Int64;
  cStart, cEnd, clen, outExp, rem: Int64;
  outBuf: PByte;
  hf: HANDLE; wr: DWORD;
  okAll: Boolean;
  offPrev, offCur: Int64;
  streamPath: UnicodeString;
  ai: Integer;
begin
  ConInit;
  if ParamCount < 1 then
  begin
    ConLn('Употреба: fwof <WOF-файл> [out.bin] [/stream суров.bin]');
    ConLn('  fwof wtest.exe                       (само отчет: алгоритъм, размер)');
    ConLn('  fraw wtest.exe:WofCompressedData wof.bin   (издърпай суровия поток)');
    ConLn('  fwof wtest.exe out.bin /stream wof.bin     (разгъни + свери хеша)');
    ConLn('');
    ConLn('Прекият прочит на потока се блокира от wof.sys - затова първо');
    ConLn('го издърпваш с fraw (под филтъра), после подаваш с /stream.');
    Halt(1);
  end;
  path := UnicodeString(ExpandFileName(ParamStr(1)));
  outPath := ''; streamPath := '';
  ai := 2;
  while ai <= ParamCount do
  begin
    if SameText(ParamStr(ai), '/stream') and (ai < ParamCount) then
    begin streamPath := UnicodeString(ParamStr(ai + 1)); Inc(ai); end
    else if outPath = '' then outPath := UnicodeString(ParamStr(ai));
    Inc(ai);
  end;

  // алгоритъм + логически размер - четат се от живия файл (минават филтъра)
  if not GetWofAlg(path, alg) then
  begin
    ConLn('Файлът не е WOF-компресиран.');
    ConLn('Направи тестов с:  compact /c /exe:xpress16k <файл>');
    Halt(2);
  end;
  cs := ChunkSize(alg);
  if not LogicalSize(path, logical) then
  begin ConLn('Не взех логическия размер.'); Halt(2); end;

  nChunks := (logical + cs - 1) div cs;
  if logical > Int64($100000000) then entrySize := 8 else entrySize := 4;
  tableBytes := (nChunks - 1) * entrySize;
  dataBase   := tableBytes;

  ConLn('Файл:        ' + path);
  ConLn('Алгоритъм:   ' + AlgName(alg));
  ConLn('Логически:   ' + HumanSize(logical));
  ConLn('Чънкове:     ' + UnicodeString(IntToStr(nChunks)) + ' x ' + HumanSize(cs));

  if outPath = '' then Halt(0);                    // само отчет

  if alg = ALG_LZX then
  begin
    ConLn('');
    ConLn('  [!] LZX чънковете искат WIM LZX decompressor - не се поддържа тук.');
    ConLn('      XPRESS 4K/8K/16K са пълни. Пресъздай с /exe:xpress16k за тест.');
    Halt(3);
  end;

  // компресираните байтове: от издърпания поток (/stream), иначе опит директно
  if streamPath <> '' then
  begin
    if not ReadRawFile(UnicodeString(ExpandFileName(string(streamPath))), comp, compSize) then
    begin ConLn('Не прочетох суровия поток "' + streamPath + '" (грешка ' +
          UnicodeString(IntToStr(gErr)) + ').'); Halt(2); end;
  end
  else
  begin
    if not ReadStream(path, comp, compSize) then
    begin
      ConLn('Прекият прочит на WofCompressedData се блокира (грешка ' +
            UnicodeString(IntToStr(gErr)) + ').');
      ConLn('Издърпай потока с fraw, после подай с /stream:');
      ConLn('  fraw ' + path + ':WofCompressedData wof.bin');
      ConLn('  fwof ' + path + ' ' + outPath + ' /stream wof.bin');
      Halt(2);
    end;
  end;
  physical := compSize;
  ConLn('Компресиран: ' + HumanSize(physical) +
        UnicodeString(Format('   (%.1f%% от логическия)', [physical * 100.0 / logical])));

  // workspace за decompressor-а
  if RtlGetCompressionWorkSpaceSize(COMPRESSION_FORMAT_XPRESS_HUFF, wsA, wsB) <> 0 then
  begin ConLn('WorkSpaceSize грешка.'); FreeMem(comp); Halt(4); end;
  gWs := GetMem(wsA);

  outBuf := GetMem(cs);
  hf := CreateFileW(PWideChar(LP(UnicodeString(ExpandFileName(string(outPath))))),
          GENERIC_WRITE, FILE_SHARE_READ, nil, CREATE_ALWAYS,
          FILE_ATTRIBUTE_NORMAL, 0);
  if hf = INVALID_HANDLE_VALUE then
  begin ConLn('Не мога да създам изхода.'); FreeMem(outBuf); FreeMem(gWs);
    FreeMem(comp); Halt(5); end;

  okAll := True;
  for i := 0 to nChunks - 1 do
  begin
    if i = 0 then offPrev := 0
    else if entrySize = 4 then offPrev := PDWORD(comp + (i-1)*4)^
    else offPrev := PInt64(comp + (i-1)*8)^;

    if i = nChunks - 1 then offCur := compSize - dataBase
    else if entrySize = 4 then offCur := PDWORD(comp + i*4)^
    else offCur := PInt64(comp + i*8)^;

    cStart := dataBase + offPrev;
    cEnd   := dataBase + offCur;
    clen   := cEnd - cStart;

    rem := logical - i*cs;
    if rem < cs then outExp := rem else outExp := cs;

    if (cStart < 0) or (cEnd > compSize) or (clen <= 0) then
    begin ConLn('Чънк ' + UnicodeString(IntToStr(i)) + ': извън обхват.');
      okAll := False; Break; end;

    if not Chunk(comp + cStart, DWORD(clen), outBuf, DWORD(outExp)) then
    begin ConLn('Чънк ' + UnicodeString(IntToStr(i)) + ': разгъването се провали.');
      okAll := False; Break; end;

    if (not WriteFile(hf, outBuf^, DWORD(outExp), wr, nil)) or (wr <> outExp) then
    begin ConLn('Грешка при запис.'); okAll := False; Break; end;
  end;

  CloseHandle(hf);
  FreeMem(outBuf); FreeMem(gWs); FreeMem(comp);

  if okAll then
    ConLn('Готово -> ' + outPath + '   (свери: certutil -hashfile срещу оригинала)')
  else
    ConLn('  [!] Разгъването прекъсна - изходът е непълен.');
end.

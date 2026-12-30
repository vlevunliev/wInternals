unit mzpar;
{ Паралелна компресия за adminzip - пише ZIP контейнера НА РЪКА (не през minizip),
  за пълен контрол над байтовете. Работните нишки четат + deflate-ват raw в
  паметта + смятат CRC32; главната нишка (writer) нарежда local header + данни,
  трупа central directory записите, и накрая изсипва CD + End-Of-Central-Dir.

  Всички файлове (нормални и вече-извлечените заключени) идват като двойки
  (readPath, arcName): readPath е откъде се четат байтовете, arcName е името в
  архива. Извличането на заключените през fraw се прави в mz.pas (главна нишка),
  преди тук - затова нишките четат само нормални файлове на диска.

  Публично:
    ParZipToNewFile(zipPath, readPaths, arcNames, level, threads, out added, out totalIn) }

{$mode objfpc}{$H+}
{$codepage UTF8}

interface

uses
  Windows, SysUtils, Classes, SyncObjs, zlibwapi, minizip_crypt;

function ParZipToNewFile(const zipPath: String; readPaths, arcNames, origPaths: TStrings;
  const password: AnsiString; level, threads: Integer; out addedCount: Integer; out totalIn: Int64): Boolean;

implementation

const
  RDBUF = 1 shl 20;
  FILE_FLAG_SEQ = $08000000;
  MAX_QUEUE = 64;
  SIG_LOCAL   = $04034B50;
  SIG_CENTRAL = $02014B50;
  SIG_EOCD    = $06054B50;
  SIG_Z64_EOCD    = $06064B50;
  SIG_Z64_LOC     = $07064B50;
  Z64_LIMIT       = Int64($FFFFFFFF);   // над това -> ZIP64 полета

type
  TJob = class
    idx: Integer;                // пореден вход (за подредба на central dir)
    name: AnsiString;            // име в архива
    dosDate: Cardinal;
    comp: PByte;                 // компресирани (или сурови при store) данни
    compLen: Int64;
    rawSize: Int64;
    crc: LongWord;
    stored: Boolean;
    ok: Boolean;
  end;

  TCentral = record
    name: AnsiString;
    dosDate, crc: LongWord;
    compLen, rawSize, offset: Int64;
    method: Word;
  end;

  TWorker = class(TThread)
  protected
    procedure Execute; override;
  end;

var
  gRead, gArc, gOrig: TStrings;
  gPwd: AnsiString;
  gLevel: Integer;
  gNextIdx: Integer;
  gIdxLock: TCriticalSection;
  gReady: TThreadList;

// ---- четене на цял файл (cap-нато четене, безопасно) ------------------------
function ReadFileMem(const path: AnsiString; out buf: PByte; out size: Int64): Boolean;
var h: HANDLE; total, got: Int64; rd, hi, lo, toRead: DWORD; p: PByte;
begin
  Result := False; buf := nil; size := 0;
  h := CreateFileW(PWideChar(UnicodeString(string(path))), GENERIC_READ,
         FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE, nil,
         OPEN_EXISTING, FILE_FLAG_SEQ, 0);
  if h = INVALID_HANDLE_VALUE then Exit;
  try
    hi := 0; lo := GetFileSize(h, @hi);
    if (lo = INVALID_FILE_SIZE) and (GetLastError <> 0) then Exit;
    total := (Int64(hi) shl 32) or lo;
    if total < 0 then Exit;
    if total = 0 then begin buf := GetMem(1); size := 0; Exit(True); end;
    buf := GetMem(total); p := buf; got := 0;
    while got < total do
    begin
      toRead := RDBUF;
      if Int64(toRead) > (total - got) then toRead := DWORD(total - got);
      if not ReadFile(h, p^, toRead, rd, nil) then begin FreeMem(buf); buf := nil; Exit; end;
      if rd = 0 then Break;
      Inc(p, rd); Inc(got, rd);
    end;
    size := got; Result := True;
  finally
    CloseHandle(h);
  end;
end;

function ExtHint(const name: AnsiString): Boolean;
var e: AnsiString;
begin
  e := LowerCase(ExtractFileExt(string(name)));
  Result :=
    // архиви / компресирани
    (e = '.zip') or (e = '.rar') or (e = '.7z') or (e = '.gz') or (e = '.tgz') or
    (e = '.xz') or (e = '.bz2') or (e = '.lz') or (e = '.lzma') or (e = '.lz4') or
    (e = '.zst') or (e = '.cab') or (e = '.arj') or (e = '.z') or (e = '.br') or
    // изображения
    (e = '.jpg') or (e = '.jpeg') or (e = '.png') or (e = '.gif') or (e = '.webp') or
    (e = '.heic') or (e = '.avif') or (e = '.jxl') or
    // видео / аудио
    (e = '.mp4') or (e = '.mkv') or (e = '.avi') or (e = '.mov') or (e = '.webm') or
    (e = '.mp3') or (e = '.aac') or (e = '.ogg') or (e = '.opus') or (e = '.flac') or
    (e = '.m4a') or (e = '.wma') or
    // вече-zip контейнери (Office / Java / пакети)
    (e = '.docx') or (e = '.xlsx') or (e = '.pptx') or (e = '.jar') or (e = '.apk') or
    (e = '.epub') or
    // документи с вътрешна компресия
    (e = '.pdf');
end;

function DosDateOf(const path: AnsiString): Cardinal;
var fd: TWin32FindDataW; h: HANDLE; lft: TFileTime; d, t: Word;
begin
  Result := 0;
  h := FindFirstFileW(PWideChar(UnicodeString(string(path))), fd);
  if h = INVALID_HANDLE_VALUE then Exit;
  Windows.FindClose(h);
  if FileTimeToLocalFileTime(fd.ftLastWriteTime, lft) and
     FileTimeToDosDateTime(lft, d, t) then
    Result := (Cardinal(d) shl 16) or t;
end;

function DeflateMem(src: PByte; srcLen: Int64; level: Integer;
  out compBuf: PByte; out compLen: Int64): Boolean;
var strm: z_stream; ret: Integer; bound: uLong; outCap: Int64;
begin
  Result := False; compBuf := nil; compLen := 0;
  FillChar(strm, SizeOf(strm), 0);
  if deflateInit2(strm, level, Z_DEFLATED, WBITS_RAW, DEF_MEM_LEVEL,
       Z_DEFAULT_STRATEGY) <> Z_OK then Exit;
  try
    bound := deflateBound(strm, srcLen);
    outCap := bound + 64;
    compBuf := GetMem(outCap);
    strm.next_in := src; strm.avail_in := srcLen;
    strm.next_out := compBuf; strm.avail_out := outCap;
    ret := deflate(strm, Z_FINISH);
    if ret <> Z_STREAM_END then begin FreeMem(compBuf); compBuf := nil; Exit; end;
    compLen := Int64(strm.total_out);
    Result := True;
  finally
    deflateEnd(strm);
  end;
end;

function BCryptGenRandom(hAlg: Pointer; buf: PByte; len, flags: ULONG): LongInt; stdcall;
  external 'bcrypt.dll';

{ Класическото ZIP шифроване: 12 случайни байта отпред, последният е за проверка
  на паролата. Слабо по днешните мерки, но го отваря всяка програма. }
function EncryptJob(job: TJob): Boolean;
var
  keys: array[0..2] of LongWord;
  p: PByte;
  i: Int64;
begin
  p := GetMem(job.compLen + 12);
  Result := BCryptGenRandom(nil, p, 11, 2) = 0;      // 2 = системният генератор
  if not Result then begin FreeMem(p); Exit; end;
  p[11] := Byte(job.crc shr 24);
  if job.compLen > 0 then Move(job.comp^, p[12], job.compLen);
  init_keys(PAnsiChar(gPwd), keys);
  for i := 0 to job.compLen + 11 do p[i] := Byte(zencode(keys, p[i]));
  if job.comp <> nil then FreeMem(job.comp);
  job.comp := p;
  Inc(job.compLen, 12);
end;

function NextIndex: Integer;
begin
  gIdxLock.Enter;
  try
    Result := gNextIdx;
    if Result < gRead.Count then Inc(gNextIdx) else Result := -1;
  finally
    gIdxLock.Leave;
  end;
end;

function QueueLen: Integer;
var lst: TList;
begin
  lst := gReady.LockList;
  try Result := lst.Count; finally gReady.UnlockList; end;
end;

procedure TWorker.Execute;
var
  idx: Integer; job: TJob; raw: PByte; rawLen: Int64; useStore: Boolean;
begin
  repeat
    while QueueLen >= MAX_QUEUE do Sleep(1);
    idx := NextIndex;
    if idx < 0 then Break;

    job := TJob.Create; job.ok := False; job.idx := idx;
    job.name := AnsiString(gArc[idx]);
    job.dosDate := DosDateOf(AnsiString(gOrig[idx]));

    if not ReadFileMem(AnsiString(gRead[idx]), raw, rawLen) then
    begin gReady.Add(job); Continue; end;

    job.rawSize := rawLen;
    if rawLen > 0 then job.crc := crc32(0, raw, rawLen) else job.crc := 0;

    useStore := (gLevel = 0) or ExtHint(AnsiString(gOrig[idx])) or (rawLen = 0);
    if useStore then
    begin
      job.stored := True; job.comp := raw; job.compLen := rawLen; job.ok := True;
    end
    else
    begin
      if DeflateMem(raw, rawLen, gLevel, job.comp, job.compLen) then
      begin
        if job.compLen >= rawLen then
        begin
          FreeMem(job.comp);
          job.stored := True; job.comp := raw; job.compLen := rawLen; job.ok := True;
        end
        else begin job.stored := False; FreeMem(raw); job.ok := True; end;
      end
      else
      begin job.stored := True; job.comp := raw; job.compLen := rawLen; job.ok := True; end;
    end;

    if job.ok and (gPwd <> '') then job.ok := EncryptJob(job);
    gReady.Add(job);
  until False;
end;

// ---- запис в изходния файл -------------------------------------------------
var
  gOut: HANDLE;
  gPos: Int64;

function W(buf: Pointer; len: DWORD): Boolean;
var wr: DWORD;
begin
  Result := WriteFile(gOut, buf^, len, wr, nil) and (wr = len);
  if Result then Inc(gPos, len);
end;

function W16(v: Word): Boolean;
begin Result := W(@v, 2); end;
function W32(v: LongWord): Boolean;
begin Result := W(@v, 4); end;
function W64(v: QWord): Boolean;
begin Result := W(@v, 8); end;

// бит 11: името е в UTF-8. Чисто ASCII име минава навсякъде и без него.
function NameFlag(const S: AnsiString): Word;
var
  i: Integer;
begin
  for i := 1 to Length(S) do
    if Ord(S[i]) > 127 then Exit($0800);
  Result := 0;
end;

function EntryFlags(const S: AnsiString): Word;
begin
  Result := NameFlag(S);
  if gPwd <> '' then Result := Result or 1;       // шифрован
end;

function WriteLocal(job: TJob; out offset: Int64): Boolean;
var method, nameLen, extraLen: Word; sig, n: LongWord; z64: Boolean; p: PByte; left: Int64;
begin
  offset := gPos;
  Result := False;
  if job.stored then method := 0 else method := 8;
  nameLen := Length(job.name);
  // ZIP64 нужен, ако компресиран ИЛИ некомпресиран размер надхвърля 4GB
  z64 := (job.compLen >= Z64_LIMIT) or (job.rawSize >= Z64_LIMIT);
  if z64 then extraLen := 20 else extraLen := 0;   // 0x0001 + size(2) + 2 x 8 байта

  sig := SIG_LOCAL;
  if not W(@sig, 4) then Exit;
  if z64 then begin if not W16(45) then Exit; end   // version needed 4.5 за ZIP64
  else begin if not W16(20) then Exit; end;
  if not W16(EntryFlags(job.name)) then Exit;        // gp flag
  if not W16(method) then Exit;
  if not W16(job.dosDate and $FFFF) then Exit;
  if not W16(job.dosDate shr 16) then Exit;
  if not W32(job.crc) then Exit;
  if z64 then
  begin
    if not W32($FFFFFFFF) then Exit;                 // compressed size -> в extra
    if not W32($FFFFFFFF) then Exit;                 // uncompressed size -> в extra
  end
  else
  begin
    if not W32(LongWord(job.compLen)) then Exit;
    if not W32(LongWord(job.rawSize)) then Exit;
  end;
  if not W16(nameLen) then Exit;
  if not W16(extraLen) then Exit;
  if (nameLen > 0) and not W(PAnsiChar(job.name), nameLen) then Exit;
  if z64 then
  begin
    if not W16($0001) then Exit;                     // ZIP64 extra tag
    if not W16(16) then Exit;                        // размер на блока: 2 x 8
    if not W64(QWord(job.rawSize)) then Exit;        // uncompressed (първо!)
    if not W64(QWord(job.compLen)) then Exit;        // compressed
  end;
  // WriteFile взема 32-битова дължина: над 4 GB на парчета
  p := job.comp;
  left := job.compLen;
  while left > 0 do
  begin
    if left > 1 shl 30 then n := 1 shl 30 else n := DWORD(left);
    if not W(p, n) then Exit;
    Inc(p, n);
    Dec(left, n);
  end;
  Result := True;
end;

function WriteCentral(const c: TCentral): Boolean;
var method, nameLen, extraLen, nExtra: Word; sig: LongWord; z64: Boolean;
begin
  Result := False;
  method := c.method; nameLen := Length(c.name);
  z64 := (c.compLen >= Z64_LIMIT) or (c.rawSize >= Z64_LIMIT) or (c.offset >= Z64_LIMIT);
  nExtra := 0;
  if c.rawSize >= Z64_LIMIT then Inc(nExtra);
  if c.compLen >= Z64_LIMIT then Inc(nExtra);
  if c.offset  >= Z64_LIMIT then Inc(nExtra);
  if z64 then extraLen := 4 + nExtra * 8 else extraLen := 0;

  sig := SIG_CENTRAL;
  if not W(@sig, 4) then Exit;
  if not W16(45) then Exit;                       // version made by 4.5
  if z64 then begin if not W16(45) then Exit; end
  else begin if not W16(20) then Exit; end;
  if not W16(EntryFlags(c.name)) then Exit;       // gp flag
  if not W16(method) then Exit;
  if not W16(c.dosDate and $FFFF) then Exit;
  if not W16(c.dosDate shr 16) then Exit;
  if not W32(c.crc) then Exit;
  if c.compLen >= Z64_LIMIT then begin if not W32($FFFFFFFF) then Exit; end
  else begin if not W32(LongWord(c.compLen)) then Exit; end;
  if c.rawSize >= Z64_LIMIT then begin if not W32($FFFFFFFF) then Exit; end
  else begin if not W32(LongWord(c.rawSize)) then Exit; end;
  if not W16(nameLen) then Exit;
  if not W16(extraLen) then Exit;
  if not W16(0) then Exit;                        // comment len
  if not W16(0) then Exit;                        // disk number start
  if not W16(0) then Exit;                        // internal attrs
  if not W32(0) then Exit;                        // external attrs
  if c.offset >= Z64_LIMIT then begin if not W32($FFFFFFFF) then Exit; end
  else begin if not W32(LongWord(c.offset)) then Exit; end;
  if (nameLen > 0) and not W(PAnsiChar(c.name), nameLen) then Exit;
  if z64 then
  begin
    if not W16($0001) then Exit;                  // ZIP64 extra tag
    if not W16(nExtra * 8) then Exit;             // размер
    // фиксиран ред: uncompressed, compressed, offset - само тези над лимита
    if c.rawSize >= Z64_LIMIT then if not W64(QWord(c.rawSize)) then Exit;
    if c.compLen >= Z64_LIMIT then if not W64(QWord(c.compLen)) then Exit;
    if c.offset  >= Z64_LIMIT then if not W64(QWord(c.offset)) then Exit;
  end;
  Result := True;
end;

function ParZipToNewFile(const zipPath: String; readPaths, arcNames, origPaths: TStrings;
  const password: AnsiString; level, threads: Integer; out addedCount: Integer; out totalIn: Int64): Boolean;
var
  i, consumed: Integer;
  workers: array of TWorker;
  si: TSystemInfo;
  lst: TList;
  job: TJob;
  centrals: array of TCentral;
  nc: Integer;
  off: Int64;
  cdStart, cdSize: Int64;
  sig: LongWord;
  z64eocd: Boolean;
  z64eocdPos: Int64;
  writeOk: Boolean;
begin
  Result := False; addedCount := 0; totalIn := 0;
  if readPaths.Count = 0 then Exit;
  writeOk := True;

  if threads <= 0 then
  begin
    GetSystemInfo(si);
    threads := si.dwNumberOfProcessors;      // реалният брой логически процесори
    if threads < 1 then threads := 1;
    if threads > 32 then threads := 32;      // разумен горен предел
  end;
  if threads > 64 then threads := 64;
  if threads > readPaths.Count then threads := readPaths.Count;

  gOut := CreateFileW(PWideChar(UnicodeString(zipPath)), GENERIC_WRITE, FILE_SHARE_READ,
            nil, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, 0);
  if gOut = INVALID_HANDLE_VALUE then Exit;

  gRead := readPaths; gArc := arcNames; gOrig := origPaths; gPwd := password; gLevel := level; gNextIdx := 0;
  gPos := 0;
  gIdxLock := TCriticalSection.Create;
  gReady := TThreadList.Create;
  SetLength(centrals, readPaths.Count); nc := 0;

  try
    SetLength(workers, threads);
    for i := 0 to threads - 1 do
    begin workers[i] := TWorker.Create(True); workers[i].FreeOnTerminate := False; end;
    for i := 0 to threads - 1 do workers[i].Start;

    consumed := 0;
    while consumed < readPaths.Count do
    begin
      job := nil;
      lst := gReady.LockList;
      try if lst.Count > 0 then begin job := TJob(lst[0]); lst.Delete(0); end;
      finally gReady.UnlockList; end;
      if job = nil then begin Sleep(1); Continue; end;

      if not job.ok then WriteLn('  Error reading file: ', gOrig[job.idx])
      else if writeOk then
      begin
        // пълен диск: дочакай нишките, но не пиши повече и върни провал
        writeOk := WriteLocal(job, off);
        if writeOk then
        begin
          centrals[nc].name := job.name; centrals[nc].dosDate := job.dosDate;
          centrals[nc].crc := job.crc; centrals[nc].compLen := job.compLen;
          centrals[nc].rawSize := job.rawSize; centrals[nc].offset := off;
          if job.stored then centrals[nc].method := 0 else centrals[nc].method := 8;
          Inc(nc); Inc(addedCount); Inc(totalIn, job.rawSize);
        end
        else WriteLn('  Error writing archive, err=', GetLastError);
      end;
      if job.comp <> nil then FreeMem(job.comp);
      job.Free;
      Inc(consumed);
    end;

    for i := 0 to threads - 1 do begin workers[i].WaitFor; workers[i].Free; end;

    // central directory
    cdStart := gPos;
    for i := 0 to nc - 1 do
      if not WriteCentral(centrals[i]) then begin writeOk := False; Break; end;
    cdSize := gPos - cdStart;

    // Ако central dir offset/size или броят entry-та надхвърлят 32-битовите
    // полета -> ZIP64 End-Of-Central-Directory + Locator преди обикновения EOCD.
    z64eocd := (cdStart >= Z64_LIMIT) or (cdSize >= Z64_LIMIT) or (nc >= $FFFF);
    if z64eocd then
    begin
      z64eocdPos := gPos;
      sig := SIG_Z64_EOCD; W(@sig, 4);
      W64(44);                    // размер на този запис (без първите 12 байта)
      W16(45);                    // version made by
      W16(45);                    // version needed
      W32(0);                     // disk number
      W32(0);                     // disk with cd start
      W64(QWord(nc));             // entries this disk
      W64(QWord(nc));             // entries total
      W64(QWord(cdSize));         // cd size
      W64(QWord(cdStart));        // cd offset

      // ZIP64 EOCD Locator
      sig := SIG_Z64_LOC; W(@sig, 4);
      W32(0);                     // disk with ZIP64 EOCD
      W64(QWord(z64eocdPos));     // offset на ZIP64 EOCD
      W32(1);                     // общ брой дискове
    end;

    // Обикновен End Of Central Directory (с $FFFF/$FFFFFFFF маркери при ZIP64)
    sig := SIG_EOCD; W(@sig, 4);
    W16(0);                       // disk number
    W16(0);                       // disk with cd start
    if nc >= $FFFF then W16($FFFF) else W16(Word(nc));
    if nc >= $FFFF then W16($FFFF) else W16(Word(nc));
    if cdSize  >= Z64_LIMIT then W32($FFFFFFFF) else W32(LongWord(cdSize));
    if cdStart >= Z64_LIMIT then W32($FFFFFFFF) else W32(LongWord(cdStart));
    writeOk := W16(0) and writeOk;  // comment len

    Result := writeOk;
  finally
    CloseHandle(gOut);
    gReady.Free; gIdxLock.Free;
  end;
end;

end.

program mz;

{$mode objfpc}{$H+}
{$codepage UTF8}
{$APPTYPE CONSOLE}
{$DEFINE ZLIB_STATIC}
uses
  SysUtils, Classes, zlibwapi, Windows, Misc, mzcollect, mzpar, mzmerge;

const
  VERSION = '1.2';
  WRITEBUFFERSIZE = 16384;
  MAXNAME = 32768;                 // дължината на име в ZIP е 16-битова

  // кодове за изход
  EXIT_OK = 0; EXIT_FAIL = 1; EXIT_PARTIAL = 2;

type
  TCommandMode = (cmNone, cmZip, cmUnzip, cmList, cmHelp);

var
  CommandMode: TCommandMode = cmNone;
  Args: array of String;           // UTF-8; ParamStr минава през ANSI и губи букви

procedure LoadArgs;
var
  i: Integer;
begin
  SetLength(Args, ArgCount);
  for i := 1 to ArgCount do Args[i - 1] := String(ArgW(i));
end;

{****************************************************************************
 * ОБЩИ ФУНКЦИИ
 ****************************************************************************}

procedure DoBanner;
begin
  WriteLn('MZ (MiniZip) v', VERSION, ' - ZIP Archive Manager');
//  WriteLn('Pascal implementation using zlibwapi.dll');
  WriteLn('Based on original minizip by Gilles Vollant');
  WriteLn;
end;

procedure DoHelp;
begin
  WriteLn('Usage: mz <command> [options] file.zip [files]');
  WriteLn;
  WriteLn('Commands:');
  WriteLn('  zip      Create ZIP archive');
  WriteLn('  unzip    Extract ZIP archive');
  WriteLn('  list     List archive contents');
  WriteLn('  help     Show this help');
  WriteLn;
  WriteLn('ZIP Options:');
  WriteLn('  -o       Overwrite existing archive (default)');
  WriteLn('  -a       Append to existing archive; same names are replaced');
  WriteLn('  -0       Store only (no compression)');
  WriteLn('  -1       Compress faster');
  WriteLn('  -9       Compress better (default: -6)');
  WriteLn('  -j       Exclude path (store filename only)');
  WriteLn('  -r       Recurse subdirectories (MFT-scan, needs admin)');
  WriteLn('  -t N     Compression threads (default: CPU count, max 8)');
  WriteLn('  -p pwd   Encrypt with password');
  WriteLn;
  WriteLn('  adminzip: enumeration is via a direct $MFT scan (Everything-class');
  WriteLn('  speed) when run elevated; locked/in-use files are read under the');
  WriteLn('  lock via fraw.exe. Without admin it falls back to FindFirst/Next.');
  WriteLn;
  WriteLn('UNZIP Options:');
  WriteLn('  -x       Extract with paths');
  WriteLn('  -e       Extract without paths');
  WriteLn('  -l       List contents (same as "list" command)');
  WriteLn('  -o       Overwrite files without prompting');
  WriteLn('  -d dir   Extract to directory');
  WriteLn('  -p pwd   Password for encrypted files');
  WriteLn;
  WriteLn('Names are stored without drive letter; use folder\* to add a folder.');
  WriteLn('Exit code: 0 ok, 1 failed, 2 done but some files were skipped.');
  WriteLn;
  WriteLn('Examples:');
  WriteLn('  mz zip -9 archive.zip *.txt');
  WriteLn('  mz zip -p secret backup.zip documents\*.*');
  WriteLn('  mz unzip -x archive.zip');
  WriteLn('  mz unzip -d c:\temp archive.zip readme.txt');
  WriteLn('  mz list archive.zip');
end;

// Fallback обход с FindFirst/FindNext (когато няма admin за MFT).
// Поддържа рекурсия чрез zip_opt_recurse.
var
  zip_opt_recurse: Boolean = False;
  zip_opt_threads: Integer = 0;          // 0 => авто (по процесорите, макс 8)

// Съществува ли пътят като ФАЙЛ? Работи и на заключени (метаданни, не отваряне).
function FileAccessibleAttr(const Name: String): Boolean;
var a: DWORD;
begin
  a := GetFileAttributesW(PWideChar(UnicodeString(Name)));
  Result := (a <> INVALID_FILE_ATTRIBUTES) and
            ((a and FILE_ATTRIBUTE_DIRECTORY) = 0);
end;

function ExpandWildcardFindNext(const Pattern: String; var FileList: TStringList): Boolean; forward;
function IsLocked(const FileName: String): Boolean; forward;

const
  DRIVE_FIXED_ = 3;
function GetDriveTypeW(lpRootPathName: PWideChar): UINT; stdcall; external 'kernel32.dll';

// MFT сканът работи САМО на локални fixed дискове. Мрежови (SMB), сменяеми и
// CD дискове нямат достъпен $MFT - там веднага падаме на FindFirst/Next.
function IsMFTCapable(const PathOrDrive: String): Boolean;
var root: WideString; dt: UINT;
begin
  Result := False;
  if (Length(PathOrDrive) >= 2) and (PathOrDrive[2] = ':') then
    root := WideString(UpCase(PathOrDrive[1]) + ':\')
  else
    Exit;   // UNC път (\\server\share) - не е MFT-способен
  dt := GetDriveTypeW(PWideChar(root));
  Result := (dt = DRIVE_FIXED_);
end;

function HasWildcard(const S: String): Boolean;
begin
  Result := (Pos('*', S) > 0) or (Pos('?', S) > 0);
end;

{ Имената се връщат ВЪВ ВИДА, в който е подаден шаблонът: относителен шаблон
  дава относителни имена, и през MFT, и без него. }
function ExpandWildcard(const Pattern: String; var FileList: TStringList): Boolean;
var
  Prefix, FileMask: String;
  rootU: UnicodeString;
  found: TStringList;
  i, skip: Integer;
begin
  Result := False;

  // гола папка = всичко в нея. Преди проверката за заключен файл: и папка
  // "отказва" да се отвори като файл.
  if not HasWildcard(Pattern) then
  begin
    if DirectoryExists(Pattern) then
      Exit(ExpandWildcard(IncludeTrailingPathDelimiter(Pattern) + '*', FileList));
    // FileExists се проваля на заключен/ACL-отказан файл (напр. config\SAM):
    // приемаме го и оставяме fraw да реши дали е там.
    Result := FileExists(Pattern) or FileAccessibleAttr(Pattern) or IsLocked(Pattern);
    if Result then FileList.Add(Pattern);
    Exit;
  end;

  Prefix := ExtractFilePath(Pattern);
  FileMask := ExtractFileName(Pattern);
  if Prefix = '' then rootU := UnicodeString(GetCurrentDir)
  else rootU := UnicodeString(ExpandFileName(Prefix));

  // през $MFT само на локални твърди дискове и с admin; иначе FindFirst/Next
  if IsMFTCapable(String(rootU)) then
  begin
    found := TStringList.Create;
    try
      if CollectMFT(rootU, UnicodeString(FileMask), zip_opt_recurse, found) then
      begin
        skip := Length(rootU);
        if (skip > 0) and (rootU[skip] <> '\') then Inc(skip);
        for i := 0 to found.Count - 1 do
          FileList.Add(Prefix + String(Copy(UnicodeString(found[i]), skip + 1, MaxInt)));
        Exit(found.Count > 0);
      end;
    finally
      found.Free;
    end;
  end;

  Result := ExpandWildcardFindNext(Pattern, FileList);
end;

function ExpandWildcardFindNext(const Pattern: String; var FileList: TStringList): Boolean;
var
  SearchRec: TSearchRec;
  Path, FileMask: String;
begin
  Result := False;
  Path := ExtractFilePath(Pattern);          // '' = текущата папка, имената остават относителни
  FileMask := ExtractFileName(Pattern);

  if FindFirst(Path + FileMask, faAnyFile, SearchRec) = 0 then
  begin
    repeat
      if (SearchRec.Attr and faDirectory) = 0 then
      begin
        FileList.Add(Path + SearchRec.Name);
        Result := True;
      end;
    until FindNext(SearchRec) <> 0;
    SysUtils.FindClose(SearchRec);
  end;

  // подпапките; връзките не се следват, иначе може да се върти в кръг
  if zip_opt_recurse then
    if FindFirst(Path + '*', faAnyFile, SearchRec) = 0 then
    begin
      repeat
        if (SearchRec.Name <> '.') and (SearchRec.Name <> '..') and
           ((SearchRec.Attr and faDirectory) <> 0) and
           ((SearchRec.Attr and FILE_ATTRIBUTE_REPARSE_POINT) = 0) then
          if ExpandWildcardFindNext(Path + SearchRec.Name + '\' + FileMask, FileList) then
            Result := True;
      until FindNext(SearchRec) <> 0;
      SysUtils.FindClose(SearchRec);
    end;
end;

{****************************************************************************
 * ZIP ФУНКЦИОНАЛНОСТ
 ****************************************************************************}

var
  zip_opt_overwrite: Integer = 0;
  zip_opt_compress_level: Integer = Z_DEFAULT_COMPRESSION;
  zip_opt_exclude_path: Boolean = False;
  zip_password: String = '';

// ---------------------------------------------------------------------------
// Хибриден източник: нормалните файлове се четат директно (кеширано, бързо);
// заключените - през вече-тестваното fraw.exe (raw MFT четене под ключалката),
// извадени във временен файл, който после влиза в архива и се трие.
// ---------------------------------------------------------------------------
const
  RDBUF = 1 shl 20;                                // 1 MB четящ буфер
  FILE_FLAG_SEQ = $08000000;                       // FILE_FLAG_SEQUENTIAL_SCAN

{ Името в архива: с '/', без диск, без водещи '\', '.\' и '..\', за да може
  винаги да се разархивира под избрана папка. }
function ArcName(const FileName: String): String;
var
  p: Integer;
begin
  if zip_opt_exclude_path then Exit(ExtractFileName(FileName));
  Result := StringReplace(FileName, '\', '/', [rfReplaceAll]);
  if Copy(Result, 1, 4) = '//?/' then Delete(Result, 1, 4);
  if (Length(Result) >= 2) and (Result[2] = ':') then Delete(Result, 1, 2);
  repeat
    if Copy(Result, 1, 1) = '/' then Delete(Result, 1, 1)
    else if Copy(Result, 1, 2) = './' then Delete(Result, 1, 2)
    else if Copy(Result, 1, 3) = '../' then Delete(Result, 1, 3)
    else Break;
  until False;
  // ".." по средата: сгъни го
  p := Pos('/../', Result);
  if p > 0 then
    Result := ArcName(Copy(Result, 1, LastDelimiter('/', Copy(Result, 1, p - 1))) +
                      Copy(Result, p + 4, MaxInt));
end;

function IsAscii(const S: String): Boolean;
var
  i: Integer;
begin
  for i := 1 to Length(S) do
    if Ord(S[i]) > 127 then Exit(False);
  Result := True;
end;

// Заключен ли е файлът за нормално четене?
function IsLocked(const FileName: String): Boolean;
var h: HANDLE; err: DWORD;
begin
  h := CreateFileW(PWideChar(UnicodeString(FileName)), GENERIC_READ,
         FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE, nil,
         OPEN_EXISTING, FILE_FLAG_SEQ, 0);
  if h <> INVALID_HANDLE_VALUE then begin CloseHandle(h); Exit(False); end;
  err := GetLastError;
  Result := (err = ERROR_SHARING_VIOLATION) or (err = ERROR_ACCESS_DENIED) or
            (err = ERROR_LOCK_VIOLATION);
end;

function ExeName: String;
var
  b: array[0..32767] of WideChar;
begin
  SetString(Result, PChar(nil), 0);
  if GetModuleFileNameW(0, @b[0], Length(b)) > 0 then Result := String(UnicodeString(PWideChar(@b[0])));
end;

// Пълен път до fraw.exe (до mz.exe, иначе разчита на PATH).
function FrawPath: String;
var dir: String;
begin
  dir := ExtractFilePath(ExeName);
  if FileExists(dir + 'fraw.exe') then Result := dir + 'fraw.exe'
  else Result := 'fraw.exe';
end;

function GetFileSizeEx(hFile: HANDLE; var lpFileSize: LARGE_INTEGER): BOOL;
  stdcall; external 'kernel32.dll';

// Размер на файл (работи и на нормални temp файлове).
function GetTempSize(const path: String): Int64;
var h: HANDLE; li: LARGE_INTEGER;
begin
  Result := -1;
  h := CreateFileW(PWideChar(UnicodeString(path)), GENERIC_READ,
         FILE_SHARE_READ or FILE_SHARE_WRITE, nil, OPEN_EXISTING, 0, 0);
  if h = INVALID_HANDLE_VALUE then Exit;
  if GetFileSizeEx(h, li) then Result := li.QuadPart;
  CloseHandle(h);
end;

// Извади заключен файл през fraw.exe във временен файл. True + tempPath при успех.
function ExtractLockedToTemp(const FileName: String; out tempPath: String): Boolean;
var
  tmpDir: array[0..MAX_PATH] of WideChar;
  tmpNm:  array[0..MAX_PATH] of WideChar;
  si: TStartupInfoW; pi: TProcessInformation;
  cmd: UnicodeString; ok: Boolean; code: DWORD;
begin
  Result := False; tempPath := '';
  GetTempPathW(MAX_PATH, tmpDir);
  if GetTempFileNameW(tmpDir, 'mzr', 0, tmpNm) = 0 then Exit;
  tempPath := string(UnicodeString(tmpNm));

  cmd := '"' + UnicodeString(FrawPath) + '" "' + UnicodeString(FileName) +
         '" "' + UnicodeString(tempPath) + '"';
  FillChar(si, SizeOf(si), 0); si.cb := SizeOf(si);
  si.dwFlags := STARTF_USESHOWWINDOW; si.wShowWindow := SW_HIDE;
  FillChar(pi, SizeOf(pi), 0);

  // явно application name + отделен mutable команден ред (по-надеждно от nil)
  UniqueString(cmd);
  ok := CreateProcessW(PWideChar(UnicodeString(FrawPath)), PWideChar(cmd),
          nil, nil, False, CREATE_NO_WINDOW, nil, nil, si, pi);
  if not ok then
  begin
    WriteLn('  [warn] CreateProcess failed, err=', GetLastError);
    WriteLn('  [warn] cmd=', string(cmd));
    DeleteFileW(tmpNm); tempPath := ''; Exit;
  end;
  WaitForSingleObject(pi.hProcess, INFINITE);
  GetExitCodeProcess(pi.hProcess, code);
  CloseHandle(pi.hThread); CloseHandle(pi.hProcess);

  // fraw връща 0 при успех; temp трябва да съществува и да е ненулев
  if (code = 0) and FileExists(tempPath) and (GetTempSize(tempPath) > 0) then
    Result := True
  else begin DeleteFileW(tmpNm); tempPath := ''; end;
end;

{ Пише в <архив>.mz~ и чак накрая го слага на мястото на стария: при провал
  или прекъсване съществуващият архив остава непокътнат. }
function DoZip(const ZipFileName: String; FilePatterns: TStringList): Integer;
var
  FileList, parRead, parArc, parOrig, parTemp: TStringList;
  i, FileCount, skipped: Integer;
  ZipFull, NewName, OutName, full, readPath, why: String;
  TotalSize, ArcSize: Int64;
  tStart: QWord;
  ok, append: Boolean;
begin
  Result := EXIT_FAIL;
  if not LoadZLibWAPI then begin WriteLn('Error: Cannot load zlib'); Exit; end;

  FileList := TStringList.Create;
  parRead := TStringList.Create;
  parArc  := TStringList.Create;
  parOrig := TStringList.Create;
  parTemp := TStringList.Create;
  skipped := 0;
  try
    for i := 0 to FilePatterns.Count - 1 do
      if not ExpandWildcard(FilePatterns[i], FileList) then
      begin
        WriteLn('Warning: No files match pattern: ', FilePatterns[i]);
        Inc(skipped);
      end;

    tStart := GetTickCount64;
    ZipFull := ExpandFileName(ZipFileName);
    NewName := ZipFull + '.mz~';
    OutName := NewName;
    append := (zip_opt_overwrite = 2) and FileExists(ZipFull);

    for i := 0 to FileList.Count - 1 do
    begin
      full := ExpandFileName(FileList[i]);
      if SameFileName(full, ZipFull) or SameFileName(full, NewName) then Continue;  // самият архив
      readPath := FileList[i];
      if IsLocked(readPath) then
        if ExtractLockedToTemp(FileList[i], readPath) then
        begin
          WriteLn('  Locked -> fraw: ', FileList[i]);
          parTemp.Add(readPath);
        end
        else
        begin
          WriteLn('  Skipping: ', FileList[i], ' (locked, fraw failed)');
          Inc(skipped);
          Continue;
        end;
      parRead.Add(readPath);
      parArc.Add(ArcName(FileList[i]));
      parOrig.Add(FileList[i]);
    end;

    if parRead.Count = 0 then
    begin
      WriteLn('Error: No files to add');
      Exit;
    end;

    if append then WriteLn('Appending to: ', ZipFileName) else WriteLn('Creating: ', ZipFileName);
    ok := ParZipToNewFile(NewName, parRead, parArc, parOrig, zip_password,
            zip_opt_compress_level, zip_opt_threads, FileCount, TotalSize);
    Inc(skipped, parRead.Count - FileCount);

    if ok and (FileCount > 0) and append then
    begin
      OutName := ZipFull + '.mz2~';
      ok := MergeZip(ZipFull, NewName, OutName, why);
      if not ok then WriteLn('Error: cannot append: ', why);
      DeleteFileW(PWideChar(UnicodeString(NewName)));
    end;

    if not ok or (FileCount = 0) then
    begin
      DeleteFileW(PWideChar(UnicodeString(OutName)));
      if FileExists(ZipFull) then WriteLn('Failed. The existing archive is unchanged.')
      else WriteLn('Failed. No archive was created.');
      Exit;
    end;
    if not MoveFileExW(PWideChar(UnicodeString(OutName)), PWideChar(UnicodeString(ZipFull)),
             MOVEFILE_REPLACE_EXISTING) then
    begin
      WriteLn('Error: cannot replace ', ZipFileName, ', err=', GetLastError);
      DeleteFileW(PWideChar(UnicodeString(OutName)));
      Exit;
    end;

    WriteLn;
    WriteLn('Done: ', FileCount, ' file(s) added');
    if skipped > 0 then WriteLn('Skipped: ', skipped);
    WriteLn('Time: ', GetTickCount64 - tStart, ' ms');
    ArcSize := GetTempSize(ZipFull);
    WriteLn('Archive size: ', ArcSize, ' bytes');
    if (TotalSize > 0) and not append then
      WriteLn('Compression ratio: ', ((TotalSize - ArcSize) * 100) div TotalSize, '%');
    if skipped > 0 then Result := EXIT_PARTIAL else Result := EXIT_OK;
  finally
    for i := 0 to parTemp.Count - 1 do DeleteFileW(PWideChar(UnicodeString(parTemp[i])));
    FileList.Free; parRead.Free; parArc.Free; parOrig.Free; parTemp.Free;
    UnloadZLibWAPI;
  end;
end;

{****************************************************************************
 * UNZIP ФУНКЦИОНАЛНОСТ
 ****************************************************************************}

var
  unz_opt_extract_without_path: Boolean = False;
  unz_opt_overwrite: Boolean = False;
  unz_extract_dir: String = '';
  unz_password: String = '';

{ Името на текущия запис. }
function EntryName(uf: unzFile; out Info: unz_file_info; out Name: String): Boolean;
var
  buf: array of AnsiChar;
  raw: RawByteString;
begin
  Name := '';
  SetLength(buf, MAXNAME * 2);
  Result := unzGetCurrentFileInfo(uf, Info, @buf[0], Length(buf), nil, 0, nil, 0) = UNZ_OK;
  if not Result then Exit;
  SetString(raw, PAnsiChar(@buf[0]), Info.size_filename);
  Name := String(DecodeName(raw, Info.flag, Info.version));
end;

{ Път, който със сигурност остава под избраната папка; '' = отказ. }
function SafeRelPath(const Name: String): String;
var
  s, part: String;
  p: Integer;
begin
  Result := '';
  s := StringReplace(Name, '/', '\', [rfReplaceAll]);
  if (Length(s) >= 2) and (s[2] = ':') and (UpCase(s[1]) in ['A'..'Z']) then Delete(s, 1, 2);
  while s <> '' do
  begin
    p := Pos('\', s);
    if p = 0 then p := Length(s) + 1;
    part := Copy(s, 1, p - 1);
    Delete(s, 1, p);
    if (part = '') or (part = '.') then Continue;
    // Windows маха крайните точки и интервали: ".. " също би било ".."
    if TrimRight(StringReplace(part, '.', ' ', [rfReplaceAll])) = '' then Exit('');
    if (Pos(':', part) > 0) or (Pos(#0, part) > 0) then Exit('');     // и скрит поток в чужд файл
    if Result <> '' then Result := Result + '\';
    Result := Result + part;
  end;
end;

{ Папка от архива не бива да минава през връзка, която води навън. }
function ThroughLink(const Base, Rel: String): Boolean;
var
  i: Integer;
  a: DWORD;
begin
  Result := False;
  for i := 1 to Length(Rel) do
    if Rel[i] = '\' then
    begin
      a := GetFileAttributesW(PWideChar(UnicodeString(Base + Copy(Rel, 1, i - 1))));
      if (a <> INVALID_FILE_ATTRIBUTES) and ((a and FILE_ATTRIBUTE_REPARSE_POINT) <> 0) then Exit(True);
    end;
end;

type
  TExtract = (exOk, exSkipped, exFailed);

function ExtractCurrentFile(uf: unzFile; const ExtractPath: String; WithPath: Boolean): TExtract;
var
  FileInfo: unz_file_info;
  FileName, Rel, Base, FullPath, Answer: String;
  fout: HANDLE;
  Buffer: array[0..WRITEBUFFERSIZE-1] of Byte;
  err: Integer;
  wr: DWORD;
  sum: LongWord;
  size: Int64;
  isDir: Boolean;
  pwdPtr: PAnsiChar;
begin
  Result := exFailed;
  if not EntryName(uf, FileInfo, FileName) then
  begin
    WriteLn('Error getting file info');
    Exit;
  end;

  isDir := (FileName <> '') and (FileName[Length(FileName)] in ['/', '\']);
  Rel := SafeRelPath(FileName);
  if Rel = '' then
  begin
    WriteLn('  REFUSED (unsafe path): ', FileName);
    Exit;
  end;
  if not WithPath then
  begin
    if isDir then Exit(exOk);
    Rel := ExtractFileName(Rel);
  end;

  if ExtractPath <> '' then Base := IncludeTrailingPathDelimiter(ExtractPath) else Base := '';
  FullPath := Base + Rel;
  if ThroughLink(Base, Rel) then
  begin
    WriteLn('  REFUSED (goes through a link): ', FileName);
    Exit;
  end;

  if isDir then
  begin
    if DirectoryExists(FullPath) or ForceDirectories(FullPath) then Result := exOk;
    Exit;
  end;

  if FileExists(FullPath) and not unz_opt_overwrite then
  begin
    Write('Replace ', FullPath, '? [y]es, [n]o, [A]ll: ');
    ReadLn(Answer);
    Answer := UpperCase(Trim(Answer));
    if Answer = 'A' then unz_opt_overwrite := True
    else if Answer <> 'Y' then
    begin
      WriteLn('  Skipped: ', FileName);
      Exit(exSkipped);
    end;
  end;

  if ExtractFileDir(FullPath) <> '' then ForceDirectories(ExtractFileDir(FullPath));

  if unz_password <> '' then pwdPtr := PAnsiChar(unz_password) else pwdPtr := nil;
  if ((FileInfo.flag and 1) <> 0) and (pwdPtr = nil) then
  begin
    WriteLn('Encrypted, use -p: ', FileName);
    Exit;
  end;
  if (FileInfo.compression_method <> 0) and (FileInfo.compression_method <> Z_DEFLATED) then
  begin
    WriteLn('Unsupported compression or encryption method ', FileInfo.compression_method, ': ', FileName);
    Exit;
  end;
  if unzOpenCurrentFilePassword(uf, pwdPtr) <> UNZ_OK then
  begin
    WriteLn('Error opening file in ZIP (wrong password?): ', FileName);
    Exit;
  end;

  fout := CreateFileW(PWideChar(UnicodeString(FullPath)), GENERIC_WRITE, 0, nil,
            CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, 0);
  if fout = INVALID_HANDLE_VALUE then
  begin
    WriteLn('Error creating file: ', FullPath, ', err=', GetLastError);
    unzCloseCurrentFile(uf);
    Exit;
  end;

  Write('  Extracting: ', FileName, '...');
  sum := 0;
  size := 0;
  repeat
    err := unzReadCurrentFile(uf, @Buffer, WRITEBUFFERSIZE);
    if err > 0 then
    begin
      sum := crc32(sum, @Buffer, err);
      Inc(size, err);
      if not WriteFile(fout, Buffer, err, wr, nil) or (wr <> DWORD(err)) then err := UNZ_ERRNO;
    end;
  until err <= 0;
  CloseHandle(fout);
  unzCloseCurrentFile(uf);
  // сумата и дължината се проверяват тук: повреден или отрязан запис не е "OK"
  if (err = 0) and ((sum <> FileInfo.crc) or (LongWord(size) <> FileInfo.uncompressed_size)) then
    err := UNZ_CRCERROR;
  if err = UNZ_OK then
  begin
    WriteLn(' OK');
    Result := exOk;
  end
  else
  begin
    WriteLn(' ERROR! code=', err);
    DeleteFileW(PWideChar(UnicodeString(FullPath)));               // повреден файл не се оставя
  end;
end;

function OpenArchive(const ZipFileName: String; out uf: unzFile; out Total: Cardinal): Boolean;
var
  gi: unz_global_info;
begin
  Result := False;
  Total := 0;
  if not LoadZLibWAPI then begin WriteLn('Error: Cannot load zlib'); Exit; end;
  uf := unzOpen(PAnsiChar(ZipFileName));
  if uf = nil then
  begin
    WriteLn('Error: Cannot open ZIP file: ', ZipFileName);
    Exit;
  end;
  Result := unzGetGlobalInfo(uf, gi) = UNZ_OK;
  if Result then Total := gi.number_entry
  else
  begin
    WriteLn('Error reading ZIP file info');
    unzClose(uf);
  end;
end;

{ Names: кои записи; празен = всички. Приема и '\' вместо '/'. }
function DoUnzip(const ZipFileName: String; Names: TStringList): Integer;
var
  uf: unzFile;
  Info: unz_file_info;
  Total, i: Cardinal;
  done, bad, skipped, k, hit: Integer;
  nm: String;
  got: array of Boolean;
begin
  Result := EXIT_FAIL;
  if not OpenArchive(ZipFileName, uf, Total) then Exit;
  done := 0; bad := 0; skipped := 0;
  SetLength(got, Names.Count);
  for k := 0 to Names.Count - 1 do Names[k] := StringReplace(Names[k], '\', '/', [rfReplaceAll]);
  try
    WriteLn('Extracting from: ', ZipFileName);
    WriteLn('Files in archive: ', Total);
    WriteLn;
    i := 0;
    while i < Total do
    begin
      hit := 0;
      if Names.Count > 0 then
      begin
        hit := -1;
        if EntryName(uf, Info, nm) then
          for k := 0 to Names.Count - 1 do
            if Lo(UnicodeString(Names[k])) =
               Lo(UnicodeString(StringReplace(nm, '\', '/', [rfReplaceAll]))) then
            begin
              hit := k;
              got[k] := True;
            end;
      end;
      if hit >= 0 then
        case ExtractCurrentFile(uf, unz_extract_dir, not unz_opt_extract_without_path) of
          exOk:      Inc(done);
          exSkipped: Inc(skipped);
          exFailed:  Inc(bad);
        end;
      Inc(i);
      if (i < Total) and (unzGoToNextFile(uf) <> UNZ_OK) then
      begin
        WriteLn('Error going to next file');
        Inc(bad);
        Break;
      end;
    end;
    for k := 0 to Names.Count - 1 do
      if not got[k] then
      begin
        WriteLn('File not found in archive: ', Names[k]);
        Inc(bad);
      end;
  finally
    unzClose(uf);
    UnloadZLibWAPI;
  end;
  WriteLn;
  WriteLn('Done: ', done, ' file(s) extracted');
  if skipped > 0 then WriteLn('Skipped: ', skipped);
  if bad > 0 then WriteLn('Failed: ', bad);
  if bad = 0 then Result := EXIT_OK
  else if done > 0 then Result := EXIT_PARTIAL;
end;

{****************************************************************************
 * LIST ФУНКЦИОНАЛНОСТ
 ****************************************************************************}

function DoList(const ZipFileName: String): Integer;
var
  uf: unzFile;
  fi: unz_file_info;
  Total, i: Cardinal;
  Ratio: Integer;
  nm: String;
begin
  Result := EXIT_FAIL;
  if not OpenArchive(ZipFileName, uf, Total) then Exit;
  try
    WriteLn('Archive: ', ZipFileName);
    WriteLn('Files: ', Total);
    WriteLn;
    WriteLn('   Length      Size  Ratio    Date    Time   Name');
    WriteLn('---------  --------  -----  --------  -----  ----');
    i := 0;
    while i < Total do
    begin
      if not EntryName(uf, fi, nm) then
      begin
        WriteLn('Error reading file info');
        Exit;
      end;
      if fi.uncompressed_size > 0 then
        Ratio := 100 - Integer((Int64(fi.compressed_size) * 100) div fi.uncompressed_size)
      else
        Ratio := 0;
      WriteLn(Format('%9d  %8d  %4d%%  %.2d-%.2d-%.2d  %.2d:%.2d  ',
        [fi.uncompressed_size, fi.compressed_size, Ratio, fi.tm_unz.tm_mday,
         fi.tm_unz.tm_mon + 1, fi.tm_unz.tm_year mod 100, fi.tm_unz.tm_hour,
         fi.tm_unz.tm_min]), nm);
      Inc(i);
      if (i < Total) and (unzGoToNextFile(uf) <> UNZ_OK) then Exit;
    end;
    WriteLn('---------  --------  -----');
    Result := EXIT_OK;
  finally
    unzClose(uf);
    UnloadZLibWAPI;
  end;
end;

{****************************************************************************
 * ГЛАВНА ПРОГРАМА
 ****************************************************************************}

{ Един проход: команда, ключове, архив, останалите са файлове.
  Ключ, който не познаваме, е грешка, а не име на файл. }
function ParseArguments(out ZipFileName: String; Names: TStringList): Boolean;
var
  i: Integer;
  a: String;

  function Value(out V: String): Boolean;
  begin
    Inc(i);
    Result := i <= High(Args);
    if Result then V := Args[i]
    else
    begin
      V := '';
      WriteLn('Error: ', a, ' needs a value');
    end;
  end;

var
  v: String;
begin
  Result := False;
  ZipFileName := '';
  i := 0;
  while i <= High(Args) do
  begin
    a := Args[i];
    if CommandMode = cmNone then
    begin
      case a of
        'zip', 'create', '-c':    CommandMode := cmZip;
        'unzip', 'extract', '-x': CommandMode := cmUnzip;
        'list', '-l':             CommandMode := cmList;
        'help', '-h', '--help', '/?': CommandMode := cmHelp;
      else
        WriteLn('Error: Unknown command: ', a);
        WriteLn('Use "mz help" for usage information');
        Exit;
      end;
    end
    else if (Length(a) > 1) and (a[1] = '-') then
      case a of
        '-o': if CommandMode = cmZip then zip_opt_overwrite := 1 else unz_opt_overwrite := True;
        '-a': zip_opt_overwrite := 2;
        '-0'..'-9': zip_opt_compress_level := Ord(a[2]) - Ord('0');
        '-j': zip_opt_exclude_path := True;
        '-r', '-R': zip_opt_recurse := True;
        '-e': unz_opt_extract_without_path := True;
        '-x': ;                                      // с пътища; така е по подразбиране
        '-l': CommandMode := cmList;
        '-t': begin
                if not Value(v) then Exit;
                zip_opt_threads := StrToIntDef(v, 0);
              end;
        '-d': if not Value(unz_extract_dir) then Exit;
        '-p': begin
                if not Value(v) then Exit;
                if CommandMode = cmZip then zip_password := v else unz_password := v;
              end;
      else
        WriteLn('Error: Unknown option: ', a, '  (a file with such a name: .\', a, ')');
        Exit;
      end
    else if ZipFileName = '' then ZipFileName := a
    else Names.Add(a);
    Inc(i);
  end;
  Result := True;
end;

var
  ZipFileName: String;
  Names: TStringList;
  code: Integer;
begin
  // вътре всичко е UTF-8; към Windows винаги през W функциите
  SetMultiByteConversionCodePage(CP_UTF8);
  SetMultiByteFileSystemCodePage(CP_UTF8);
  SetMultiByteRTLFileSystemCodePage(CP_UTF8);
  LoadArgs;
  DoBanner;
  if Length(Args) = 0 then
  begin
    DoHelp;
    Halt(EXIT_FAIL);
  end;

  code := EXIT_FAIL;
  Names := TStringList.Create;
  try
    if ParseArguments(ZipFileName, Names) then
      if CommandMode = cmHelp then
      begin
        DoHelp;
        code := EXIT_OK;
      end
      else if ZipFileName = '' then WriteLn('Error: No ZIP file specified')
      else
        case CommandMode of
          cmZip:
            if Names.Count = 0 then WriteLn('Error: No files to add')
            else code := DoZip(ZipFileName, Names);
          cmUnzip: code := DoUnzip(ZipFileName, Names);
          cmList:  code := DoList(ZipFileName);
        end;
  finally
    Names.Free;
  end;
  Halt(code);
end.

unit minizip_unzip;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Windows, iowin32_new, minizip_crypt, zlib;

const
  // UNZ error codes
  UNZ_OK                  =  0;
  UNZ_END_OF_LIST_OF_FILE = -100;
  UNZ_ERRNO               = -1;
  UNZ_EOF                 =  0;
  UNZ_PARAMERROR          = -102;
  UNZ_BADZIPFILE          = -103;
  UNZ_INTERNALERROR       = -104;
  UNZ_CRCERROR            = -105;

  // Seek origins (same values as Windows FILE_BEGIN etc.)
  ZLIB_FILEFUNC_SEEK_CUR  = 1;   // FILE_CURRENT
  ZLIB_FILEFUNC_SEEK_END  = 2;   // FILE_END
  ZLIB_FILEFUNC_SEEK_SET  = 0;   // FILE_BEGIN

const
  UNZ_BUFSIZE = 16384;
  UNZ_MAXFILENAMEINZIP = 256;
  SIZECENTRALDIRITEM = $2e;
  SIZEZIPLOCALHEADER = $1e;

type
  tm_zip_s = record
    tm_sec:  uInt;
    tm_min:  uInt;
    tm_hour: uInt;
    tm_mday: uInt;
    tm_mon:  uInt;
    tm_year: uInt;
  end;
  tm_zip = tm_zip_s;

  ZPOS64_T = Int64;
  
  unz_global_info64 = record
    number_entry: ZPOS64_T;
    size_comment: uLong;
  end;

  unz_global_info = record
    number_entry: uLong;
    size_comment: uLong;
  end;

  unz_file_info64 = record
    version: uLong;
    version_needed: uLong;
    flag: uLong;
    compression_method: uLong;
    dosDate: uLong;
    crc: uLong;
    compressed_size: ZPOS64_T;
    uncompressed_size: ZPOS64_T;
    size_filename: uLong;
    size_file_extra: uLong;
    size_file_comment: uLong;
    disk_num_start: uLong;
    internal_fa: uLong;
    external_fa: uLong;
    tm_unz: tm_zip;
  end;

  unz_file_info = record
    version: uLong;
    version_needed: uLong;
    flag: uLong;
    compression_method: uLong;
    dosDate: uLong;
    crc: uLong;
    compressed_size: uLong;
    uncompressed_size: uLong;
    size_filename: uLong;
    size_file_extra: uLong;
    size_file_comment: uLong;
    disk_num_start: uLong;
    internal_fa: uLong;
    external_fa: uLong;
    tm_unz: tm_zip;
  end;

  unz_file_pos = record
    pos_in_zip_directory: uLong;
    num_of_file: uLong;
  end;

  file_in_zip64_read_info = record
    read_buffer: array[0..UNZ_BUFSIZE-1] of Byte;
    stream: z_stream;
    pos_in_zipfile: ZPOS64_T;
    stream_initialised: uLong;
    offset_local_extrafield: ZPOS64_T;
    size_local_extrafield: uInt;
    pos_local_extrafield: ZPOS64_T;
    crc32: uLong;
    crc32_wait: uLong;
    rest_read_compressed: ZPOS64_T;
    rest_read_uncompressed: ZPOS64_T;
    hFile: THandle;  // Win32 file handle
    compression_method: uLong;
    byte_before_the_zipfile: ZPOS64_T;
    raw: Integer;
    encrypted: Integer;
    keys: array[0..2] of uLong;
  end;

  unz64_internal = record
    hFile: THandle;  // Win32 file handle
    global_info: unz_global_info64;
    byte_before_the_zipfile: ZPOS64_T;
    num_file: ZPOS64_T;
    pos_in_central_dir: ZPOS64_T;
    current_file_ok: uLong;
    central_pos: ZPOS64_T;
    size_central_dir: ZPOS64_T;
    offset_central_dir: ZPOS64_T;
    cur_file_info: unz_file_info64;
    cur_file_info_internal: file_in_zip64_read_info;
    pfile_in_zip_read: Pointer;
    encrypted: Integer;
  end;

  unzFile = Pointer;

function unzOpen(path: PChar): unzFile;
function unzOpen2(path: PChar; pzlib_filefunc_def: Pointer): unzFile;
function unzOpen2_64(path: Pointer; pzlib_filefunc_def: Pointer): unzFile;
function unzClose(file_: unzFile): Integer;
function unzGetGlobalInfo(file_: unzFile; var pglobal_info: unz_global_info): Integer;
function unzGetGlobalInfo64(file_: unzFile; var pglobal_info: unz_global_info64): Integer;
function unzGetGlobalComment(file_: unzFile; szComment: PChar; uSizeBuf: uLong): Integer;

function unzGoToFirstFile(file_: unzFile): Integer;
function unzGoToNextFile(file_: unzFile): Integer;
function unzLocateFile(file_: unzFile; szFileName: PChar; iCaseSensitivity: Integer): Integer;

function unzGetFilePos(file_: unzFile; var file_pos: unz_file_pos): Integer;
function unzGoToFilePos(file_: unzFile; const file_pos: unz_file_pos): Integer;

function unzGetCurrentFileInfo(file_: unzFile; var pfile_info: unz_file_info;
                               szFileName: PChar; fileNameBufferSize: uLong;
                               extraField: Pointer; extraFieldBufferSize: uLong;
                               szComment: PChar; commentBufferSize: uLong): Integer;

function unzGetCurrentFileInfo64(file_: unzFile; var pfile_info: unz_file_info64;
                                 szFileName: PChar; fileNameBufferSize: uLong;
                                 extraField: Pointer; extraFieldBufferSize: uLong;
                                 szComment: PChar; commentBufferSize: uLong): Integer;

function unzOpenCurrentFile(file_: unzFile): Integer;
function unzOpenCurrentFilePassword(file_: unzFile; password: PChar): Integer;
function unzOpenCurrentFile2(file_: unzFile; var method: Integer; var level: Integer; raw: Integer): Integer;
function unzOpenCurrentFile3(file_: unzFile; var method: Integer; var level: Integer; raw: Integer; password: PChar): Integer;

function unzReadCurrentFile(file_: unzFile; buf: Pointer; len: Cardinal): Integer;
function unztell(file_: unzFile): LongInt;
function unztell64(file_: unzFile): ZPOS64_T;
function unzeof(file_: unzFile): Integer;
function unzGetLocalExtrafield(file_: unzFile; buf: Pointer; len: Cardinal): Integer;
function unzCloseCurrentFile(file_: unzFile): Integer;

function unzGetFilePos64(file_: unzFile; var file_pos: ZPOS64_T): Integer;
function unzGoToFilePos64(file_: unzFile; const file_pos: ZPOS64_T): Integer;
function unzGetOffset64(file_: unzFile): ZPOS64_T;
function unzGetOffset(file_: unzFile): uLong;
function unzSetOffset64(file_: unzFile; pos: ZPOS64_T): Integer;
function unzSetOffset(file_: unzFile; pos: uLong): Integer;

implementation










function unzlocal_getByte(hFile: THandle; var pi: Integer): Integer;
var
  c: Byte;
  err: Integer;
begin
  if W32Read(hFile, @c, 1) then err := 1 else err := 0;
  if err = 1 then
  begin
    pi := Integer(c);
    Result := UNZ_OK;
  end
  else
  begin
    if GetLastError() <> 0 then
      Result := UNZ_ERRNO
    else
      Result := UNZ_EOF;
  end;
end;

function unzlocal_getShort(hFile: THandle; var pX: uLong): Integer;
var
  x: uLong;
  i: Integer;
  err: Integer;
begin
  err := unzlocal_getByte(hFile, i);
  x := uLong(i);
  
  if err = UNZ_OK then
    err := unzlocal_getByte(hFile, i);
  x := x or (uLong(i) shl 8);
  
  if err = UNZ_OK then
    pX := x
  else
    pX := 0;
    
  Result := err;
end;

function unzlocal_getLong(hFile: THandle; var pX: uLong): Integer;
var
  x: uLong;
  i: Integer;
  err: Integer;
begin
  err := unzlocal_getByte(hFile, i);
  x := uLong(i);
  
  if err = UNZ_OK then
    err := unzlocal_getByte(hFile, i);
  x := x or (uLong(i) shl 8);
  
  if err = UNZ_OK then
    err := unzlocal_getByte(hFile, i);
  x := x or (uLong(i) shl 16);
  
  if err = UNZ_OK then
    err := unzlocal_getByte(hFile, i);
  x := x or (uLong(i) shl 24);
  
  if err = UNZ_OK then
    pX := x
  else
    pX := 0;
    
  Result := err;
end;

function unzlocal_getLong64(hFile: THandle; var pX: ZPOS64_T): Integer;
var
  x: ZPOS64_T;
  i: Integer;
  err: Integer;
begin
  err := unzlocal_getByte(hFile, i);
  x := ZPOS64_T(i);
  
  if err = UNZ_OK then
    err := unzlocal_getByte(hFile, i);
  x := x or (ZPOS64_T(i) shl 8);
  
  if err = UNZ_OK then
    err := unzlocal_getByte(hFile, i);
  x := x or (ZPOS64_T(i) shl 16);
  
  if err = UNZ_OK then
    err := unzlocal_getByte(hFile, i);
  x := x or (ZPOS64_T(i) shl 24);
  
  if err = UNZ_OK then
    err := unzlocal_getByte(hFile, i);
  x := x or (ZPOS64_T(i) shl 32);
  
  if err = UNZ_OK then
    err := unzlocal_getByte(hFile, i);
  x := x or (ZPOS64_T(i) shl 40);
  
  if err = UNZ_OK then
    err := unzlocal_getByte(hFile, i);
  x := x or (ZPOS64_T(i) shl 48);
  
  if err = UNZ_OK then
    err := unzlocal_getByte(hFile, i);
  x := x or (ZPOS64_T(i) shl 56);
  
  if err = UNZ_OK then
    pX := x
  else
    pX := 0;
    
  Result := err;
end;

function unzlocal_DosDateToTmuDate(ulDosDate: uLong; var ptm: tm_zip): Integer;
var
  uDate: uLong;
begin
  uDate := ulDosDate shr 16;
  
  ptm.tm_mday := uDate and $1f;
  ptm.tm_mon := ((uDate and $1E0) div $20) - 1;
  ptm.tm_year := ((uDate and $0FE00) div $0200) + 1980;
  
  ptm.tm_hour := (ulDosDate and $F800) div $800;
  ptm.tm_min := (ulDosDate and $7E0) div $20;
  ptm.tm_sec := (ulDosDate and $1f) * 2;
  
  Result := UNZ_OK;
end;

function unzlocal_SearchCentralDir(hFile: THandle): ZPOS64_T;
var
  buf: array[0..UNZ_BUFSIZE + 3] of Byte;
  uSizeFile: ZPOS64_T;
  uBackRead: ZPOS64_T;
  uMaxBack: ZPOS64_T;
  uPosFound: ZPOS64_T;
  uReadSize, uReadPos: uLong;
  i: Integer;
begin
  uMaxBack := $ffff;
  uPosFound := 0;
  
  if not W32Seek(hFile, 0, FILE_END) then
  begin
    Result := 0;
    Exit;
  end;
  
  uSizeFile := W32Tell(hFile);
  
  if uMaxBack > uSizeFile then
    uMaxBack := uSizeFile;
    
  uBackRead := 4;
  while (uBackRead < uMaxBack) do
  begin
    if uBackRead + UNZ_BUFSIZE > uMaxBack then
      uBackRead := uMaxBack
    else
      Inc(uBackRead, UNZ_BUFSIZE);
      
    uReadPos := uSizeFile - uBackRead;
    
    if UNZ_BUFSIZE < (uSizeFile - uReadPos) then
      uReadSize := UNZ_BUFSIZE
    else
      uReadSize := uSizeFile - uReadPos;
      
    if not W32Seek(hFile, uReadPos, ZLIB_FILEFUNC_SEEK_SET) then
      Break;
      
    if W32ReadCount(hFile, @buf[0], uReadSize) <> uReadSize then
      Break;
      
    for i := Integer(uReadSize) - 3 downto 0 do
    begin
      if (buf[i] = $50) and (buf[i+1] = $4b) and (buf[i+2] = $05) and (buf[i+3] = $06) then
      begin
        uPosFound := uReadPos + uLong(i);
        Break;
      end;
    end;
    
    if uPosFound <> 0 then
      Break;
  end;
  
  Result := uPosFound;
end;

function unzlocal_SearchCentralDir64(hFile: THandle): ZPOS64_T;
var
  relativeOffset: ZPOS64_T;
  uL: uLong;
  uL64: ZPOS64_T;
begin
  relativeOffset := unzlocal_SearchCentralDir(hFile);
  
  if relativeOffset = 0 then
  begin
    Result := 0;
    Exit;
  end;
  
  if not W32Seek(hFile, relativeOffset, ZLIB_FILEFUNC_SEEK_SET) then
  begin
    Result := 0;
    Exit;
  end;
  
  if unzlocal_getLong(hFile, uL) <> UNZ_OK then
  begin
    Result := 0;
    Exit;
  end;
  
  if uL <> $06054b50 then
  begin
    Result := 0;
    Exit;
  end;
  
  if unzlocal_getShort(hFile, uL) <> UNZ_OK then
  begin
    Result := 0;
    Exit;
  end;
    
  if unzlocal_getShort(hFile, uL) <> UNZ_OK then
  begin
    Result := 0;
    Exit;
  end;
    
  if unzlocal_getShort(hFile, uL) <> UNZ_OK then
  begin
    Result := 0;
    Exit;
  end;
    
  if unzlocal_getShort(hFile, uL) <> UNZ_OK then
  begin
    Result := 0;
    Exit;
  end;
    
  if unzlocal_getLong(hFile, uL) <> UNZ_OK then
  begin
    Result := 0;
    Exit;
  end;
    
  if unzlocal_getLong(hFile, uL) <> UNZ_OK then
  begin
    Result := 0;
    Exit;
  end;
  
  if relativeOffset < 20 then
  begin
    Result := 0;
    Exit;
  end;
  
  if not W32Seek(hFile, relativeOffset - 20, ZLIB_FILEFUNC_SEEK_SET) then
  begin
    Result := 0;
    Exit;
  end;
  
  if unzlocal_getLong(hFile, uL) <> UNZ_OK then
  begin
    Result := 0;
    Exit;
  end;
  
  if uL <> $07064b50 then
  begin
    Result := 0;
    Exit;
  end;
  
  if unzlocal_getLong(hFile, uL) <> UNZ_OK then
  begin
    Result := 0;
    Exit;
  end;
  
  if unzlocal_getLong64(hFile, uL64) <> UNZ_OK then
  begin
    Result := 0;
    Exit;
  end;
  
  Result := uL64;
end;

function unzlocal_GetCurrentFileInfoInternal(file_: unzFile; var pfile_info: unz_file_info64;
                                              var pfile_info_internal: file_in_zip64_read_info;
                                              szFileName: PChar; fileNameBufferSize: uLong;
                                              extraField: Pointer; extraFieldBufferSize: uLong;
                                              szComment: PChar; commentBufferSize: uLong): Integer;
var
  s: ^unz64_internal;
  file_info: unz_file_info64;
  file_info_internal: file_in_zip64_read_info;
  err: Integer;
  uMagic: uLong;
  lSeek: LongInt;
  uL: uLong;
begin
  err := UNZ_OK;
  
  if file_ = nil then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  s := file_;
  
  if not W32Seek(s^.hFile, s^.pos_in_central_dir + s^.byte_before_the_zipfile, ZLIB_FILEFUNC_SEEK_SET) then
    err := UNZ_ERRNO;
    
  if err = UNZ_OK then
  begin
    if unzlocal_getLong(s^.hFile, uMagic) <> UNZ_OK then
      err := UNZ_ERRNO
    else if uMagic <> $02014b50 then
      err := UNZ_BADZIPFILE;
  end;
  
  if (err = UNZ_OK) and (unzlocal_getShort(s^.hFile, file_info.version) <> UNZ_OK) then
    err := UNZ_ERRNO;
    
  if (err = UNZ_OK) and (unzlocal_getShort(s^.hFile, file_info.version_needed) <> UNZ_OK) then
    err := UNZ_ERRNO;
    
  if (err = UNZ_OK) and (unzlocal_getShort(s^.hFile, file_info.flag) <> UNZ_OK) then
    err := UNZ_ERRNO;
    
  if (err = UNZ_OK) and (unzlocal_getShort(s^.hFile, file_info.compression_method) <> UNZ_OK) then
    err := UNZ_ERRNO;
    
  if (err = UNZ_OK) and (unzlocal_getLong(s^.hFile, file_info.dosDate) <> UNZ_OK) then
    err := UNZ_ERRNO;
    
  unzlocal_DosDateToTmuDate(file_info.dosDate, file_info.tm_unz);
  
  if (err = UNZ_OK) and (unzlocal_getLong(s^.hFile, file_info.crc) <> UNZ_OK) then
    err := UNZ_ERRNO;
    
  if (err = UNZ_OK) and (unzlocal_getLong(s^.hFile, uL) <> UNZ_OK) then
    err := UNZ_ERRNO;
  file_info.compressed_size := uL;
  
  if (err = UNZ_OK) and (unzlocal_getLong(s^.hFile, uL) <> UNZ_OK) then
    err := UNZ_ERRNO;
  file_info.uncompressed_size := uL;
  
  if (err = UNZ_OK) and (unzlocal_getShort(s^.hFile, file_info.size_filename) <> UNZ_OK) then
    err := UNZ_ERRNO;
    
  if (err = UNZ_OK) and (unzlocal_getShort(s^.hFile, file_info.size_file_extra) <> UNZ_OK) then
    err := UNZ_ERRNO;
    
  if (err = UNZ_OK) and (unzlocal_getShort(s^.hFile, file_info.size_file_comment) <> UNZ_OK) then
    err := UNZ_ERRNO;
    
  if (err = UNZ_OK) and (unzlocal_getShort(s^.hFile, file_info.disk_num_start) <> UNZ_OK) then
    err := UNZ_ERRNO;
    
  if (err = UNZ_OK) and (unzlocal_getShort(s^.hFile, file_info.internal_fa) <> UNZ_OK) then
    err := UNZ_ERRNO;
    
  if (err = UNZ_OK) and (unzlocal_getLong(s^.hFile, file_info.external_fa) <> UNZ_OK) then
    err := UNZ_ERRNO;
    
  if (err = UNZ_OK) and (unzlocal_getLong(s^.hFile, uL) <> UNZ_OK) then
    err := UNZ_ERRNO;
  file_info_internal.offset_local_extrafield := uL;
  
  lSeek := 0;
  if (err = UNZ_OK) and (file_info.size_filename > 0) then
  begin
    if (szFileName <> nil) and (fileNameBufferSize > 0) then
    begin
      if file_info.size_filename < fileNameBufferSize then
      begin
        szFileName[file_info.size_filename] := #0;
        uL := file_info.size_filename;
      end
      else
        uL := fileNameBufferSize;
        
      if W32ReadCount(s^.hFile, szFileName, uL) <> uL then
        err := UNZ_ERRNO;
      lSeek := lSeek + Integer(file_info.size_filename) - Integer(uL);
    end
    else
      lSeek := lSeek + file_info.size_filename;
  end;
  
  if (err = UNZ_OK) and (file_info.size_file_extra > 0) then
  begin
    if (extraField <> nil) and (extraFieldBufferSize > 0) then
    begin
      if file_info.size_file_extra < extraFieldBufferSize then
        uL := file_info.size_file_extra
      else
        uL := extraFieldBufferSize;
        
      if W32ReadCount(s^.hFile, extraField, uL) <> uL then
        err := UNZ_ERRNO;
      lSeek := lSeek + Integer(file_info.size_file_extra) - Integer(uL);
    end
    else
      lSeek := lSeek + file_info.size_file_extra;
  end;
  
  if (err = UNZ_OK) and (file_info.size_file_comment > 0) then
  begin
    if (szComment <> nil) and (commentBufferSize > 0) then
    begin
      if file_info.size_file_comment < commentBufferSize then
      begin
        szComment[file_info.size_file_comment] := #0;
        uL := file_info.size_file_comment;
      end
      else
        uL := commentBufferSize;
        
      if W32ReadCount(s^.hFile, szComment, uL) <> uL then
        err := UNZ_ERRNO;
      lSeek := lSeek + Integer(file_info.size_file_comment) - Integer(uL);
    end
    else
      lSeek := lSeek + file_info.size_file_comment;
  end;
  
  if (err = UNZ_OK) and (lSeek <> 0) then
  begin
    if W32Seek(s^.hFile, lSeek, ZLIB_FILEFUNC_SEEK_CUR) then
      lSeek := 0
    else
      err := UNZ_ERRNO;
  end;
  
  pfile_info := file_info;
  pfile_info_internal := file_info_internal;
  
  Result := err;
end;

function unzOpen2_64(path: Pointer; pzlib_filefunc_def: Pointer): unzFile;
var
  us: unz64_internal;
  s: ^unz64_internal;
  central_pos: ZPOS64_T;
  uL: uLong;
  uL64: ZPOS64_T;
  number_disk: uLong;
  number_disk_with_CD: uLong;
  number_entry_CD: ZPOS64_T;
  err: Integer;
begin
  err := UNZ_OK;
  
  // Always use Win32 IO
    
  us.hFile := CreateFileA(PAnsiChar(path), GENERIC_READ, FILE_SHARE_READ, nil, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, 0);
  
  if (us.hFile = 0) or (us.hFile = INVALID_HANDLE_VALUE) then
  begin
    Result := nil;
    Exit;
  end;
  
  central_pos := unzlocal_SearchCentralDir64(us.hFile);
  
  if central_pos <> 0 then
  begin
    if not W32Seek(us.hFile, central_pos, ZLIB_FILEFUNC_SEEK_SET) then
      err := UNZ_ERRNO;
      
    if (err = UNZ_OK) and (unzlocal_getLong(us.hFile, uL) <> UNZ_OK) then
      err := UNZ_ERRNO;
      
    if (err = UNZ_OK) and (uL <> $06064b50) then
      err := UNZ_BADZIPFILE;
      
    if (err = UNZ_OK) and (unzlocal_getLong64(us.hFile, uL64) <> UNZ_OK) then
      err := UNZ_ERRNO;
      
    if (err = UNZ_OK) and (unzlocal_getShort(us.hFile, uL) <> UNZ_OK) then
      err := UNZ_ERRNO;
      
    if (err = UNZ_OK) and (unzlocal_getShort(us.hFile, uL) <> UNZ_OK) then
      err := UNZ_ERRNO;
      
    if (err = UNZ_OK) and (unzlocal_getLong(us.hFile, number_disk) <> UNZ_OK) then
      err := UNZ_ERRNO;
      
    if (err = UNZ_OK) and (unzlocal_getLong(us.hFile, number_disk_with_CD) <> UNZ_OK) then
      err := UNZ_ERRNO;
      
    if (err = UNZ_OK) and (unzlocal_getLong64(us.hFile, us.global_info.number_entry) <> UNZ_OK) then
      err := UNZ_ERRNO;
      
    if (err = UNZ_OK) and (unzlocal_getLong64(us.hFile, number_entry_CD) <> UNZ_OK) then
      err := UNZ_ERRNO;
      
    if (err = UNZ_OK) and ((number_entry_CD <> us.global_info.number_entry) or (number_disk_with_CD <> 0) or (number_disk <> 0)) then
      err := UNZ_BADZIPFILE;
      
    if (err = UNZ_OK) and (unzlocal_getLong64(us.hFile, us.size_central_dir) <> UNZ_OK) then
      err := UNZ_ERRNO;
      
    if (err = UNZ_OK) and (unzlocal_getLong64(us.hFile, us.offset_central_dir) <> UNZ_OK) then
      err := UNZ_ERRNO;
      
    us.global_info.size_comment := 0;
  end
  else
  begin
    central_pos := unzlocal_SearchCentralDir(us.hFile);
    
    if central_pos = 0 then
      err := UNZ_ERRNO;
      
    if not W32Seek(us.hFile, central_pos, ZLIB_FILEFUNC_SEEK_SET) then
      err := UNZ_ERRNO;
      
    if (err = UNZ_OK) and (unzlocal_getLong(us.hFile, uL) <> UNZ_OK) then
      err := UNZ_ERRNO;
      
    if (err = UNZ_OK) and (unzlocal_getShort(us.hFile, number_disk) <> UNZ_OK) then
      err := UNZ_ERRNO;
      
    if (err = UNZ_OK) and (unzlocal_getShort(us.hFile, number_disk_with_CD) <> UNZ_OK) then
      err := UNZ_ERRNO;
      
    if (err = UNZ_OK) and (unzlocal_getShort(us.hFile, uL) <> UNZ_OK) then
      err := UNZ_ERRNO;
    us.global_info.number_entry := uL;
    
    if (err = UNZ_OK) and (unzlocal_getShort(us.hFile, uL) <> UNZ_OK) then
      err := UNZ_ERRNO;
    number_entry_CD := uL;
    
    if (err = UNZ_OK) and ((number_entry_CD <> us.global_info.number_entry) or (number_disk_with_CD <> 0) or (number_disk <> 0)) then
      err := UNZ_BADZIPFILE;
      
    if (err = UNZ_OK) and (unzlocal_getLong(us.hFile, uL) <> UNZ_OK) then
      err := UNZ_ERRNO;
    us.size_central_dir := uL;
    
    if (err = UNZ_OK) and (unzlocal_getLong(us.hFile, uL) <> UNZ_OK) then
      err := UNZ_ERRNO;
    us.offset_central_dir := uL;
    
    if (err = UNZ_OK) and (unzlocal_getShort(us.hFile, us.global_info.size_comment) <> UNZ_OK) then
      err := UNZ_ERRNO;
  end;
  
  if (err = UNZ_OK) and (central_pos < us.offset_central_dir + us.size_central_dir) then
    err := UNZ_BADZIPFILE;
    
  if err <> UNZ_OK then
  begin
    CloseHandle(us.hFile);
    Result := nil;
    Exit;
  end;
  
  us.byte_before_the_zipfile := central_pos - (us.offset_central_dir + us.size_central_dir);
  us.central_pos := central_pos;
  us.pfile_in_zip_read := nil;
  us.encrypted := 0;
  
  s := GetMem(SizeOf(unz64_internal));
  s^ := us;
  
  unzGoToFirstFile(unzFile(s));
  
  Result := unzFile(s);
end;

function unzOpen2(path: PChar; pzlib_filefunc_def: Pointer): unzFile;
begin
  Result := unzOpen2_64(path, nil);  // pzlib_filefunc_def ignored - Win32 IO always used
end;

function unzOpen(path: PChar): unzFile;
begin
  Result := unzOpen2_64(path, nil);
end;

function unzClose(file_: unzFile): Integer;
var
  s: ^unz64_internal;
begin
  if file_ = nil then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  s := file_;
  
  if s^.pfile_in_zip_read <> nil then
    unzCloseCurrentFile(file_);
    
  CloseHandle(s^.hFile);
  
  FreeMem(s);
  
  Result := UNZ_OK;
end;

function unzGetGlobalInfo64(file_: unzFile; var pglobal_info: unz_global_info64): Integer;
var
  s: ^unz64_internal;
begin
  if file_ = nil then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  s := file_;
  pglobal_info := s^.global_info;
  
  Result := UNZ_OK;
end;

function unzGetGlobalInfo(file_: unzFile; var pglobal_info: unz_global_info): Integer;
var
  pglobal_info64: unz_global_info64;
  err: Integer;
begin
  err := unzGetGlobalInfo64(file_, pglobal_info64);
  
  if err = UNZ_OK then
  begin
    pglobal_info.number_entry := uLong(pglobal_info64.number_entry);
    pglobal_info.size_comment := pglobal_info64.size_comment;
  end;
  
  Result := err;
end;

function unzGetGlobalComment(file_: unzFile; szComment: PChar; uSizeBuf: uLong): Integer;
var
  s: ^unz64_internal;
  uReadThis: uLong;
begin
  if file_ = nil then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  s := file_;
  
  uReadThis := uSizeBuf;
  if uReadThis > s^.global_info.size_comment then
    uReadThis := s^.global_info.size_comment;
    
  if not W32Seek(s^.hFile, s^.central_pos + 22, ZLIB_FILEFUNC_SEEK_SET) then
  begin
    Result := UNZ_ERRNO;
    Exit;
  end;
  
  if uReadThis > 0 then
  begin
    szComment[uReadThis] := #0;
    if W32ReadCount(s^.hFile, szComment, uReadThis) <> uReadThis then
    begin
      Result := UNZ_ERRNO;
      Exit;
    end;
  end;
  
  Result := Integer(uReadThis);
end;

function unzGoToFirstFile(file_: unzFile): Integer;
var
  s: ^unz64_internal;
  err: Integer;
begin
  if file_ = nil then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  s := file_;
  s^.pos_in_central_dir := s^.offset_central_dir;
  s^.num_file := 0;
  
  err := unzlocal_GetCurrentFileInfoInternal(file_, s^.cur_file_info, s^.cur_file_info_internal, nil, 0, nil, 0, nil, 0);
  
  s^.current_file_ok := LongWord(err = UNZ_OK);
  
  Result := err;
end;

function unzGoToNextFile(file_: unzFile): Integer;
var
  s: ^unz64_internal;
  err: Integer;
begin
  if file_ = nil then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  s := file_;
  
  if s^.current_file_ok = 0 then
  begin
    Result := UNZ_END_OF_LIST_OF_FILE;
    Exit;
  end;
  
  if s^.num_file + 1 = s^.global_info.number_entry then
  begin
    Result := UNZ_END_OF_LIST_OF_FILE;
    Exit;
  end;
  
  s^.pos_in_central_dir := s^.pos_in_central_dir + SIZECENTRALDIRITEM + s^.cur_file_info.size_filename + s^.cur_file_info.size_file_extra + s^.cur_file_info.size_file_comment;
  Inc(s^.num_file);
  
  err := unzlocal_GetCurrentFileInfoInternal(file_, s^.cur_file_info, s^.cur_file_info_internal, nil, 0, nil, 0, nil, 0);
  
  s^.current_file_ok := LongWord(err = UNZ_OK);
  
  Result := err;
end;

function unzLocateFile(file_: unzFile; szFileName: PChar; iCaseSensitivity: Integer): Integer;
var
  s: ^unz64_internal;
  err: Integer;
  num_fileSaved: ZPOS64_T;
  pos_in_central_dirSaved: ZPOS64_T;
  szCurrentFileName: array[0..UNZ_MAXFILENAMEINZIP] of Char;
begin
  if file_ = nil then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  if strlen(szFileName) >= UNZ_MAXFILENAMEINZIP then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  s := file_;
  
  if s^.current_file_ok = 0 then
  begin
    Result := UNZ_END_OF_LIST_OF_FILE;
    Exit;
  end;
  
  num_fileSaved := s^.num_file;
  pos_in_central_dirSaved := s^.pos_in_central_dir;
  
  err := unzGoToFirstFile(file_);
  
  while err = UNZ_OK do
  begin
    unzGetCurrentFileInfo64(file_, s^.cur_file_info, @szCurrentFileName[0], SizeOf(szCurrentFileName) - 1, nil, 0, nil, 0);
    
    if iCaseSensitivity = 0 then
    begin
      if StrIComp(szCurrentFileName, szFileName) = 0 then
      begin
        Result := UNZ_OK;
        Exit;
      end;
    end
    else
    begin
      if StrComp(szCurrentFileName, szFileName) = 0 then
      begin
        Result := UNZ_OK;
        Exit;
      end;
    end;
    
    err := unzGoToNextFile(file_);
  end;
  
  s^.num_file := num_fileSaved;
  s^.pos_in_central_dir := pos_in_central_dirSaved;
  
  Result := err;
end;

function unzGetFilePos(file_: unzFile; var file_pos: unz_file_pos): Integer;
var
  s: ^unz64_internal;
begin
  if file_ = nil then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  s := file_;
  
  file_pos.pos_in_zip_directory := s^.pos_in_central_dir;
  file_pos.num_of_file := s^.num_file;
  
  Result := UNZ_OK;
end;

function unzGoToFilePos(file_: unzFile; const file_pos: unz_file_pos): Integer;
var
  s: ^unz64_internal;
  err: Integer;
begin
  if file_ = nil then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  s := file_;
  
  s^.pos_in_central_dir := file_pos.pos_in_zip_directory;
  s^.num_file := file_pos.num_of_file;
  
  err := unzlocal_GetCurrentFileInfoInternal(file_, s^.cur_file_info, s^.cur_file_info_internal, nil, 0, nil, 0, nil, 0);
  
  s^.current_file_ok := LongWord(err = UNZ_OK);
  
  Result := err;
end;

function unzGetFilePos64(file_: unzFile; var file_pos: ZPOS64_T): Integer;
var
  s: ^unz64_internal;
begin
  if file_ = nil then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  s := file_;
  file_pos := s^.pos_in_central_dir;
  
  Result := UNZ_OK;
end;

function unzGoToFilePos64(file_: unzFile; const file_pos: ZPOS64_T): Integer;
var
  s: ^unz64_internal;
  err: Integer;
begin
  if file_ = nil then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  s := file_;
  s^.pos_in_central_dir := file_pos;
  s^.num_file := 0;
  
  err := unzlocal_GetCurrentFileInfoInternal(file_, s^.cur_file_info, s^.cur_file_info_internal, nil, 0, nil, 0, nil, 0);
  
  s^.current_file_ok := LongWord(err = UNZ_OK);
  
  Result := err;
end;

function unzGetCurrentFileInfo64(file_: unzFile; var pfile_info: unz_file_info64;
                                 szFileName: PChar; fileNameBufferSize: uLong;
                                 extraField: Pointer; extraFieldBufferSize: uLong;
                                 szComment: PChar; commentBufferSize: uLong): Integer;
var
  s: ^unz64_internal;
  file_info_internal: file_in_zip64_read_info;
begin
  if file_ = nil then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  s := file_;
  
  Result := unzlocal_GetCurrentFileInfoInternal(file_, pfile_info, file_info_internal,
                                                 szFileName, fileNameBufferSize,
                                                 extraField, extraFieldBufferSize,
                                                 szComment, commentBufferSize);
end;

function unzGetCurrentFileInfo(file_: unzFile; var pfile_info: unz_file_info;
                               szFileName: PChar; fileNameBufferSize: uLong;
                               extraField: Pointer; extraFieldBufferSize: uLong;
                               szComment: PChar; commentBufferSize: uLong): Integer;
var
  file_info64: unz_file_info64;
  err: Integer;
begin
  err := unzGetCurrentFileInfo64(file_, file_info64, szFileName, fileNameBufferSize,
                                 extraField, extraFieldBufferSize, szComment, commentBufferSize);
  
  if err = UNZ_OK then
  begin
    pfile_info.version := file_info64.version;
    pfile_info.version_needed := file_info64.version_needed;
    pfile_info.flag := file_info64.flag;
    pfile_info.compression_method := file_info64.compression_method;
    pfile_info.dosDate := file_info64.dosDate;
    pfile_info.crc := file_info64.crc;
    pfile_info.size_filename := file_info64.size_filename;
    pfile_info.size_file_extra := file_info64.size_file_extra;
    pfile_info.size_file_comment := file_info64.size_file_comment;
    pfile_info.disk_num_start := file_info64.disk_num_start;
    pfile_info.internal_fa := file_info64.internal_fa;
    pfile_info.external_fa := file_info64.external_fa;
    pfile_info.tm_unz := file_info64.tm_unz;
    
    pfile_info.compressed_size := uLong(file_info64.compressed_size);
    pfile_info.uncompressed_size := uLong(file_info64.uncompressed_size);
  end;
  
  Result := err;
end;

function unzOpenCurrentFile3(file_: unzFile; var method: Integer; var level: Integer; raw: Integer; password: PChar): Integer;
var
  s: ^unz64_internal;
  pfile_in_zip_read_info: ^file_in_zip64_read_info;
  iSizeVar: uInt;
  offset_local_extrafield: ZPOS64_T;
  size_local_extrafield: uInt;
  err: Integer;
  uMagic: uLong;
  uL: uLong;
  uL64: ZPOS64_T;
  uData: uLong;
  i: Integer;
begin
  err := UNZ_OK;
  
  if file_ = nil then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  s := file_;
  
  if s^.current_file_ok = 0 then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  if s^.pfile_in_zip_read <> nil then
    unzCloseCurrentFile(file_);
    
  if not W32Seek(s^.hFile,
           s^.cur_file_info_internal.offset_local_extrafield + s^.byte_before_the_zipfile,
           ZLIB_FILEFUNC_SEEK_SET) then
  begin
    Result := UNZ_ERRNO;
    Exit;
  end;
  
  if err = UNZ_OK then
  begin
    if unzlocal_getLong(s^.hFile, uMagic) <> UNZ_OK then
      err := UNZ_ERRNO
    else if uMagic <> $04034b50 then
      err := UNZ_BADZIPFILE;
  end;
  
  New(pfile_in_zip_read_info);
  FillChar(pfile_in_zip_read_info^, SizeOf(file_in_zip64_read_info), 0);
  FillChar(pfile_in_zip_read_info^, SizeOf(file_in_zip64_read_info), 0);
  
  pfile_in_zip_read_info^.hFile := s^.hFile;
  // pos_in_zipfile set after reading local header (see below)
  
  if (err = UNZ_OK) and (unzlocal_getShort(s^.hFile, uL) <> UNZ_OK) then
    err := UNZ_ERRNO;
    
  if (err = UNZ_OK) and (unzlocal_getShort(s^.hFile, uL) <> UNZ_OK) then
    err := UNZ_ERRNO;
    
  if (err = UNZ_OK) and (unzlocal_getShort(s^.hFile, uL) <> UNZ_OK) then
    err := UNZ_ERRNO;
  pfile_in_zip_read_info^.compression_method := uL;
  
  if (err = UNZ_OK) and (unzlocal_getLong(s^.hFile, uL) <> UNZ_OK) then
    err := UNZ_ERRNO;
    
  if (err = UNZ_OK) and (unzlocal_getLong(s^.hFile, uL) <> UNZ_OK) then
    err := UNZ_ERRNO;
  pfile_in_zip_read_info^.crc32_wait := uL;
  
  if (err = UNZ_OK) and (unzlocal_getLong(s^.hFile, uL) <> UNZ_OK) then
    err := UNZ_ERRNO;
  pfile_in_zip_read_info^.rest_read_compressed := uL;
  
  if (err = UNZ_OK) and (unzlocal_getLong(s^.hFile, uL) <> UNZ_OK) then
    err := UNZ_ERRNO;
  pfile_in_zip_read_info^.rest_read_uncompressed := uL;
  
  if (err = UNZ_OK) and (unzlocal_getShort(s^.hFile, uL) <> UNZ_OK) then
    err := UNZ_ERRNO;
  iSizeVar := uL;
  
  if (err = UNZ_OK) and (unzlocal_getShort(s^.hFile, uL) <> UNZ_OK) then
    err := UNZ_ERRNO;
  offset_local_extrafield := W32Tell(s^.hFile) + iSizeVar;
  size_local_extrafield := uL;
  
  pfile_in_zip_read_info^.offset_local_extrafield := offset_local_extrafield;
  pfile_in_zip_read_info^.size_local_extrafield := size_local_extrafield;
  pfile_in_zip_read_info^.pos_local_extrafield := 0;
  // Compressed data starts after local header + filename + extra field
  pfile_in_zip_read_info^.pos_in_zipfile := offset_local_extrafield + size_local_extrafield;
  pfile_in_zip_read_info^.raw := raw;
  
  if pfile_in_zip_read_info^.rest_read_compressed = $ffffffff then
    pfile_in_zip_read_info^.rest_read_compressed := s^.cur_file_info.compressed_size;
    
  if pfile_in_zip_read_info^.rest_read_uncompressed = $ffffffff then
    pfile_in_zip_read_info^.rest_read_uncompressed := s^.cur_file_info.uncompressed_size;
    
  // бит 3: размерите и сумата ги няма в локалния хедър, вземат се от списъка
  if (s^.cur_file_info.flag and 8) <> 0 then
  begin
    pfile_in_zip_read_info^.crc32_wait := s^.cur_file_info.crc;
    pfile_in_zip_read_info^.rest_read_compressed := s^.cur_file_info.compressed_size;
    pfile_in_zip_read_info^.rest_read_uncompressed := s^.cur_file_info.uncompressed_size;
  end;

  if (s^.cur_file_info.flag and 1) <> 0 then pfile_in_zip_read_info^.encrypted := 1
  else pfile_in_zip_read_info^.encrypted := 0;
  if (err <> UNZ_OK) or ((pfile_in_zip_read_info^.encrypted <> 0) and (password = nil)) then
  begin
    Dispose(pfile_in_zip_read_info);
    if err = UNZ_OK then err := UNZ_PARAMERROR;
    Result := err;
    Exit;
  end;
  
  if (password <> nil) and (pfile_in_zip_read_info^.encrypted <> 0) then
  begin
    init_keys(password, pfile_in_zip_read_info^.keys);
    
    if not W32Seek(s^.hFile,
             pfile_in_zip_read_info^.pos_in_zipfile + pfile_in_zip_read_info^.byte_before_the_zipfile,
             ZLIB_FILEFUNC_SEEK_SET) then
    begin
      Dispose(pfile_in_zip_read_info);
      Result := UNZ_INTERNALERROR;
      Exit;
    end;
    
    if W32ReadCount(s^.hFile, @pfile_in_zip_read_info^.read_buffer[0], 12) <> 12 then
    begin
      Dispose(pfile_in_zip_read_info);
      Result := UNZ_INTERNALERROR;
      Exit;
    end;
    
    // 12-те байта също въртят ключовете; последният казва вярна ли е паролата
    for i := 0 to 11 do
      pfile_in_zip_read_info^.read_buffer[i] :=
        Byte(zdecode(pfile_in_zip_read_info^.keys, pfile_in_zip_read_info^.read_buffer[i]));
    if (s^.cur_file_info.flag and 8) <> 0 then uData := (s^.cur_file_info.dosDate shr 8) and $FF
    else uData := (s^.cur_file_info.crc shr 24) and $FF;
    if (pfile_in_zip_read_info^.read_buffer[11] <> uData) or
       (pfile_in_zip_read_info^.rest_read_compressed < 12) then
    begin
      Dispose(pfile_in_zip_read_info);
      Result := UNZ_PARAMERROR;
      Exit;
    end;
    Inc(pfile_in_zip_read_info^.pos_in_zipfile, 12);
    pfile_in_zip_read_info^.rest_read_compressed := pfile_in_zip_read_info^.rest_read_compressed - 12;
  end;
  
  pfile_in_zip_read_info^.stream_initialised := 0;
  
  method := Integer(pfile_in_zip_read_info^.compression_method);
  
  if (pfile_in_zip_read_info^.compression_method = Z_DEFLATED) and (raw = 0) then
  begin
    pfile_in_zip_read_info^.stream.zalloc := nil;
    pfile_in_zip_read_info^.stream.zfree := nil;
    pfile_in_zip_read_info^.stream.opaque := nil;
    pfile_in_zip_read_info^.stream.next_in := nil;
    pfile_in_zip_read_info^.stream.avail_in := 0;
    
    err := inflateInit2(@pfile_in_zip_read_info^.stream, -MAX_WBITS);
    
    if err = Z_OK then
      pfile_in_zip_read_info^.stream_initialised := 1;
  end;
  
  pfile_in_zip_read_info^.crc32 := 0;
  
  s^.pfile_in_zip_read := pfile_in_zip_read_info;
  
  Result := UNZ_OK;
end;

function unzOpenCurrentFile(file_: unzFile): Integer;
var
  method, level: Integer;
begin
  Result := unzOpenCurrentFile3(file_, method, level, 0, nil);
end;

function unzOpenCurrentFilePassword(file_: unzFile; password: PChar): Integer;
var
  method, level: Integer;
begin
  Result := unzOpenCurrentFile3(file_, method, level, 0, password);
end;

function unzOpenCurrentFile2(file_: unzFile; var method: Integer; var level: Integer; raw: Integer): Integer;
begin
  Result := unzOpenCurrentFile3(file_, method, level, raw, nil);
end;

function unzReadCurrentFile(file_: unzFile; buf: Pointer; len: Cardinal): Integer;
var
  s: ^unz64_internal;
  pfile_in_zip_read_info: ^file_in_zip64_read_info;
  iRead: Integer;
  err: Integer;
  uReadThis: uInt;
  uDoCopy, i: uInt;
begin
  err := UNZ_OK;
  iRead := 0;
  
  if file_ = nil then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  s := file_;
  pfile_in_zip_read_info := s^.pfile_in_zip_read;
  
  if pfile_in_zip_read_info = nil then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  // read_buffer is a static array, always valid when pfile_in_zip_read_info is allocated
  
  if len = 0 then
  begin
    Result := 0;
    Exit;
  end;
  
  pfile_in_zip_read_info^.stream.next_out := buf;
  pfile_in_zip_read_info^.stream.avail_out := len;
  
  if (pfile_in_zip_read_info^.compression_method = 0) or (pfile_in_zip_read_info^.raw <> 0) then
  begin
    if len > pfile_in_zip_read_info^.rest_read_uncompressed then
      pfile_in_zip_read_info^.stream.avail_out := uInt(pfile_in_zip_read_info^.rest_read_uncompressed);
      
    if pfile_in_zip_read_info^.stream.avail_out > 0 then
    begin
      if W32SeekB(pfile_in_zip_read_info^.hFile,
             pfile_in_zip_read_info^.pos_in_zipfile + pfile_in_zip_read_info^.byte_before_the_zipfile,
               ZLIB_FILEFUNC_SEEK_SET) <> 0 then
      begin
        Result := UNZ_ERRNO;
        Exit;
      end;
      
      if W32ReadCount(pfile_in_zip_read_info^.hFile,
               pfile_in_zip_read_info^.stream.next_out, pfile_in_zip_read_info^.stream.avail_out) <> pfile_in_zip_read_info^.stream.avail_out then
      begin
        Result := UNZ_ERRNO;
        Exit;
      end;
      
      if pfile_in_zip_read_info^.encrypted <> 0 then
      begin
        for i := 0 to pfile_in_zip_read_info^.stream.avail_out - 1 do
          PByte(pfile_in_zip_read_info^.stream.next_out)[i] :=
            zdecode(pfile_in_zip_read_info^.keys, PByte(pfile_in_zip_read_info^.stream.next_out)[i]);
      end;
      
      Inc(pfile_in_zip_read_info^.pos_in_zipfile, pfile_in_zip_read_info^.stream.avail_out);
      
      pfile_in_zip_read_info^.rest_read_uncompressed := pfile_in_zip_read_info^.rest_read_uncompressed - pfile_in_zip_read_info^.stream.avail_out;
      pfile_in_zip_read_info^.rest_read_compressed := pfile_in_zip_read_info^.rest_read_compressed - pfile_in_zip_read_info^.stream.avail_out;
      
      pfile_in_zip_read_info^.crc32 := crc32(pfile_in_zip_read_info^.crc32,
                                             pfile_in_zip_read_info^.stream.next_out,
                                             pfile_in_zip_read_info^.stream.avail_out);
      
      iRead := Integer(pfile_in_zip_read_info^.stream.avail_out);
    end;
  end
  else
  begin
    while pfile_in_zip_read_info^.stream.avail_out > 0 do
    begin
      if (pfile_in_zip_read_info^.stream.avail_in = 0) and (pfile_in_zip_read_info^.rest_read_compressed > 0) then
      begin
        uReadThis := UNZ_BUFSIZE;
        if pfile_in_zip_read_info^.rest_read_compressed < uReadThis then
          uReadThis := uInt(pfile_in_zip_read_info^.rest_read_compressed);
          
        if uReadThis = 0 then
        begin
          Result := UNZ_EOF;
          Exit;
        end;
        
        if W32SeekB(pfile_in_zip_read_info^.hFile,
                 pfile_in_zip_read_info^.pos_in_zipfile + pfile_in_zip_read_info^.byte_before_the_zipfile,
                 ZLIB_FILEFUNC_SEEK_SET) <> 0 then
        begin
          Result := UNZ_ERRNO;
          Exit;
        end;
        
        if W32ReadCount(pfile_in_zip_read_info^.hFile,
                 @pfile_in_zip_read_info^.read_buffer[0], uReadThis) <> uReadThis then
        begin
          Result := UNZ_ERRNO;
          Exit;
        end;
        
        if pfile_in_zip_read_info^.encrypted <> 0 then
        begin
          for i := 0 to uReadThis - 1 do
            pfile_in_zip_read_info^.read_buffer[i] :=
              zdecode(pfile_in_zip_read_info^.keys, pfile_in_zip_read_info^.read_buffer[i]);
        end;
        
        Inc(pfile_in_zip_read_info^.pos_in_zipfile, uReadThis);
        
        pfile_in_zip_read_info^.rest_read_compressed := pfile_in_zip_read_info^.rest_read_compressed - uReadThis;
        
        pfile_in_zip_read_info^.stream.next_in := @pfile_in_zip_read_info^.read_buffer[0];
        pfile_in_zip_read_info^.stream.avail_in := uReadThis;

      end;
      
      // No more input and no more compressed data = EOF
      if (pfile_in_zip_read_info^.stream.avail_in = 0) and (pfile_in_zip_read_info^.rest_read_compressed = 0) then
        Break;
      // Stream already finished (after Z_STREAM_END)
      if pfile_in_zip_read_info^.stream_initialised = 0 then
        Break;

      if (pfile_in_zip_read_info^.compression_method = Z_DEFLATED) and (pfile_in_zip_read_info^.raw = 0) then
      begin
        uDoCopy := pfile_in_zip_read_info^.stream.avail_out;
        
        err := inflate(@pfile_in_zip_read_info^.stream, Z_SYNC_FLUSH);
        
        iRead := iRead + Integer(uDoCopy - pfile_in_zip_read_info^.stream.avail_out);
        
        if err = Z_STREAM_END then
        begin
          inflateEnd(@pfile_in_zip_read_info^.stream);
          pfile_in_zip_read_info^.stream_initialised := 0;
          pfile_in_zip_read_info^.rest_read_compressed   := 0;
          pfile_in_zip_read_info^.rest_read_uncompressed := 0;
          Result := iRead;
          Exit;
        end;
        
        if err <> Z_OK then
          Break;
      end;
    end;
  end;
  
  if err = Z_OK then
    Result := iRead
  else
    Result := err;
end;

function unztell(file_: unzFile): LongInt;
begin
  Result := LongInt(unztell64(file_));
end;

function unztell64(file_: unzFile): ZPOS64_T;
var
  s: ^unz64_internal;
  pfile_in_zip_read_info: ^file_in_zip64_read_info;
begin
  if file_ = nil then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  s := file_;
  pfile_in_zip_read_info := s^.pfile_in_zip_read;
  
  if pfile_in_zip_read_info = nil then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  Result := pfile_in_zip_read_info^.stream.total_out;
end;

function unzeof(file_: unzFile): Integer;
var
  s: ^unz64_internal;
  pfile_in_zip_read_info: ^file_in_zip64_read_info;
begin
  if file_ = nil then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  s := file_;
  pfile_in_zip_read_info := s^.pfile_in_zip_read;
  
  if pfile_in_zip_read_info = nil then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  if pfile_in_zip_read_info^.rest_read_uncompressed = 0 then
    Result := 1
  else
    Result := 0;
end;

function unzGetLocalExtrafield(file_: unzFile; buf: Pointer; len: Cardinal): Integer;
var
  s: ^unz64_internal;
  pfile_in_zip_read_info: ^file_in_zip64_read_info;
  read_now: uInt;
  size_to_read: ZPOS64_T;
begin
  if file_ = nil then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  s := file_;
  pfile_in_zip_read_info := s^.pfile_in_zip_read;
  
  if pfile_in_zip_read_info = nil then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  size_to_read := pfile_in_zip_read_info^.size_local_extrafield - pfile_in_zip_read_info^.pos_local_extrafield;
  
  if buf = nil then
  begin
    Result := Integer(size_to_read);
    Exit;
  end;
  
  if len > size_to_read then
    read_now := uInt(size_to_read)
  else
    read_now := len;
    
  if read_now = 0 then
  begin
    Result := 0;
    Exit;
  end;
  
  if W32SeekB(pfile_in_zip_read_info^.hFile,
           pfile_in_zip_read_info^.offset_local_extrafield + pfile_in_zip_read_info^.pos_local_extrafield,
           ZLIB_FILEFUNC_SEEK_SET) <> 0 then
  begin
    Result := UNZ_ERRNO;
    Exit;
  end;
  
  if W32ReadCount(pfile_in_zip_read_info^.hFile, buf, read_now) <> read_now then
  begin
    Result := UNZ_ERRNO;
    Exit;
  end;
  
  Result := Integer(read_now);
end;

function unzCloseCurrentFile(file_: unzFile): Integer;
var
  s: ^unz64_internal;
  pfile_in_zip_read_info: ^file_in_zip64_read_info;
  err: Integer;
begin
  err := UNZ_OK;
  
  if file_ = nil then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  s := file_;
  pfile_in_zip_read_info := s^.pfile_in_zip_read;
  
  if pfile_in_zip_read_info = nil then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  if (pfile_in_zip_read_info^.rest_read_uncompressed = 0) and
     (pfile_in_zip_read_info^.crc32 <> pfile_in_zip_read_info^.crc32_wait) then
    err := UNZ_CRCERROR;
    
  if pfile_in_zip_read_info^.stream_initialised <> 0 then
    inflateEnd(@pfile_in_zip_read_info^.stream);
    
  pfile_in_zip_read_info^.stream_initialised := 0;
  
  Dispose(pfile_in_zip_read_info);
  s^.pfile_in_zip_read := nil;
  
  Result := err;
end;

function unzGetOffset64(file_: unzFile): ZPOS64_T;
var
  s: ^unz64_internal;
begin
  if file_ = nil then
  begin
    Result := 0;
    Exit;
  end;
  
  s := file_;
  
  if s^.pfile_in_zip_read = nil then
    Result := s^.pos_in_central_dir
  else
    Result := s^.pos_in_central_dir + s^.byte_before_the_zipfile;
end;

function unzGetOffset(file_: unzFile): uLong;
var
  offset64: ZPOS64_T;
begin
  offset64 := unzGetOffset64(file_);
  Result := uLong(offset64);
end;

function unzSetOffset64(file_: unzFile; pos: ZPOS64_T): Integer;
var
  s: ^unz64_internal;
begin
  if file_ = nil then
  begin
    Result := UNZ_PARAMERROR;
    Exit;
  end;
  
  s := file_;
  
  s^.pos_in_central_dir := pos;
  s^.num_file := 0;
  
  Result := unzlocal_GetCurrentFileInfoInternal(file_, s^.cur_file_info, s^.cur_file_info_internal, nil, 0, nil, 0, nil, 0);
end;

function unzSetOffset(file_: unzFile; pos: uLong): Integer;
begin
  Result := unzSetOffset64(file_, pos);
end;

end.

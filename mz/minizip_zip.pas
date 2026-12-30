unit minizip_zip;
{
  ZIP Archive Creation — based on minizip by Gilles Vollant.
  IO layer replaced with direct Win32 (iowin32_new unit).
  No portability callbacks, no zlib_filefunc_def.
}
{$mode objfpc}{$H+}{$J+}

interface

uses
  SysUtils, Windows, iowin32_new, zlib;

const
  ZIP_OK            =  0;
  ZIP_EOF           =  0;
  ZIP_ERRNO         = -1;
  ZIP_PARAMERROR    = -102;
  ZIP_BADZIPFILE    = -103;
  ZIP_INTERNALERROR = -104;

  APPEND_STATUS_CREATE      = 0;
  APPEND_STATUS_CREATEAFTER = 1;
  APPEND_STATUS_ADDINZIP    = 2;

  Z_BUFSIZE            = 16384;
  Z_MAXFILENAMEINZIP   = 256;
  SIZEDATA_INDATABLOCK = 4096;

  LOCALHEADERMAGIC:       LongWord = $04034b50;
  CENTRALHEADERMAGIC:     LongWord = $02014b50;
  ENDHEADERMAGIC:         LongWord = $06054b50;
  ZIP64ENDHEADERMAGIC:    LongWord = $06064b50;
  ZIP64ENDLOCHEADERMAGIC: LongWord = $07064b50;
  DATADESCRIPTORMAGIC:    LongWord = $08074b50;

  FLAG_LOCALHEADER_OFFSET  = $06;
  CRC_LOCALHEADER_OFFSET   = $0e;
  SIZECENTRALHEADER        = $2e;
  SIZEZIPLOCALHEADER       = $1e;
  SIZECENTRALDIRITEM       = $2e;

  ZIP64_EXTRA_FIELD_TAG: Word = $0001;
  ZIP64_VERSION_NEEDED: Word = 45;
  RAND_HEAD_LEN         = 12;
  VERSIONMADEBY         = $0314;

type
  ZPOS64_T = Int64;

  tm_zip_s = record
    tm_sec:  uInt;
    tm_min:  uInt;
    tm_hour: uInt;
    tm_mday: uInt;
    tm_mon:  uInt;
    tm_year: uInt;
  end;
  tm_zip = tm_zip_s;

  TZipFileInfo = record
    tmz_date:    tm_zip;
    dosDate:     uLong;
    internal_fa: uLong;
    external_fa: uLong;
  end;
  PZipFileInfo = ^TZipFileInfo;

  PLinkedListDataData = ^TLinkedListDataData;
  TLinkedListDataData = record
    next_datablock:       PLinkedListDataData;
    avail_in_this_block:  uLong;
    filled_in_this_block: uLong;
    unused:               uLong;
    data: array[0..SIZEDATA_INDATABLOCK-1] of Byte;
  end;

  PCentralFileHeader = ^TCentralFileHeader;
  TCentralFileHeader = record
    next:               PCentralFileHeader;
    version_madeby:     uLong;
    version_needed:     uLong;
    flag:               uLong;
    compression_method: uLong;
    dosDate:            uLong;
    crc32:              uLong;
    compressed_size:    ZPOS64_T;
    uncompressed_size:  ZPOS64_T;
    size_filename:      uLong;
    size_file_extra:    uLong;
    size_file_comment:  uLong;
    disk_num_start:     uLong;
    internal_fa:        uLong;
    external_fa:        uLong;
    offset_local_header: ZPOS64_T;
    filename:           PChar;
    extrafield:         PChar;
    comment:            PChar;
  end;

  curfile64_info = record
    stream:                    z_stream;
    stream_initialised:        Integer;
    pos_in_buffered_data:      uInt;
    pos_local_header:          ZPOS64_T;
    size_local_header:         uInt;
    size_local_header_extrafield: uInt;
    central_header:            TCentralFileHeader;
    size_centralheader:        uLong;
    size_centralExtra:         uLong;
    size_centralExtraFree:     uLong;
    size_comment:              uLong;
    flag:                      uLong;
    method:                    Integer;
    raw:                       Integer;
    buffered_data:             array[0..Z_BUFSIZE-1] of Byte;
    dosDate:                   uLong;
    crc32:                     uLong;
    encrypt:                   Integer;
    zip64:                     Integer;
    pos_zip64extrainfo:        ZPOS64_T;
    totalCompressedData:       ZPOS64_T;
    totalUncompressedData:     ZPOS64_T;
    keys:                      array[0..2] of uLong;
  end;

  PZipInternal = ^TZipInternal;
  TZipInternal = record
    hFile:                           THandle;
    in_opened_file_inzip:            Integer;
    ci:                              curfile64_info;
    begin_pos:                       ZPOS64_T;
    add_position_when_writing_offset: ZPOS64_T;
    number_entry:                    ZPOS64_T;
    central_dir:                     PCentralFileHeader;
    first_block:                     PLinkedListDataData;
    central_dir_pos:                 ZPOS64_T;
    size_centralheader:              ZPOS64_T;
    globalcomment:                   PChar;
  end;

  zipFile = Pointer;

function zipOpen(pathname: PAnsiChar; append: Integer): zipFile;
function zipOpen2_64(pathname: Pointer; append: Integer; globalcomment: PPAnsiChar; pzlib_filefunc_def: Pointer): zipFile;
function zipOpen2(pathname: PAnsiChar; append: Integer; globalcomment: PPAnsiChar; pzlib_filefunc_def: Pointer): zipFile;
function zipOpen3(pathname: Pointer; append: Integer; globalcomment: PPAnsiChar; pzlib_filefunc_def: Pointer): zipFile;

function zipOpenNewFileInZip(file_: zipFile; filename: PAnsiChar; const zipfi: PZipFileInfo;
             const extrafield_local: Pointer; size_extrafield_local: uInt;
             const extrafield_global: Pointer; size_extrafield_global: uInt;
             comment: PAnsiChar; method: Integer; level: Integer): Integer;
function zipOpenNewFileInZip2(file_: zipFile; filename: PAnsiChar; const zipfi: PZipFileInfo;
             const extrafield_local: Pointer; size_extrafield_local: uInt;
             const extrafield_global: Pointer; size_extrafield_global: uInt;
             comment: PAnsiChar; method: Integer; level: Integer; raw: Integer): Integer;
function zipOpenNewFileInZip3(file_: zipFile; filename: PAnsiChar; const zipfi: PZipFileInfo;
             const extrafield_local: Pointer; size_extrafield_local: uInt;
             const extrafield_global: Pointer; size_extrafield_global: uInt;
             comment: PAnsiChar; method: Integer; level: Integer; raw: Integer;
             windowBits: Integer; memLevel: Integer; strategy: Integer;
             password: PAnsiChar; crcForCrypting: uLong): Integer;
function zipOpenNewFileInZip4(file_: zipFile; filename: PAnsiChar; const zipfi: PZipFileInfo;
             const extrafield_local: Pointer; size_extrafield_local: uInt;
             const extrafield_global: Pointer; size_extrafield_global: uInt;
             comment: PAnsiChar; method: Integer; level: Integer; raw: Integer;
             windowBits: Integer; memLevel: Integer; strategy: Integer;
             password: PAnsiChar; crcForCrypting: uLong;
             versionMadeBy: uLong; flagBase: uLong): Integer;
function zipOpenNewFileInZip4_64(file_: zipFile; filename: PAnsiChar; const zipfi: PZipFileInfo;
             const extrafield_local: Pointer; size_extrafield_local: uInt;
             const extrafield_global: Pointer; size_extrafield_global: uInt;
             comment: PAnsiChar; method: Integer; level: Integer; raw: Integer;
             windowBits: Integer; memLevel: Integer; strategy: Integer;
             password: PAnsiChar; crcForCrypting: uLong;
             versionMadeBy: uLong; flagBase: uLong; zip64: Integer): Integer;

function zipWriteInFileInZip(file_: zipFile; const buf: Pointer; len: Cardinal): Integer;
function zipCloseFileInZip(file_: zipFile): Integer;
function zipCloseFileInZipRaw(file_: zipFile; uncompressed_size: uLong; crc32: uLong): Integer;
function zipCloseFileInZipRaw64(file_: zipFile; uncompressed_size: ZPOS64_T; crc32: uLong): Integer;
function zipClose(file_: zipFile; global_comment: PAnsiChar): Integer;
function zipRemoveExtraInfoBlock(pData: PAnsiChar; var dataLen: Integer; sHeader: SmallInt): Integer;

implementation

// -----------------------------------------------------------------------
// Linked-list helpers
// -----------------------------------------------------------------------

function allocate_new_datablock: PLinkedListDataData;
begin
  Result := GetMem(SizeOf(TLinkedListDataData));
  if Result <> nil then
  begin
    Result^.next_datablock       := nil;
    Result^.filled_in_this_block := 0;
    Result^.avail_in_this_block  := SIZEDATA_INDATABLOCK;
  end;
end;

procedure free_datablock(ldi: PLinkedListDataData);
var ldinext: PLinkedListDataData;
begin
  while ldi <> nil do
  begin
    ldinext := ldi^.next_datablock;
    FreeMem(ldi);
    ldi := ldinext;
  end;
end;

procedure init_linkedlist(var ll: PLinkedListDataData);
begin
  ll := allocate_new_datablock;
end;

procedure free_linkedlist(var ll: PLinkedListDataData);
begin
  free_datablock(ll);
  ll := nil;
end;

function add_data_in_datablock(ll: PLinkedListDataData; const buf: Pointer; len: uLong): Integer;
var
  ldi:      PLinkedListDataData;
  copy_this: uLong;
  i:        uLong;
  src_ptr:  PByte;
begin
  if ll = nil then begin Result := ZIP_INTERNALERROR; Exit; end;
  ldi := ll;
  src_ptr := PByte(buf);
  while len > 0 do
  begin
    while (ldi <> nil) and (ldi^.avail_in_this_block = 0) do
      ldi := ldi^.next_datablock;
    if ldi = nil then begin Result := ZIP_INTERNALERROR; Exit; end;
    if ldi^.avail_in_this_block < len then copy_this := ldi^.avail_in_this_block
    else copy_this := len;
    for i := 0 to copy_this - 1 do
      ldi^.data[ldi^.filled_in_this_block + i] := src_ptr[i];
    Inc(src_ptr, copy_this);
    Dec(ldi^.avail_in_this_block, copy_this);
    Inc(ldi^.filled_in_this_block, copy_this);
    Dec(len, copy_this);
    if (len > 0) and (ldi^.next_datablock = nil) then
    begin
      ldi^.next_datablock := allocate_new_datablock;
      if ldi^.next_datablock = nil then begin Result := ZIP_INTERNALERROR; Exit; end;
    end;
  end;
  Result := ZIP_OK;
end;

function write_datablock(h: THandle; datablock: PLinkedListDataData): Integer;
var ldi: PLinkedListDataData;
begin
  ldi := datablock;
  while ldi <> nil do
  begin
    if ldi^.filled_in_this_block > 0 then
      if not W32Write(h, @ldi^.data[0], ldi^.filled_in_this_block) then
      begin Result := ZIP_ERRNO; Exit; end;
    ldi := ldi^.next_datablock;
  end;
  Result := ZIP_OK;
end;

// -----------------------------------------------------------------------
// putValue helpers — write little-endian value directly to file
// -----------------------------------------------------------------------

procedure ziplocal_putValue(h: THandle; x: uLong; nbByte: Integer);
var buf: array[0..7] of Byte; n: Integer;
begin
  for n := 0 to nbByte - 1 do begin buf[n] := Byte(x and $ff); x := x shr 8; end;
  W32Write(h, @buf[0], nbByte);
end;

procedure ziplocal_putValue64(h: THandle; x: ZPOS64_T; nbByte: Integer);
var buf: array[0..7] of Byte; n: Integer;
begin
  for n := 0 to nbByte - 1 do begin buf[n] := Byte(x and $ff); x := x shr 8; end;
  W32Write(h, @buf[0], nbByte);
end;

procedure ziplocal_putValue_inmemory(dest: Pointer; x: uLong; nbByte: Integer);
var buf: PByte; n: Integer;
begin
  buf := PByte(dest);
  for n := 0 to nbByte - 1 do begin buf[n] := Byte(x and $ff); x := x shr 8; end;
end;

procedure ziplocal_putValue64_inmemory(dest: Pointer; x: ZPOS64_T; nbByte: Integer);
var buf: PByte; n: Integer;
begin
  buf := PByte(dest);
  for n := 0 to nbByte - 1 do begin buf[n] := Byte(x and $ff); x := x shr 8; end;
end;

// -----------------------------------------------------------------------
// getByte/getShort/getLong — read from file (used for APPEND_STATUS_ADDINZIP)
// -----------------------------------------------------------------------

function ziplocal_getByte(h: THandle; var pi: Integer): Integer;
var c: Byte;
begin
  if W32Read(h, @c, 1) then begin pi := Integer(c); Result := ZIP_OK; end
  else if GetLastError <> 0 then Result := ZIP_ERRNO
  else Result := ZIP_EOF;
end;

function ziplocal_getShort(h: THandle; var pX: uLong): Integer;
var x: uLong; i: Integer; err: Integer;
begin
  err := ziplocal_getByte(h, i); x := uLong(i);
  if err = ZIP_OK then err := ziplocal_getByte(h, i);
  x := x or (uLong(i) shl 8);
  if err = ZIP_OK then pX := x else pX := 0;
  Result := err;
end;

function ziplocal_getLong(h: THandle; var pX: uLong): Integer;
var x: uLong; i: Integer; err: Integer;
begin
  err := ziplocal_getByte(h, i); x := uLong(i);
  if err = ZIP_OK then err := ziplocal_getByte(h, i); x := x or (uLong(i) shl 8);
  if err = ZIP_OK then err := ziplocal_getByte(h, i); x := x or (uLong(i) shl 16);
  if err = ZIP_OK then err := ziplocal_getByte(h, i); x := x or (uLong(i) shl 24);
  if err = ZIP_OK then pX := x else pX := 0;
  Result := err;
end;

function ziplocal_getLong64(h: THandle; var pX: ZPOS64_T): Integer;
var x: ZPOS64_T; i: Integer; err: Integer;
begin
  err := ziplocal_getByte(h, i); x := ZPOS64_T(i);
  if err = ZIP_OK then err := ziplocal_getByte(h, i); x := x or (ZPOS64_T(i) shl  8);
  if err = ZIP_OK then err := ziplocal_getByte(h, i); x := x or (ZPOS64_T(i) shl 16);
  if err = ZIP_OK then err := ziplocal_getByte(h, i); x := x or (ZPOS64_T(i) shl 24);
  if err = ZIP_OK then err := ziplocal_getByte(h, i); x := x or (ZPOS64_T(i) shl 32);
  if err = ZIP_OK then err := ziplocal_getByte(h, i); x := x or (ZPOS64_T(i) shl 40);
  if err = ZIP_OK then err := ziplocal_getByte(h, i); x := x or (ZPOS64_T(i) shl 48);
  if err = ZIP_OK then err := ziplocal_getByte(h, i); x := x or (ZPOS64_T(i) shl 56);
  if err = ZIP_OK then pX := x else pX := 0;
  Result := err;
end;

// -----------------------------------------------------------------------
// Date helper
// -----------------------------------------------------------------------

function ziplocal_TmzDateToDosDate(const ptm: tm_zip): uLong;
var year, mon, mday: uLong;
begin
  year := ptm.tm_year;
  if year >= 1980 then year := year - 1980
  else if year >= 80 then year := year - 80;
  // FIX: кламп до валидни DOS стойности. Ден 0 (напр. от нулирана
  // tm_zip) прави невалидна дата -> 7-Zip "Headers Error".
  mday := ptm.tm_mday;
  if mday < 1 then mday := 1 else if mday > 31 then mday := 31;
  mon := ptm.tm_mon + 1;                 // C конвенция: 0..11
  if mon < 1 then mon := 1 else if mon > 12 then mon := 12;
  Result :=
    ((mday + (32 * mon) + (512 * year)) shl 16) or
    ((ptm.tm_sec div 2) + (32 * ptm.tm_min) + (2048 * ptm.tm_hour));
end;

// -----------------------------------------------------------------------
// LoadCentralDirectoryRecord — stub (for APPEND_STATUS_ADDINZIP)
// -----------------------------------------------------------------------

function LoadCentralDirectoryRecord(pziinit: PZipInternal): Integer;
begin
  Result := ZIP_OK; // TODO: implement if ADDINZIP is needed
end;

// -----------------------------------------------------------------------
// zipOpen API
// -----------------------------------------------------------------------

function zipOpen2_64(pathname: Pointer; append: Integer; globalcomment: PPAnsiChar; pzlib_filefunc_def: Pointer): zipFile;
var
  ziinit: TZipInternal;
  zi: PZipInternal;
  err: Integer;
begin
  FillChar(ziinit, SizeOf(ziinit), 0);

  ziinit.hFile := W32Open(PAnsiChar(pathname), append = APPEND_STATUS_CREATE);
  if (ziinit.hFile = 0) or (ziinit.hFile = INVALID_HANDLE_VALUE) then
  begin Result := nil; Exit; end;

  if append = APPEND_STATUS_CREATEAFTER then
    W32Seek(ziinit.hFile, 0, FILE_END);

  ziinit.begin_pos := W32Tell(ziinit.hFile);
  init_linkedlist(ziinit.first_block);

  err := ZIP_OK;
  if append = APPEND_STATUS_ADDINZIP then
    err := LoadCentralDirectoryRecord(@ziinit);

  if globalcomment <> nil then
    if ziinit.globalcomment <> nil then globalcomment^ := ziinit.globalcomment
    else globalcomment^ := nil;

  if err <> ZIP_OK then
  begin CloseHandle(ziinit.hFile); Result := nil; Exit; end;

  zi := GetMem(SizeOf(TZipInternal));
  if zi = nil then begin CloseHandle(ziinit.hFile); Result := nil; Exit; end;
  zi^ := ziinit;
  Result := zipFile(zi);
end;

function zipOpen3(pathname: Pointer; append: Integer; globalcomment: PPAnsiChar; pzlib_filefunc_def: Pointer): zipFile;
begin
  Result := zipOpen2_64(pathname, append, globalcomment, pzlib_filefunc_def);
end;

function zipOpen2(pathname: PAnsiChar; append: Integer; globalcomment: PPAnsiChar; pzlib_filefunc_def: Pointer): zipFile;
begin
  Result := zipOpen2_64(pathname, append, globalcomment, pzlib_filefunc_def);
end;

function zipOpen(pathname: PAnsiChar; append: Integer): zipFile;
begin
  Result := zipOpen2_64(pathname, append, nil, nil);
end;

// -----------------------------------------------------------------------
// zipOpenNewFileInZip4_64 — core open function
// -----------------------------------------------------------------------

function zipOpenNewFileInZip4_64(file_: zipFile; filename: PAnsiChar; const zipfi: PZipFileInfo;
             const extrafield_local: Pointer; size_extrafield_local: uInt;
             const extrafield_global: Pointer; size_extrafield_global: uInt;
             comment: PAnsiChar; method: Integer; level: Integer; raw: Integer;
             windowBits: Integer; memLevel: Integer; strategy: Integer;
             password: PAnsiChar; crcForCrypting: uLong;
             versionMadeBy: uLong; flagBase: uLong; zip64: Integer): Integer;
var
  zi: PZipInternal;
  size_filename, size_comment: uInt;
  err: Integer;
  dummy: uLong;
  i: Integer;
  zero64: ZPOS64_T;
begin
  err := ZIP_OK;
  if file_ = nil then begin Result := ZIP_PARAMERROR; Exit; end;
  if (method <> 0) and (method <> Z_DEFLATED) then begin Result := ZIP_PARAMERROR; Exit; end;

  zi := PZipInternal(file_);
  if zi^.in_opened_file_inzip = 1 then
  begin
    err := zipCloseFileInZip(file_);
    if err <> ZIP_OK then begin Result := err; Exit; end;
  end;

  if filename = nil then filename := '-';
  if comment = nil then size_comment := 0 else size_comment := strlen(comment);
  size_filename := strlen(filename);

  if zipfi = nil then zi^.ci.dosDate := 0
  else begin
    if zipfi^.dosDate <> 0 then zi^.ci.dosDate := zipfi^.dosDate
    else zi^.ci.dosDate := ziplocal_TmzDateToDosDate(zipfi^.tmz_date);
  end;

  zi^.ci.flag := flagBase;
  if (level = 8) or (level = 9) then zi^.ci.flag := zi^.ci.flag or 2
  else if level = 2 then zi^.ci.flag := zi^.ci.flag or 4
  else if level = 1 then zi^.ci.flag := zi^.ci.flag or 6;

  zi^.ci.crc32 := 0;
  zi^.ci.method := method;
  zi^.ci.encrypt := 0;
  zi^.ci.stream_initialised := 0;
  zi^.ci.pos_in_buffered_data := 0;
  zi^.ci.raw := raw;
  zi^.ci.pos_local_header := W32Tell(zi^.hFile);
  zi^.ci.totalCompressedData := 0;
  zi^.ci.totalUncompressedData := 0;
  zi^.ci.pos_zip64extrainfo := 0;
  zi^.ci.zip64 := zip64;

  zi^.ci.size_centralheader := SIZECENTRALHEADER + size_filename + size_extrafield_global;
  zi^.ci.size_centralExtraFree := 32;
  zi^.ci.size_centralheader := zi^.ci.size_centralheader + zi^.ci.size_centralExtraFree;
  zi^.ci.size_comment := size_comment;

  FillChar(zi^.ci.central_header, SizeOf(TCentralFileHeader), 0);
  zi^.ci.central_header.version_madeby     := versionMadeBy;
  zi^.ci.central_header.version_needed     := 20;
  zi^.ci.central_header.flag               := zi^.ci.flag;
  zi^.ci.central_header.compression_method := zi^.ci.method;
  zi^.ci.central_header.dosDate            := zi^.ci.dosDate;
  zi^.ci.central_header.crc32              := 0;
  zi^.ci.central_header.compressed_size    := 0;
  zi^.ci.central_header.uncompressed_size  := 0;
  zi^.ci.central_header.size_filename      := size_filename;
  // FIX: БЕЗ size_centralExtraFree! Старият код обявяваше 32 байта extra
  // без backing storage -> add_data_in_datablock(nil, 32) -> AV на zipClose.
  // ZIP64 extra блокът се строи реално в zipCloseFileInZipRaw64 при нужда.
  zi^.ci.central_header.size_file_extra    := size_extrafield_global;
  zi^.ci.central_header.size_file_comment  := size_comment;
  zi^.ci.central_header.disk_num_start     := 0;
  zi^.ci.central_header.internal_fa        := 0;
  if zipfi <> nil then zi^.ci.central_header.external_fa := zipfi^.external_fa;
  zi^.ci.central_header.offset_local_header := zi^.ci.pos_local_header - zi^.add_position_when_writing_offset;

  zi^.ci.central_header.filename := GetMem(size_filename + 1);
  Move(filename^, zi^.ci.central_header.filename^, size_filename);
  zi^.ci.central_header.filename[size_filename] := #0;

  if size_extrafield_global > 0 then
  begin
    zi^.ci.central_header.extrafield := GetMem(size_extrafield_global);
    Move(extrafield_global^, zi^.ci.central_header.extrafield^, size_extrafield_global);
  end;
  if size_comment > 0 then
  begin
    zi^.ci.central_header.comment := GetMem(size_comment + 1);
    Move(comment^, zi^.ci.central_header.comment^, size_comment);
    zi^.ci.central_header.comment[size_comment] := #0;
  end;

  // Build local header in first_block
  err := add_data_in_datablock(zi^.first_block, @LOCALHEADERMAGIC, 4);
  if err = ZIP_OK then
  begin
    if zip64 <> 0 then
      err := add_data_in_datablock(zi^.first_block, @ZIP64_VERSION_NEEDED, 2)
    else
      err := add_data_in_datablock(zi^.first_block, @zi^.ci.central_header.version_needed, 2);
  end;
  if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @zi^.ci.flag, 2);
  if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @zi^.ci.method, 2);
  if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @zi^.ci.dosDate, 4);
  if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @zi^.ci.crc32, 4);

  if zip64 <> 0 then
  begin
    dummy := $FFFFFFFF;
    if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @dummy, 4);
    if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @dummy, 4);
  end
  else
  begin
    if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @zi^.ci.central_header.compressed_size, 4);
    if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @zi^.ci.central_header.uncompressed_size, 4);
  end;

  if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @size_filename, 2);

  zi^.ci.size_local_header_extrafield := size_extrafield_local;
  if zip64 <> 0 then Inc(zi^.ci.size_local_header_extrafield, 20);
  if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @zi^.ci.size_local_header_extrafield, 2);
  if (err = ZIP_OK) and (size_filename > 0) then
    err := add_data_in_datablock(zi^.first_block, filename, size_filename);
  if (err = ZIP_OK) and (size_extrafield_local > 0) then
    err := add_data_in_datablock(zi^.first_block, extrafield_local, size_extrafield_local);

  if zip64 <> 0 then
  begin
    zi^.ci.pos_zip64extrainfo := W32Tell(zi^.hFile) + zi^.ci.pos_in_buffered_data;
    if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @ZIP64_EXTRA_FIELD_TAG, 2);
    if err = ZIP_OK then begin i := 16; err := add_data_in_datablock(zi^.first_block, @i, 2); end;
    zero64 := 0;
    if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @zero64, 8);
    if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @zero64, 8);
  end;

  // Write local header to file, reset first_block
  if err = ZIP_OK then err := write_datablock(zi^.hFile, zi^.first_block);
  free_datablock(zi^.first_block);
  zi^.first_block := allocate_new_datablock;

  zi^.ci.stream.avail_in  := 0;
  zi^.ci.stream.avail_out := Z_BUFSIZE;
  zi^.ci.stream.next_out  := @zi^.ci.buffered_data[0];
  zi^.ci.stream.total_in  := 0;
  zi^.ci.stream.total_out := 0;

  if (err = ZIP_OK) and (method = Z_DEFLATED) and (raw = 0) then
  begin
    zi^.ci.stream.zalloc := nil; zi^.ci.stream.zfree := nil; zi^.ci.stream.opaque := nil;
    if windowBits > 0 then windowBits := -windowBits;
    err := deflateInit2(@zi^.ci.stream, level, Z_DEFLATED, windowBits, memLevel, strategy);
    if err = Z_OK then zi^.ci.stream_initialised := 1;
  end;

  if err = Z_OK then zi^.in_opened_file_inzip := 1;
  Result := err;
end;

function zipOpenNewFileInZip4(file_: zipFile; filename: PAnsiChar; const zipfi: PZipFileInfo;
             const extrafield_local: Pointer; size_extrafield_local: uInt;
             const extrafield_global: Pointer; size_extrafield_global: uInt;
             comment: PAnsiChar; method: Integer; level: Integer; raw: Integer;
             windowBits: Integer; memLevel: Integer; strategy: Integer;
             password: PAnsiChar; crcForCrypting: uLong;
             versionMadeBy: uLong; flagBase: uLong): Integer;
begin
  Result := zipOpenNewFileInZip4_64(file_, filename, zipfi,
    extrafield_local, size_extrafield_local, extrafield_global, size_extrafield_global,
    comment, method, level, raw, windowBits, memLevel, strategy,
    password, crcForCrypting, versionMadeBy, flagBase, 0);
end;

function zipOpenNewFileInZip3(file_: zipFile; filename: PAnsiChar; const zipfi: PZipFileInfo;
             const extrafield_local: Pointer; size_extrafield_local: uInt;
             const extrafield_global: Pointer; size_extrafield_global: uInt;
             comment: PAnsiChar; method: Integer; level: Integer; raw: Integer;
             windowBits: Integer; memLevel: Integer; strategy: Integer;
             password: PAnsiChar; crcForCrypting: uLong): Integer;
begin
  Result := zipOpenNewFileInZip4_64(file_, filename, zipfi,
    extrafield_local, size_extrafield_local, extrafield_global, size_extrafield_global,
    comment, method, level, raw, windowBits, memLevel, strategy,
    password, crcForCrypting, VERSIONMADEBY, 0, 0);
end;

function zipOpenNewFileInZip2(file_: zipFile; filename: PAnsiChar; const zipfi: PZipFileInfo;
             const extrafield_local: Pointer; size_extrafield_local: uInt;
             const extrafield_global: Pointer; size_extrafield_global: uInt;
             comment: PAnsiChar; method: Integer; level: Integer; raw: Integer): Integer;
begin
  Result := zipOpenNewFileInZip4_64(file_, filename, zipfi,
    extrafield_local, size_extrafield_local, extrafield_global, size_extrafield_global,
    comment, method, level, raw, -MAX_WBITS, DEF_MEM_LEVEL, Z_DEFAULT_STRATEGY,
    nil, 0, VERSIONMADEBY, 0, 0);
end;

function zipOpenNewFileInZip(file_: zipFile; filename: PAnsiChar; const zipfi: PZipFileInfo;
             const extrafield_local: Pointer; size_extrafield_local: uInt;
             const extrafield_global: Pointer; size_extrafield_global: uInt;
             comment: PAnsiChar; method: Integer; level: Integer): Integer;
begin
  Result := zipOpenNewFileInZip4_64(file_, filename, zipfi,
    extrafield_local, size_extrafield_local, extrafield_global, size_extrafield_global,
    comment, method, level, 0, -MAX_WBITS, DEF_MEM_LEVEL, Z_DEFAULT_STRATEGY,
    nil, 0, VERSIONMADEBY, 0, 0);
end;

// -----------------------------------------------------------------------
// zipWriteInFileInZip
// -----------------------------------------------------------------------

function zipWriteInFileInZip(file_: zipFile; const buf: Pointer; len: Cardinal): Integer;
var
  zi: PZipInternal;
  err: Integer;
  uTotalOutBefore: uLong;
  copy_this, i: uInt;
begin
  err := ZIP_OK;
  if file_ = nil then begin Result := ZIP_PARAMERROR; Exit; end;
  zi := PZipInternal(file_);
  if zi^.in_opened_file_inzip = 0 then begin Result := ZIP_PARAMERROR; Exit; end;

  zi^.ci.crc32 := crc32(zi^.ci.crc32, buf, len);
  zi^.ci.stream.next_in  := buf;
  zi^.ci.stream.avail_in := len;
  Inc(zi^.ci.totalUncompressedData, len);

  while (err = ZIP_OK) and (zi^.ci.stream.avail_in > 0) do
  begin
    if zi^.ci.stream.avail_out = 0 then
    begin
      // FIX: пишем РЕАЛНИЯ deflate изход (buffered_data), не first_block
      // (first_block е празен след open - старият код губеше данните)
      if zi^.ci.pos_in_buffered_data > 0 then
        if not W32Write(zi^.hFile, @zi^.ci.buffered_data[0], zi^.ci.pos_in_buffered_data) then
          err := ZIP_ERRNO;
      Inc(zi^.ci.totalCompressedData, zi^.ci.pos_in_buffered_data);
      zi^.ci.pos_in_buffered_data := 0;
      zi^.ci.stream.avail_out := Z_BUFSIZE;
      zi^.ci.stream.next_out  := @zi^.ci.buffered_data[0];
    end;
    if err <> ZIP_OK then Break;

    if (zi^.ci.method = Z_DEFLATED) and (zi^.ci.raw = 0) then
    begin
      uTotalOutBefore := zi^.ci.stream.total_out;
      err := deflate(@zi^.ci.stream, Z_NO_FLUSH);
      Inc(zi^.ci.pos_in_buffered_data, zi^.ci.stream.total_out - uTotalOutBefore);
    end
    else
    begin
      copy_this := zi^.ci.stream.avail_in;
      if copy_this > zi^.ci.stream.avail_out then copy_this := zi^.ci.stream.avail_out;
      for i := 0 to copy_this - 1 do
        PByte(zi^.ci.stream.next_out)[i] := PByte(zi^.ci.stream.next_in)[i];
      Dec(zi^.ci.stream.avail_in,  copy_this);
      Dec(zi^.ci.stream.avail_out, copy_this);
      Inc(zi^.ci.stream.next_in,   copy_this);
      Inc(zi^.ci.stream.next_out,  copy_this);
      Inc(zi^.ci.stream.total_in,  copy_this);
      Inc(zi^.ci.stream.total_out, copy_this);
      Inc(zi^.ci.pos_in_buffered_data, copy_this);
    end;
  end;
  Result := err;
end;

// -----------------------------------------------------------------------
// zipCloseFileInZipRaw64 — core close
// -----------------------------------------------------------------------

function zipCloseFileInZipRaw64(file_: zipFile; uncompressed_size: ZPOS64_T; crc32: uLong): Integer;
var
  zi: PZipInternal;
  err: Integer;
  compressed_size: ZPOS64_T;
  uTotalOutBefore: uLong;
  ldi: PCentralFileHeader;
  dummy: uLong;
  needU, needC, needO: Boolean;
  zsize, oldsz: uInt;
  zp, zq: PByte;
begin
  err := ZIP_OK;
  if file_ = nil then begin Result := ZIP_PARAMERROR; Exit; end;
  zi := PZipInternal(file_);
  if zi^.in_opened_file_inzip = 0 then begin Result := ZIP_PARAMERROR; Exit; end;

  zi^.ci.stream.avail_in := 0;

  if (zi^.ci.method = Z_DEFLATED) and (zi^.ci.raw = 0) then
  begin
    while err = ZIP_OK do
    begin
      if zi^.ci.stream.avail_out = 0 then
      begin
        // FIX: пишем buffered_data, не празния first_block
        if zi^.ci.pos_in_buffered_data > 0 then
          if not W32Write(zi^.hFile, @zi^.ci.buffered_data[0], zi^.ci.pos_in_buffered_data) then
            err := ZIP_ERRNO;
        Inc(zi^.ci.totalCompressedData, zi^.ci.pos_in_buffered_data);
        zi^.ci.pos_in_buffered_data := 0;
        zi^.ci.stream.avail_out := Z_BUFSIZE;
        zi^.ci.stream.next_out  := @zi^.ci.buffered_data[0];
      end;
      if err <> ZIP_OK then Break;
      uTotalOutBefore := zi^.ci.stream.total_out;
      err := deflate(@zi^.ci.stream, Z_FINISH);
      Inc(zi^.ci.pos_in_buffered_data, zi^.ci.stream.total_out - uTotalOutBefore);
      if err = Z_STREAM_END then begin err := ZIP_OK; Break; end;
      if err <> ZIP_OK then Break;
    end;
  end;

  if err = ZIP_OK then
  begin
    if zi^.ci.stream_initialised <> 0 then
      err := deflateEnd(@zi^.ci.stream);
    zi^.ci.stream_initialised := 0;
  end;

  if zi^.ci.raw = 0 then
  begin
    crc32 := zi^.ci.crc32;
    uncompressed_size := zi^.ci.totalUncompressedData;
  end;

  compressed_size := zi^.ci.totalCompressedData + zi^.ci.pos_in_buffered_data;

  // FIX: финалният остатък от deflate изхода отива на диска оттук
  if (zi^.ci.pos_in_buffered_data > 0) and (err = ZIP_OK) then
  begin
    if not W32Write(zi^.hFile, @zi^.ci.buffered_data[0], zi^.ci.pos_in_buffered_data) then
      err := ZIP_ERRNO;
    Inc(zi^.ci.totalCompressedData, zi^.ci.pos_in_buffered_data);
    zi^.ci.pos_in_buffered_data := 0;
  end;

  // Update ZIP64 extra field if used
  if zi^.ci.zip64 <> 0 then
  begin
    if not W32Seek(zi^.hFile, zi^.ci.pos_zip64extrainfo + 4, FILE_BEGIN) then
      err := ZIP_ERRNO;
    if err = ZIP_OK then ziplocal_putValue64(zi^.hFile, uncompressed_size, 8);
    if err = ZIP_OK then ziplocal_putValue64(zi^.hFile, compressed_size, 8);
    W32Seek(zi^.hFile, 0, FILE_END);
  end;

  // Seek back and update local header CRC+sizes at offset 14
  if err = ZIP_OK then
  begin
    W32Seek(zi^.hFile, zi^.ci.pos_local_header + 14, FILE_BEGIN);
    W32Write(zi^.hFile, @crc32, 4);
    if zi^.ci.zip64 <> 0 then
    begin
      dummy := $FFFFFFFF;
      W32Write(zi^.hFile, @dummy, 4);
      W32Write(zi^.hFile, @dummy, 4);
    end
    else
    begin
      W32Write(zi^.hFile, @compressed_size, 4);
      W32Write(zi^.hFile, @uncompressed_size, 4);
    end;
    W32Seek(zi^.hFile, 0, FILE_END);
  end;

  zi^.ci.central_header.crc32             := crc32;
  zi^.ci.central_header.compressed_size   := compressed_size;
  zi^.ci.central_header.uncompressed_size := uncompressed_size;

  // FIX: ZIP64 extra блок в централната директория, когато поле прелива.
  // Ред по APPNOTE 4.5.3: uncompressed, compressed, offset - само
  // полетата, маркирани с $FFFFFFFF в самия запис.
  needU := uncompressed_size >= $FFFFFFFF;
  needC := compressed_size  >= $FFFFFFFF;
  needO := zi^.ci.central_header.offset_local_header >= $FFFFFFFF;
  if needU or needC or needO then
  begin
    zsize := 4 + 8*uInt(Ord(needU)) + 8*uInt(Ord(needC)) + 8*uInt(Ord(needO));
    oldsz := zi^.ci.central_header.size_file_extra;
    zp := GetMem(oldsz + zsize);
    if (oldsz > 0) and (zi^.ci.central_header.extrafield <> nil) then
      Move(zi^.ci.central_header.extrafield^, zp^, oldsz);
    zq := zp + oldsz;
    PWord(zq)^ := ZIP64_EXTRA_FIELD_TAG; Inc(zq, 2);
    PWord(zq)^ := Word(zsize - 4);       Inc(zq, 2);
    if needU then begin PInt64(zq)^ := uncompressed_size; Inc(zq, 8); end;
    if needC then begin PInt64(zq)^ := compressed_size;   Inc(zq, 8); end;
    if needO then begin PInt64(zq)^ := zi^.ci.central_header.offset_local_header; Inc(zq, 8); end;
    if zi^.ci.central_header.extrafield <> nil then
      FreeMem(zi^.ci.central_header.extrafield);
    zi^.ci.central_header.extrafield := Pointer(zp);
    Inc(zi^.ci.central_header.size_file_extra, zsize);
    zi^.ci.central_header.version_needed := ZIP64_VERSION_NEEDED;
  end;

  GetMem(ldi, SizeOf(TCentralFileHeader));
  ldi^ := zi^.ci.central_header;
  ldi^.next := zi^.central_dir;
  zi^.central_dir := ldi;

  Inc(zi^.number_entry);
  Inc(zi^.size_centralheader,
      SIZECENTRALHEADER + ldi^.size_filename + ldi^.size_file_extra + ldi^.size_file_comment);
  zi^.in_opened_file_inzip := 0;

  // Reset first_block for central dir
  free_datablock(zi^.first_block);
  zi^.first_block := allocate_new_datablock;

  Result := err;
end;

function zipCloseFileInZipRaw(file_: zipFile; uncompressed_size: uLong; crc32: uLong): Integer;
begin
  Result := zipCloseFileInZipRaw64(file_, uncompressed_size, crc32);
end;

function zipCloseFileInZip(file_: zipFile): Integer;
begin
  Result := zipCloseFileInZipRaw64(file_, 0, 0);
end;

// -----------------------------------------------------------------------
// zipClose
// -----------------------------------------------------------------------

function zipClose(file_: zipFile; global_comment: PAnsiChar): Integer;
var
  zi: PZipInternal;
  err: Integer;
  centraldir_pos: ZPOS64_T;
  size_centraldir: ZPOS64_T;
  size_global_comment: uInt;
  ldi, ldinext: PCentralFileHeader;
  datasize: ZPOS64_T;
  zip64: Integer;
  dummy: uLong;
begin
  err := ZIP_OK;
  if file_ = nil then begin Result := ZIP_PARAMERROR; Exit; end;
  zi := PZipInternal(file_);

  if zi^.in_opened_file_inzip = 1 then err := zipCloseFileInZip(file_);

  if global_comment = nil then size_global_comment := 0
  else size_global_comment := strlen(global_comment);

  centraldir_pos := W32Tell(zi^.hFile);
  zip64 := 0;
  if centraldir_pos >= $FFFFFFFF then zip64 := 1;

  if err = ZIP_OK then
  begin
    ldi := zi^.central_dir;
    while ldi <> nil do
    begin
      if (ldi^.compressed_size   >= $FFFFFFFF) or
         (ldi^.uncompressed_size >= $FFFFFFFF) or
         (ldi^.offset_local_header >= $FFFFFFFF) then zip64 := 1;

      err := add_data_in_datablock(zi^.first_block, @CENTRALHEADERMAGIC, 4);
      if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @ldi^.version_madeby, 2);
      if zip64 <> 0 then
      begin if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @ZIP64_VERSION_NEEDED, 2); end
      else
      begin if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @ldi^.version_needed, 2); end;
      if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @ldi^.flag, 2);
      if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @ldi^.compression_method, 2);
      if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @ldi^.dosDate, 4);
      if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @ldi^.crc32, 4);

      // compressed_size
      if ldi^.compressed_size >= $FFFFFFFF then
      begin dummy := $FFFFFFFF; if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @dummy, 4); end
      else begin datasize := ldi^.compressed_size; if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @datasize, 4); end;

      // uncompressed_size
      if ldi^.uncompressed_size >= $FFFFFFFF then
      begin dummy := $FFFFFFFF; if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @dummy, 4); end
      else begin datasize := ldi^.uncompressed_size; if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @datasize, 4); end;

      if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @ldi^.size_filename, 2);
      if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @ldi^.size_file_extra, 2);
      if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @ldi^.size_file_comment, 2);
      if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @ldi^.disk_num_start, 2);
      if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @ldi^.internal_fa, 2);
      if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @ldi^.external_fa, 4);

      // offset_local_header
      if ldi^.offset_local_header >= $FFFFFFFF then
      begin dummy := $FFFFFFFF; if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @dummy, 4); end
      else begin
        // FIX: offset_local_header ВЕЧЕ е с изваден add_position (от open) -
        // старият код го вадеше втори път.
        datasize := ldi^.offset_local_header;
        if err = ZIP_OK then err := add_data_in_datablock(zi^.first_block, @datasize, 4);
      end;

      if (err = ZIP_OK) and (ldi^.size_filename > 0) then
        err := add_data_in_datablock(zi^.first_block, ldi^.filename, ldi^.size_filename);
      if (err = ZIP_OK) and (ldi^.size_file_extra > 0) then
        err := add_data_in_datablock(zi^.first_block, ldi^.extrafield, ldi^.size_file_extra);
      if (err = ZIP_OK) and (ldi^.size_file_comment > 0) then
        err := add_data_in_datablock(zi^.first_block, ldi^.comment, ldi^.size_file_comment);
      if err <> ZIP_OK then Break;
      ldi := ldi^.next;
    end;
  end;

  if err = ZIP_OK then err := write_datablock(zi^.hFile, zi^.first_block);
  free_linkedlist(zi^.first_block);

  size_centraldir := W32Tell(zi^.hFile) - centraldir_pos;

  if err = ZIP_OK then
  begin
    ziplocal_putValue(zi^.hFile, ENDHEADERMAGIC, 4);
    ziplocal_putValue(zi^.hFile, 0, 2); // disk number
    ziplocal_putValue(zi^.hFile, 0, 2); // disk with CD

    if zi^.number_entry >= $FFFF then ziplocal_putValue(zi^.hFile, $FFFF, 2)
    else begin datasize := zi^.number_entry; ziplocal_putValue(zi^.hFile, uLong(datasize), 2); end;
    if zi^.number_entry >= $FFFF then ziplocal_putValue(zi^.hFile, $FFFF, 2)
    else begin datasize := zi^.number_entry; ziplocal_putValue(zi^.hFile, uLong(datasize), 2); end;

    if size_centraldir >= $FFFFFFFF then ziplocal_putValue(zi^.hFile, $FFFFFFFF, 4)
    else begin datasize := size_centraldir; ziplocal_putValue(zi^.hFile, uLong(datasize), 4); end;

    if centraldir_pos >= $FFFFFFFF then ziplocal_putValue(zi^.hFile, $FFFFFFFF, 4)
    else begin
      datasize := centraldir_pos - zi^.add_position_when_writing_offset;
      ziplocal_putValue(zi^.hFile, uLong(datasize), 4);
    end;

    ziplocal_putValue(zi^.hFile, size_global_comment, 2);
    if size_global_comment > 0 then
      W32Write(zi^.hFile, global_comment, size_global_comment);
  end;

  CloseHandle(zi^.hFile);

  ldi := zi^.central_dir;
  while ldi <> nil do
  begin
    ldinext := ldi^.next;
    if ldi^.filename  <> nil then FreeMem(ldi^.filename);
    if ldi^.extrafield <> nil then FreeMem(ldi^.extrafield);
    if ldi^.comment   <> nil then FreeMem(ldi^.comment);
    FreeMem(ldi);
    ldi := ldinext;
  end;

  if zi^.globalcomment <> nil then FreeMem(zi^.globalcomment);
  FreeMem(zi);
  Result := err;
end;

// -----------------------------------------------------------------------
// zipRemoveExtraInfoBlock
// -----------------------------------------------------------------------

function zipRemoveExtraInfoBlock(pData: PAnsiChar; var dataLen: Integer; sHeader: SmallInt): Integer;
var
  p: PAnsiChar;
  size: Integer;
  header: SmallInt;
  dataSize: SmallInt;
begin
  p := pData; size := dataLen;
  if size < 4 then begin Result := ZIP_OK; Exit; end;
  while size >= 4 do
  begin
    header   := PSmallInt(p)^; Inc(p, 2);
    dataSize := PSmallInt(p)^; Inc(p, 2);
    Dec(size, 4);
    if header = sHeader then
    begin
      if size < dataSize then begin Result := ZIP_ERRNO; Exit; end;
      Move(PAnsiChar(p + dataSize)^, p^, size - dataSize);
      Dec(dataLen, dataSize + 4);
      Result := ZIP_OK; Exit;
    end;
    if size < dataSize then begin Result := ZIP_ERRNO; Exit; end;
    Inc(p, dataSize); Dec(size, dataSize);
  end;
  Result := ZIP_OK;
end;

end.

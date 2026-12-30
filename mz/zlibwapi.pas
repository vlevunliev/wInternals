unit zlibwapi;
{
  zlibwapi.pas  -  zlib 1.3.x + minizip Pascal bindings  (Windows x64)
  =====================================================================
  Поддържа два режима чрез define:

  ДИНАМИЧЕН (по подразбиране):
    Зарежда zlibwapi.dll динамично (LoadLibrary).
    Задължително извикай LoadZLibWAPI преди употреба.

  СТАТИЧЕН  (дефинирай ZLIB_STATIC):
    Линква MSVC-компилирани .obj файлове от .\obj\
    LoadZLibWAPI е no-op (връща True), IsZLibWAPILoaded е always True.
    Изисква: MSVCRuntime.pas + nasm stubs.asm
    Компилирай с: fpc -Xe yourproject.lpr

  За статичен режим, компилирай (x64 Native Tools Command Prompt):
    cd zlib-1.3.2
    cl /c /O2 /Zl /MT *.c
    cl /c /O2 /Zl /MT /GS- inftrees.c
    cd contrib\minizip
    cl /c /O2 /Zl /MT ioapi.c iowin32.c zip.c unzip.c
    nasm -f win64 path\to\stubs.asm -o obj\stubs.obj
    copy всички .obj в .\obj\
}

{$MODE OBJFPC}
{$H+}
{$PACKRECORDS C}
{$DEFINE ZLIB_STATIC}

interface

{$IFDEF ZLIB_STATIC}
uses minizip_zip,minizip_unzip;
{$ENDIF}

{===============================================================================
    Константи
===============================================================================}
const
  ZLIBWAPI_DLL = 'zlibwapi.dll';

{$IFDEF ZLIB_STATIC}
  ZLIB_VERSION : PAnsiChar = '1.3.2';
{$ELSE}
  ZLIB_VERSION : PAnsiChar = '1.3.1';
{$ENDIF}

  SEEK_SET = 0;
  SEEK_CUR = 1;
  SEEK_END = 2;

  MAX_WBITS     = 15;
  MAX_MEM_LEVEL = 9;
  DEF_MEM_LEVEL = 8;

  WBITS_RAW  = -15;
  WBITS_ZLIB =  15;
  WBITS_GZIP =  31;

  Z_NO_FLUSH      = 0;
  Z_PARTIAL_FLUSH = 1;
  Z_SYNC_FLUSH    = 2;
  Z_FULL_FLUSH    = 3;
  Z_FINISH        = 4;
  Z_BLOCK         = 5;
  Z_TREES         = 6;

  Z_OK            =  0;
  Z_STREAM_END    =  1;
  Z_NEED_DICT     =  2;
  Z_ERRNO         = -1;
  Z_STREAM_ERROR  = -2;
  Z_DATA_ERROR    = -3;
  Z_MEM_ERROR     = -4;
  Z_BUF_ERROR     = -5;
  Z_VERSION_ERROR = -6;

  Z_NO_COMPRESSION      =  0;
  Z_BEST_SPEED          =  1;
  Z_BEST_COMPRESSION    =  9;
  Z_DEFAULT_COMPRESSION = -1;

  Z_FILTERED         = 1;
  Z_HUFFMAN_ONLY     = 2;
  Z_RLE              = 3;
  Z_FIXED            = 4;
  Z_DEFAULT_STRATEGY = 0;

  Z_BINARY   = 0;
  Z_TEXT     = 1;
  Z_ASCII    = Z_TEXT;
  Z_UNKNOWN  = 2;

  Z_DEFLATED = 8;
  Z_NULL     = nil;

  UNZ_OK                  =  0;
  UNZ_END_OF_LIST_OF_FILE = -100;
  UNZ_ERRNO               = Z_ERRNO;
  UNZ_EOF                 =  0;
  UNZ_PARAMERROR          = -102;
  UNZ_BADZIPFILE          = -103;
  UNZ_INTERNALERROR       = -104;
  UNZ_CRCERROR            = -105;

  ZIP_OK            =  0;
  ZIP_EOF           =  0;
  ZIP_ERRNO         = Z_ERRNO;
  ZIP_PARAMERROR    = -102;
  ZIP_BADZIPFILE    = -103;
  ZIP_INTERNALERROR = -104;

  APPEND_STATUS_CREATE      = 0;
  APPEND_STATUS_CREATEAFTER = 1;
  APPEND_STATUS_ADDINZIP    = 2;

  ZLIB_FILEFUNC_SEEK_CUR = 1;
  ZLIB_FILEFUNC_SEEK_END = 2;
  ZLIB_FILEFUNC_SEEK_SET = 0;

  ZLIB_FILEFUNC_MODE_READ            = 1;
  ZLIB_FILEFUNC_MODE_WRITE           = 2;
  ZLIB_FILEFUNC_MODE_READWRITEFILTER = 3;
  ZLIB_FILEFUNC_MODE_EXISTING        = 4;
  ZLIB_FILEFUNC_MODE_CREATE          = 8;

{===============================================================================
    Типове
===============================================================================}
type
  Bytef    = Byte;
  PBytef   = ^Bytef;
  PPBytef  = ^PBytef;
  uInt     = Cardinal;         PuInt    = ^uInt;
  uLong    = Cardinal;         PuLong   = ^uLong;
  uLongf   = uLong;            PuLongf  = ^uLongf;
  z_size_t = PtrUInt;
  z_off_t  = Int32;
  z_off64_t = Int64;
  voidpf   = Pointer;

  alloc_func = function(opaque: Pointer; items, size: uInt): Pointer; cdecl;
  free_func  = procedure(opaque, address: Pointer); cdecl;
  in_func    = function(opaque: Pointer; var buf: PBytef): Cardinal; cdecl;
  out_func   = function(opaque: Pointer; buf: PBytef; size: Cardinal): Integer; cdecl;

  z_stream = record
    next_in   : PBytef;
    avail_in  : uInt;
    total_in  : uLong;
    next_out  : PBytef;
    avail_out : uInt;
    total_out : uLong;
    msg       : PAnsiChar;
    state     : Pointer;
    zalloc    : alloc_func;
    zfree     : free_func;
    opaque    : Pointer;
    data_type : Integer;
    adler     : uLong;
    reserved  : uLong;
  end;
  z_streamp = ^z_stream;

  gz_header = record
    text      : Integer;
    time      : uLong;
    xflags    : Integer;
    os        : Integer;
    extra     : PBytef;
    extra_len : uInt;
    extra_max : uInt;
    name      : PBytef;
    name_max  : uInt;
    comment   : PBytef;
    comm_max  : uInt;
    hcrc      : Integer;
    done      : Integer;
  end;
  gz_headerp = ^gz_header;

  gzFile = Pointer;

  // ioapi filefunc types
  open_file_func   = function(opaque: voidpf; filename: PAnsiChar; mode: Integer): voidpf; cdecl;
  read_file_func   = function(opaque: voidpf; stream: voidpf; buf: Pointer; size: uLong): uLong; cdecl;
  write_file_func  = function(opaque: voidpf; stream: voidpf; const buf: Pointer; size: uLong): uLong; cdecl;
  tell_file_func   = function(opaque: voidpf; stream: voidpf): LongInt; cdecl;
  seek_file_func   = function(opaque: voidpf; stream: voidpf; offset: uLong; origin: Integer): LongInt; cdecl;
  close_file_func  = function(opaque: voidpf; stream: voidpf): Integer; cdecl;
  testerr_file_func = function(opaque: voidpf; stream: voidpf): Integer; cdecl;
  open64_file_func = function(opaque: voidpf; filename: Pointer; mode: Integer): voidpf; cdecl;
  tell64_file_func = function(opaque: voidpf; stream: voidpf): QWord; cdecl;
  seek64_file_func = function(opaque: voidpf; stream: voidpf; offset: QWord; origin: Integer): LongInt; cdecl;

  Pzlib_filefunc_def = ^zlib_filefunc_def;
  zlib_filefunc_def = record
    zopen_file  : open_file_func;
    zread_file  : read_file_func;
    zwrite_file : write_file_func;
    ztell_file  : tell_file_func;
    zseek_file  : seek_file_func;
    zclose_file : close_file_func;
    zerror_file : testerr_file_func;
    opaque      : voidpf;
  end;

  Pzlib_filefunc64_def = ^zlib_filefunc64_def;
  zlib_filefunc64_def = record
    zopen64_file  : open64_file_func;
    zread_file    : read_file_func;
    zwrite_file   : write_file_func;
    ztell64_file  : tell64_file_func;
    zseek64_file  : seek64_file_func;
    zclose_file   : close_file_func;
    zerror_file   : testerr_file_func;
    opaque        : voidpf;
  end;

  Pzlib_filefunc64_32_def = ^zlib_filefunc64_32_def;
  zlib_filefunc64_32_def = record
    zopen64_file  : open64_file_func;
    zread_file    : read_file_func;
    zwrite_file   : write_file_func;
    ztell64_file  : tell64_file_func;
    zseek64_file  : seek64_file_func;
    zclose_file   : close_file_func;
    zerror_file   : testerr_file_func;
    opaque        : voidpf;
    ztell32_file  : tell_file_func;
    zseek32_file  : seek_file_func;
  end;

{ $IFNDEF ZLIB_STATIC}
  // In static mode these types come from minizip units
  // minizip
  PPAnsiChar = ^PAnsiChar;

  unzFile = Pointer;
  zipFile = Pointer;

  Ptm_unz = ^tm_unz;
  tm_unz = record
    tm_sec  : uInt;
    tm_min  : uInt;
    tm_hour : uInt;
    tm_mday : uInt;
    tm_mon  : uInt;
    tm_year : uInt;
  end;

  Ptm_zip = ^tm_zip;
  tm_zip = record
    tm_sec  : uInt;
    tm_min  : uInt;
    tm_hour : uInt;
    tm_mday : uInt;
    tm_mon  : uInt;
    tm_year : uInt;
  end;

  Punz_global_info = ^unz_global_info;
  unz_global_info = record
    number_entry   : uLong;
    size_comment   : uLong;
  end;

  Punz_global_info64 = ^unz_global_info64;
  unz_global_info64 = record
    number_entry   : QWord;
    size_comment   : uLong;
  end;

  Punz_file_info = ^unz_file_info;
  unz_file_info = record
    version             : uLong;
    version_needed      : uLong;
    flag                : uLong;
    compression_method  : uLong;
    dosDate             : uLong;
    crc                 : uLong;
    compressed_size     : uLong;
    uncompressed_size   : uLong;
    size_filename       : uLong;
    size_file_extra     : uLong;
    size_file_comment   : uLong;
    disk_num_start      : uLong;
    internal_fa         : uLong;
    external_fa         : uLong;
    tm_unz              : tm_zip;  // field matches minizip_unzip layout
  end;

  Punz_file_info64 = ^unz_file_info64;
  unz_file_info64 = record
    version             : uLong;
    version_needed      : uLong;
    flag                : uLong;
    compression_method  : uLong;
    dosDate             : uLong;
    crc                 : uLong;
    compressed_size     : QWord;
    uncompressed_size   : QWord;
    size_filename       : uLong;
    size_file_extra     : uLong;
    size_file_comment   : uLong;
    disk_num_start      : uLong;
    internal_fa         : uLong;
    external_fa         : uLong;
    tm_unz              : tm_zip;  // matches minizip_unzip field name
  end;

  Punz_file_pos = ^unz_file_pos;
  unz_file_pos = record
    pos_in_zip_directory : uLong;
    num_of_file          : uLong;
  end;

  Punz64_file_pos = ^unz64_file_pos;
  unz64_file_pos = record
    pos_in_zip_directory : QWord;
    num_of_file          : QWord;
  end;

  Pzip_fileinfo = ^zip_fileinfo;
  zip_fileinfo = record
    tmz_date        : tm_zip;
    dosDate         : uLong;
    internal_fa     : uLong;
    external_fa     : uLong;
  end;

{ $ELSE}
  // In static mode: type aliases to minizip unit types
//  zip_fileinfo  = TZipFileInfo;
//  Pzip_fileinfo = PZipFileInfo;
{ $ENDIF} // ZLIB_STATIC types

// wrapper macros
function deflateInit(var strm: z_stream; level: Integer): Integer; inline;
function deflateInit2(var strm: z_stream; level, method, windowBits, memLevel, strategy: Integer): Integer; inline;
function inflateInit(var strm: z_stream): Integer; inline;
function inflateInit2(var strm: z_stream; windowBits: Integer): Integer; inline;
function inflateBackInit(var strm: z_stream; windowBits: Integer; window: PBytef): Integer; inline;

{$IFDEF ZLIB_STATIC}
{===============================================================================
    СТАТИЧЕН РЕЖИМ — директни external декларации
===============================================================================}

// --- управление (no-op stubs) ---
function  LoadZLibWAPI(const LibName: String = ZLIBWAPI_DLL): Boolean;
procedure UnloadZLibWAPI;
function  IsZLibWAPILoaded: Boolean;

// --- zlib ---
function  zlibVersion: PAnsiChar; cdecl; external;
function  deflate(var strm: z_stream; flush: Integer): Integer; cdecl; external;
function  deflateEnd(var strm: z_stream): Integer; cdecl; external;
function  inflate(var strm: z_stream; flush: Integer): Integer; cdecl; external;
function  inflateEnd(var strm: z_stream): Integer; cdecl; external;
function  deflateSetDictionary(var strm: z_stream; dictionary: PBytef; dictLength: uInt): Integer; cdecl; external;
function  deflateGetDictionary(var strm: z_stream; dictionary: PBytef; var dictLength: uInt): Integer; cdecl; external;
function  deflateCopy(var dest, source: z_stream): Integer; cdecl; external;
function  deflateReset(var strm: z_stream): Integer; cdecl; external;
function  deflateParams(var strm: z_stream; level, strategy: Integer): Integer; cdecl; external;
function  deflateTune(var strm: z_stream; good_length, max_lazy, nice_length, max_chain: Integer): Integer; cdecl; external;
function  deflateBound(var strm: z_stream; sourceLen: uLong): uLong; cdecl; external;
function  deflatePending(var strm: z_stream; var pending: Cardinal; var bits: Integer): Integer; cdecl; external;
function  deflatePrime(var strm: z_stream; bits, value: Integer): Integer; cdecl; external;
function  deflateSetHeader(var strm: z_stream; var head: gz_header): Integer; cdecl; external;
function  inflateSetDictionary(var strm: z_stream; dictionary: PBytef; dictLength: uInt): Integer; cdecl; external;
function  inflateGetDictionary(var strm: z_stream; dictionary: PBytef; var dictLength: uInt): Integer; cdecl; external;
function  inflateSync(var strm: z_stream): Integer; cdecl; external;
function  inflateCopy(var dest, source: z_stream): Integer; cdecl; external;
function  inflateReset(var strm: z_stream): Integer; cdecl; external;
function  inflateReset2(var strm: z_stream; windowBits: Integer): Integer; cdecl; external;
function  inflatePrime(var strm: z_stream; bits, value: Integer): Integer; cdecl; external;
function  inflateMark(var strm: z_stream): LongInt; cdecl; external;
function  inflateGetHeader(var strm: z_stream; var head: gz_header): Integer; cdecl; external;
function  inflateBack(var strm: z_stream; in_fn: in_func; in_desc: Pointer; out_fn: out_func; out_desc: Pointer): Integer; cdecl; external;
function  inflateBackEnd(var strm: z_stream): Integer; cdecl; external;
function  zlibCompileFlags: uLong; cdecl; external;
function  compress(dest: PBytef; var destLen: uLong; source: PBytef; sourceLen: uLong): Integer; cdecl; external;
function  compress2(dest: PBytef; var destLen: uLong; source: PBytef; sourceLen: uLong; level: Integer): Integer; cdecl; external;
function  compressBound(sourceLen: uLong): uLong; cdecl; external;
function  uncompress(dest: PBytef; var destLen: uLong; source: PBytef; sourceLen: uLong): Integer; cdecl; external;
function  uncompress2(dest: PBytef; var destLen: uLong; source: PBytef; var sourceLen: uLong): Integer; cdecl; external;
function  adler32(adler: uLong; buf: PBytef; len: uInt): uLong; cdecl; external;
function  adler32_z(adler: uLong; buf: PBytef; len: z_size_t): uLong; cdecl; external;
function  adler32_combine(adler1, adler2: uLong; len2: z_off_t): uLong; cdecl; external;
function  crc32(crc: uLong; buf: PBytef; len: uInt): uLong; cdecl; external;
function  crc32_z(crc: uLong; buf: PBytef; len: z_size_t): uLong; cdecl; external;
function  crc32_combine(crc1, crc2: uLong; len2: z_off_t): uLong; cdecl; external;
function  crc32_combine_gen(len2: z_off_t): uLong; cdecl; external;
function  crc32_combine_op(crc1, crc2, op: uLong): uLong; cdecl; external;

// --- gzip ---
function  gzopen(path: PAnsiChar; mode: PAnsiChar): gzFile; cdecl; external;
function  gzdopen(fd: Integer; mode: PAnsiChar): gzFile; cdecl; external;
function  gzbuffer(file_: gzFile; size: Cardinal): Integer; cdecl; external;
function  gzsetparams(file_: gzFile; level, strategy: Integer): Integer; cdecl; external;
function  gzread(file_: gzFile; buf: Pointer; len: Cardinal): Integer; cdecl; external;
function  gzfread(buf: Pointer; size, nitems: z_size_t; file_: gzFile): z_size_t; cdecl; external;
function  gzwrite(file_: gzFile; buf: Pointer; len: Cardinal): Integer; cdecl; external;
function  gzfwrite(buf: Pointer; size, nitems: z_size_t; file_: gzFile): z_size_t; cdecl; external;
function  gzprintf(file_: gzFile; format: PAnsiChar): Integer; cdecl; varargs; external;
function  gzputs(file_: gzFile; s: PAnsiChar): Integer; cdecl; external;
function  gzgets(file_: gzFile; buf: PAnsiChar; len: Integer): PAnsiChar; cdecl; external;
function  gzputc(file_: gzFile; c: Integer): Integer; cdecl; external;
function  gzgetc(file_: gzFile): Integer; cdecl; external;
function  gzungetc(c: Integer; file_: gzFile): Integer; cdecl; external;
function  gzflush(file_: gzFile; flush: Integer): Integer; cdecl; external;
function  gzseek(file_: gzFile; offset: z_off_t; whence: Integer): z_off_t; cdecl; external;
function  gzrewind(file_: gzFile): Integer; cdecl; external;
function  gztell(file_: gzFile): z_off_t; cdecl; external;
function  gzoffset(file_: gzFile): z_off_t; cdecl; external;
function  gzeof(file_: gzFile): Integer; cdecl; external;
function  gzdirect(file_: gzFile): Integer; cdecl; external;
function  gzclose(file_: gzFile): Integer; cdecl; external;
function  gzclose_r(file_: gzFile): Integer; cdecl; external;
function  gzclose_w(file_: gzFile): Integer; cdecl; external;
function  gzerror(file_: gzFile; var errnum: Integer): PAnsiChar; cdecl; external;
procedure gzclearerr(file_: gzFile); cdecl; external;
function  gzopen_w(path: PWideChar; mode: PAnsiChar): gzFile; cdecl; external;

// --- minizip functions come from uses minizip_zip, minizip_unzip ---

// --- вътрешни init entry points ---
function  deflateInit_(var strm: z_stream; level: Integer; version: PAnsiChar; stream_size: Integer): Integer; cdecl; external;
function  inflateInit_(var strm: z_stream; version: PAnsiChar; stream_size: Integer): Integer; cdecl; external;
function  deflateInit2_(var strm: z_stream; level, method, windowBits, memLevel, strategy: Integer; version: PAnsiChar; stream_size: Integer): Integer; cdecl; external;
function  inflateInit2_(var strm: z_stream; windowBits: Integer; version: PAnsiChar; stream_size: Integer): Integer; cdecl; external;
function  inflateBackInit_(var strm: z_stream; windowBits: Integer; window: PBytef; version: PAnsiChar; stream_size: Integer): Integer; cdecl; external;

// --- minizip ZIP functions (delegate to minizip_zip) ---
function  zipOpen(pathname: PAnsiChar; append: Integer): zipFile;
function  zipOpen2(pathname: PAnsiChar; append: Integer; globalcomment: PPAnsiChar; pzlib_filefunc_def: Pzlib_filefunc_def): zipFile;
function  zipOpenNewFileInZip(file_: zipFile; filename: PAnsiChar; const zipfi: Pzip_fileinfo; const extrafield_local: Pointer; size_extrafield_local: uInt; const extrafield_global: Pointer; size_extrafield_global: uInt; const comment: PAnsiChar; method, level: Integer): Integer;
function  zipOpenNewFileInZip2(file_: zipFile; filename: PAnsiChar; const zipfi: Pzip_fileinfo; const extrafield_local: Pointer; size_extrafield_local: uInt; const extrafield_global: Pointer; size_extrafield_global: uInt; const comment: PAnsiChar; method, level, raw: Integer): Integer;
function  zipOpenNewFileInZip3(file_: zipFile; filename: PAnsiChar; const zipfi: Pzip_fileinfo; const extrafield_local: Pointer; size_extrafield_local: uInt; const extrafield_global: Pointer; size_extrafield_global: uInt; const comment: PAnsiChar; method, level, raw, windowBits, memLevel, strategy: Integer; const password: PAnsiChar; crcForCrypting: uLong): Integer;
function  zipWriteInFileInZip(file_: zipFile; const buf: Pointer; len: Cardinal): Integer;
function  zipCloseFileInZip(file_: zipFile): Integer;
function  zipClose(file_: zipFile; const global_comment: PAnsiChar): Integer;

// --- minizip UNZIP functions (delegate to minizip_unzip) ---
function  unzOpen(path: PAnsiChar): unzFile;
function  unzOpen2(path: PAnsiChar; pzlib_filefunc_def: Pointer): unzFile;
function  unzClose(file_: unzFile): Integer;
function  unzGetGlobalInfo(file_: unzFile; var pglobal_info: unz_global_info): Integer;
function  unzGetGlobalComment(file_: unzFile; szComment: PAnsiChar; uSizeBuf: uLong): Integer;
function  unzGoToFirstFile(file_: unzFile): Integer;
function  unzGoToNextFile(file_: unzFile): Integer;
function  unzLocateFile(file_: unzFile; szFileName: PAnsiChar; iCaseSensitivity: Integer): Integer;
function  unzGetCurrentFileInfo(file_: unzFile; var pfile_info: unz_file_info; szFileName: PAnsiChar; fileNameBufferSize: uLong; extraField: Pointer; extraFieldBufferSize: uLong; szComment: PAnsiChar; commentBufferSize: uLong): Integer;
function  unzOpenCurrentFile(file_: unzFile): Integer;
function  unzOpenCurrentFilePassword(file_: unzFile; password: PAnsiChar): Integer;
function  unzReadCurrentFile(file_: unzFile; buf: Pointer; len: Cardinal): Integer;
function  unzCloseCurrentFile(file_: unzFile): Integer;
function  unztell(file_: unzFile): LongInt;
function  unzeof(file_: unzFile): Integer;
function  unzGetLocalExtrafield(file_: unzFile; buf: Pointer; len: Cardinal): Integer;


{$ELSE}
{===============================================================================
    ДИНАМИЧЕН РЕЖИМ — function pointer variables + LoadLibrary
===============================================================================}
function  LoadZLibWAPI(const LibName: String = ZLIBWAPI_DLL): Boolean;
procedure UnloadZLibWAPI;
function  IsZLibWAPILoaded: Boolean;

var
  // zlib
  zlibVersion     : function: PAnsiChar; cdecl;
  deflate         : function(strm: z_streamp; flush: Integer): Integer; cdecl;
  deflateEnd      : function(strm: z_streamp): Integer; cdecl;
  inflate         : function(strm: z_streamp; flush: Integer): Integer; cdecl;
  inflateEnd      : function(strm: z_streamp): Integer; cdecl;
  deflateSetDictionary : function(strm: z_streamp; dictionary: PBytef; dictLength: uInt): Integer; cdecl;
  deflateGetDictionary : function(strm: z_streamp; dictionary: PBytef; dictLength: PuInt): Integer; cdecl;
  deflateCopy     : function(dest, source: z_streamp): Integer; cdecl;
  deflateReset    : function(strm: z_streamp): Integer; cdecl;
  deflateParams   : function(strm: z_streamp; level, strategy: Integer): Integer; cdecl;
  deflateTune     : function(strm: z_streamp; good_length, max_lazy, nice_length, max_chain: Integer): Integer; cdecl;
  deflateBound    : function(strm: z_streamp; sourceLen: uLong): uLong; cdecl;
  deflatePending  : function(strm: z_streamp; pending: PCardinal; bits: PInteger): Integer; cdecl;
  deflatePrime    : function(strm: z_streamp; bits, value: Integer): Integer; cdecl;
  deflateSetHeader : function(strm: z_streamp; head: gz_headerp): Integer; cdecl;
  inflateSetDictionary : function(strm: z_streamp; dictionary: PBytef; dictLength: uInt): Integer; cdecl;
  inflateGetDictionary : function(strm: z_streamp; dictionary: PBytef; dictLength: PuInt): Integer; cdecl;
  inflateSync     : function(strm: z_streamp): Integer; cdecl;
  inflateCopy     : function(dest, source: z_streamp): Integer; cdecl;
  inflateReset    : function(strm: z_streamp): Integer; cdecl;
  inflateReset2   : function(strm: z_streamp; windowBits: Integer): Integer; cdecl;
  inflatePrime    : function(strm: z_streamp; bits, value: Integer): Integer; cdecl;
  inflateMark     : function(strm: z_streamp): LongInt; cdecl;
  inflateGetHeader : function(strm: z_streamp; head: gz_headerp): Integer; cdecl;
  inflateBack     : function(strm: z_streamp; in_f: Pointer; in_desc: Pointer; out_f: Pointer; out_desc: Pointer): Integer; cdecl;
  inflateBackEnd  : function(strm: z_streamp): Integer; cdecl;
  zlibCompileFlags : function: uLong; cdecl;
  compress        : function(dest: PBytef; destLen: PuLongf; const source: PBytef; sourceLen: uLong): Integer; cdecl;
  compress2       : function(dest: PBytef; destLen: PuLongf; const source: PBytef; sourceLen: uLong; level: Integer): Integer; cdecl;
  compressBound   : function(sourceLen: uLong): uLong; cdecl;
  uncompress      : function(dest: PBytef; destLen: PuLongf; const source: PBytef; sourceLen: uLong): Integer; cdecl;
  uncompress2     : function(dest: PBytef; destLen: PuLongf; const source: PBytef; sourceLen: PuLongf): Integer; cdecl;
  adler32         : function(adler: uLong; const buf: PBytef; len: uInt): uLong; cdecl;
  adler32_z       : function(adler: uLong; const buf: PBytef; len: QWord): uLong; cdecl;
  adler32_combine : function(adler1, adler2: uLong; len2: QWord): uLong; cdecl;
  crc32           : function(crc: uLong; const buf: PBytef; len: uInt): uLong; cdecl;
  crc32_z         : function(crc: uLong; const buf: PBytef; len: QWord): uLong; cdecl;
  crc32_combine   : function(crc1, crc2: uLong; len2: QWord): uLong; cdecl;
  crc32_combine_gen : function(len2: QWord): uLong; cdecl;
  crc32_combine_op : function(crc1, crc2, op: uLong): uLong; cdecl;
  // gzip
  gzopen          : function(const path, mode: PAnsiChar): gzFile; cdecl;
  gzopen_w        : function(const path: PWideChar; const mode: PAnsiChar): gzFile; cdecl;
  gzdopen         : function(fd: Integer; const mode: PAnsiChar): gzFile; cdecl;
  gzbuffer        : function(file_: gzFile; size: Cardinal): Integer; cdecl;
  gzsetparams     : function(file_: gzFile; level, strategy: Integer): Integer; cdecl;
  gzread          : function(file_: gzFile; buf: Pointer; len: Cardinal): Integer; cdecl;
  gzfread         : function(buf: Pointer; size, nitems: QWord; file_: gzFile): QWord; cdecl;
  gzwrite         : function(file_: gzFile; const buf: Pointer; len: Cardinal): Integer; cdecl;
  gzfwrite        : function(const buf: Pointer; size, nitems: QWord; file_: gzFile): QWord; cdecl;
  gzprintf        : function(file_: gzFile; const format: PAnsiChar): Integer; cdecl varargs;
  gzputs          : function(file_: gzFile; const s: PAnsiChar): Integer; cdecl;
  gzgets          : function(file_: gzFile; buf: PAnsiChar; len: Integer): PAnsiChar; cdecl;
  gzputc          : function(file_: gzFile; c: Integer): Integer; cdecl;
  gzgetc          : function(file_: gzFile): Integer; cdecl;
  gzgetc_         : function(file_: gzFile): Integer; cdecl;
  gzungetc        : function(c: Integer; file_: gzFile): Integer; cdecl;
  gzflush         : function(file_: gzFile; flush: Integer): Integer; cdecl;
  gzseek          : function(file_: gzFile; offset: Int64; whence: Integer): Int64; cdecl;
  gzrewind        : function(file_: gzFile): Integer; cdecl;
  gztell          : function(file_: gzFile): Int64; cdecl;
  gzoffset        : function(file_: gzFile): Int64; cdecl;
  gzeof           : function(file_: gzFile): Integer; cdecl;
  gzdirect        : function(file_: gzFile): Integer; cdecl;
  gzclose         : function(file_: gzFile): Integer; cdecl;
  gzclose_r       : function(file_: gzFile): Integer; cdecl;
  gzclose_w       : function(file_: gzFile): Integer; cdecl;
  gzerror         : function(file_: gzFile; errnum: PInteger): PAnsiChar; cdecl;
  gzclearerr      : procedure(file_: gzFile); cdecl;
  // ioapi
  // unzip
  unzOpen         : function(const path: PAnsiChar): unzFile; cdecl;
  unzOpen64       : function(const path: Pointer): unzFile; cdecl;
  unzOpen2        : function(const path: PAnsiChar; pzlib_filefunc_def: Pzlib_filefunc_def): unzFile; cdecl;
  unzOpen2_64     : function(const path: Pointer; pzlib_filefunc_def: Pzlib_filefunc64_def): unzFile; cdecl;
  unzClose        : function(file_: unzFile): Integer; cdecl;
  unzGetGlobalInfo : function(file_: unzFile; pglobal_info: Punz_global_info): Integer; cdecl;
  unzGetGlobalInfo64 : function(file_: unzFile; pglobal_info: Punz_global_info64): Integer; cdecl;
  unzGetGlobalComment : function(file_: unzFile; szComment: PAnsiChar; uSizeBuf: uLong): Integer; cdecl;
  unzGoToFirstFile : function(file_: unzFile): Integer; cdecl;
  unzGoToNextFile : function(file_: unzFile): Integer; cdecl;
  unzLocateFile   : function(file_: unzFile; const szFileName: PAnsiChar; iCaseSensitivity: Integer): Integer; cdecl;
  unzGetCurrentFileInfo : function(file_: unzFile; pfile_info: Punz_file_info; szFileName: PAnsiChar; fileNameBufferSize: uLong; extraField: Pointer; extraFieldBufferSize: uLong; szComment: PAnsiChar; commentBufferSize: uLong): Integer; cdecl;
  unzGetCurrentFileInfo64 : function(file_: unzFile; pfile_info: Punz_file_info64; szFileName: PAnsiChar; fileNameBufferSize: uLong; extraField: Pointer; extraFieldBufferSize: uLong; szComment: PAnsiChar; commentBufferSize: uLong): Integer; cdecl;
  unzGetCurrentFileZStreamPos64 : function(file_: unzFile): QWord; cdecl;
  unzOpenCurrentFile : function(file_: unzFile): Integer; cdecl;
  unzOpenCurrentFilePassword : function(file_: unzFile; const password: PAnsiChar): Integer; cdecl;
  unzOpenCurrentFile2 : function(file_: unzFile; method, level: PInteger; raw: Integer): Integer; cdecl;
  unzOpenCurrentFile3 : function(file_: unzFile; method, level: PInteger; raw: Integer; const password: PAnsiChar): Integer; cdecl;
  unzCloseCurrentFile : function(file_: unzFile): Integer; cdecl;
  unzReadCurrentFile : function(file_: unzFile; buf: Pointer; len: Cardinal): Integer; cdecl;
  unztell         : function(file_: unzFile): Int64; cdecl;
  unztell64       : function(file_: unzFile): QWord; cdecl;
  unzeof          : function(file_: unzFile): Integer; cdecl;
  unzGetLocalExtrafield : function(file_: unzFile; buf: Pointer; len: Cardinal): Integer; cdecl;
  unzGetFilePos   : function(file_: unzFile; file_pos: Punz_file_pos): Integer; cdecl;
  unzGoToFilePos  : function(file_: unzFile; file_pos: Punz_file_pos): Integer; cdecl;
  unzGetFilePos64 : function(file_: unzFile; file_pos: Punz64_file_pos): Integer; cdecl;
  unzGoToFilePos64 : function(file_: unzFile; file_pos: Punz64_file_pos): Integer; cdecl;
  unzStringFileNameCompare : function(const fn1, fn2: PAnsiChar; iCaseSensitivity: Integer): Integer; cdecl;
  // zip
  zipOpen         : function(const pathname: PAnsiChar; append: Integer): zipFile; cdecl;
  zipOpen64       : function(const pathname: Pointer; append: Integer): zipFile; cdecl;
  zipOpen2        : function(const pathname: PAnsiChar; append: Integer; globalcomment: PPAnsiChar; pzlib_filefunc_def: Pzlib_filefunc_def): zipFile; cdecl;
  zipOpen2_64     : function(const pathname: Pointer; append: Integer; globalcomment: PPAnsiChar; pzlib_filefunc_def: Pzlib_filefunc64_def): zipFile; cdecl;
  zipOpenNewFileInZip : function(file_: zipFile; const filename: PAnsiChar; const zipfi: Pzip_fileinfo; const extrafield_local: Pointer; size_extrafield_local: uInt; const extrafield_global: Pointer; size_extrafield_global: uInt; const comment: PAnsiChar; method, level: Integer): Integer; cdecl;
  zipOpenNewFileInZip64 : function(file_: zipFile; const filename: PAnsiChar; const zipfi: Pzip_fileinfo; const extrafield_local: Pointer; size_extrafield_local: uInt; const extrafield_global: Pointer; size_extrafield_global: uInt; const comment: PAnsiChar; method, level, zip64: Integer): Integer; cdecl;
  zipOpenNewFileInZip2 : function(file_: zipFile; const filename: PAnsiChar; const zipfi: Pzip_fileinfo; const extrafield_local: Pointer; size_extrafield_local: uInt; const extrafield_global: Pointer; size_extrafield_global: uInt; const comment: PAnsiChar; method, level, raw: Integer): Integer; cdecl;
  zipOpenNewFileInZip2_64 : function(file_: zipFile; const filename: PAnsiChar; const zipfi: Pzip_fileinfo; const extrafield_local: Pointer; size_extrafield_local: uInt; const extrafield_global: Pointer; size_extrafield_global: uInt; const comment: PAnsiChar; method, level, raw, zip64: Integer): Integer; cdecl;
  zipOpenNewFileInZip3 : function(file_: zipFile; const filename: PAnsiChar; const zipfi: Pzip_fileinfo; const extrafield_local: Pointer; size_extrafield_local: uInt; const extrafield_global: Pointer; size_extrafield_global: uInt; const comment: PAnsiChar; method, level, raw, windowBits, memLevel, strategy: Integer; const password: PAnsiChar; crcForCrypting: uLong): Integer; cdecl;
  zipOpenNewFileInZip3_64 : function(file_: zipFile; const filename: PAnsiChar; const zipfi: Pzip_fileinfo; const extrafield_local: Pointer; size_extrafield_local: uInt; const extrafield_global: Pointer; size_extrafield_global: uInt; const comment: PAnsiChar; method, level, raw, windowBits, memLevel, strategy: Integer; const password: PAnsiChar; crcForCrypting: uLong; zip64: Integer): Integer; cdecl;
  zipOpenNewFileInZip4_64 : function(file_: zipFile; const filename: PAnsiChar; const zipfi: Pzip_fileinfo; const extrafield_local: Pointer; size_extrafield_local: uInt; const extrafield_global: Pointer; size_extrafield_global: uInt; const comment: PAnsiChar; method, level, raw, windowBits, memLevel, strategy: Integer; const password: PAnsiChar; crcForCrypting, versionMadeBy, flagBase: uLong; zip64: Integer): Integer; cdecl;
  zipWriteInFileInZip : function(file_: zipFile; const buf: Pointer; len: Cardinal): Integer; cdecl;
  zipCloseFileInZip : function(file_: zipFile): Integer; cdecl;
  zipCloseFileInZipRaw : function(file_: zipFile; uncompressed_size, crc32: uLong): Integer; cdecl;
  zipCloseFileInZipRaw64 : function(file_: zipFile; uncompressed_size: QWord; crc32: uLong): Integer; cdecl;
  zipClose        : function(file_: zipFile; const global_comment: PAnsiChar): Integer; cdecl;
  zipRemoveExtraInfoBlock : function(pData: PAnsiChar; dataLen: PInteger; sHeader: Word): Integer; cdecl;
  // init entry points
  deflateInit_    : function(strm: z_streamp; level: Integer; const version: PAnsiChar; stream_size: Integer): Integer; cdecl;
  inflateInit_    : function(strm: z_streamp; const version: PAnsiChar; stream_size: Integer): Integer; cdecl;
  deflateInit2_   : function(strm: z_streamp; level, method, windowBits, memLevel, strategy: Integer; const version: PAnsiChar; stream_size: Integer): Integer; cdecl;
  inflateInit2_   : function(strm: z_streamp; windowBits: Integer; const version: PAnsiChar; stream_size: Integer): Integer; cdecl;
  inflateBackInit_ : function(strm: z_streamp; windowBits: Integer; window: PBytef; const version: PAnsiChar; stream_size: Integer): Integer; cdecl;

{$ENDIF} // ZLIB_STATIC

{===============================================================================
    Implementation
===============================================================================}
implementation

{$IFDEF ZLIB_STATIC}

uses MSVCRuntime;

// --- zlib .obj ---
{$L obj\stubs.obj}
{$L obj\zutil.obj}
{$L obj\adler32.obj}
{$L obj\crc32.obj}
{$L obj\compress.obj}
{$L obj\uncompr.obj}
{$L obj\deflate.obj}
{$L obj\trees.obj}
{$L obj\inflate.obj}
{$L obj\inftrees.obj}   // компилиран с /GS-
{$L obj\inffast.obj}
{$L obj\infback.obj}
{$L obj\gzclose.obj}
{$L obj\gzlib.obj}
{$L obj\gzread.obj}
{$L obj\gzwrite.obj}

// --- minizip .obj (от contrib/minizip) ---
{ $L obj\ioapi.obj}
{ $L obj\iowin32.obj}
{ $L obj\unzip.obj}
{ $L obj\zip.obj}

// POSIX I/O stubs are in MSVCRuntime.pas (JMP thunks)

// --- LoadZLibWAPI stub за статичен режим ---
function LoadZLibWAPI(const LibName: String): Boolean;
begin
  Result := True; // символите са линкнати статично
end;

procedure UnloadZLibWAPI;
begin
  // no-op
end;

function IsZLibWAPILoaded: Boolean;
begin
  Result := True;
end;

// === ZIP wrappers ===
function zipOpen(pathname: PAnsiChar; append: Integer): zipFile;
begin Result := minizip_zip.zipOpen(pathname, append); end;

function zipOpen2(pathname: PAnsiChar; append: Integer; globalcomment: PPAnsiChar; pzlib_filefunc_def: Pzlib_filefunc_def): zipFile;
begin Result := minizip_zip.zipOpen(pathname, append); end;  // pzlib_filefunc_def ignored

function zipOpenNewFileInZip(file_: zipFile; filename: PAnsiChar; const zipfi: Pzip_fileinfo; const extrafield_local: Pointer; size_extrafield_local: uInt; const extrafield_global: Pointer; size_extrafield_global: uInt; const comment: PAnsiChar; method, level: Integer): Integer;
begin Result := minizip_zip.zipOpenNewFileInZip(file_, filename, minizip_zip.PZipFileInfo(zipfi), extrafield_local, size_extrafield_local, extrafield_global, size_extrafield_global, comment, method, level); end;

function zipOpenNewFileInZip2(file_: zipFile; filename: PAnsiChar; const zipfi: Pzip_fileinfo; const extrafield_local: Pointer; size_extrafield_local: uInt; const extrafield_global: Pointer; size_extrafield_global: uInt; const comment: PAnsiChar; method, level, raw: Integer): Integer;
begin Result := minizip_zip.zipOpenNewFileInZip2(file_, filename, minizip_zip.PZipFileInfo(zipfi), extrafield_local, size_extrafield_local, extrafield_global, size_extrafield_global, comment, method, level, raw); end;

function zipOpenNewFileInZip3(file_: zipFile; filename: PAnsiChar; const zipfi: Pzip_fileinfo; const extrafield_local: Pointer; size_extrafield_local: uInt; const extrafield_global: Pointer; size_extrafield_global: uInt; const comment: PAnsiChar; method, level, raw, windowBits, memLevel, strategy: Integer; const password: PAnsiChar; crcForCrypting: uLong): Integer;
begin Result := minizip_zip.zipOpenNewFileInZip3(file_, filename, minizip_zip.PZipFileInfo(zipfi), extrafield_local, size_extrafield_local, extrafield_global, size_extrafield_global, comment, method, level, raw, windowBits, memLevel, strategy, password, crcForCrypting); end;

function zipWriteInFileInZip(file_: zipFile; const buf: Pointer; len: Cardinal): Integer;
begin Result := minizip_zip.zipWriteInFileInZip(file_, buf, len); end;

function zipCloseFileInZip(file_: zipFile): Integer;
begin Result := minizip_zip.zipCloseFileInZip(file_); end;

function zipClose(file_: zipFile; const global_comment: PAnsiChar): Integer;
begin Result := minizip_zip.zipClose(file_, global_comment); end;

// === UNZIP wrappers ===
function unzOpen(path: PAnsiChar): unzFile;
begin Result := minizip_unzip.unzOpen(path); end;

function unzOpen2(path: PAnsiChar; pzlib_filefunc_def: Pointer): unzFile;
begin Result := minizip_unzip.unzOpen2(path, pzlib_filefunc_def); end;

function unzClose(file_: unzFile): Integer;
begin Result := minizip_unzip.unzClose(file_); end;

function unzGetGlobalInfo(file_: unzFile; var pglobal_info: unz_global_info): Integer;
var gi: minizip_unzip.unz_global_info absolute pglobal_info;
begin Result := minizip_unzip.unzGetGlobalInfo(file_, gi); end;

function unzGetGlobalComment(file_: unzFile; szComment: PAnsiChar; uSizeBuf: uLong): Integer;
begin Result := minizip_unzip.unzGetGlobalComment(file_, szComment, uSizeBuf); end;

function unzGoToFirstFile(file_: unzFile): Integer;
begin Result := minizip_unzip.unzGoToFirstFile(file_); end;

function unzGoToNextFile(file_: unzFile): Integer;
begin Result := minizip_unzip.unzGoToNextFile(file_); end;

function unzLocateFile(file_: unzFile; szFileName: PAnsiChar; iCaseSensitivity: Integer): Integer;
begin Result := minizip_unzip.unzLocateFile(file_, szFileName, iCaseSensitivity); end;

function unzGetCurrentFileInfo(file_: unzFile; var pfile_info: unz_file_info;
    szFileName: PAnsiChar; fileNameBufferSize: uLong;
    extraField: Pointer; extraFieldBufferSize: uLong;
    szComment: PAnsiChar; commentBufferSize: uLong): Integer;
var fi: minizip_unzip.unz_file_info absolute pfile_info;
begin
  Result := minizip_unzip.unzGetCurrentFileInfo(file_, fi,
    szFileName, fileNameBufferSize, extraField, extraFieldBufferSize, szComment, commentBufferSize);
end;

function unzOpenCurrentFile(file_: unzFile): Integer;
begin Result := minizip_unzip.unzOpenCurrentFile(file_); end;

function unzOpenCurrentFilePassword(file_: unzFile; password: PAnsiChar): Integer;
begin Result := minizip_unzip.unzOpenCurrentFilePassword(file_, password); end;

function unzReadCurrentFile(file_: unzFile; buf: Pointer; len: Cardinal): Integer;
begin Result := minizip_unzip.unzReadCurrentFile(file_, buf, len); end;

function unzCloseCurrentFile(file_: unzFile): Integer;
begin Result := minizip_unzip.unzCloseCurrentFile(file_); end;

function unztell(file_: unzFile): LongInt;
begin Result := minizip_unzip.unztell(file_); end;

function unzeof(file_: unzFile): Integer;
begin Result := minizip_unzip.unzeof(file_); end;

function unzGetLocalExtrafield(file_: unzFile; buf: Pointer; len: Cardinal): Integer;
begin Result := minizip_unzip.unzGetLocalExtrafield(file_, buf, len); end;


{$ELSE}

// --- ДИНАМИЧЕН РЕЖИМ ---
var
  _LibHandle: TLibHandle = NilHandle;

function LoadZLibWAPI(const LibName: String): Boolean;
begin
  if _LibHandle <> NilHandle then
  begin
    Result := True;
    Exit;
  end;
  _LibHandle := LoadLibrary(LibName);
  if _LibHandle = NilHandle then begin Result := False; Exit; end;

  @zlibVersion     := GetProcAddress(_LibHandle, 'zlibVersion');
  @deflate         := GetProcAddress(_LibHandle, 'deflate');
  @deflateEnd      := GetProcAddress(_LibHandle, 'deflateEnd');
  @inflate         := GetProcAddress(_LibHandle, 'inflate');
  @inflateEnd      := GetProcAddress(_LibHandle, 'inflateEnd');
  @deflateSetDictionary := GetProcAddress(_LibHandle, 'deflateSetDictionary');
  @deflateGetDictionary := GetProcAddress(_LibHandle, 'deflateGetDictionary');
  @deflateCopy     := GetProcAddress(_LibHandle, 'deflateCopy');
  @deflateReset    := GetProcAddress(_LibHandle, 'deflateReset');
  @deflateParams   := GetProcAddress(_LibHandle, 'deflateParams');
  @deflateTune     := GetProcAddress(_LibHandle, 'deflateTune');
  @deflateBound    := GetProcAddress(_LibHandle, 'deflateBound');
  @deflatePending  := GetProcAddress(_LibHandle, 'deflatePending');
  @deflatePrime    := GetProcAddress(_LibHandle, 'deflatePrime');
  @deflateSetHeader := GetProcAddress(_LibHandle, 'deflateSetHeader');
  @inflateSetDictionary := GetProcAddress(_LibHandle, 'inflateSetDictionary');
  @inflateGetDictionary := GetProcAddress(_LibHandle, 'inflateGetDictionary');
  @inflateSync     := GetProcAddress(_LibHandle, 'inflateSync');
  @inflateCopy     := GetProcAddress(_LibHandle, 'inflateCopy');
  @inflateReset    := GetProcAddress(_LibHandle, 'inflateReset');
  @inflateReset2   := GetProcAddress(_LibHandle, 'inflateReset2');
  @inflatePrime    := GetProcAddress(_LibHandle, 'inflatePrime');
  @inflateMark     := GetProcAddress(_LibHandle, 'inflateMark');
  @inflateGetHeader := GetProcAddress(_LibHandle, 'inflateGetHeader');
  @inflateBack     := GetProcAddress(_LibHandle, 'inflateBack');
  @inflateBackEnd  := GetProcAddress(_LibHandle, 'inflateBackEnd');
  @zlibCompileFlags := GetProcAddress(_LibHandle, 'zlibCompileFlags');
  @compress        := GetProcAddress(_LibHandle, 'compress');
  @compress2       := GetProcAddress(_LibHandle, 'compress2');
  @compressBound   := GetProcAddress(_LibHandle, 'compressBound');
  @uncompress      := GetProcAddress(_LibHandle, 'uncompress');
  @uncompress2     := GetProcAddress(_LibHandle, 'uncompress2');
  @adler32         := GetProcAddress(_LibHandle, 'adler32');
  @adler32_z       := GetProcAddress(_LibHandle, 'adler32_z');
  @adler32_combine := GetProcAddress(_LibHandle, 'adler32_combine');
  @crc32           := GetProcAddress(_LibHandle, 'crc32');
  @crc32_z         := GetProcAddress(_LibHandle, 'crc32_z');
  @crc32_combine   := GetProcAddress(_LibHandle, 'crc32_combine');
  @crc32_combine_gen := GetProcAddress(_LibHandle, 'crc32_combine_gen');
  @crc32_combine_op := GetProcAddress(_LibHandle, 'crc32_combine_op');
  @gzopen          := GetProcAddress(_LibHandle, 'gzopen');
  @gzopen_w        := GetProcAddress(_LibHandle, 'gzopen_w');
  @gzdopen         := GetProcAddress(_LibHandle, 'gzdopen');
  @gzbuffer        := GetProcAddress(_LibHandle, 'gzbuffer');
  @gzsetparams     := GetProcAddress(_LibHandle, 'gzsetparams');
  @gzread          := GetProcAddress(_LibHandle, 'gzread');
  @gzfread         := GetProcAddress(_LibHandle, 'gzfread');
  @gzwrite         := GetProcAddress(_LibHandle, 'gzwrite');
  @gzfwrite        := GetProcAddress(_LibHandle, 'gzfwrite');
  @gzprintf        := GetProcAddress(_LibHandle, 'gzprintf');
  @gzputs          := GetProcAddress(_LibHandle, 'gzputs');
  @gzgets          := GetProcAddress(_LibHandle, 'gzgets');
  @gzputc          := GetProcAddress(_LibHandle, 'gzputc');
  @gzgetc          := GetProcAddress(_LibHandle, 'gzgetc');
  @gzgetc_         := GetProcAddress(_LibHandle, 'gzgetc_');
  @gzungetc        := GetProcAddress(_LibHandle, 'gzungetc');
  @gzflush         := GetProcAddress(_LibHandle, 'gzflush');
  @gzseek          := GetProcAddress(_LibHandle, 'gzseek');
  @gzrewind        := GetProcAddress(_LibHandle, 'gzrewind');
  @gztell          := GetProcAddress(_LibHandle, 'gztell');
  @gzoffset        := GetProcAddress(_LibHandle, 'gzoffset');
  @gzeof           := GetProcAddress(_LibHandle, 'gzeof');
  @gzdirect        := GetProcAddress(_LibHandle, 'gzdirect');
  @gzclose         := GetProcAddress(_LibHandle, 'gzclose');
  @gzclose_r       := GetProcAddress(_LibHandle, 'gzclose_r');
  @gzclose_w       := GetProcAddress(_LibHandle, 'gzclose_w');
  @gzerror         := GetProcAddress(_LibHandle, 'gzerror');
  @gzclearerr      := GetProcAddress(_LibHandle, 'gzclearerr');
  @unzOpen         := GetProcAddress(_LibHandle, 'unzOpen');
  @unzOpen64       := GetProcAddress(_LibHandle, 'unzOpen64');
  @unzOpen2        := GetProcAddress(_LibHandle, 'unzOpen2');
  @unzOpen2_64     := GetProcAddress(_LibHandle, 'unzOpen2_64');
  @unzClose        := GetProcAddress(_LibHandle, 'unzClose');
  @unzGetGlobalInfo := GetProcAddress(_LibHandle, 'unzGetGlobalInfo');
  @unzGetGlobalInfo64 := GetProcAddress(_LibHandle, 'unzGetGlobalInfo64');
  @unzGetGlobalComment := GetProcAddress(_LibHandle, 'unzGetGlobalComment');
  @unzGoToFirstFile := GetProcAddress(_LibHandle, 'unzGoToFirstFile');
  @unzGoToNextFile := GetProcAddress(_LibHandle, 'unzGoToNextFile');
  @unzLocateFile   := GetProcAddress(_LibHandle, 'unzLocateFile');
  @unzGetCurrentFileInfo := GetProcAddress(_LibHandle, 'unzGetCurrentFileInfo');
  @unzGetCurrentFileInfo64 := GetProcAddress(_LibHandle, 'unzGetCurrentFileInfo64');
  @unzGetCurrentFileZStreamPos64 := GetProcAddress(_LibHandle, 'unzGetCurrentFileZStreamPos64');
  @unzOpenCurrentFile := GetProcAddress(_LibHandle, 'unzOpenCurrentFile');
  @unzOpenCurrentFilePassword := GetProcAddress(_LibHandle, 'unzOpenCurrentFilePassword');
  @unzOpenCurrentFile2 := GetProcAddress(_LibHandle, 'unzOpenCurrentFile2');
  @unzOpenCurrentFile3 := GetProcAddress(_LibHandle, 'unzOpenCurrentFile3');
  @unzCloseCurrentFile := GetProcAddress(_LibHandle, 'unzCloseCurrentFile');
  @unzReadCurrentFile := GetProcAddress(_LibHandle, 'unzReadCurrentFile');
  @unztell         := GetProcAddress(_LibHandle, 'unztell');
  @unztell64       := GetProcAddress(_LibHandle, 'unztell64');
  @unzeof          := GetProcAddress(_LibHandle, 'unzeof');
  @unzGetLocalExtrafield := GetProcAddress(_LibHandle, 'unzGetLocalExtrafield');
  @unzGetFilePos   := GetProcAddress(_LibHandle, 'unzGetFilePos');
  @unzGoToFilePos  := GetProcAddress(_LibHandle, 'unzGoToFilePos');
  @unzGetFilePos64 := GetProcAddress(_LibHandle, 'unzGetFilePos64');
  @unzGoToFilePos64 := GetProcAddress(_LibHandle, 'unzGoToFilePos64');
  @unzStringFileNameCompare := GetProcAddress(_LibHandle, 'unzStringFileNameCompare');
  @zipOpen         := GetProcAddress(_LibHandle, 'zipOpen');
  @zipOpen64       := GetProcAddress(_LibHandle, 'zipOpen64');
  @zipOpen2        := GetProcAddress(_LibHandle, 'zipOpen2');
  @zipOpen2_64     := GetProcAddress(_LibHandle, 'zipOpen2_64');
  @zipOpenNewFileInZip := GetProcAddress(_LibHandle, 'zipOpenNewFileInZip');
  @zipOpenNewFileInZip64 := GetProcAddress(_LibHandle, 'zipOpenNewFileInZip64');
  @zipOpenNewFileInZip2 := GetProcAddress(_LibHandle, 'zipOpenNewFileInZip2');
  @zipOpenNewFileInZip2_64 := GetProcAddress(_LibHandle, 'zipOpenNewFileInZip2_64');
  @zipOpenNewFileInZip3 := GetProcAddress(_LibHandle, 'zipOpenNewFileInZip3');
  @zipOpenNewFileInZip3_64 := GetProcAddress(_LibHandle, 'zipOpenNewFileInZip3_64');
  @zipOpenNewFileInZip4_64 := GetProcAddress(_LibHandle, 'zipOpenNewFileInZip4_64');
  @zipWriteInFileInZip := GetProcAddress(_LibHandle, 'zipWriteInFileInZip');
  @zipCloseFileInZip := GetProcAddress(_LibHandle, 'zipCloseFileInZip');
  @zipCloseFileInZipRaw := GetProcAddress(_LibHandle, 'zipCloseFileInZipRaw');
  @zipCloseFileInZipRaw64 := GetProcAddress(_LibHandle, 'zipCloseFileInZipRaw64');
  @zipClose        := GetProcAddress(_LibHandle, 'zipClose');
  @zipRemoveExtraInfoBlock := GetProcAddress(_LibHandle, 'zipRemoveExtraInfoBlock');
  @deflateInit_    := GetProcAddress(_LibHandle, 'deflateInit_');
  @inflateInit_    := GetProcAddress(_LibHandle, 'inflateInit_');
  @deflateInit2_   := GetProcAddress(_LibHandle, 'deflateInit2_');
  @inflateInit2_   := GetProcAddress(_LibHandle, 'inflateInit2_');
  @inflateBackInit_ := GetProcAddress(_LibHandle, 'inflateBackInit_');

  Result := Assigned(@deflate) and Assigned(@unzOpen) and Assigned(@zipOpen);
end;

procedure UnloadZLibWAPI;
begin
  if _LibHandle <> NilHandle then
  begin
    FreeLibrary(_LibHandle);
    _LibHandle := NilHandle;
    // нулиране на всички function pointers
    @zlibVersion    := nil;  @deflate        := nil;  @deflateEnd     := nil;
    @inflate        := nil;  @inflateEnd     := nil;  @compress       := nil;
    @uncompress     := nil;  @adler32        := nil;  @crc32          := nil;
    @gzopen         := nil;  @gzclose        := nil;  @gzread         := nil;
    @gzwrite        := nil;  @unzOpen        := nil;  @unzClose       := nil;
    @zipOpen        := nil;  @zipClose       := nil;
    // ... достатъчно е за cleanup — останалите са nil по default
  end;
end;

function IsZLibWAPILoaded: Boolean;
begin
  Result := _LibHandle <> NilHandle;
end;

{$ENDIF} // not ZLIB_STATIC

// --- wrapper-и за deflateInit/inflateInit (еднакви и в двата режима) ---

{$IFDEF ZLIB_STATIC}
function deflateInit(var strm: z_stream; level: Integer): Integer;
begin
  Result := deflateInit_(strm, level, ZLIB_VERSION, SizeOf(z_stream));
end;

function deflateInit2(var strm: z_stream; level, method, windowBits, memLevel, strategy: Integer): Integer;
begin
  Result := deflateInit2_(strm, level, method, windowBits, memLevel, strategy, ZLIB_VERSION, SizeOf(z_stream));
end;

function inflateInit(var strm: z_stream): Integer;
begin
  Result := inflateInit_(strm, ZLIB_VERSION, SizeOf(z_stream));
end;

function inflateInit2(var strm: z_stream; windowBits: Integer): Integer;
begin
  Result := inflateInit2_(strm, windowBits, ZLIB_VERSION, SizeOf(z_stream));
end;

function inflateBackInit(var strm: z_stream; windowBits: Integer; window: PBytef): Integer;
begin
  Result := inflateBackInit_(strm, windowBits, window, ZLIB_VERSION, SizeOf(z_stream));
end;

{$ELSE}

function deflateInit(var strm: z_stream; level: Integer): Integer;
begin
  Result := deflateInit_(@strm, level, ZLIB_VERSION, SizeOf(z_stream));
end;

function deflateInit2(var strm: z_stream; level, method, windowBits, memLevel, strategy: Integer): Integer;
begin
  Result := deflateInit2_(@strm, level, method, windowBits, memLevel, strategy, ZLIB_VERSION, SizeOf(z_stream));
end;

function inflateInit(var strm: z_stream): Integer;
begin
  Result := inflateInit_(@strm, ZLIB_VERSION, SizeOf(z_stream));
end;

function inflateInit2(var strm: z_stream; windowBits: Integer): Integer;
begin
  Result := inflateInit2_(@strm, windowBits, ZLIB_VERSION, SizeOf(z_stream));
end;

function inflateBackInit(var strm: z_stream; windowBits: Integer; window: PBytef): Integer;
begin
  Result := inflateBackInit_(@strm, windowBits, window, ZLIB_VERSION, SizeOf(z_stream));
end;

{$ENDIF}

finalization
  {$IFNDEF ZLIB_STATIC}
  UnloadZLibWAPI;
  {$ENDIF}

end.

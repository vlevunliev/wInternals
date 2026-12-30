unit ZLib;
{
  ZLib.pas  -  zlib 1.3.2 bindings for Free Pascal / Lazarus (Windows x64, MSVC)
  ==============================================================================
  Self-contained unit: all types, constants and function declarations included.
  Links MSVC-compiled .obj files via MSVCRuntime.pas CRT compatibility layer.

  USAGE
  -----
  1. Compile zlib with build_msvc.bat (remembers the /GS- exception for inftrees.c):
       build_msvc.bat C:\libs\zlib-1.3.2  C:\MyProject\zlib_obj

  2. Compile stubs.asm:
       nasm -f win64 stubs.asm -o stubs.obj

  3. In your project set the .obj paths (see {$L} directives below) and add:
       uses ZLib;

  4. Compile with external linker:
       fpc -Xe myproject.lpr
     or in Lazarus: Project Options → Compiler Options → Additional: -Xe

  TYPES (Windows x64 LLP64 model)
  --------------------------------
    uLong = UInt32   (NOT 64-bit — Windows long is 32-bit even on x64)
    uInt  = UInt32
    long  = Int32
    off_t = Int32
    z_off_t = Int32
    z_off64_t = Int64

  Based on TheLazyTomcat/Bnd.ZLib binding (MPL 2.0).
  Types and declarations adapted for MSVC static .obj workflow.
}

{$MODE OBJFPC}
{$H+}

interface

{===============================================================================
    C primitive types  (Windows x64 LLP64)
===============================================================================}
type
  int      = Int32;
  pint      = ^int;
  long     = Int32;
  plong     = ^long;
//  ulong    = UInt32;
//  {$IFDEF FPC}pulong = ^ulong;{$ENDIF}
  unsigned = UInt32;
  punsigned = ^unsigned;
  size_t   = PtrUInt;
  off_t    = Int32;
  off64_t  = Int64;

  uInt     = UInt32;          puInt     = ^uInt;
  uLong    = UInt32;          puLong    = ^uLong;
  PPByte   = ^PByte;

{===============================================================================
    zlib types
===============================================================================}
type
  z_size_t   = size_t;
  z_off_t    = off_t;
  z_off64_t  = off64_t;
  z_crc_t    = UInt32;        pz_crc_t  = ^z_crc_t;

  alloc_func = function(opaque: Pointer; items, size: uInt): Pointer; cdecl;
  free_func  = procedure(opaque, address: Pointer); cdecl;

  internal_state = record end;

  z_stream_s = record
    next_in   : PByte;
    avail_in  : uInt;
    total_in  : uLong;
    next_out  : PByte;
    avail_out : uInt;
    total_out : uLong;
    msg       : PAnsiChar;
    state     : ^internal_state;
    zalloc    : alloc_func;
    zfree     : free_func;
    opaque    : Pointer;
    data_type : int;
    adler     : uLong;
    reserved  : uLong;
  end;
  z_stream  = z_stream_s;
  z_streamp = ^z_stream_s;

  gz_header_s = record
    text      : int;
    time      : uLong;
    xflags    : int;
    os        : int;
    extra     : PByte;
    extra_len : uInt;
    extra_max : uInt;
    name      : PByte;
    name_max  : uInt;
    comment   : PByte;
    comm_max  : uInt;
    hcrc      : int;
    done      : int;
  end;
  gz_header  = gz_header_s;
  gz_headerp = ^gz_header;

  in_func  = function(Ptr: Pointer; Buff: PPByte): unsigned; cdecl;
  out_func = function(Ptr: Pointer; Buff: PByte; Len: unsigned): int; cdecl;

  gzFile_s = record
    have : unsigned;
    next : PByte;
    pos  : z_off64_t;
  end;
  gzFile = ^gzFile_s;

{===============================================================================
    Constants
===============================================================================}
const
  ZLIB_VERSION         = AnsiString('1.3.2');
  ZLIB_VERNUM          = $1320;
  ZLIB_VER_MAJOR       = 1;
  ZLIB_VER_MINOR       = 3;
  ZLIB_VER_REVISION    = 2;
  ZLIB_VER_SUBREVISION = 0;

  MAX_MEM_LEVEL = 9;
  MAX_WBITS     = 15;
  DEF_MEM_LEVEL = 8;
  DEF_WBITS     = MAX_WBITS;

  WBITS_RAW  = -15;
  WBITS_ZLIB =  15;
  WBITS_GZIP =  31;

  // flush values
  Z_NO_FLUSH      = 0;
  Z_PARTIAL_FLUSH = 1;
  Z_SYNC_FLUSH    = 2;
  Z_FULL_FLUSH    = 3;
  Z_FINISH        = 4;
  Z_BLOCK         = 5;
  Z_TREES         = 6;

  // return codes
  Z_OK            =  0;
  Z_STREAM_END    =  1;
  Z_NEED_DICT     =  2;
  Z_ERRNO         = -1;
  Z_STREAM_ERROR  = -2;
  Z_DATA_ERROR    = -3;
  Z_MEM_ERROR     = -4;
  Z_BUF_ERROR     = -5;
  Z_VERSION_ERROR = -6;

  // compression levels
  Z_NO_COMPRESSION      =  0;
  Z_BEST_SPEED          =  1;
  Z_BEST_COMPRESSION    =  9;
  Z_DEFAULT_COMPRESSION = -1;

  // compression strategy
  Z_FILTERED         = 1;
  Z_HUFFMAN_ONLY     = 2;
  Z_RLE              = 3;
  Z_FIXED            = 4;
  Z_DEFAULT_STRATEGY = 0;

  // data_type values
  Z_BINARY  = 0;
  Z_TEXT    = 1;
  Z_ASCII   = Z_TEXT;
  Z_UNKNOWN = 2;

  Z_DEFLATED = 8;
  Z_NULL     = nil;

  // gzseek origins (mirrors SEEK_*)
  SEEK_SET = 0;
  SEEK_CUR = 1;
  SEEK_END = 2;

{===============================================================================
    zlib function declarations
===============================================================================}

// --- basic ---
function  zlibVersion: PAnsiChar; cdecl; external;
function  deflateInit(strm: z_streamp; level: int): int; inline;
function  deflate(strm: z_streamp; flush: int): int; cdecl; external;
function  deflateEnd(strm: z_streamp): int; cdecl; external;
function  inflateInit(strm: z_streamp): int; inline;
function  inflate(strm: z_streamp; flush: int): int; cdecl; external;
function  inflateEnd(strm: z_streamp): int; cdecl; external;

// --- advanced deflate ---
function  deflateInit2(strm: z_streamp; level, method, windowBits, memLevel, strategy: int): int; inline;
function  deflateSetDictionary(strm: z_streamp; dictionary: PByte; dictLength: uInt): int; cdecl; external;
function  deflateGetDictionary(strm: z_streamp; dictionary: PByte; dictLength: puInt): int; cdecl; external;
function  deflateCopy(dest, source: z_streamp): int; cdecl; external;
function  deflateReset(strm: z_streamp): int; cdecl; external;
function  deflateParams(strm: z_streamp; level, strategy: int): int; cdecl; external;
function  deflateTune(strm: z_streamp; good_length, max_lazy, nice_length, max_chain: int): int; cdecl; external;
function  deflateBound(strm: z_streamp; sourceLen: uLong): uLong; cdecl; external;
function  deflatePending(strm: z_streamp; pending: punsigned; bits: pint): int; cdecl; external;
function  deflatePrime(strm: z_streamp; bits, value: int): int; cdecl; external;
function  deflateSetHeader(strm: z_streamp; head: gz_headerp): int; cdecl; external;

// --- advanced inflate ---
function  inflateInit2(strm: z_streamp; windowBits: int): int; inline;
function  inflateSetDictionary(strm: z_streamp; dictionary: PByte; dictLength: uInt): int; cdecl; external;
function  inflateGetDictionary(strm: z_streamp; dictionary: PByte; dictLength: puInt): int; cdecl; external;
function  inflateSync(strm: z_streamp): int; cdecl; external;
function  inflateCopy(dest, source: z_streamp): int; cdecl; external;
function  inflateReset(strm: z_streamp): int; cdecl; external;
function  inflateReset2(strm: z_streamp; windowBits: int): int; cdecl; external;
function  inflatePrime(strm: z_streamp; bits, value: int): int; cdecl; external;
function  inflateMark(strm: z_streamp): long; cdecl; external;
function  inflateGetHeader(strm: z_streamp; head: gz_headerp): int; cdecl; external;
function  inflateBackInit(strm: z_streamp; windowBits: int; window: PByte): int; inline;
function  inflateBack(strm: z_streamp; in_f: in_func; in_desc: Pointer; out_f: out_func; out_desc: Pointer): int; cdecl; external;
function  inflateBackEnd(strm: z_streamp): int; cdecl; external;

// --- utility ---
function  zlibCompileFlags: uLong; cdecl; external;
function  compress(dest: PByte; destLen: puLong; source: PByte; sourceLen: uLong): int; cdecl; external;
function  compress2(dest: PByte; destLen: puLong; source: PByte; sourceLen: uLong; level: int): int; cdecl; external;
function  compressBound(sourceLen: uLong): uLong; cdecl; external;
function  uncompress(dest: PByte; destLen: puLong; source: PByte; sourceLen: uLong): int; cdecl; external;
function  uncompress2(dest: PByte; destLen: puLong; source: PByte; sourceLen: puLong): int; cdecl; external;

// --- gzip file access ---
function  gzopen(path: PAnsiChar; mode: PAnsiChar): gzFile; cdecl; external;
function  gzdopen(fd: int; mode: PAnsiChar): gzFile; cdecl; external;
function  gzbuffer(aFile: gzFile; size: unsigned): int; cdecl; external;
function  gzsetparams(aFile: gzFile; level, strategy: int): int; cdecl; external;
function  gzread(aFile: gzFile; buf: Pointer; len: unsigned): int; cdecl; external;
function  gzfread(buf: Pointer; size, nitems: z_size_t; aFile: gzFile): z_size_t; cdecl; external;
function  gzwrite(aFile: gzFile; buf: Pointer; len: unsigned): int; cdecl; external;
function  gzfwrite(buf: Pointer; size, nitems: z_size_t; aFile: gzFile): z_size_t; cdecl; external;
function  gzprintf(aFile: gzFile; format: PAnsiChar): int; cdecl; varargs; external;
function  gzputs(aFile: gzFile; s: PAnsiChar): int; cdecl; external;
function  gzgets(aFile: gzFile; buf: PAnsiChar; len: int): PAnsiChar; cdecl; external;
function  gzputc(aFile: gzFile; c: int): int; cdecl; external;
function  gzgetc(aFile: gzFile): int; cdecl; external;
function  gzungetc(c: int; aFile: gzFile): int; cdecl; external;
function  gzflush(aFile: gzFile; flush: int): int; cdecl; external;
function  gzseek(aFile: gzFile; offset: z_off_t; whence: int): z_off_t; cdecl; external;
function  gzrewind(aFile: gzFile): int; cdecl; external;
function  gztell(aFile: gzFile): z_off_t; cdecl; external;
function  gzoffset(aFile: gzFile): z_off_t; cdecl; external;
function  gzeof(aFile: gzFile): int; cdecl; external;
function  gzdirect(aFile: gzFile): int; cdecl; external;
function  gzclose(aFile: gzFile): int; cdecl; external;
function  gzclose_r(aFile: gzFile): int; cdecl; external;
function  gzclose_w(aFile: gzFile): int; cdecl; external;
function  gzerror(aFile: gzFile; errnum: pint): PAnsiChar; cdecl; external;
procedure gzclearerr(aFile: gzFile); cdecl; external;
function  gzopen_w(path: PWideChar; mode: PAnsiChar): gzFile; cdecl; external;

// --- checksum ---
function  adler32(adler: uLong; buf: PByte; len: uInt): uLong; cdecl; external;
function  adler32_z(adler: uLong; buf: PByte; len: z_size_t): uLong; cdecl; external;
function  adler32_combine(adler1, adler2: uLong; len2: z_off_t): uLong; cdecl; external;
function  adler32_combine64(adler1, adler2: uLong; len2: z_off64_t): uLong; cdecl; external;
function  crc32(crc: uLong; buf: PByte; len: uInt): uLong; cdecl; external;
function  crc32_z(crc: uLong; buf: PByte; len: z_size_t): uLong; cdecl; external;
function  crc32_combine(crc1, crc2: uLong; len2: z_off_t): uLong; cdecl; external;
function  crc32_combine64(crc1, crc2: uLong; len2: z_off64_t): uLong; cdecl; external;
function  crc32_combine_gen(len2: z_off_t): uLong; cdecl; external;
function  crc32_combine_gen64(len2: z_off64_t): uLong; cdecl; external;
function  crc32_combine_op(crc1, crc2, op: uLong): uLong; cdecl; external;

// --- internal init entry points (called by inline macros) ---
function  deflateInit_(strm: z_streamp; level: int; version: PAnsiChar; stream_size: int): int; cdecl; external;
function  inflateInit_(strm: z_streamp; version: PAnsiChar; stream_size: int): int; cdecl; external;
function  deflateInit2_(strm: z_streamp; level, method, windowBits, memLevel, strategy: int; version: PAnsiChar; stream_size: int): int; cdecl; external;
function  inflateInit2_(strm: z_streamp; windowBits: int; version: PAnsiChar; stream_size: int): int; cdecl; external;
function  inflateBackInit_(strm: z_streamp; windowBits: int; window: PByte; version: PAnsiChar; stream_size: int): int; cdecl; external;

// --- gzip 64-bit variants ---
function  gzgetc_(aFile: gzFile): int; cdecl; external;
function  gzopen64(path: PAnsiChar; mode: PAnsiChar): gzFile; cdecl; external;
function  gzseek64(aFile: gzFile; offset: z_off64_t; whence: int): z_off64_t; cdecl; external;
function  gztell64(aFile: gzFile): z_off64_t; cdecl; external;
function  gzoffset64(aFile: gzFile): z_off64_t; cdecl; external;

// --- undocumented ---
function  zError(errnum: int): PAnsiChar; cdecl; external;
function  inflateSyncPoint(strm: z_streamp): int; cdecl; external;
function  get_crc_table: pz_crc_t; cdecl; external;
function  inflateUndermine(strm: z_streamp; subvert: int): int; cdecl; external;
function  inflateValidate(strm: z_streamp; check: int): int; cdecl; external;
function  inflateCodesUsed(strm: z_streamp): ulong; cdecl; external;
function  inflateResetKeep(strm: z_streamp): int; cdecl; external;
function  deflateResetKeep(strm: z_streamp): int; cdecl; external;

{===============================================================================
    Implementation
===============================================================================}
implementation

uses MSVCRuntime;

{===============================================================================
    Object file linking
    Adjust paths to match your build output directory.
    Compile order matters for symbol resolution.
    NOTE: inftrees.obj MUST be compiled with /GS- (see build_msvc.bat)
===============================================================================}
{$L obj\stubs.obj}
{$L obj\zutil.obj}
{$L obj\adler32.obj}
{$L obj\crc32.obj}
{$L obj\compress.obj}
{$L obj\uncompr.obj}
{$L obj\deflate.obj}
{$L obj\trees.obj}
{$L obj\inflate.obj}
{$L obj\inftrees.obj}
{$L obj\inffast.obj}
{$L obj\infback.obj}
{$L obj\gzclose.obj}
{$L obj\gzlib.obj}
{$L obj\gzread.obj}
{$L obj\gzwrite.obj}

{===============================================================================
    GZ POSIX I/O stubs
    gz* functions use low-level POSIX file I/O (_open/_close/_read/_write).
    Forward to msvcrt.dll / ucrtbase.dll.
    MSVCRuntime already covers: strlen, memmove, memchr, strerror,
    vsnprintf, snprintf, memmove, etc.
===============================================================================}
const
  crtlib  = 'msvcrt.dll';
  ucrtlib = 'ucrtbase.dll';

// POSIX file descriptors
function  open(path: PAnsiChar; flags: Integer): Integer;               cdecl; external crtlib  name '_open';
function  close(fd: Integer): Integer;                                   cdecl; external crtlib  name '_close';
function  read(fd: Integer; buf: Pointer; count: Cardinal): Integer;    cdecl; external crtlib  name '_read';
function  write(fd: Integer; buf: Pointer; count: Cardinal): Integer;   cdecl; external crtlib  name '_write';
function  lseek(fd: Integer; offset: LongInt; origin: Integer): LongInt; cdecl; external crtlib name '_lseek';
function  _lseeki64(fd: Integer; offset: Int64; origin: Integer): Int64; cdecl; external crtlib name '_lseeki64';

// Wide-char open (used by gzopen_w on Windows)
function  _wopen(path: PWideChar; flags: Integer): Integer;             cdecl; external crtlib  name '_wopen';

// Wide-char to multibyte conversion
function  wcstombs(dest: PAnsiChar; src: PWideChar; count: NativeUInt): NativeUInt; cdecl; external crtlib name 'wcstombs';

// Universal CRT formatted output (VS2015+ — used by gzprintf/gzwrite internally)
// Signature: __stdio_common_vsprintf(options, str, len, format, locale, arglist)
function  __stdio_common_vsprintf(options: UInt64; str: PAnsiChar; len: NativeUInt;
            fmt: PAnsiChar; locale: Pointer; args: Pointer): Integer;  cdecl; external ucrtlib name '__stdio_common_vsprintf';

{===============================================================================
    Inline macro implementations
    These correspond to zlib.h macros that call the versioned _() variants.
===============================================================================}
function deflateInit(strm: z_streamp; level: int): int;
begin
  Result := deflateInit_(strm, level, PAnsiChar(ZLIB_VERSION), SizeOf(z_stream_s));
end;

function inflateInit(strm: z_streamp): int;
begin
  Result := inflateInit_(strm, PAnsiChar(ZLIB_VERSION), SizeOf(z_stream_s));
end;

function deflateInit2(strm: z_streamp; level, method, windowBits, memLevel, strategy: int): int;
begin
  Result := deflateInit2_(strm, level, method, windowBits, memLevel, strategy,
                          PAnsiChar(ZLIB_VERSION), SizeOf(z_stream_s));
end;

function inflateInit2(strm: z_streamp; windowBits: int): int;
begin
  Result := inflateInit2_(strm, windowBits, PAnsiChar(ZLIB_VERSION), SizeOf(z_stream_s));
end;

function inflateBackInit(strm: z_streamp; windowBits: int; window: PByte): int;
begin
  Result := inflateBackInit_(strm, windowBits, window, PAnsiChar(ZLIB_VERSION), SizeOf(z_stream_s));
end;

end.

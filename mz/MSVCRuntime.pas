unit MSVCRuntime;
{
  MSVCRuntime.pas  -  MSVC x64 CRT compatibility layer for Free Pascal / Lazarus
  ================================================================================
  Tier 1  ASM (stubs.obj)    : __chkstk, __security_cookie data symbol
  Tier 2  Pascal -> FPC RTL  : malloc/free, mem*, str* functions
  Tier 3  JMP thunks         : CRT/POSIX functions forwarded to msvcrt.dll
                               (JMP thunks required — plain 'external dll' does
                               NOT generate COFF-visible linker symbols)
}

{$MODE OBJFPC}
{$H+}
{$CALLING CDECL}

interface
implementation

uses Windows, SysUtils;

// ============================================================
// TIER 1 - ASM OBJECT  (stubs.obj)
// ============================================================
{$L obj\stubs.obj}

var
  __security_cookie: QWord; external name '__security_cookie';

// ============================================================
// TIER 1 - SECURITY COOKIE
// ============================================================

procedure __report_gsfailure(cookie: QWord); cdecl; forward;

procedure __security_init_cookie; cdecl; public name '__security_init_cookie';
var ft: FILETIME; t: QWord;
begin
  GetSystemTimeAsFileTime(ft);
  t := (QWord(ft.dwHighDateTime) shl 32) or QWord(ft.dwLowDateTime);
  __security_cookie := QWord($BB40E64E2B9A0375)
                        xor t
                        xor (QWord(GetCurrentProcessId) shl 17)
                        xor (QWord(GetCurrentThreadId)  shl  5);
  if __security_cookie = QWord($BB40E64E2B9A0375) then
    __security_cookie := QWord($DEADBEEFCAFEBABE);
end;

procedure __security_check_cookie(cookie: QWord); cdecl; public name '__security_check_cookie';
begin
  if cookie <> __security_cookie then __report_gsfailure(cookie);
end;

procedure __report_gsfailure(cookie: QWord); cdecl; public name '__report_gsfailure';
begin
  Halt(1);
end;

function __GSHandlerCheck(ExcRecord, EstFrame, CtxRecord, DispCtx: Pointer): Integer;
  cdecl; public name '__GSHandlerCheck';
begin
  Result := 1;
end;

procedure __report_rangecheckfailure; cdecl; public name '__report_rangecheckfailure';
begin
  Halt(1);
end;

// ============================================================
// TIER 1 - CRT INIT STUBS
// ============================================================

function _CRT_INIT(hInst: Pointer; reason: DWORD; reserved: Pointer): BOOL;
  cdecl; public name '_CRT_INIT';
begin Result := True; end;

procedure _initterm(pfbegin, pfend: Pointer); cdecl; public name '_initterm';
begin end;

function _initterm_e(pfbegin, pfend: Pointer): Integer; cdecl; public name '_initterm_e';
begin Result := 0; end;

procedure _crt__exit(code: Integer); cdecl; public name '_exit';
begin Halt(code); end;

procedure _crt_exit(code: Integer); cdecl; public name 'exit';
begin Halt(code); end;

procedure abort; cdecl; public name 'abort';
begin Halt(3); end;

var _errno_val: Integer = 0;

function _errno: PInteger; cdecl; public name '_errno';
begin Result := @_errno_val; end;

// ============================================================
// TIER 2 - HEAP
// ============================================================

function malloc(size: NativeUInt): Pointer; cdecl; public name 'malloc';
begin
  if size = 0 then size := 1;
  Result := GetMem(size);
end;

procedure free(p: Pointer); cdecl; public name 'free';
begin
  if p <> nil then FreeMem(p);
end;

function realloc(p: Pointer; size: NativeUInt): Pointer; cdecl; public name 'realloc';
begin
  if p = nil   then begin Result := malloc(size); System.Exit; end;
  if size = 0  then begin free(p); Result := nil; System.Exit; end;
  Result := p;
  ReallocMem(Result, size);
end;

function calloc(count, size: NativeUInt): Pointer; cdecl; public name 'calloc';
var total: NativeUInt;
begin
  total := count * size;
  Result := malloc(total);
  if Result <> nil then FillChar(Result^, total, 0);
end;

function _expand(p: Pointer; size: NativeUInt): Pointer; cdecl; public name '_expand';
begin Result := nil; end;

function _msize(p: Pointer): NativeUInt; cdecl; public name '_msize';
begin Result := MemSize(p); end;

// ============================================================
// TIER 2 - MEMORY
// ============================================================

function memset(dest: Pointer; val: Integer; count: NativeUInt): Pointer;
  cdecl; public name 'memset';
begin FillChar(dest^, count, Byte(val)); Result := dest; end;

function memcpy(dest, src: Pointer; count: NativeUInt): Pointer;
  cdecl; public name 'memcpy';
begin Move(src^, dest^, count); Result := dest; end;

function memmove(dest, src: Pointer; count: NativeUInt): Pointer;
  cdecl; public name 'memmove';
begin Move(src^, dest^, count); Result := dest; end;

function memcmp(p1, p2: Pointer; count: NativeUInt): Integer;
  cdecl; public name 'memcmp';
var b1, b2: PByte; i: NativeUInt;
begin
  b1 := p1; b2 := p2; Result := 0;
  for i := 0 to count - 1 do
  begin
    if b1^ < b2^ then begin Result := -1; System.Exit; end;
    if b1^ > b2^ then begin Result :=  1; System.Exit; end;
    Inc(b1); Inc(b2);
  end;
end;

function memchr(p: Pointer; c: Integer; count: NativeUInt): Pointer;
  cdecl; public name 'memchr';
var pb: PByte; i: NativeUInt;
begin
  pb := p;
  for i := 0 to count - 1 do
  begin
    if pb^ = Byte(c) then begin Result := pb; System.Exit; end;
    Inc(pb);
  end;
  Result := nil;
end;

// ============================================================
// TIER 2 - STRING
// ============================================================

// ВНИМАНИЕ: Pascal е case-insensitive — в тяло на функция 'strlen'
// идентификаторът StrLen е САМАТА функция (безкрайна рекурсия ->
// stack overflow при първото gz* извикване). Затова ръчна реализация
// и различно Pascal име.
function c_strlen(s: PAnsiChar): NativeUInt; cdecl; public name 'strlen';
begin
  Result := 0;
  if s = nil then Exit;
  while s[Result] <> #0 do Inc(Result);
end;

function strcpy(dest, src: PAnsiChar): PAnsiChar; cdecl; public name 'strcpy';
begin StrCopy(dest, src); Result := dest; end;

function strncpy(dest, src: PAnsiChar; count: NativeUInt): PAnsiChar;
  cdecl; public name 'strncpy';
var i: NativeUInt;
begin
  i := 0;
  while (i < count) and (src[i] <> #0) do begin dest[i] := src[i]; Inc(i); end;
  while i < count do begin dest[i] := #0; Inc(i); end;
  Result := dest;
end;

// Същият капан: StrCat в тялото = самата функция. Ръчна реализация.
function c_strcat(dest, src: PAnsiChar): PAnsiChar; cdecl; public name 'strcat';
var d: PAnsiChar;
begin
  d := dest;
  while d^ <> #0 do Inc(d);
  while src^ <> #0 do begin d^ := src^; Inc(d); Inc(src); end;
  d^ := #0;
  Result := dest;
end;

function strncat(dest, src: PAnsiChar; count: NativeUInt): PAnsiChar;
  cdecl; public name 'strncat';
var d: PAnsiChar; i: NativeUInt;
begin
  d := dest + StrLen(dest); i := 0;
  while (i < count) and (src[i] <> #0) do begin d[i] := src[i]; Inc(i); end;
  d[i] := #0;
  Result := dest;
end;

function strcmp(s1, s2: PAnsiChar): Integer; cdecl; public name 'strcmp';
begin Result := StrComp(s1, s2); end;

function strncmp(s1, s2: PAnsiChar; count: NativeUInt): Integer;
  cdecl; public name 'strncmp';
begin Result := StrLComp(s1, s2, count); end;

function _stricmp(s1, s2: PAnsiChar): Integer; cdecl; public name '_stricmp';
begin Result := StrIComp(s1, s2); end;

function _strnicmp(s1, s2: PAnsiChar; n: NativeUInt): Integer;
  cdecl; public name '_strnicmp';
begin Result := StrLIComp(s1, s2, n); end;

function strchr(s: PAnsiChar; c: Integer): PAnsiChar; cdecl; public name 'strchr';
begin Result := StrScan(s, AnsiChar(c)); end;

function strrchr(s: PAnsiChar; c: Integer): PAnsiChar; cdecl; public name 'strrchr';
begin Result := StrRScan(s, AnsiChar(c)); end;

function strstr(haystack, needle: PAnsiChar): PAnsiChar; cdecl; public name 'strstr';
begin Result := StrPos(haystack, needle); end;

function _strdup(s: PAnsiChar): PAnsiChar; cdecl; public name '_strdup';
begin Result := StrNew(s); end;

function strdup(s: PAnsiChar): PAnsiChar; cdecl; public name 'strdup';
begin Result := StrNew(s); end;

function strerror(errnum: Integer): PAnsiChar; cdecl; public name 'strerror';
begin Result := 'error'; end;

// ============================================================
// TIER 3 - JMP THUNKS  (msvcrt.dll / ucrtbase.dll)
//
// Plain 'external dll name' in implementation section does NOT
// generate a globally visible COFF symbol that ld.exe can use to
// satisfy references in MSVC-compiled .obj files.
// JMP thunks with 'public name' DO generate such symbols.
// ============================================================

{$STACKFRAMES OFF}

const
  _crt  = 'msvcrt.dll';
  _ucrt = 'ucrtbase.dll';

// --- STDIO ---
procedure _i_fopen;    cdecl; external _crt name 'fopen';
procedure fopen;    cdecl; public name 'fopen';    assembler; nostackframe; asm jmp _i_fopen    end;

procedure _i_fclose;   cdecl; external _crt name 'fclose';
procedure fclose;   cdecl; public name 'fclose';   assembler; nostackframe; asm jmp _i_fclose   end;

procedure _i_fread;    cdecl; external _crt name 'fread';
procedure fread;    cdecl; public name 'fread';    assembler; nostackframe; asm jmp _i_fread    end;

procedure _i_fwrite;   cdecl; external _crt name 'fwrite';
procedure fwrite;   cdecl; public name 'fwrite';   assembler; nostackframe; asm jmp _i_fwrite   end;

procedure _i_fseek;    cdecl; external _crt name 'fseek';
procedure fseek;    cdecl; public name 'fseek';    assembler; nostackframe; asm jmp _i_fseek    end;

procedure _i_fseeki64; cdecl; external _ucrt name '_fseeki64';
procedure _fseeki64; cdecl; public name '_fseeki64'; assembler; nostackframe; asm jmp _i_fseeki64 end;

procedure _i_ftell;    cdecl; external _crt name 'ftell';
procedure ftell;    cdecl; public name 'ftell';    assembler; nostackframe; asm jmp _i_ftell    end;

procedure _i_ftelli64; cdecl; external _ucrt name '_ftelli64';
procedure _ftelli64; cdecl; public name '_ftelli64'; assembler; nostackframe; asm jmp _i_ftelli64 end;

procedure _i_rewind;   cdecl; external _crt name 'rewind';
procedure rewind;   cdecl; public name 'rewind';   assembler; nostackframe; asm jmp _i_rewind   end;

procedure _i_feof;     cdecl; external _crt name 'feof';
procedure feof;     cdecl; public name 'feof';     assembler; nostackframe; asm jmp _i_feof     end;

procedure _i_ferror;   cdecl; external _crt name 'ferror';
procedure ferror;   cdecl; public name 'ferror';   assembler; nostackframe; asm jmp _i_ferror   end;

procedure _i_clearerr; cdecl; external _crt name 'clearerr';
procedure clearerr; cdecl; public name 'clearerr'; assembler; nostackframe; asm jmp _i_clearerr end;

procedure _i_fflush;   cdecl; external _crt name 'fflush';
procedure fflush;   cdecl; public name 'fflush';   assembler; nostackframe; asm jmp _i_fflush   end;

procedure _i_fgetc;    cdecl; external _crt name 'fgetc';
procedure fgetc;    cdecl; public name 'fgetc';    assembler; nostackframe; asm jmp _i_fgetc    end;

procedure _i_fputc;    cdecl; external _crt name 'fputc';
procedure fputc;    cdecl; public name 'fputc';    assembler; nostackframe; asm jmp _i_fputc    end;

procedure _i_fgets;    cdecl; external _crt name 'fgets';
procedure fgets;    cdecl; public name 'fgets';    assembler; nostackframe; asm jmp _i_fgets    end;

procedure _i_fputs;    cdecl; external _crt name 'fputs';
procedure fputs;    cdecl; public name 'fputs';    assembler; nostackframe; asm jmp _i_fputs    end;

procedure _i_ungetc;   cdecl; external _crt name 'ungetc';
procedure ungetc;   cdecl; public name 'ungetc';   assembler; nostackframe; asm jmp _i_ungetc   end;

procedure _i_printf;   cdecl; external _crt name 'printf';
procedure printf;   cdecl; public name 'printf';   assembler; nostackframe; asm jmp _i_printf   end;

procedure _i_fprintf;  cdecl; external _crt name 'fprintf';
procedure fprintf;  cdecl; public name 'fprintf';  assembler; nostackframe; asm jmp _i_fprintf  end;

procedure _i_sprintf;  cdecl; external _crt name 'sprintf';
procedure sprintf;  cdecl; public name 'sprintf';  assembler; nostackframe; asm jmp _i_sprintf  end;

// След rebuild с /D_NO_CRT_STDIO_INLINE тези thunk-ове носят целия
// snprintf трафик на gz* слоя. msvcrt _snprintf: без NUL при overflow,
// връща -1 вместо нужната дължина — буферът на gzprintf е 8KB default.
procedure _i_snprintf; cdecl; external _crt name '_snprintf';
procedure snprintf; cdecl; public name 'snprintf'; assembler; nostackframe; asm jmp _i_snprintf end;
procedure _snprintf; cdecl; public name '_snprintf'; assembler; nostackframe; asm jmp _i_snprintf end;

procedure _i_sscanf;   cdecl; external _crt name 'sscanf';
procedure sscanf;   cdecl; public name 'sscanf';   assembler; nostackframe; asm jmp _i_sscanf   end;

procedure _i_vsprintf; cdecl; external _crt name 'vsprintf';
procedure vsprintf; cdecl; public name 'vsprintf'; assembler; nostackframe; asm jmp _i_vsprintf end;

procedure _i_vsnprintf; cdecl; external _crt name '_vsnprintf';
procedure vsnprintf; cdecl; public name 'vsnprintf'; assembler; nostackframe; asm jmp _i_vsnprintf end;

procedure _i_vfprintf; cdecl; external _crt name 'vfprintf';
procedure vfprintf; cdecl; public name 'vfprintf'; assembler; nostackframe; asm jmp _i_vfprintf end;

procedure _i_vprintf;  cdecl; external _crt name 'vprintf';
procedure vprintf;  cdecl; public name 'vprintf';  assembler; nostackframe; asm jmp _i_vprintf  end;

procedure _i_acrt_iob; cdecl; external _ucrt name '__acrt_iob_func';
procedure __acrt_iob_func; cdecl; public name '__acrt_iob_func'; assembler; nostackframe; asm jmp _i_acrt_iob end;

// ucrtbase __stdio_common_vsprintf  (VS2015+ gzwrite uses this internally)
procedure _i_stdio_csv; cdecl; external _ucrt name '__stdio_common_vsprintf';
procedure __stdio_common_vsprintf; cdecl; public name '__stdio_common_vsprintf'; assembler; nostackframe; asm jmp _i_stdio_csv end;

// --- POSIX FILE I/O  (gz* functions) ---
procedure _i_open;     cdecl; external _crt name '_open';
procedure open;     cdecl; public name 'open';     assembler; nostackframe; asm jmp _i_open     end;

procedure _i_close;    cdecl; external _crt name '_close';
procedure close;    cdecl; public name 'close';    assembler; nostackframe; asm jmp _i_close    end;

procedure _i_read;     cdecl; external _crt name '_read';
procedure read;     cdecl; public name 'read';     assembler; nostackframe; asm jmp _i_read     end;

procedure _i_write;    cdecl; external _crt name '_write';
procedure write;    cdecl; public name 'write';    assembler; nostackframe; asm jmp _i_write    end;

procedure _i_lseek;    cdecl; external _crt name '_lseek';
procedure lseek;    cdecl; public name 'lseek';    assembler; nostackframe; asm jmp _i_lseek    end;

procedure _i_lseeki64; cdecl; external _crt name '_lseeki64';
procedure _lseeki64; cdecl; public name '_lseeki64'; assembler; nostackframe; asm jmp _i_lseeki64 end;

procedure _i_wopen;    cdecl; external _crt name '_wopen';
procedure _wopen;   cdecl; public name '_wopen';   assembler; nostackframe; asm jmp _i_wopen    end;

procedure _i_wcstombs; cdecl; external _crt name 'wcstombs';
procedure wcstombs; cdecl; public name 'wcstombs'; assembler; nostackframe; asm jmp _i_wcstombs end;

// --- MATH ---
procedure _i_sin;   cdecl; external _crt name 'sin';
procedure sin;   cdecl; public name 'sin';   assembler; nostackframe; asm jmp _i_sin   end;
procedure _i_cos;   cdecl; external _crt name 'cos';
procedure cos;   cdecl; public name 'cos';   assembler; nostackframe; asm jmp _i_cos   end;
procedure _i_tan;   cdecl; external _crt name 'tan';
procedure tan;   cdecl; public name 'tan';   assembler; nostackframe; asm jmp _i_tan   end;
procedure _i_asin;  cdecl; external _crt name 'asin';
procedure asin;  cdecl; public name 'asin';  assembler; nostackframe; asm jmp _i_asin  end;
procedure _i_acos;  cdecl; external _crt name 'acos';
procedure acos;  cdecl; public name 'acos';  assembler; nostackframe; asm jmp _i_acos  end;
procedure _i_atan;  cdecl; external _crt name 'atan';
procedure atan;  cdecl; public name 'atan';  assembler; nostackframe; asm jmp _i_atan  end;
procedure _i_atan2; cdecl; external _crt name 'atan2';
procedure atan2; cdecl; public name 'atan2'; assembler; nostackframe; asm jmp _i_atan2 end;
procedure _i_sqrt;  cdecl; external _crt name 'sqrt';
procedure sqrt;  cdecl; public name 'sqrt';  assembler; nostackframe; asm jmp _i_sqrt  end;
procedure _i_pow;   cdecl; external _crt name 'pow';
procedure pow;   cdecl; public name 'pow';   assembler; nostackframe; asm jmp _i_pow   end;
procedure _i_exp;   cdecl; external _crt name 'exp';
procedure exp;   cdecl; public name 'exp';   assembler; nostackframe; asm jmp _i_exp   end;
procedure _i_log;   cdecl; external _crt name 'log';
procedure log;   cdecl; public name 'log';   assembler; nostackframe; asm jmp _i_log   end;
procedure _i_log10; cdecl; external _crt name 'log10';
procedure log10; cdecl; public name 'log10'; assembler; nostackframe; asm jmp _i_log10 end;
procedure _i_fabs;  cdecl; external _crt name 'fabs';
procedure fabs;  cdecl; public name 'fabs';  assembler; nostackframe; asm jmp _i_fabs  end;
procedure _i_floor; cdecl; external _crt name 'floor';
procedure floor; cdecl; public name 'floor'; assembler; nostackframe; asm jmp _i_floor end;
procedure _i_ceil;  cdecl; external _crt name 'ceil';
procedure ceil;  cdecl; public name 'ceil';  assembler; nostackframe; asm jmp _i_ceil  end;
procedure _i_fmod;  cdecl; external _crt name 'fmod';
procedure fmod;  cdecl; public name 'fmod';  assembler; nostackframe; asm jmp _i_fmod  end;
procedure _i_ldexp; cdecl; external _crt name 'ldexp';
procedure ldexp; cdecl; public name 'ldexp'; assembler; nostackframe; asm jmp _i_ldexp end;
procedure _i_frexp; cdecl; external _crt name 'frexp';
procedure frexp; cdecl; public name 'frexp'; assembler; nostackframe; asm jmp _i_frexp end;
procedure _i_modf;  cdecl; external _crt name 'modf';
procedure modf;  cdecl; public name 'modf';  assembler; nostackframe; asm jmp _i_modf  end;
procedure _i_abs;   cdecl; external _crt name 'abs';
procedure abs;   cdecl; public name 'abs';   assembler; nostackframe; asm jmp _i_abs   end;
procedure _i_labs;  cdecl; external _crt name 'labs';
procedure labs;  cdecl; public name 'labs';  assembler; nostackframe; asm jmp _i_labs  end;
procedure _i_fma;   cdecl; external _ucrt name 'fma';
procedure fma;   cdecl; public name 'fma';   assembler; nostackframe; asm jmp _i_fma   end;

// --- CONVERSION ---
procedure _i_atoi;   cdecl; external _crt name 'atoi';
procedure atoi;   cdecl; public name 'atoi';   assembler; nostackframe; asm jmp _i_atoi   end;
procedure _i_atol;   cdecl; external _crt name 'atol';
procedure atol;   cdecl; public name 'atol';   assembler; nostackframe; asm jmp _i_atol   end;
procedure _i_atof;   cdecl; external _crt name 'atof';
procedure atof;   cdecl; public name 'atof';   assembler; nostackframe; asm jmp _i_atof   end;
procedure _i_strtol; cdecl; external _crt name 'strtol';
procedure strtol; cdecl; public name 'strtol'; assembler; nostackframe; asm jmp _i_strtol end;
procedure _i_strtoul; cdecl; external _crt name 'strtoul';
procedure strtoul; cdecl; public name 'strtoul'; assembler; nostackframe; asm jmp _i_strtoul end;
procedure _i_strtod; cdecl; external _crt name 'strtod';
procedure strtod; cdecl; public name 'strtod'; assembler; nostackframe; asm jmp _i_strtod end;
procedure _i_itoa;   cdecl; external _crt name '_itoa';
procedure _itoa;  cdecl; public name '_itoa';  assembler; nostackframe; asm jmp _i_itoa   end;
procedure _i_ltoa;   cdecl; external _crt name '_ltoa';
procedure _ltoa;  cdecl; public name '_ltoa';  assembler; nostackframe; asm jmp _i_ltoa   end;

// --- MISC ---
procedure _i_qsort;   cdecl; external _crt name 'qsort';
procedure qsort;   cdecl; public name 'qsort';   assembler; nostackframe; asm jmp _i_qsort   end;
procedure _i_bsearch; cdecl; external _crt name 'bsearch';
procedure bsearch; cdecl; public name 'bsearch'; assembler; nostackframe; asm jmp _i_bsearch end;

// --- TIME / RANDOM  (zip.c needs these) ---
procedure _i_time64;  cdecl; external _crt name '_time64';
procedure _time64;  cdecl; public name '_time64';  assembler; nostackframe; asm jmp _i_time64  end;
procedure _i_time32;  cdecl; external _crt name '_time32';
procedure _time32;  cdecl; public name '_time32';  assembler; nostackframe; asm jmp _i_time32  end;
procedure _i_clock;   cdecl; external _crt name 'clock';
procedure clock;    cdecl; public name 'clock';    assembler; nostackframe; asm jmp _i_clock   end;
procedure _i_srand;   cdecl; external _crt name 'srand';
procedure srand;    cdecl; public name 'srand';    assembler; nostackframe; asm jmp _i_srand   end;
procedure _i_rand;    cdecl; external _crt name 'rand';
procedure rand;     cdecl; public name 'rand';     assembler; nostackframe; asm jmp _i_rand    end;

// _wassert  (debug assertion failure — zip.c uses it when compiled with NDEBUG not set)
procedure _i_wassert; cdecl; external _crt name '_wassert';
procedure _wassert; cdecl; public name '_wassert'; assembler; nostackframe; asm jmp _i_wassert end;

// --- SETJMP / LONGJMP  (libpng, libjpeg, zip.c) ---
procedure _i_setjmp;    cdecl; external _crt name 'setjmp';
procedure setjmp;    cdecl; public name 'setjmp';    assembler; nostackframe; asm jmp _i_setjmp    end;
procedure _i__setjmp;   cdecl; external _crt name '_setjmp';
procedure _setjmp;   cdecl; public name '_setjmp';   assembler; nostackframe; asm jmp _i__setjmp   end;
procedure _i_setjmpex;  cdecl; external _crt name '_setjmpex';
procedure _setjmpex; cdecl; public name '_setjmpex'; assembler; nostackframe; asm jmp _i_setjmpex  end;
procedure _i_longjmp;   cdecl; external _crt name 'longjmp';
procedure longjmp;   cdecl; public name 'longjmp';   assembler; nostackframe; asm jmp _i_longjmp   end;

{$STACKFRAMES ON}

// ============================================================
initialization
  __security_init_cookie;
end.

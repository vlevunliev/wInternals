unit iowin32_new;
{
  Direct Win32 IO helpers for minizip_zip / minizip_unzip.
  No portability layer, no callbacks — CreateFile/ReadFile/WriteFile/
  SetFilePointer directly. Supports 64-bit file positions via the
  high-DWORD variant of SetFilePointer (kernel32, all Win versions).
}
{$mode objfpc}{$H+}
interface
uses Windows;

{ path е в UTF-8 }
function W32Open(const path: PAnsiChar; forWrite: Boolean): THandle;
function W32Read(h: THandle; buf: Pointer; size: Cardinal): Boolean;
function W32ReadCount(h: THandle; buf: Pointer; size: Cardinal): Cardinal;
function W32Write(h: THandle; const buf: Pointer; size: Cardinal): Boolean;
function W32Tell(h: THandle): Int64;
function W32Seek(h: THandle; offset: Int64; method: DWORD): Boolean;
function W32SeekB(h: THandle; offset: Int64; origin: Integer): LongInt;

implementation

function W32Open(const path: PAnsiChar; forWrite: Boolean): THandle;
var disp, access: DWORD;
begin
  if forWrite then disp := CREATE_ALWAYS else disp := OPEN_EXISTING;
  access := GENERIC_READ;
  if forWrite then access := access or GENERIC_WRITE;   // архив само за четене се отваря
  Result := CreateFileW(PWideChar(UTF8Decode(RawByteString(path))), access,
                        FILE_SHARE_READ, nil, disp,
                        FILE_ATTRIBUTE_NORMAL, 0);
end;

function W32Read(h: THandle; buf: Pointer; size: Cardinal): Boolean;
var rd: DWORD;
begin
  Result := ReadFile(h, buf^, size, rd, nil) and (rd = size);
end;

function W32ReadCount(h: THandle; buf: Pointer; size: Cardinal): Cardinal;
var rd: DWORD;
begin
  if ReadFile(h, buf^, size, rd, nil) then Result := rd else Result := 0;
end;

function W32Write(h: THandle; const buf: Pointer; size: Cardinal): Boolean;
var written: DWORD;
begin
  Result := WriteFile(h, buf^, size, written, nil) and (written = size);
end;

function W32Tell(h: THandle): Int64;
var hiDW: DWORD;
    loDW: DWORD;
begin
  hiDW := 0;
  loDW := SetFilePointer(h, 0, @hiDW, FILE_CURRENT);
  Result := Int64(loDW) or (Int64(hiDW) shl 32);
end;

function W32Seek(h: THandle; offset: Int64; method: DWORD): Boolean;
var loDW, hiDW, res: DWORD;
begin
  loDW := DWORD(offset and $FFFFFFFF);
  hiDW := DWORD(Int64(offset) shr 32);
  res  := SetFilePointer(h, Integer(loDW), @hiDW, method);
  Result := (res <> DWORD(-1)) or (GetLastError = NO_ERROR);
end;

function W32SeekB(h: THandle; offset: Int64; origin: Integer): LongInt;
begin
  if W32Seek(h, offset, DWORD(origin)) then Result := 0 else Result := -1;
end;

end.

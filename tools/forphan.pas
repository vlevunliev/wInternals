program forphan;
{ Намира осиротели файлове в C:\Windows\Installer: кеширани .msi/.msp, към които
  вече не сочи никой инсталиран продукт или кръпка. Питаме Windows Installer за
  LocalPackage на всеки продукт и всяка кръпка НА ВСИЧКИ ПОТРЕБИТЕЛИ; каквото е
  в папката, а не е в списъка, е сирак. Иска admin.
  Употреба: forphan [/move ПАПКА | /del]
    (без ключ) - само докладва, нищо не пипа
    /move D    - мести сираците в папка D (обратимо, препоръчително)
    /del       - изтрива сираците (необратимо!)

  Ако списъкът от Installer е празен или непълен, нищо не се пипа: без него
  всеки файл изглежда сирак.
  Код за изход: 0 наред, 1 грешка или отказ, 2 част от файловете не се преместиха. }
{$mode objfpc}{$H+}
{$codepage UTF8}

uses
  Windows, SysUtils, Classes, Misc;

const
  NO_MORE_ITEMS    = 259;
  UNKNOWN_PRODUCT  = 1605;
  UNKNOWN_PROPERTY = 1608;
  EVERYONE         = 's-1-1-0';
  CTX_MACHINE      = 4;
  CTX_USERS        = 3;            // управлявани + неуправлявани
  PATCH_ALL        = 15;           // приложени, заменени, остарели, регистрирани
  MOVEFILE_WRITE_THROUGH = 8;      // върни се чак когато копието е на диска

function GetSystemWindowsDirectoryW(Buf: PWideChar; Size: UINT): UINT; stdcall;
  external 'kernel32.dll';

function MsiEnumProductsExW(Product, Sid: PWideChar; Ctx, Index: DWORD; OutProduct: PWideChar;
  OutCtx: PDWORD; OutSid: PWideChar; SidLen: PDWORD): UINT; stdcall; external 'msi.dll';
function MsiGetProductInfoExW(Product, Sid: PWideChar; Ctx: DWORD; Prop, Value: PWideChar;
  Len: PDWORD): UINT; stdcall; external 'msi.dll';
function MsiEnumPatchesExW(Product, Sid: PWideChar; Ctx, Filter, Index: DWORD; OutPatch,
  OutProduct: PWideChar; OutCtx: PDWORD; OutSid: PWideChar; SidLen: PDWORD): UINT;
  stdcall; external 'msi.dll';
function MsiGetPatchInfoExW(Patch, Product, Sid: PWideChar; Ctx: DWORD; Prop, Value: PWideChar;
  Len: PDWORD): UINT; stdcall; external 'msi.dll';

type
  TGuidBuf = array[0..38] of WideChar;

var
  refs: TStringList;
  MoveDir: UnicodeString = '';
  DoDel: Boolean = False;
  Products: Integer = 0;
  Patches: Integer = 0;
  Unknown: Integer = 0;            // пакети, чийто път Installer не можа да каже

function Num(n: Int64): UnicodeString;
begin
  Result := UnicodeString(IntToStr(n));
end;

procedure AddRef(r: UINT; const Id, Path: UnicodeString);
begin
  // обявен, но неинсталиран продукт няма пакет: това е нормално
  if (r = UNKNOWN_PROPERTY) or (r = UNKNOWN_PRODUCT) then Exit;
  if r <> ERROR_SUCCESS then
  begin
    Inc(Unknown);
    ConLn('  не мога да питам за ' + Id + ' (грешка ' + Num(r) + ')');
  end
  else if Path <> '' then
    refs.Add(UTF8Encode(Lo(BaseName(Path))));
end;

{ Кръпките на един продукт. pSid е nil за машинен. }
procedure CollectPatches(Prod, pSid: PWideChar; Ctx: DWORD);
var
  j, n: DWORD;
  r: UINT;
  patch, target: TGuidBuf;
  sid: array[0..255] of WideChar;
  val: array[0..32767] of WideChar;
  pc: DWORD;
begin
  j := 0;
  repeat
    n := Length(sid);
    r := MsiEnumPatchesExW(Prod, pSid, Ctx, PATCH_ALL, j, @patch[0], @target[0], @pc, @sid[0], @n);
    if r <> ERROR_SUCCESS then Break;
    n := Length(val);
    val[0] := #0;
    r := MsiGetPatchInfoExW(@patch[0], Prod, pSid, Ctx, 'LocalPackage', @val[0], @n);
    AddRef(r, PWideChar(@patch[0]), PWideChar(@val[0]));
    Inc(Patches);
    Inc(j);
  until False;
  if r <> NO_MORE_ITEMS then AddRef(r, 'кръпките на ' + UnicodeString(Prod), '');
end;

{ Един обхват: машината (Who = nil) или всички потребители.
  0 = изброено докрай; иначе кодът, на който е спряло. }
function CollectScope(Who: PWideChar; Scope: DWORD): UINT;
var
  i, ctx, n: DWORD;
  r: UINT;
  prod: TGuidBuf;
  sid: array[0..255] of WideChar;
  val: array[0..32767] of WideChar;
  pSid: PWideChar;
begin
  i := 0;
  repeat
    n := Length(sid);
    ctx := 0;
    Result := MsiEnumProductsExW(nil, Who, Scope, i, @prod[0], @ctx, @sid[0], @n);
    if Result <> ERROR_SUCCESS then Break;
    if ctx = CTX_MACHINE then pSid := nil else pSid := @sid[0];
    n := Length(val);
    val[0] := #0;
    r := MsiGetProductInfoExW(@prod[0], pSid, ctx, 'LocalPackage', @val[0], @n);
    AddRef(r, PWideChar(@prod[0]), PWideChar(@val[0]));
    CollectPatches(@prod[0], pSid, ctx);
    Inc(Products);
    Inc(i);
  until False;
  if Result = NO_MORE_ITEMS then Result := ERROR_SUCCESS;
end;

function CollectReferenced: UINT;
begin
  Result := CollectScope(nil, CTX_MACHINE);
  if Result = ERROR_SUCCESS then Result := CollectScope(EVERYONE, CTX_USERS);
end;

procedure Usage(const Why: UnicodeString);
begin
  if Why <> '' then ConLn(Why);
  ConLn('Употреба: forphan [/move ПАПКА | /del]');
  Halt(1);
end;

var
  winDir: array[0..MAX_PATH] of WideChar;
  instDir, name, ext, full, a: UnicodeString;
  h: HANDLE;
  fd: TWin32FindDataW;
  i, idx: Integer;
  fsize: Int64;
  refCnt, orphCnt, doneCnt, badCnt: Integer;
  refSz, orphSz: Int64;
  st: UINT;
  ok, act: Boolean;
begin
  ConInit;
  i := 1;
  while i <= ArgCount do
  begin
    a := Lo(ArgW(i));
    if a = '/move' then
    begin
      Inc(i);
      MoveDir := ArgW(i);
      if (MoveDir = '') or (MoveDir[1] = '/') then Usage('/move иска папка.');
      MoveDir := ExpandFileName(MoveDir);
      StripTrailingSep(MoveDir);
    end
    else if a = '/del' then DoDel := True
    else Usage('Непознат ключ: ' + ArgW(i));
    Inc(i);
  end;
  if DoDel and (MoveDir <> '') then Usage('Или /move, или /del.');
  act := DoDel or (MoveDir <> '');

  // истинската папка на Windows, а не личната при терминален сървър
  GetSystemWindowsDirectoryW(@winDir[0], MAX_PATH);
  instDir := UnicodeString(PWideChar(@winDir[0])) + '\Installer';
  if act and (Lo(MoveDir) = Lo(instDir)) then Usage('Сираците вече са там.');

  refs := TStringList.Create;
  refs.Sorted := True;
  refs.Duplicates := dupIgnore;

  st := CollectReferenced;
  ConLn('Продукти: ' + Num(Products) + ', кръпки: ' + Num(Patches) +
        ', реферирани пакети: ' + Num(refs.Count));
  ConLn('Папка: ' + instDir);
  ConLn('');

  if st <> ERROR_SUCCESS then
    ConLn('ВНИМАНИЕ: списъкът е непълен, Installer спря с грешка ' + Num(st) +
          '. Трябва admin.')
  else if refs.Count = 0 then
    ConLn('ВНИМАНИЕ: Installer не върна нито един пакет. Списъкът по-долу не значи нищо.')
  else if Unknown > 0 then
    ConLn('ВНИМАНИЕ: за ' + Num(Unknown) + ' пакета Installer не каза къде са; може да са сред сираците.');
  if act and ((st <> ERROR_SUCCESS) or (refs.Count = 0) or (DoDel and (Unknown > 0))) then
  begin
    ConLn('Отказвам да пипам. Нищо не е преместено или изтрито.');
    Halt(1);
  end;

  if (MoveDir <> '') and not MakeDirs(MoveDir) then
  begin
    ConLn('Не мога да създам ' + MoveDir + ' (грешка ' + Num(GetLastError) + ').');
    Halt(1);
  end;

  refCnt := 0; orphCnt := 0; doneCnt := 0; badCnt := 0;
  refSz := 0; orphSz := 0;

  h := FindFirstFileW(PWideChar(instDir + '\*'), fd);
  if h = INVALID_HANDLE_VALUE then
  begin
    ConLn('Не мога да чета папката (грешка ' + Num(GetLastError) + '). Трябва admin.');
    Halt(1);
  end;
  repeat
    if (fd.dwFileAttributes and FILE_ATTRIBUTE_DIRECTORY) <> 0 then Continue;
    name := PWideChar(@fd.cFileName[0]);
    ext := Lo(ExtractFileExt(name));
    if (ext <> '.msi') and (ext <> '.msp') then Continue;
    fsize := (Int64(fd.nFileSizeHigh) shl 32) or fd.nFileSizeLow;

    if refs.Find(UTF8Encode(Lo(name)), idx) then
    begin
      Inc(refCnt);
      Inc(refSz, fsize);
      Continue;
    end;
    Inc(orphCnt);
    Inc(orphSz, fsize);
    ConLn('  СИРАК ' + HumanSize(fsize) + '  ' + name);
    if not act then Continue;

    full := instDir + '\' + name;
    if DoDel then ok := DeleteFileW(PWideChar(full))
    else ok := MoveFileExW(PWideChar(full), PWideChar(LP(MoveDir + '\' + name)),
                 MOVEFILE_COPY_ALLOWED or MOVEFILE_WRITE_THROUGH);
    if ok then Inc(doneCnt)
    else
    begin
      st := GetLastError;
      Inc(badCnt);
      ConLn('        не стана (грешка ' + Num(st) + ')');
    end;
  until not FindNextFileW(h, fd);
  Windows.FindClose(h);

  ConLn('');
  ConLn('Общо в папката: ' + Num(refCnt + orphCnt) + ' файла, ' + HumanSize(refSz + orphSz));
  ConLn('  реферирани:   ' + Num(refCnt) + ' файла, ' + HumanSize(refSz));
  ConLn('  СИРАЦИ:       ' + Num(orphCnt) + ' файла, ' + HumanSize(orphSz));
  ConLn('');
  if not act then
    ConLn('Само доклад. За действие: /move <папка> (обратимо) или /del (необратимо).')
  else if DoDel then ConLn('Изтрити: ' + Num(doneCnt))
  else ConLn('Преместени в ' + MoveDir + ': ' + Num(doneCnt));
  if badCnt > 0 then
  begin
    ConLn('Не станаха: ' + Num(badCnt));
    Halt(2);
  end;
end.

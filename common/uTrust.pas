unit uTrust;
{ Authenticode: валиден ли е подписът, чий е, и има ли го файлът в каталог.
  Ползват го fcert и fgate. Без мрежова проверка за отнет сертификат. }
{$mode objfpc}{$H+}
{$codepage UTF8}

interface

uses
  Windows, SysUtils, Misc, Win_Primitive;

const
  TRUST_NOSIGNATURE = LongInt($800B0100);

{ 0 = валиден; иначе кодът на WinVerifyTrust }
function VerifyFile(const Path: UnicodeString): LongInt;

{ Работи и за .cat файл. Празни низове, ако няма подпис. }
procedure GetSigner(const Path: UnicodeString; out Signer, Issuer: UnicodeString);

{ Повечето файлове на Windows не носят подпис в себе си: хешът им е в подписан
  каталог. Връща пълния път до него или ''. }
function FindCatalog(const Path: UnicodeString): UnicodeString;

implementation

function VerifyFile(const Path: UnicodeString): LongInt;
var
  fi: WINTRUST_FILE_INFO;
  wd: WINTRUST_DATA;
  g: TGUID;
begin
  FillChar(fi, SizeOf(fi), 0);
  fi.cbStruct := SizeOf(fi);
  fi.pcwszFilePath := PWideChar(Path);
  FillChar(wd, SizeOf(wd), 0);
  wd.cbStruct := SizeOf(wd);
  wd.dwUIChoice := WTD_UI_NONE;
  wd.fdwRevocationChecks := WTD_REVOKE_NONE;
  wd.dwUnionChoice := WTD_CHOICE_FILE;
  wd.pFile := @fi;
  wd.dwStateAction := WTD_STATEACTION_VERIFY;
  g := WINTRUST_ACTION_GENERIC_VERIFY_V2;
  Result := WinVerifyTrust(0, @g, @wd);
  wd.dwStateAction := WTD_STATEACTION_CLOSE;
  WinVerifyTrust(0, @g, @wd);
end;

procedure GetSigner(const Path: UnicodeString; out Signer, Issuer: UnicodeString);
var
  enc, ct, ft, cb: DWORD;
  hStore, hMsg, pCert, signerBuf: Pointer;
  nameBuf: array[0..255] of WideChar;
begin
  Signer := '';
  Issuer := '';
  hStore := nil;
  hMsg := nil;
  if not CryptQueryObject(CERT_QUERY_OBJECT_FILE, PWideChar(Path),
       CERT_QUERY_CONTENT_FLAG_PKCS7_SIGNED_EMBED or CERT_QUERY_CONTENT_FLAG_PKCS7_SIGNED,
       CERT_QUERY_FORMAT_FLAG_BINARY, 0, @enc, @ct, @ft, @hStore, @hMsg, nil) then Exit;
  cb := 0;
  CryptMsgGetParam(hMsg, CMSG_SIGNER_CERT_INFO_PARAM, 0, nil, @cb);
  if cb > 0 then
  begin
    signerBuf := GetMem(cb);
    if CryptMsgGetParam(hMsg, CMSG_SIGNER_CERT_INFO_PARAM, 0, signerBuf, @cb) then
    begin
      pCert := CertFindCertificateInStore(hStore, enc, 0, CERT_FIND_SUBJECT_CERT, signerBuf, nil);
      if pCert <> nil then
      begin
        if CertGetNameStringW(pCert, CERT_NAME_SIMPLE_DISPLAY_TYPE, 0, nil, @nameBuf[0], 256) > 1 then
          Signer := PWideChar(@nameBuf[0]);
        if CertGetNameStringW(pCert, CERT_NAME_SIMPLE_DISPLAY_TYPE, CERT_NAME_ISSUER_FLAG, nil,
             @nameBuf[0], 256) > 1 then
          Issuer := PWideChar(@nameBuf[0]);
        CertFreeCertificateContext(pCert);
      end;
    end;
    FreeMem(signerBuf);
  end;
  if hMsg <> nil then CryptMsgClose(hMsg);
  if hStore <> nil then CertCloseStore(hStore, 0);
end;

type
  TCatInfo = record
    cbStruct: DWORD;
    FileName: array[0..MAX_PATH - 1] of WideChar;
  end;
  TAcquire2 = function(out hAdmin: THandle; Subsys: PGUID; Alg: PWideChar; Policy: Pointer;
                       Flags: DWORD): BOOL; stdcall;
  TCalc2 = function(hAdmin, hF: THandle; var cb: DWORD; pb: PByte; Flags: DWORD): BOOL; stdcall;
  TEnum = function(hAdmin: THandle; pb: PByte; cb, Flags: DWORD; Prev: Pointer): THandle; stdcall;
  TCatFile = function(hInfo: THandle; var Info: TCatInfo; Flags: DWORD): BOOL; stdcall;
  TRelCat = function(hAdmin, hInfo: THandle; Flags: DWORD): BOOL; stdcall;
  TRelAdm = function(hAdmin: THandle; Flags: DWORD): BOOL; stdcall;

function FindCatalog(const Path: UnicodeString): UnicodeString;
const
  // новите каталози са по SHA256, част от драйверите още са по SHA1
  Algs: array[0..1] of PWideChar = ('SHA256', 'SHA1');
var
  lib: HMODULE;
  acq: TAcquire2;
  calc: TCalc2;
  enum: TEnum;
  catf: TCatFile;
  relc: TRelCat;
  rela: TRelAdm;
  hF, adm, info: THandle;
  hash: array[0..63] of Byte;
  cb: DWORD;
  ci: TCatInfo;
  a: Integer;
begin
  Result := '';
  // функциите се търсят в движение, за да тръгва тулът и където ги няма
  lib := LoadLibraryW('wintrust.dll');
  if lib = 0 then Exit;
  Pointer(acq)  := GetProcAddress(lib, 'CryptCATAdminAcquireContext2');
  Pointer(calc) := GetProcAddress(lib, 'CryptCATAdminCalcHashFromFileHandle2');
  Pointer(enum) := GetProcAddress(lib, 'CryptCATAdminEnumCatalogFromHash');
  Pointer(catf) := GetProcAddress(lib, 'CryptCATCatalogInfoFromContext');
  Pointer(relc) := GetProcAddress(lib, 'CryptCATAdminReleaseCatalogContext');
  Pointer(rela) := GetProcAddress(lib, 'CryptCATAdminReleaseContext');
  if (acq = nil) or (calc = nil) or (enum = nil) or (catf = nil) or
     (relc = nil) or (rela = nil) then Exit;
  hF := CreateFileW(PWideChar(LP(Path)), GENERIC_READ, FILE_SHARE_READ or FILE_SHARE_WRITE or
          FILE_SHARE_DELETE, nil, OPEN_EXISTING, 0, 0);
  if hF = INVALID_HANDLE_VALUE then Exit;
  for a := 0 to High(Algs) do
  begin
    if Result <> '' then Break;
    adm := 0;
    if not acq(adm, nil, Algs[a], nil, 0) then Continue;
    cb := SizeOf(hash);
    SetFilePointer(hF, 0, nil, FILE_BEGIN);
    if calc(adm, hF, cb, @hash[0], 0) then
    begin
      info := enum(adm, @hash[0], cb, 0, nil);
      if info <> 0 then
      begin
        FillChar(ci, SizeOf(ci), 0);
        ci.cbStruct := SizeOf(ci);
        if catf(info, ci, 0) then Result := PWideChar(@ci.FileName[0]);
        relc(adm, info, 0);
      end;
    end;
    rela(adm, 0);
  end;
  CloseHandle(hF);
end;

end.

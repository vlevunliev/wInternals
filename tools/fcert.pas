program fcert;
{ Authenticode инспектор за EXE/DLL/MSI. Показва дали е подписан, дали подписът
  е валиден, и кой го е подписал. WinVerifyTrust за статуса + CryptQueryObject/
  CertGetNameString за подписалия. Файловете на Windows обикновено са подписани
  чрез каталог (.cat): тогава се проверява той. Без мрежова revocation проверка (offline).
  Употреба: fcert <файл> }
{$mode objfpc}{$H+}
{$codepage UTF8}

uses
  Windows, SysUtils, misc, uTrust;


var
  path, cat, signer, issuer, verdict: UnicodeString;
  st: LongInt;

begin
  ConInit;
  if ParamCount < 1 then
  begin
    ConLn('Употреба: fcert <файл>');
    Halt(1);
  end;
  path := ExpandFileName(ArgW(1));

  ConLn('Файл: ' + path);

  if not FileExists(path) then
  begin
    ConLn('Няма такъв файл.');
    Halt(1);
  end;

  cat := '';
  st := VerifyFile(path);
  if st = TRUST_NOSIGNATURE then
  begin
    cat := FindCatalog(path);
    if cat <> '' then
    begin
      ConLn('Каталог: ' + cat);
      st := VerifyFile(cat);
    end;
  end;
  case DWORD(st) of
    $00000000: verdict := 'ВАЛИДЕН - доверен подпис';
    $800B0100: verdict := 'НЕПОДПИСАН';
    $80096010: verdict := 'НЕВАЛИДЕН - файлът е променен след подписване';
    $800B0101: verdict := 'подписан, но сертификатът е ИЗТЕКЪЛ';
    $800B010C: verdict := 'подписан, но сертификатът е ОТНЕТ';
    $800B0109: verdict := 'подписан, но root-ът НЕ е доверен (self-signed / чужд CA)';
    $800B0111: verdict := 'ИЗРИЧНО недоверен';
    $80092026: verdict := 'подписът е блокиран от политика';
  else
    verdict := 'друго (0x' + UnicodeString(IntToHex(DWORD(st), 8)) + ')';
  end;
  ConLn('Подпис: ' + verdict);

  if DWORD(st) <> $800B0100 then              // ако изобщо има подпис
  begin
    if cat <> '' then GetSigner(cat, signer, issuer) else GetSigner(path, signer, issuer);
    if signer <> '' then ConLn('Подписал: ' + signer);
    if issuer <> '' then ConLn('Издател:  ' + issuer);
  end;
end.

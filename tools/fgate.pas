program fgate;
{ Вратар: какво е този файл, преди да го пусна.

  Гледа файла отвън и отвътре, без да го изпълнява, и казва на един екран:
    - какъв е наистина (по съдържание) и съвпада ли с разширението;
    - лъже ли името: двойно разширение, обърнат текст, скрито зад интервали;
    - откъде е дошъл (Zone.Identifier: зоната, адресът, страницата);
    - подписан ли е, от кого, или е в каталог на Windows;
    - ако е изпълним: архитектура, сведения за версия, ентропия на разделите,
      преименуван системен интерпретатор;
    - ако е пряк път (.lnk, .url): какво всъщност ще се изпълни;
    - ако е скрипт: сваля ли, изпълнява ли, маскиран ли е, записва ли се за автостарт;
    - ако е архив (zip): какво има вътре и шифрован ли е;
    - ако е документ: макроси, JavaScript в PDF, вградени обекти;
    - SHA-256 и какво казва Defender (сканиране без лечение: нищо не се трие).

  Накрая: белезите, оценка и избор какво да стане с файла.

  Употреба:
    fgate <файл>           провери и питай какво да правя
    fgate <файл> /q        само отчетът, без въпроси (код за изход: 0 нисък,
                           1 среден, 2 висок риск)
    fgate /install         добави "Провери с Шило" в десния бутон (за текущия потребител)
    fgate /uninstall       махни го
  Ключове:
    /nodef                 не питай Defender
    /zone:<файл>           вземи Zone.Identifier от този файл (за проба)

  Не иска admin. Нищо не праща никъде: за VirusTotal само отваря страницата
  по хеш, файлът не се качва.

  Това е проверка по белези, не присъда. Чист отчет не значи безопасен файл:
  добре направен зловреден софтуер е подписан и изглежда скучно. Висок риск
  не значи заразен: собствените ти неподписани тулове ще излязат "средни". }
{$mode objfpc}{$H+}
{$codepage UTF8}
{$APPTYPE CONSOLE}
{$R-}{$Q-}

uses
  Windows, SysUtils, misc, win_primitive, uTrust;

type
  TStrArr = array of UnicodeString;
  TBytes_ = array of Byte;
  TKindOfFile = (fkUnknown, fkPE, fkZip, fkOle, fkPdf, fkRtf, fkLnk, fkUrl, fkRar, fk7z,
                 fkCab, fkIso, fkVhd, fkOneNote, fkHtml, fkText, fkImage, fkMsi);
  TExtClass = (ecOther, ecExec, ecScript, ecShortcut, ecContainer, ecMacroDoc, ecPlainDoc);

const
  HEAD_MAX = 8 * 1024 * 1024;        // толкова от началото се държи в паметта
  SCN_NAME_LEN = 8;

function ShellExecuteW_(wnd: HWND; Op, FileName, Params, Dir: PWideChar; Show: Integer): PtrInt;
  stdcall; external 'shell32.dll' name 'ShellExecuteW';
function GetFileVersionInfoSizeW_(FileName: PWideChar; Handle: PDWORD): DWORD;
  stdcall; external 'version.dll' name 'GetFileVersionInfoSizeW';
function GetFileVersionInfoW_(FileName: PWideChar; Handle, Len: DWORD; Data: Pointer): BOOL;
  stdcall; external 'version.dll' name 'GetFileVersionInfoW';
function VerQueryValueW_(Block: Pointer; SubBlock: PWideChar; out Buf: Pointer; out Len: UINT): BOOL;
  stdcall; external 'version.dll' name 'VerQueryValueW';
function GetConsoleProcessList_(List: PDWORD; Count: DWORD): DWORD;
  stdcall; external 'kernel32.dll' name 'GetConsoleProcessList';

var
  Path, Name, Ext : UnicodeString;
  hFile : THandle = INVALID_HANDLE_VALUE;
  FileSize_ : QWord = 0;
  Head : TBytes_;                    // началото на файла
  Kind : TKindOfFile = fkUnknown;
  KindText : UnicodeString = '';
  optQuiet : Boolean = False;
  optNoDef : Boolean = False;
  optZoneFile : UnicodeString = '';

  Score : Integer = 0;
  Strong : Integer = 0;              // брой силни белези: и един стига за "висок"
  Marks : TStrArr;                   // белезите, вече с тежестта отпред
  Sha256 : UnicodeString = '';
  FromInternet : Boolean = False;
  IsSigned : Boolean = False;

{ ================= помощни ================= }

function U(i: Int64): UnicodeString;
begin Result := UnicodeString(IntToStr(i)); end;

function Lower(const s: UnicodeString): UnicodeString;
begin Result := WideLowerCase(s); end;

procedure Row(const Lbl, Val: UnicodeString);
var
  l: UnicodeString;
begin
  l := Lbl;
  while Length(l) < 11 do l := l + ' ';
  ConLn('  ' + l + Val);
end;

{ Sev: 3 силен · 2 среден · 1 слаб · 0 само бележка }
procedure Flag(Sev: Integer; const Text: UnicodeString);
var
  m: UnicodeString;
begin
  case Sev of
    3: m := '[!!] ';
    2: m := '[! ] ';
    1: m := '[. ] ';
  else m := '[i ] ';
  end;
  SetLength(Marks, Length(Marks) + 1);
  Marks[High(Marks)] := m + Text;
  Inc(Score, Sev);
  if Sev >= 3 then Inc(Strong);
end;

function SizeText(q: QWord): UnicodeString;
begin
  if q >= 1024 * 1024 then
    Result := UnicodeString(Format('%.1f MB', [q / (1024 * 1024)]))
  else if q >= 1024 then Result := UnicodeString(Format('%.1f KB', [q / 1024]))
  else Result := U(q) + ' B';
end;

function ReadAt(Off: QWord; Buf: Pointer; Len: DWORD): DWORD;
var
  got: DWORD;
begin
  Result := 0;
  if not SetFilePointerEx(hFile, Int64(Off), nil, FILE_BEGIN) then Exit;
  got := 0;
  if ReadFile(hFile, Buf^, Len, got, nil) then Result := got;
end;

function HeadIs(Off: Integer; const Sig: array of Byte): Boolean;
var
  i: Integer;
begin
  Result := False;
  if Off + Length(Sig) > Length(Head) then Exit;
  for i := 0 to High(Sig) do
    if Head[Off + i] <> Sig[i] then Exit;
  Result := True;
end;

{ търсене на ASCII низ в байтовете, без оглед на главни и малки }
function FindBytes(const Data: TBytes_; const What: AnsiString; From: Integer = 0): Integer;
var
  i, j, n, m: Integer;
  c: Byte;
begin
  Result := -1;
  n := Length(Data);
  m := Length(What);
  if (m = 0) or (n < m) then Exit;
  for i := From to n - m do
  begin
    j := 0;
    while j < m do
    begin
      c := Data[i + j];
      if (c >= Ord('A')) and (c <= Ord('Z')) then c := c + 32;
      if c <> Ord(What[j + 1]) then Break;
      Inc(j);
    end;
    if j = m then Exit(i);
  end;
end;

{ същото, но низът е записан като UTF-16LE (имена на потоци в OLE файл) }
function FindWide(const Data: TBytes_; const What: AnsiString): Integer;
var
  i, j, n, m: Integer;
begin
  Result := -1;
  n := Length(Data);
  m := Length(What);
  if (m = 0) or (n < m * 2) then Exit;
  for i := 0 to n - m * 2 do
  begin
    j := 0;
    while (j < m) and (Data[i + j * 2] = Ord(What[j + 1])) and (Data[i + j * 2 + 1] = 0) do Inc(j);
    if j = m then Exit(i);
  end;
end;

function Entropy(p: PByte; n: PtrUInt): Double;
var
  cnt: array[0..255] of PtrUInt;
  i: PtrUInt;
  k: Integer;
  f: Double;
begin
  Result := 0;
  if n = 0 then Exit;
  FillChar(cnt, SizeOf(cnt), 0);
  for i := 0 to n - 1 do Inc(cnt[p[i]]);
  for k := 0 to 255 do
    if cnt[k] > 0 then
    begin
      f := cnt[k] / n;
      Result := Result - f * (Ln(f) / Ln(2));
    end;
end;

{ ================= разширение и име ================= }

function ClassOf(const e: UnicodeString): TExtClass;
const
  Exec: array[0..10] of UnicodeString =
    ('exe', 'scr', 'com', 'pif', 'cpl', 'msi', 'msp', 'dll', 'sys', 'ocx', 'msix');
  Script: array[0..17] of UnicodeString =
    ('bat', 'cmd', 'ps1', 'psm1', 'vbs', 'vbe', 'js', 'jse', 'wsf', 'wsh', 'hta', 'sct',
     'reg', 'inf', 'msc', 'jar', 'py', 'svg');
  Shortcut: array[0..5] of UnicodeString =
    ('lnk', 'url', 'appref-ms', 'library-ms', 'search-ms', 'settingcontent-ms');
  Container: array[0..8] of UnicodeString =
    ('zip', 'rar', '7z', 'cab', 'iso', 'img', 'vhd', 'vhdx', 'gz');
  MacroDoc: array[0..17] of UnicodeString =
    ('doc', 'docm', 'dot', 'dotm', 'xls', 'xlsm', 'xlsb', 'xlt', 'xltm', 'xlam', 'ppt',
     'pptm', 'pps', 'ppsm', 'rtf', 'one', 'chm', 'html');
  PlainDoc: array[0..17] of UnicodeString =
    ('docx', 'xlsx', 'pptx', 'pdf', 'txt', 'jpg', 'jpeg', 'png', 'gif', 'bmp', 'mp3',
     'mp4', 'avi', 'mkv', 'csv', 'odt', 'htm', 'xml');
var
  i: Integer;
begin
  for i := 0 to High(Exec) do if e = Exec[i] then Exit(ecExec);
  for i := 0 to High(Script) do if e = Script[i] then Exit(ecScript);
  for i := 0 to High(Shortcut) do if e = Shortcut[i] then Exit(ecShortcut);
  for i := 0 to High(Container) do if e = Container[i] then Exit(ecContainer);
  for i := 0 to High(MacroDoc) do if e = MacroDoc[i] then Exit(ecMacroDoc);
  for i := 0 to High(PlainDoc) do if e = PlainDoc[i] then Exit(ecPlainDoc);
  Result := ecOther;
end;

function ExtOf(const n: UnicodeString): UnicodeString;
var
  i: Integer;
begin
  Result := '';
  for i := Length(n) downto 1 do
    if n[i] = '.' then Exit(Lower(Copy(n, i + 1, MaxInt)));
end;

procedure CheckName;
var
  i, run, maxRun: Integer;
  c: Word;
  base, ext2: UnicodeString;
  cls: TExtClass;
begin
  // знаци, които обръщат посоката на текста: "exe.fdp" се вижда като "pdf.exe" наобратно
  for i := 1 to Length(Name) do
  begin
    c := Ord(Name[i]);
    if ((c >= $202A) and (c <= $202E)) or ((c >= $2066) and (c <= $2069)) or
       (c = $200E) or (c = $200F) then
    begin
      Flag(3, 'в името има знак за обръщане на текста (U+' + UnicodeString(IntToHex(c, 4)) +
              '): видимото разширение не е истинското');
      Break;
    end;
  end;

  // дълга поредица интервали избутва истинското разширение извън екрана
  run := 0;
  maxRun := 0;
  for i := 1 to Length(Name) do
    if (Name[i] = ' ') or (Ord(Name[i]) = $A0) then
    begin
      Inc(run);
      if run > maxRun then maxRun := run;
    end
    else run := 0;
  if maxRun >= 8 then
    Flag(3, 'в името има ' + U(maxRun) + ' интервала подред: разширението е избутано, за да не се вижда');

  // двойно разширение: фактура.pdf.exe
  cls := ClassOf(Ext);
  if cls in [ecExec, ecScript, ecShortcut] then
  begin
    base := Copy(Name, 1, Length(Name) - Length(Ext) - 1);
    ext2 := ExtOf(base);
    if (ext2 <> '') and (Length(ext2) <= 5) and
       (ClassOf(ext2) in [ecPlainDoc, ecMacroDoc, ecContainer]) then
      Flag(3, 'двойно разширение: прилича на .' + ext2 + ', а е .' + Ext);
  end;
end;

{ ================= тип по съдържание ================= }

procedure DetectKind;
var
  lfa: DWORD;
  buf: array[0..7] of Byte;
  i, printable, n: Integer;
begin
  if (Length(Head) >= $40) and HeadIs(0, [$4D, $5A]) then
  begin
    lfa := PDWORD(@Head[$3C])^;
    if (lfa + 4 <= DWORD(Length(Head))) and (PDWORD(@Head[lfa])^ = $00004550) then
    begin Kind := fkPE; KindText := 'изпълним файл (PE)'; Exit; end;
  end;
  if HeadIs(0, [$50, $4B, $03, $04]) or HeadIs(0, [$50, $4B, $05, $06]) then
  begin
    Kind := fkZip;
    KindText := 'ZIP архив';
    if (FindBytes(Head, '[content_types].xml') >= 0) and ((FindBytes(Head, 'word/') >= 0) or
       (FindBytes(Head, 'xl/') >= 0) or (FindBytes(Head, 'ppt/') >= 0)) then
      KindText := 'документ на Office (ZIP отвътре)';
    Exit;
  end;
  if HeadIs(0, [$D0, $CF, $11, $E0, $A1, $B1, $1A, $E1]) then
  begin Kind := fkOle; KindText := 'OLE2 контейнер'; Exit; end;
  if HeadIs(0, [$25, $50, $44, $46]) then begin Kind := fkPdf; KindText := 'PDF'; Exit; end;
  if HeadIs(0, [$7B, $5C, $72, $74]) then begin Kind := fkRtf; KindText := 'RTF'; Exit; end;
  if HeadIs(0, [$4C, 0, 0, 0, $01, $14, $02, 0]) then
  begin Kind := fkLnk; KindText := 'пряк път (LNK)'; Exit; end;
  if HeadIs(0, [$52, $61, $72, $21]) then begin Kind := fkRar; KindText := 'RAR архив'; Exit; end;
  if HeadIs(0, [$37, $7A, $BC, $AF, $27, $1C]) then begin Kind := fk7z; KindText := '7z архив'; Exit; end;
  if HeadIs(0, [$4D, $53, $43, $46]) then begin Kind := fkCab; KindText := 'CAB архив'; Exit; end;
  if HeadIs(0, [$E4, $52, $5C, $7B, $8C, $D8, $A7, $4D]) then
  begin Kind := fkOneNote; KindText := 'OneNote'; Exit; end;
  if HeadIs(0, [$76, $68, $64, $78, $66, $69, $6C, $65]) or HeadIs(0, [$63, $6F, $6E, $65, $63, $74, $69, $78]) then
  begin Kind := fkVhd; KindText := 'виртуален диск (VHD)'; Exit; end;
  if HeadIs(0, [$89, $50, $4E, $47]) or HeadIs(0, [$FF, $D8, $FF]) or HeadIs(0, [$47, $49, $46, $38]) or
     HeadIs(0, [$42, $4D]) then
  begin Kind := fkImage; KindText := 'изображение'; Exit; end;
  // ISO 9660: "CD001" на отместване 0x8001
  if (FileSize_ > $8006) and (ReadAt($8001, @buf[0], 5) = 5) and (buf[0] = $43) and
     (buf[1] = $44) and (buf[2] = $30) and (buf[3] = $30) and (buf[4] = $31) then
  begin Kind := fkIso; KindText := 'образ на диск (ISO)'; Exit; end;

  // текст ли е? (UTF-16 с BOM също се брои)
  if HeadIs(0, [$FF, $FE]) then begin Kind := fkText; KindText := 'текст (UTF-16)'; end
  else
  begin
    n := Length(Head);
    if n > 4096 then n := 4096;
    printable := 0;
    for i := 0 to n - 1 do
      if (Head[i] >= 32) or (Head[i] in [9, 10, 13]) then Inc(printable);
    if (n > 0) and (printable * 100 >= n * 97) then
    begin Kind := fkText; KindText := 'текст'; end;
  end;
  if Kind = fkText then
  begin
    if (FindBytes(Head, '[internetshortcut]') >= 0) then
    begin Kind := fkUrl; KindText := 'интернет пряк път (URL)'; end
    else if (FindBytes(Head, '<html') >= 0) or (FindBytes(Head, '<script') >= 0) or
            (FindBytes(Head, '<svg') >= 0) or (FindBytes(Head, '<hta:') >= 0) then
    begin Kind := fkHtml; KindText := 'HTML/скрипт в маркиране'; end;
    Exit;
  end;
  KindText := 'двоичен, неразпознат';
end;

procedure CheckMismatch;
var
  cls: TExtClass;
begin
  cls := ClassOf(Ext);
  if (Kind = fkPE) and not (cls = ecExec) then
  begin
    if cls in [ecPlainDoc, ecMacroDoc] then
      Flag(3, 'съдържанието е изпълним файл, а разширението .' + Ext + ' казва документ')
    else
      Flag(1, 'съдържанието е изпълним файл, а разширението е .' + Ext);
  end
  else if (Kind = fkLnk) and (Ext <> 'lnk') then
    Flag(3, 'съдържанието е пряк път, а разширението е .' + Ext)
  else if (Kind in [fkText, fkHtml]) and (cls = ecPlainDoc) and
          (Ext <> 'txt') and (Ext <> 'csv') and (Ext <> 'htm') and (Ext <> 'xml') then
    Flag(2, 'съдържанието е текст или скрипт, а разширението .' + Ext + ' казва друго')
  else if (Kind = fkZip) and (cls = ecPlainDoc) and (Ext <> 'docx') and (Ext <> 'xlsx') and
          (Ext <> 'pptx') and (Ext <> 'odt') then
    Flag(2, 'съдържанието е ZIP архив, а разширението е .' + Ext);
end;

{ ================= произход ================= }

function IniValue(const Text, Key: UnicodeString): UnicodeString;
var
  p, e: Integer;
  low: UnicodeString;
begin
  Result := '';
  low := Lower(Text);
  p := Pos(Lower(Key) + '=', low);
  if p = 0 then Exit;
  Inc(p, Length(Key) + 1);
  e := p;
  while (e <= Length(Text)) and (Text[e] <> #13) and (Text[e] <> #10) do Inc(e);
  Result := Trim(Copy(Text, p, e - p));
end;

procedure CheckOrigin;
var
  h: THandle;
  buf: array[0..4095] of Byte;
  got: DWORD;
  raw: RawByteString;
  txt, zone, host, ref, line: UnicodeString;
  src: UnicodeString;
begin
  if optZoneFile <> '' then src := optZoneFile else src := Path + ':Zone.Identifier';
  h := CreateFileW(PWideChar(src), GENERIC_READ, FILE_SHARE_READ or FILE_SHARE_WRITE, nil,
                   OPEN_EXISTING, 0, 0);
  if h = INVALID_HANDLE_VALUE then
  begin
    // Edge оставя и втори поток, SmartScreen, който остава и след като белегът
    // от интернет е махнат (файлът е пуснат и приет, или е отблокиран)
    h := CreateFileW(PWideChar(Path + ':SmartScreen'), GENERIC_READ,
                     FILE_SHARE_READ or FILE_SHARE_WRITE, nil, OPEN_EXISTING, 0, 0);
    if (h <> INVALID_HANDLE_VALUE) and (optZoneFile = '') then
    begin
      CloseHandle(h);
      FromInternet := True;
      Row('Произход', 'свален с Edge · белегът от интернет е махнат (вече е пускан и приет, ' +
                      'или е отблокиран)');
    end
    else
      Row('Произход', 'без белег от интернет (създаден тук, разархивиран или белегът е свален)');
    Exit;
  end;
  got := 0;
  ReadFile(h, buf[0], SizeOf(buf), got, nil);
  CloseHandle(h);
  SetString(raw, PAnsiChar(@buf[0]), got);
  txt := UTF8Decode(raw);
  if (txt = '') and (got > 0) then txt := UnicodeString(raw);
  zone := IniValue(txt, 'ZoneId');
  host := IniValue(txt, 'HostUrl');
  ref := IniValue(txt, 'ReferrerUrl');
  if zone = '3' then line := 'интернет'
  else if zone = '4' then line := 'ограничени сайтове'
  else if zone = '2' then line := 'доверени сайтове'
  else if zone = '1' then line := 'локалната мрежа'
  else line := 'зона ' + zone;
  FromInternet := (zone = '3') or (zone = '4');
  if host <> '' then line := line + ' · ' + host;
  Row('Произход', line);
  if ref <> '' then Row('', 'от страница: ' + ref);
end;

{ ================= подпис ================= }

procedure CheckSignature;
var
  st: LongInt;
  signer, issuer, v, cat: UnicodeString;
begin
  if not ((Kind = fkPE) or (Ext = 'msi') or (Ext = 'msp') or (Ext = 'cab') or (Ext = 'ps1') or
          (Ext = 'vbs') or (Ext = 'js') or (Ext = 'msix') or (Ext = 'cat')) then Exit;
  st := VerifyFile(Path);
  // при скрипт липсата на подпис е обичайна и идва с различни кодове: мълчим
  if (Kind <> fkPE) and ((DWORD(st) = $800B0100) or (DWORD(st) = $800B0003) or
     (DWORD(st) = $800B0001) or (DWORD(st) = $80092009)) then
  begin
    if (Ext = 'msi') or (Ext = 'msp') or (Ext = 'msix') then Row('Подпис', 'НЕПОДПИСАН');
    Exit;
  end;
  case DWORD(st) of
    $00000000: begin v := 'валиден'; IsSigned := True; end;
    $800B0100:
    begin
      // каталогът може да е и на чужд драйвер: важи само ако самият той е доверен
      if Kind = fkPE then cat := FindCatalog(Path) else cat := '';
      if (cat <> '') and (VerifyFile(cat) = 0) then
      begin
        GetSigner(cat, signer, issuer);
        v := 'валиден, чрез каталог (' + BaseName(cat) + ')';
        if signer <> '' then v := v + ' · ' + signer;
        IsSigned := True;
      end
      else v := 'НЕПОДПИСАН';
    end;
    $80096010: v := 'НЕВАЛИДЕН: файлът е променен след подписването';
    $800B0101: v := 'подписан, но сертификатът е изтекъл';
    $800B010C: v := 'подписан, но сертификатът е ОТНЕТ';
    $800B0109: v := 'подписан, но коренът не е доверен (самоподписан или чужд CA)';
    $800B0111: v := 'ИЗРИЧНО недоверен';
  else
    v := 'неясен (0x' + UnicodeString(IntToHex(DWORD(st), 8)) + ')';
  end;
  if (DWORD(st) <> $800B0100) then
  begin
    GetSigner(Path, signer, issuer);
    if signer <> '' then v := v + ' · ' + signer;
    if issuer <> '' then v := v + ' (издател: ' + issuer + ')';
  end;
  Row('Подпис', v);

  case DWORD(st) of
    $80096010: Flag(3, 'подписът е счупен: съдържанието е пипано след подписването');
    $800B010C: Flag(3, 'сертификатът на подписа е отнет');
    $800B0111: Flag(3, 'подписалият е изрично недоверен на тази машина');
    $800B0109: Flag(2, 'подписан е, но от издател, на когото Windows не вярва');
    $800B0101: Flag(1, 'подписът е с изтекъл сертификат');
    $800B0100:
      if not IsSigned then
      begin
        if (Kind = fkPE) and FromInternet then
          Flag(2, 'свален от интернет изпълним файл без подпис')
        else if Kind = fkPE then
          Flag(1, 'изпълним файл без подпис (нормално за собствени и малки програми)');
      end;
  end;
end;

{ ================= PE ================= }

function VersionString(Block: Pointer; const LangCp, Key: UnicodeString): UnicodeString;
var
  p: Pointer;
  n: UINT;
begin
  Result := '';
  p := nil;
  n := 0;
  if VerQueryValueW_(Block, PWideChar('\StringFileInfo\' + LangCp + '\' + Key), p, n) and
     (p <> nil) and (n > 0) then
    Result := Trim(UnicodeString(PWideChar(p)));
end;

procedure CheckPE;
const
  Interp: array[0..15] of UnicodeString =
    ('cmd.exe', 'powershell.exe', 'pwsh.exe', 'wscript.exe', 'cscript.exe', 'mshta.exe',
     'rundll32.exe', 'regsvr32.exe', 'certutil.exe', 'msbuild.exe', 'python.exe',
     'pythonw.exe', 'autoit3.exe', 'autohotkey.exe', 'node.exe', 'java.exe');
var
  lfa, opt, so, optsz: DWORD;
  nsec, i, k, packed_: Integer;
  machine, magic, subsys, chars: Word;
  arch, sub, line, nm, lang, company, desc, orig, product: UnicodeString;
  sname: array[0..8] of AnsiChar;
  rawPtr, rawSize, secEnd, maxEnd, comRva: DWORD;
  buf: TBytes_;
  got: DWORD;
  e: Double;
  vsz, dummy: DWORD;
  vblock: Pointer;
  tr: Pointer;
  trLen: UINT;
begin
  lfa := PDWORD(@Head[$3C])^;
  if lfa + 24 + 96 > DWORD(Length(Head)) then Exit;
  machine := PWord(@Head[lfa + 4])^;
  nsec := PWord(@Head[lfa + 6])^;
  optsz := PWord(@Head[lfa + 20])^;
  chars := PWord(@Head[lfa + 22])^;
  opt := lfa + 24;
  magic := PWord(@Head[opt])^;
  subsys := PWord(@Head[opt + 68])^;
  case machine of
    $8664: arch := 'x64';
    $014C: arch := 'x86';
    $AA64: arch := 'ARM64';
  else     arch := 'машина 0x' + UnicodeString(IntToHex(machine, 4));
  end;
  case subsys of
    2: sub := 'прозоречен';
    3: sub := 'конзолен';
    1: sub := 'драйвер/native';
  else sub := 'подсистема ' + U(subsys);
  end;
  line := arch + ' · ' + sub;
  if (chars and $2000) <> 0 then line := line + ' · DLL';
  comRva := 0;
  if (magic = $20B) and (opt + 112 + 14 * 8 + 4 <= DWORD(Length(Head))) then
    comRva := PDWORD(@Head[opt + 112 + 14 * 8])^
  else if (magic = $10B) and (opt + 96 + 14 * 8 + 4 <= DWORD(Length(Head))) then
    comRva := PDWORD(@Head[opt + 96 + 14 * 8])^;
  if comRva <> 0 then line := line + ' · .NET';
  Row('Вид', line);

  // сведения за версия
  dummy := 0;
  vsz := GetFileVersionInfoSizeW_(PWideChar(Path), @dummy);
  company := '';
  desc := '';
  orig := '';
  product := '';
  if vsz > 0 then
  begin
    vblock := GetMem(vsz);
    if GetFileVersionInfoW_(PWideChar(Path), 0, vsz, vblock) then
    begin
      lang := '040904B0';
      tr := nil;
      trLen := 0;
      if VerQueryValueW_(vblock, '\VarFileInfo\Translation', tr, trLen) and (tr <> nil) and
         (trLen >= 4) then
        lang := UnicodeString(IntToHex(PWord(tr)^, 4) + IntToHex(PWord(PByte(tr) + 2)^, 4));
      company := VersionString(vblock, lang, 'CompanyName');
      desc := VersionString(vblock, lang, 'FileDescription');
      orig := VersionString(vblock, lang, 'OriginalFilename');
      // сведенията често идват от езиковия ресурс: NOTEPAD.EXE.MUI е същият notepad.exe
      if (Length(orig) > 4) and (Lower(Copy(orig, Length(orig) - 3, 4)) = '.mui') then
        orig := Copy(orig, 1, Length(orig) - 4);
      product := VersionString(vblock, lang, 'ProductName');
    end;
    FreeMem(vblock);
  end;
  if (company = '') and (desc = '') and (product = '') then
    Row('Версия', '(няма сведения за версия)')
  else
  begin
    line := desc;
    if company <> '' then
    begin
      if line <> '' then line := line + ' · ';
      line := line + company;
    end;
    if (orig <> '') and (Lower(orig) <> Lower(Name)) then
      line := line + ' · оригинално име: ' + orig;
    Row('Версия', line);
  end;

  // системен интерпретатор под чуждо име: powershell.exe, преименуван на фактура.exe
  if orig <> '' then
  begin
    nm := Lower(orig);
    if (Length(nm) > 4) and (Copy(nm, Length(nm) - 3, 4) = '.mui') then
      nm := Copy(nm, 1, Length(nm) - 4);
    for i := 0 to High(Interp) do
      if (nm = Interp[i]) and (Lower(Name) <> Interp[i]) then
      begin
        Flag(3, 'това е ' + orig + ' под друго име: преименуван системен интерпретатор');
        Break;
      end;
  end;
  if (company = '') and (desc = '') and FromInternet and not IsSigned then
    Flag(1, 'няма сведения за версия (производител, описание)');

  // раздели и ентропия
  so := opt + optsz;
  if (nsec <= 0) or (nsec > 96) or (so + DWORD(nsec) * 40 > DWORD(Length(Head))) then Exit;
  line := '';
  packed_ := 0;
  maxEnd := 0;
  for i := 0 to nsec - 1 do
  begin
    FillChar(sname, SizeOf(sname), 0);
    Move(Head[so + DWORD(i) * 40], sname[0], SCN_NAME_LEN);
    rawSize := PDWORD(@Head[so + DWORD(i) * 40 + 16])^;
    rawPtr := PDWORD(@Head[so + DWORD(i) * 40 + 20])^;
    secEnd := rawPtr + rawSize;
    if (rawSize > 0) and (secEnd > maxEnd) then maxEnd := secEnd;
    if (rawSize = 0) or (rawPtr >= FileSize_) then Continue;
    k := rawSize;
    if k > 16 * 1024 * 1024 then k := 16 * 1024 * 1024;
    SetLength(buf, k);
    got := ReadAt(rawPtr, @buf[0], k);
    if got = 0 then Continue;
    e := Entropy(@buf[0], got);
    if line <> '' then line := line + ' · ';
    line := line + UnicodeString(AnsiString(PAnsiChar(@sname[0]))) + ' ' +
            UnicodeString(Format('%.1f', [e]));
    // ресурсите често са компресирани картинки: тях не ги броим
    if (e >= 7.2) and (got >= 4096) and (Lower(UnicodeString(AnsiString(PAnsiChar(@sname[0])))) <> '.rsrc') then
    begin
      line := line + '!';
      Inc(packed_);
    end;
  end;
  if line <> '' then Row('Ентропия', line + '   (над 7.2 = компресирано или шифровано)');
  if packed_ > 0 then
  begin
    if IsSigned then
      Flag(0, 'има компресиран или шифрован раздел (при подписан инсталатор е обичайно)')
    else
      Flag(2, 'има компресиран или шифрован раздел: пакер или скрит товар');
  end;
  if (maxEnd > 0) and (FileSize_ > maxEnd) and (FileSize_ - maxEnd > 64 * 1024) then
    Row('Опашка', SizeText(FileSize_ - maxEnd) + ' след края на образа (инсталатор или прикачени данни)');
end;

{ ================= преки пътища ================= }

function IsInterpreter(const Target: UnicodeString; out Which: UnicodeString): Boolean;
const
  L: array[0..17] of UnicodeString =
    ('cmd.exe', 'powershell.exe', 'pwsh.exe', 'mshta.exe', 'wscript.exe', 'cscript.exe',
     'rundll32.exe', 'regsvr32.exe', 'certutil.exe', 'bitsadmin.exe', 'msiexec.exe',
     'conhost.exe', 'forfiles.exe', 'curl.exe', 'ftp.exe', 'wmic.exe', 'msbuild.exe', 'cmd');
var
  b: UnicodeString;
  i: Integer;
begin
  Result := False;
  b := Lower(BaseName(Target));
  for i := 0 to High(L) do
    if b = L[i] then
    begin
      Which := L[i];
      Exit(True);
    end;
end;

procedure CheckLnk;
var
  flags: DWORD;
  pos_, n, liSize, liHdr, off: Integer;
  uni: Boolean;
  target, relPath, workDir, args, icon, nameStr, which, low: UnicodeString;
  i, spaces: Integer;

  function ReadStr: UnicodeString;
  var
    cnt: Integer;
    a: AnsiString;
  begin
    Result := '';
    if pos_ + 2 > Length(Head) then Exit;
    cnt := PWord(@Head[pos_])^;
    Inc(pos_, 2);
    if uni then
    begin
      if pos_ + cnt * 2 > Length(Head) then Exit;
      SetString(Result, PWideChar(@Head[pos_]), cnt);
      Inc(pos_, cnt * 2);
    end
    else
    begin
      if pos_ + cnt > Length(Head) then Exit;
      SetString(a, PAnsiChar(@Head[pos_]), cnt);
      Result := UnicodeString(a);
      Inc(pos_, cnt);
    end;
  end;

  function AnsiAt(o: Integer): UnicodeString;
  var
    e: Integer;
    a: AnsiString;
  begin
    Result := '';
    if (o <= 0) or (o >= Length(Head)) then Exit;
    e := o;
    while (e < Length(Head)) and (Head[e] <> 0) do Inc(e);
    SetString(a, PAnsiChar(@Head[o]), e - o);
    Result := UnicodeString(a);
  end;

  function WideAt(o: Integer): UnicodeString;
  var
    e: Integer;
  begin
    Result := '';
    if (o <= 0) or (o + 1 >= Length(Head)) then Exit;
    e := o;
    while (e + 1 < Length(Head)) and ((Head[e] <> 0) or (Head[e + 1] <> 0)) do Inc(e, 2);
    SetString(Result, PWideChar(@Head[o]), (e - o) div 2);
  end;

begin
  if Length(Head) < 76 then Exit;
  flags := PDWORD(@Head[$14])^;
  uni := (flags and $80) <> 0;
  pos_ := 76;
  if (flags and 1) <> 0 then                      // IDList
  begin
    if pos_ + 2 > Length(Head) then Exit;
    Inc(pos_, 2 + PWord(@Head[pos_])^);
  end;
  target := '';
  if (flags and 2) <> 0 then                      // LinkInfo
  begin
    if pos_ + 28 > Length(Head) then Exit;
    liSize := PLongInt(@Head[pos_])^;
    liHdr := PLongInt(@Head[pos_ + 4])^;
    off := PLongInt(@Head[pos_ + 16])^;           // LocalBasePath
    if off > 0 then target := AnsiAt(pos_ + off);
    if (liHdr >= $24) and (pos_ + 32 <= Length(Head)) then
    begin
      off := PLongInt(@Head[pos_ + 28])^;         // LocalBasePathUnicode
      if off > 0 then target := WideAt(pos_ + off);
    end;
    if liSize <= 0 then Exit;
    Inc(pos_, liSize);
  end;
  nameStr := ''; relPath := ''; workDir := ''; args := ''; icon := '';
  if (flags and $04) <> 0 then nameStr := ReadStr;
  if (flags and $08) <> 0 then relPath := ReadStr;
  if (flags and $10) <> 0 then workDir := ReadStr;
  if (flags and $20) <> 0 then args := ReadStr;
  if (flags and $40) <> 0 then icon := ReadStr;

  // блокът с променливи на средата: целта като %windir%\system32\cmd.exe
  n := pos_;
  while n + 8 <= Length(Head) do
  begin
    liSize := PLongInt(@Head[n])^;
    if liSize < 4 then Break;
    if (PDWORD(@Head[n + 4])^ = $A0000001) and (n + 8 + 260 + 520 <= Length(Head)) then
    begin
      which := WideAt(n + 8 + 260);
      if which = '' then which := AnsiAt(n + 8);
      if which <> '' then target := which;
    end;
    Inc(n, liSize);
  end;
  if target = '' then target := relPath;

  if target = '' then Row('Цел', '(не се чете: целта е само като вътрешен идентификатор)')
  else Row('Цел', target);
  if args <> '' then
  begin
    // дълга поредица интервали се показва като брой, за да се види какво има след нея
    which := '';
    i := 1;
    while i <= Length(args) do
    begin
      if args[i] = ' ' then
      begin
        spaces := 0;
        while (i <= Length(args)) and (args[i] = ' ') do begin Inc(spaces); Inc(i); end;
        if spaces >= 8 then which := which + ' <' + U(spaces) + ' интервала> '
        else
          while spaces > 0 do begin which := which + ' '; Dec(spaces); end;
      end
      else
      begin
        which := which + args[i];
        Inc(i);
      end;
    end;
    if Length(which) > 700 then
      Row('Аргументи', Copy(which, 1, 700) + ' ... (още ' + U(Length(which) - 700) + ' знака)')
    else Row('Аргументи', which);
  end;
  if workDir <> '' then Row('Папка', workDir);
  if icon <> '' then Row('Икона', icon);

  if IsInterpreter(target, which) then
  begin
    if args <> '' then
      Flag(3, 'прекият път пуска ' + which + ' с команда: това не е препратка към документ')
    else
      Flag(1, 'прекият път сочи към ' + which);
  end;
  spaces := 0;
  for i := 1 to Length(args) do if args[i] = ' ' then Inc(spaces);
  if (Length(args) > 260) and (spaces * 2 > Length(args)) then
    Flag(3, 'аргументите са избутани с интервали, за да не се виждат в свойствата на прекия път');
  low := Lower(args);
  if (Pos('http://', low) > 0) or (Pos('https://', low) > 0) then
    Flag(2, 'в аргументите има интернет адрес');
  if (Pos('-enc', low) > 0) or (Pos('frombase64', low) > 0) or (Pos('-w hidden', low) > 0) or
     (Pos('-windowstyle hidden', low) > 0) then
    Flag(3, 'аргументите крият какво се изпълнява (кодиран низ или скрит прозорец)');
  if (Copy(target, 1, 2) = '\\') then
    Flag(2, 'целта е на мрежов път: изпълнимото идва от чужда машина');
end;

procedure CheckUrl;
var
  raw: RawByteString;
  txt, url, low: UnicodeString;
begin
  SetString(raw, PAnsiChar(@Head[0]), Length(Head));
  txt := UTF8Decode(raw);
  if txt = '' then txt := UnicodeString(raw);
  url := IniValue(txt, 'URL');
  Row('Адрес', url);
  low := Lower(url);
  if (Copy(low, 1, 7) = 'file://') or (Copy(low, 1, 2) = '\\') then
    Flag(3, 'интернет прекият път сочи към файл или мрежов дял, не към страница: ' +
            'изпълнява оттам и издава паролата ти (NTLM) на чуждия сървър')
  else if (Copy(low, 1, 7) <> 'http://') and (Copy(low, 1, 8) <> 'https://') and (low <> '') then
    Flag(2, 'адресът е с необичаен протокол: ' + Copy(url, 1, 40));
  if IniValue(txt, 'IconFile') <> '' then
    Row('Икона', IniValue(txt, 'IconFile'));
end;

{ ================= скриптове ================= }

procedure CheckScript;
type
  TInd = record
    Txt : AnsiString;
    Cls : Integer;        // 1 сваля · 2 изпълнява · 3 маскира · 4 автостарт · 5 крие
  end;
const
  Ind: array[0..40] of TInd = (
    (Txt: 'downloadstring'; Cls: 1), (Txt: 'downloadfile'; Cls: 1), (Txt: 'downloaddata'; Cls: 1),
    (Txt: 'invoke-webrequest'; Cls: 1), (Txt: 'iwr '; Cls: 1), (Txt: 'net.webclient'; Cls: 1),
    (Txt: 'msxml2.xmlhttp'; Cls: 1), (Txt: 'winhttp.winhttprequest'; Cls: 1),
    (Txt: 'adodb.stream'; Cls: 1), (Txt: 'bitsadmin'; Cls: 1), (Txt: 'certutil'; Cls: 1),
    (Txt: 'start-bitstransfer'; Cls: 1), (Txt: 'curl '; Cls: 1), (Txt: 'urlmon'; Cls: 1),
    (Txt: 'invoke-expression'; Cls: 2), (Txt: 'iex '; Cls: 2), (Txt: 'iex('; Cls: 2),
    (Txt: 'wscript.shell'; Cls: 2), (Txt: 'shell.application'; Cls: 2),
    (Txt: 'start-process'; Cls: 2), (Txt: 'shellexecute'; Cls: 2), (Txt: 'mshta'; Cls: 2),
    (Txt: 'regsvr32'; Cls: 2), (Txt: 'rundll32'; Cls: 2), (Txt: 'powershell'; Cls: 2),
    (Txt: 'executeglobal'; Cls: 2), (Txt: 'eval('; Cls: 2),
    (Txt: 'frombase64string'; Cls: 3), (Txt: '-encodedcommand'; Cls: 3), (Txt: ' -enc '; Cls: 3),
    (Txt: 'fromcharcode'; Cls: 3), (Txt: 'chrw('; Cls: 3), (Txt: '[char]'; Cls: 3),
    (Txt: 'unescape('; Cls: 3),
    (Txt: 'currentversion\run'; Cls: 4), (Txt: 'schtasks'; Cls: 4), (Txt: 'startup'; Cls: 4),
    (Txt: 'register-scheduledtask'; Cls: 4),
    (Txt: '-windowstyle hidden'; Cls: 5), (Txt: '-w hidden'; Cls: 5),
    (Txt: 'set-mppreference'; Cls: 5));
  ClsName: array[1..5] of UnicodeString =
    ('сваля от мрежата', 'изпълнява друг код', 'маскира съдържанието си',
     'записва се за автостарт', 'крие се или пипа защитата');
var
  data: TBytes_;
  i, p, k, line, longest, cur, urls, n: Integer;
  have: array[1..5] of Boolean;
  found: array[1..5] of UnicodeString;
  firstUrl: UnicodeString;
  a: AnsiString;
begin
  // UTF-16: махаме нулевите байтове, за да търсим като в обикновен текст
  if HeadIs(0, [$FF, $FE]) then
  begin
    SetLength(data, Length(Head) div 2);
    n := 0;
    i := 2;
    while i + 1 < Length(Head) do
    begin
      if Head[i + 1] = 0 then begin data[n] := Head[i]; Inc(n); end
      else begin data[n] := Ord('?'); Inc(n); end;
      Inc(i, 2);
    end;
    SetLength(data, n);
  end
  else
    data := Head;

  for k := 1 to 5 do begin have[k] := False; found[k] := ''; end;
  for i := 0 to High(Ind) do
  begin
    p := FindBytes(data, Ind[i].Txt);
    if p < 0 then Continue;
    line := 1;
    for k := 0 to p - 1 do if data[k] = 10 then Inc(line);
    have[Ind[i].Cls] := True;
    if Length(found[Ind[i].Cls]) < 90 then
    begin
      if found[Ind[i].Cls] <> '' then found[Ind[i].Cls] := found[Ind[i].Cls] + ', ';
      found[Ind[i].Cls] := found[Ind[i].Cls] + Trim(UnicodeString(Ind[i].Txt)) + ' (ред ' + U(line) + ')';
    end;
  end;

  // адреси
  urls := 0;
  firstUrl := '';
  p := 0;
  repeat
    p := FindBytes(data, 'http', p);
    if p < 0 then Break;
    if (p + 8 < Length(data)) and ((data[p + 4] = Ord(':')) or
       ((data[p + 4] in [Ord('s'), Ord('S')]) and (data[p + 5] = Ord(':')))) and
       (FindBytes(data, 'www.w3.org', p) <> p + 7) and (FindBytes(data, 'schemas.microsoft.com', p) <> p + 7) then
    begin
      Inc(urls);
      if firstUrl = '' then
      begin
        k := p;
        while (k < Length(data)) and (data[k] > 32) and not (data[k] in [34, 39, 41, 60, 62]) and
              (k - p < 120) do Inc(k);
        SetString(a, PAnsiChar(@data[p]), k - p);
        firstUrl := UnicodeString(a);
      end;
    end;
    Inc(p, 4);
  until False;

  // най-дългият ред: маскираният код обикновено е един безкраен ред
  longest := 0;
  cur := 0;
  line := 1;
  for i := 0 to High(data) do
    if data[i] = 10 then
    begin
      if cur > longest then longest := cur;
      cur := 0;
      Inc(line);
    end
    else Inc(cur);
  if cur > longest then longest := cur;
  Row('Скрипт', 'редове: ' + U(line) + ' · най-дългият е ' + U(longest) + ' знака · адреси: ' + U(urls));
  if firstUrl <> '' then Row('', 'първият адрес: ' + firstUrl);
  for k := 1 to 5 do
    if have[k] then Row('', ClsName[k] + ': ' + found[k]);
  if QWord(Length(Head)) < FileSize_ then
    Row('', '(прегледани са първите ' + SizeText(Length(Head)) + ')');

  if have[1] and have[2] then
    Flag(3, 'скриптът сваля нещо от мрежата и изпълнява код: класическият сваляч')
  else if have[1] then Flag(1, 'скриптът сваля от мрежата')
  else if have[2] then Flag(1, 'скриптът пуска други програми или код');
  if have[3] then Flag(2, 'скриптът маскира съдържанието си (Base64, сглобяване знак по знак)');
  if have[4] then Flag(2, 'скриптът се записва да тръгва сам');
  if have[5] then Flag(2, 'скриптът се крие или пипа настройките на Defender');
  if longest > 3000 then
    Flag(2, 'има ред от ' + U(longest) + ' знака: така изглежда маскиран код');
  if FromInternet and (ClassOf(Ext) = ecScript) then
    Flag(2, 'скрипт, свален от интернет');
end;

{ ================= ZIP и документи върху ZIP ================= }

procedure CheckZip;
var
  tail: TBytes_;
  tailLen, i, eocd, shown: Integer;
  tailOff, cdOff, cdSize: QWord;
  cd: TBytes_;
  p, total, enc, risky, nlen, elen, clen: Integer;
  gp: Word;
  nm, e, list: UnicodeString;
  a: AnsiString;
  isOffice, hasVba, isAppx, isJar: Boolean;
  cls: TExtClass;
begin
  tailLen := 66000;
  if QWord(tailLen) > FileSize_ then tailLen := FileSize_;
  tailOff := FileSize_ - QWord(tailLen);
  SetLength(tail, tailLen);
  if ReadAt(tailOff, @tail[0], tailLen) <> DWORD(tailLen) then Exit;
  eocd := -1;
  for i := tailLen - 22 downto 0 do
    if (tail[i] = $50) and (tail[i + 1] = $4B) and (tail[i + 2] = 5) and (tail[i + 3] = 6) then
    begin eocd := i; Break; end;
  if eocd < 0 then
  begin
    Row('Архив', 'не намирам края на ZIP структурата (повреден или много голям)');
    Exit;
  end;
  cdSize := PDWORD(@tail[eocd + 12])^;
  cdOff := PDWORD(@tail[eocd + 16])^;
  if (cdOff = $FFFFFFFF) or (cdSize = 0) or (cdSize > 32 * 1024 * 1024) or (cdOff + cdSize > FileSize_) then
  begin
    Row('Архив', 'съдържанието не се изброява (ZIP64 или необичайна структура)');
    Exit;
  end;
  SetLength(cd, cdSize);
  if ReadAt(cdOff, @cd[0], cdSize) <> cdSize then Exit;

  total := 0; enc := 0; risky := 0; shown := 0;
  list := '';
  isOffice := False; hasVba := False; isAppx := False; isJar := False;
  p := 0;
  while p + 46 <= Length(cd) do
  begin
    if PDWORD(@cd[p])^ <> $02014B50 then Break;
    gp := PWord(@cd[p + 8])^;
    nlen := PWord(@cd[p + 28])^;
    elen := PWord(@cd[p + 30])^;
    clen := PWord(@cd[p + 32])^;
    if p + 46 + nlen > Length(cd) then Break;
    SetString(a, PAnsiChar(@cd[p + 46]), nlen);
    if (gp and $800) <> 0 then nm := UTF8Decode(a) else nm := UnicodeString(a);
    Inc(total);
    if (gp and 1) <> 0 then Inc(enc);
    e := Lower(nm);
    if (Pos('word/', e) = 1) or (Pos('xl/', e) = 1) or (Pos('ppt/', e) = 1) then isOffice := True;
    if Pos('vbaproject.bin', e) > 0 then hasVba := True;
    if e = 'appxmanifest.xml' then isAppx := True;
    if e = 'meta-inf/manifest.mf' then isJar := True;
    if (nm <> '') and (nm[Length(nm)] <> '/') then
    begin
      cls := ClassOf(ExtOf(nm));
      if cls in [ecExec, ecScript, ecShortcut, ecContainer] then
      begin
        Inc(risky);
        if shown < 8 then
        begin
          if list <> '' then list := list + ', ';
          list := list + nm;
          Inc(shown);
        end;
      end;
    end;
    Inc(p, 46 + nlen + elen + clen);
  end;

  if isOffice then
  begin
    if hasVba then
    begin
      KindText := 'документ на Office с макроси';
      Row('Документ', 'Office (OOXML) · съдържа VBA макроси');
      if FromInternet then Flag(3, 'документ с макроси, свален от интернет')
      else Flag(2, 'документът съдържа макроси');
    end
    else
    begin
      KindText := 'документ на Office';
      Row('Документ', 'Office (OOXML) · без макроси');
    end;
    Exit;
  end;
  if isAppx then begin Row('Архив', 'пакет за Windows (APPX/MSIX) · файлове: ' + U(total)); Exit; end;
  if isJar then
  begin
    Row('Архив', 'Java архив (JAR) · файлове: ' + U(total));
    Flag(1, 'JAR се изпълнява с двоен клик, ако има Java');
    Exit;
  end;

  nm := 'файлове: ' + U(total);
  if enc > 0 then nm := nm + ' · шифровани: ' + U(enc);
  Row('Архив', nm);
  if risky > 0 then
  begin
    if risky > shown then list := list + ' ... и още ' + U(risky - shown);
    Row('', 'изпълними вътре: ' + list);
  end;
  if (enc > 0) and (risky > 0) then
    Flag(3, 'архив с парола и изпълними файлове вътре: паролата е там, за да не го види антивирусът')
  else if enc > 0 then
    Flag(1, 'архивът е с парола: антивирусът не може да погледне вътре')
  else if (risky > 0) and FromInternet then
    Flag(2, 'свален архив с изпълними файлове или скриптове вътре')
  else if risky > 0 then
    Flag(0, 'в архива има изпълними файлове или скриптове');
end;

procedure CheckOle;
var
  what: UnicodeString;
  macros: Boolean;
begin
  what := 'друг (възможно MSI инсталатор)';
  if FindWide(Head, 'WordDocument') >= 0 then what := 'Word (стар формат)'
  else if (FindWide(Head, 'Workbook') >= 0) or (FindWide(Head, 'Book') >= 0) then what := 'Excel (стар формат)'
  else if FindWide(Head, 'PowerPoint Document') >= 0 then what := 'PowerPoint (стар формат)'
  else if FindWide(Head, '__substg1.0_') >= 0 then what := 'писмо на Outlook (MSG)';
  macros := (FindWide(Head, '_VBA_PROJECT') >= 0) or (FindWide(Head, 'VBA') >= 0) and
            (FindBytes(Head, 'attribute vb_') >= 0);
  if Ext = 'msi' then what := 'MSI инсталатор';
  if what = 'MSI инсталатор' then Row('Вид', what)
  else if macros then Row('Документ', what + ' · съдържа VBA макроси')
  else Row('Документ', what);
  if macros then
  begin
    if FromInternet then Flag(3, 'документ с макроси, свален от интернет')
    else Flag(2, 'документът съдържа макроси');
  end
  else if (what <> 'MSI инсталатор') and (Pos('друг', what) = 0) and FromInternet then
    Flag(1, 'стар двоичен формат на Office от интернет: може да носи макроси и вградени обекти');
  if (Ext = 'msi') and FromInternet and not IsSigned then
    Flag(2, 'инсталатор от интернет без валиден подпис');
end;

procedure CheckPdf;
var
  s: UnicodeString;
begin
  s := '';
  if (FindBytes(Head, '/javascript') >= 0) or (FindBytes(Head, '/js ') >= 0) or (FindBytes(Head, '/js(') >= 0) then
    s := s + ' JavaScript';
  if FindBytes(Head, '/openaction') >= 0 then s := s + ' автоматично действие при отваряне';
  if FindBytes(Head, '/launch') >= 0 then s := s + ' пускане на програма';
  if FindBytes(Head, '/embeddedfile') >= 0 then s := s + ' вграден файл';
  if s = '' then Row('PDF', 'без активно съдържание в прегледаната част')
  else Row('PDF', 'съдържа:' + s);
  if FindBytes(Head, '/launch') >= 0 then Flag(3, 'PDF с команда за пускане на програма')
  else if (FindBytes(Head, '/javascript') >= 0) and (FindBytes(Head, '/openaction') >= 0) then
    Flag(2, 'PDF с JavaScript, който тръгва при отваряне')
  else if FindBytes(Head, '/embeddedfile') >= 0 then Flag(1, 'PDF с вграден файл');
end;

procedure CheckOtherKinds;
begin
  case Kind of
    fkIso, fkVhd:
      begin
        Row('Образ', 'монтира се с двоен клик като диск');
        if FromInternet then
          Flag(2, 'образ на диск от интернет: файловете вътре може да нямат белег от интернет ' +
                  'и SmartScreen да не ги спре')
        else Flag(0, 'образ на диск: провери какво има вътре, преди да пускаш оттам');
      end;
    fkRar, fk7z, fkCab:
      begin
        Row('Архив', 'съдържанието не се изброява за този формат');
        if FromInternet then Flag(0, 'свален архив: провери файловете след разархивиране');
      end;
    fkOneNote:
      begin
        Row('Документ', 'OneNote: може да носи вградени файлове зад картинка "кликни тук"');
        if (FindBytes(Head, '.hta') >= 0) or (FindBytes(Head, '.vbs') >= 0) or (FindBytes(Head, '.bat') >= 0) or
           (FindBytes(Head, '.cmd') >= 0) or (FindBytes(Head, 'powershell') >= 0) or
           (FindWide(Head, '.hta') >= 0) or (FindWide(Head, '.bat') >= 0) or (FindWide(Head, '.cmd') >= 0) then
          Flag(3, 'в бележника има вграден скрипт')
        else if FromInternet then Flag(1, 'бележник на OneNote от интернет');
      end;
    fkRtf:
      begin
        if (FindBytes(Head, '\objdata') >= 0) or (FindBytes(Head, '\objupdate') >= 0) then
        begin
          Row('Документ', 'RTF с вградени обекти');
          Flag(2, 'RTF с вграден обект: стар, но работещ начин за експлойт');
        end
        else Row('Документ', 'RTF без вградени обекти');
      end;
    fkHtml:
      begin
        if (FindBytes(Head, 'atob(') >= 0) and ((FindBytes(Head, 'blob') >= 0) or (FindBytes(Head, 'download') >= 0)) then
          Flag(3, 'страницата сглобява файл от кодиран низ и го подава за сваляне (HTML smuggling)')
        else if (Ext = 'svg') and (FindBytes(Head, '<script') >= 0) then
          Flag(3, 'SVG "картинка" със скрипт вътре')
        else if (Ext = 'hta') then
          Flag(2, 'HTA е програма, не страница: изпълнява се с пълни права на потребителя');
      end;
  end;
end;

{ ================= хеш и Defender ================= }

function HashFile: UnicodeString;
var
  hAlg, hHash, ho, buf: Pointer;
  objLen, cb: ULONG;
  rd: DWORD;
  dig: array[0..31] of Byte;
  i: Integer;
begin
  Result := '';
  hAlg := nil;
  if BCryptOpenAlgorithmProvider(hAlg, 'SHA256', nil, 0) <> 0 then Exit;
  objLen := 0;
  BCryptGetProperty(hAlg, 'ObjectLength', @objLen, SizeOf(objLen), cb, 0);
  if objLen = 0 then Exit;
  ho := GetMem(objLen);
  buf := GetMem(1024 * 1024);
  SetFilePointerEx(hFile, 0, nil, FILE_BEGIN);
  if BCryptCreateHash(hAlg, hHash, ho, objLen, nil, 0, 0) = 0 then
  begin
    while ReadFile(hFile, buf^, 1024 * 1024, rd, nil) and (rd > 0) do
      BCryptHashData(hHash, buf, rd, 0);
    if BCryptFinishHash(hHash, @dig[0], 32, 0) = 0 then
      for i := 0 to 31 do Result := Result + UnicodeString(LowerCase(IntToHex(dig[i], 2)));
    BCryptDestroyHash(hHash);
  end;
  FreeMem(ho);
  FreeMem(buf);
end;

{ сканиране на един файл без лечение: Defender само казва мнението си }
procedure AskDefender;
var
  exe, cmd, outText, threat: UnicodeString;
  buf: array[0..1023] of WideChar;
  sa: TSecurityAttributes;
  hRead, hWrite: THandle;
  si: TStartupInfoW;
  pi: TProcessInformation;
  cbuf: PWideChar;
  raw: array[0..4095] of Byte;
  got, code, avail: DWORD;
  a: AnsiString;
  t0: QWord;
  p, e: Integer;
begin
  ExpandEnvironmentStringsW('%ProgramFiles%\Windows Defender\MpCmdRun.exe', @buf[0], Length(buf));
  exe := UnicodeString(PWideChar(@buf[0]));
  if GetFileAttributesW(PWideChar(exe)) = $FFFFFFFF then
  begin
    Row('Defender', 'няма го на тази машина');
    Exit;
  end;
  sa.nLength := SizeOf(sa);
  sa.lpSecurityDescriptor := nil;
  sa.bInheritHandle := True;
  if not CreatePipe(hRead, hWrite, @sa, 0) then Exit;
  SetHandleInformation(hRead, 1, 0);
  FillChar(si, SizeOf(si), 0);
  si.cb := SizeOf(si);
  si.dwFlags := STARTF_USESTDHANDLES;
  si.hStdOutput := hWrite;
  si.hStdError := hWrite;
  FillChar(pi, SizeOf(pi), 0);
  cmd := '"' + exe + '" -Scan -ScanType 3 -File "' + Path + '" -DisableRemediation';
  cbuf := GetMem((Length(cmd) + 1) * SizeOf(WideChar));
  Move(PWideChar(cmd)^, cbuf^, (Length(cmd) + 1) * SizeOf(WideChar));
  if not CreateProcessW(nil, cbuf, nil, nil, True, $08000000, nil, nil, si, pi) then
  begin
    FreeMem(cbuf);
    CloseHandle(hRead);
    CloseHandle(hWrite);
    Row('Defender', 'не можах да го попитам (грешка ' + U(GetLastError) + ')');
    Exit;
  end;
  FreeMem(cbuf);
  CloseHandle(hWrite);
  outText := '';
  t0 := GetTickCount64;
  repeat
    avail := 0;
    while PeekNamedPipe(hRead, nil, 0, nil, @avail, nil) and (avail > 0) do
    begin
      got := 0;
      if not ReadFile(hRead, raw[0], SizeOf(raw), got, nil) or (got = 0) then Break;
      SetString(a, PAnsiChar(@raw[0]), got);
      outText := outText + UnicodeString(a);
    end;
    if WaitForSingleObject(pi.hProcess, 50) <> WAIT_TIMEOUT then Break;
    if GetTickCount64 - t0 > 90000 then
    begin
      TerminateProcess(pi.hProcess, 1);
      Break;
    end;
  until False;
  avail := 0;
  while PeekNamedPipe(hRead, nil, 0, nil, @avail, nil) and (avail > 0) do
  begin
    got := 0;
    if not ReadFile(hRead, raw[0], SizeOf(raw), got, nil) or (got = 0) then Break;
    SetString(a, PAnsiChar(@raw[0]), got);
    outText := outText + UnicodeString(a);
  end;
  code := 0;
  GetExitCodeProcess(pi.hProcess, code);
  CloseHandle(pi.hThread);
  CloseHandle(pi.hProcess);
  CloseHandle(hRead);

  if code = 2 then
  begin
    threat := '';
    p := Pos('Threat  ', outText);
    if p = 0 then p := Pos('Threat', outText);
    if p > 0 then
    begin
      p := p + 6;
      while (p <= Length(outText)) and ((outText[p] = ' ') or (outText[p] = ':') or (outText[p] = #9)) do Inc(p);
      e := p;
      while (e <= Length(outText)) and (outText[e] <> #13) and (outText[e] <> #10) do Inc(e);
      threat := Trim(Copy(outText, p, e - p));
    end;
    if threat = '' then Row('Defender', 'ОТКРИ ЗАПЛАХА')
    else Row('Defender', 'ОТКРИ: ' + threat);
    Flag(3, 'Defender го разпознава като заплаха');
  end
  else if code = 0 then
    Row('Defender', 'не намира нищо (само по сигнатури и облак, не е гаранция)')
  else
    Row('Defender', 'сканирането не мина (код ' + U(code) + ')');
end;

{ ================= действия ================= }

function OwnConsole: Boolean;
var
  list: array[0..3] of DWORD;
begin
  // пуснат от десния бутон: в конзолата сме само ние и прозорецът ще изчезне
  Result := GetConsoleProcessList_(@list[0], 4) <= 1;
end;

function AskLine(const Prompt: UnicodeString): string;
begin
  ConOut(Prompt);
  ReadLn(Result);
  Result := LowerCase(Trim(Result));
end;

procedure RunInSandbox;
var
  tmp: array[0..MAX_PATH] of WideChar;
  dir, wsb, xml: UnicodeString;
  h: THandle;
  r: RawByteString;
  w: DWORD;
  win: array[0..MAX_PATH] of WideChar;
begin
  GetWindowsDirectoryW(@win[0], MAX_PATH);
  if GetFileAttributesW(PWideChar(UnicodeString(PWideChar(@win[0])) + '\System32\WindowsSandbox.exe')) = $FFFFFFFF then
  begin
    ConLn('  Windows Sandbox не е включен. Включва се от dismtui, Features:');
    ConLn('  Containers-DisposableClientVM, после рестарт.');
    Exit;
  end;
  GetTempPathW(MAX_PATH, @tmp[0]);
  dir := UnicodeString(PWideChar(@tmp[0])) + 'fgate_sbx_' + U(GetTickCount64 and $FFFFFF);
  if not CreateDirectoryW(PWideChar(dir), nil) then
  begin
    ConLn('  Не мога да направя временната папка.');
    Exit;
  end;
  // само копие на този файл влиза вътре, не цялата папка, в която лежи
  if not CopyFileW(PWideChar(Path), PWideChar(dir + '\' + Name), True) then
  begin
    ConLn('  Не мога да копирам файла във временната папка.');
    Exit;
  end;
  xml := '<Configuration>'#13#10 +
         '  <Networking>Disable</Networking>'#13#10 +
         '  <ClipboardRedirection>Disable</ClipboardRedirection>'#13#10 +
         '  <vGPU>Disable</vGPU>'#13#10 +
         '  <MappedFolders><MappedFolder>'#13#10 +
         '    <HostFolder>' + dir + '</HostFolder>'#13#10 +
         '    <SandboxFolder>C:\proba</SandboxFolder>'#13#10 +
         '    <ReadOnly>true</ReadOnly>'#13#10 +
         '  </MappedFolder></MappedFolders>'#13#10 +
         '  <LogonCommand><Command>explorer.exe C:\proba</Command></LogonCommand>'#13#10 +
         '</Configuration>'#13#10;
  wsb := dir + '.wsb';
  h := CreateFileW(PWideChar(wsb), GENERIC_WRITE, 0, nil, CREATE_ALWAYS, 0, 0);
  if h = INVALID_HANDLE_VALUE then Exit;
  r := UTF8Encode(xml);
  WriteFile(h, r[1], Length(r), w, nil);
  CloseHandle(h);
  if ShellExecuteW_(0, 'open', PWideChar(wsb), nil, nil, SW_SHOWNORMAL) <= 32 then
    ConLn('  Не успях да пусна пясъчника.')
  else
  begin
    ConLn('  Пясъчникът тръгва: без мрежа, без клипборд, файлът е в C:\proba (само за четене).');
    ConLn('  Копието остава в ' + dir + ' - изтрий го, като свършиш.');
  end;
end;

procedure Actions;
var
  s: string;
begin
  repeat
    ConLn('');
    s := AskLine('  [P] пусни · [S] пясъчник · [V] VirusTotal · [D] изтрий · [Enter] нищо > ');
    if s = '' then Break;
    case s[1] of
      'p':
        begin
          if ((Strong > 0) or (Score >= 5)) and (AskLine('  Рискът е висок. Наистина ли да го пусна? [y/N] ') <> 'y') then Continue;
          if ShellExecuteW_(0, 'open', PWideChar(Path), nil, nil, SW_SHOWNORMAL) <= 32 then
            ConLn('  Не тръгна.')
          else Break;
        end;
      's': RunInSandbox;
      'v':
        if Sha256 <> '' then
          ShellExecuteW_(0, 'open', PWideChar('https://www.virustotal.com/gui/file/' + Sha256),
                         nil, nil, SW_SHOWNORMAL);
      'd':
        if AskLine('  Изтривам ' + Name + ' без кошче. Сигурно? [y/N] ') = 'y' then
        begin
          CloseHandle(hFile);
          hFile := INVALID_HANDLE_VALUE;
          if DeleteFileW(PWideChar(Path)) then begin ConLn('  Изтрит.'); Break; end
          else ConLn('  Не се изтри (грешка ' + U(GetLastError) + ').');
        end;
    end;
  until False;
end;

{ ================= десен бутон ================= }

procedure InstallMenu(Remove: Boolean);
var
  h: HKEY;
  exe: array[0..32767] of WideChar;
  cmd, title: UnicodeString;
  disp: DWORD;
const
  K = 'Software\Classes\*\shell\fgate';
begin
  if Remove then
  begin
    RegDeleteKeyW(HKEY_CURRENT_USER, K + '\command');
    RegDeleteKeyW(HKEY_CURRENT_USER, K);
    ConLn('Махнато от десния бутон.');
    Exit;
  end;
  GetModuleFileNameW(0, @exe[0], Length(exe));
  title := 'Провери с Шило';
  cmd := '"' + UnicodeString(PWideChar(@exe[0])) + '" "%1"';
  if RegCreateKeyExW(HKEY_CURRENT_USER, K, 0, nil, 0, KEY_WRITE, nil, h, @disp) = ERROR_SUCCESS then
  begin
    RegSetValueExW(h, nil, 0, REG_SZ, PWideChar(title), (Length(title) + 1) * 2);
    RegCloseKey(h);
  end;
  if RegCreateKeyExW(HKEY_CURRENT_USER, K + '\command', 0, nil, 0, KEY_WRITE, nil, h, @disp) = ERROR_SUCCESS then
  begin
    RegSetValueExW(h, nil, 0, REG_SZ, PWideChar(cmd), (Length(cmd) + 1) * 2);
    RegCloseKey(h);
    ConLn('Добавено: десен бутон върху файл -> "Провери с Шило".');
    ConLn('На Windows 11 е под "Покажи още опции" (или Shift + десен бутон).');
    ConLn('Командата сочи към ' + UnicodeString(PWideChar(@exe[0])) + ' - ако го преместиш, пусни /install пак.');
  end
  else
    ConLn('Не можах да запиша в регистъра.');
end;

{ ================= main ================= }
var
  i, n: Integer;
  arg, verdict: UnicodeString;
  fad: TWin32FileAttributeData;
  got: DWORD;
  st: TSystemTime;
  lft: TFileTime;
  full: array[0..32767] of WideChar;
  fp: PWideChar;
begin
  ConInit;
  DefaultFormatSettings.DecimalSeparator := '.';
  Path := '';
  for i := 1 to ParamCount do
  begin
    arg := UnicodeString(ParamStr(i));
    if Lower(arg) = '/q' then optQuiet := True
    else if Lower(arg) = '/nodef' then optNoDef := True
    else if Lower(Copy(arg, 1, 6)) = '/zone:' then optZoneFile := Copy(arg, 7, MaxInt)
    else if Lower(arg) = '/install' then begin InstallMenu(False); Halt(0); end
    else if Lower(arg) = '/uninstall' then begin InstallMenu(True); Halt(0); end
    else if (arg = '/?') or (arg = '-?') then Path := ''
    else Path := arg;
  end;
  if Path = '' then
  begin
    ConLn('fgate <файл> [/q] [/nodef]     провери файл, преди да го пуснеш');
    ConLn('fgate /install | /uninstall    "Провери с Шило" в десния бутон');
    Halt(1);
  end;
  fp := nil;
  if GetFullPathNameW(PWideChar(Path), Length(full), @full[0], fp) > 0 then
    Path := UnicodeString(PWideChar(@full[0]));
  Name := BaseName(Path);
  Ext := ExtOf(Name);

  hFile := CreateFileW(PWideChar(Path), GENERIC_READ,
             FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE, nil, OPEN_EXISTING, 0, 0);
  if hFile = INVALID_HANDLE_VALUE then
  begin
    ConLn('Не мога да отворя: ' + Path + ' (грешка ' + U(GetLastError) + ')');
    if (not optQuiet) and OwnConsole then ReadLn;
    Halt(3);
  end;
  FillChar(fad, SizeOf(fad), 0);
  GetFileAttributesExW(PWideChar(Path), GetFileExInfoStandard, @fad);
  FileSize_ := (QWord(fad.nFileSizeHigh) shl 32) or fad.nFileSizeLow;
  n := HEAD_MAX;
  if QWord(n) > FileSize_ then n := FileSize_;
  SetLength(Head, n);
  if n > 0 then
  begin
    got := ReadAt(0, @Head[0], n);
    SetLength(Head, got);
  end;

  ConLn('fgate · ' + Name);
  Row('Път', Path);
  FileTimeToLocalFileTime(fad.ftLastWriteTime, lft);
  FileTimeToSystemTime(lft, st);
  Row('Размер', SizeText(FileSize_) + ' · променен ' +
      UnicodeString(Format('%.4d-%.2d-%.2d %.2d:%.2d', [st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute])));

  DetectKind;
  if Ext <> '' then Row('Тип', KindText + ' · разширение .' + Ext)
  else Row('Тип', KindText + ' · без разширение');
  CheckOrigin;
  CheckName;
  CheckMismatch;
  CheckSignature;

  case Kind of
    fkPE:   CheckPE;
    fkLnk:  CheckLnk;
    fkUrl:  CheckUrl;
    fkZip:  CheckZip;
    fkOle:  CheckOle;
    fkPdf:  CheckPdf;
  else
    CheckOtherKinds;
  end;
  if (Kind in [fkText, fkHtml]) and ((ClassOf(Ext) = ecScript) or (Kind = fkHtml)) then
    CheckScript;

  Sha256 := HashFile;
  if Sha256 <> '' then Row('SHA-256', Sha256);
  if not optNoDef then AskDefender;

  ConLn('');
  if Length(Marks) = 0 then
    ConLn('  Белези: няма')
  else
  begin
    ConLn('  Белези');
    for i := 0 to High(Marks) do ConLn('   ' + Marks[i]);
  end;
  if (Strong > 0) or (Score >= 5) then verdict := 'ВИСОК РИСК'
  else if Score >= 2 then verdict := 'среден риск'
  else verdict := 'нисък риск';
  ConLn('');
  ConLn('  Оценка: ' + verdict + '   ([!!] силен белег · [! ] среден · [. ] слаб · [i ] бележка)');

  if not optQuiet then Actions;
  if hFile <> INVALID_HANDLE_VALUE then CloseHandle(hFile);
  if (Strong > 0) or (Score >= 5) then Halt(2)
  else if Score >= 2 then Halt(1);
end.

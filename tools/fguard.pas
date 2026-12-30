program fguard;
{ Броня: показва и включва защитите, които Windows вече има, но държи
  изключени или заровени в политики. Нищо свое не добавя към системата:
  няма услуга, няма драйвер, няма фонов процес. Само настройки.

  Четири групи:
    Defender   облачна защита, нежелани програми, мрежова защита, защитени папки
    ASR        правилата за намаляване на повърхността (Office да не пуска
               процеси, скрипт да не тръгва свален файл, lsass, флашки...)
    Windows    разширенията да се виждат, скриптовете да се отварят в Notepad,
               SmartScreen, UAC, защита на LSA
    Следи      одит на процесите с командния ред, лог на PowerShell: не пазят,
               а оставят диря, по която после се вижда какво е станало

  Употреба:
    fguard                 състояние
    fguard /apply          включи препоръчаните, които са изключени
    fguard /apply id ...   включи точно тези (и тези "по избор")
    fguard /audit          ASR правилата в режим одит: само записват, не спират
    fguard /off id ...     изключи точно тези
    fguard /undo           върни всичко, както беше преди първото /apply
  Ключове:
    /dry                   само покажи какво би направил
    /y                     не питай

  Как пише:
    - настройките на Defender и ASR минават през Set-MpPreference и
      Add-MpPreference (powershell.exe). Това е единственият поддържан
      начин, който работи при включена Tamper Protection и не оставя
      надписа "управлява се от вашата организация". Командата се показва,
      преди да тръгне.
    - всичко останало е директно в регистъра или през advapi32.
    - състоянието се чете само от регистъра, без PowerShell.

  Преди всяка промяна старата стойност се записва във fguard.undo до exe-то.
  Файлът пази най-старото състояние: второ /apply не го презаписва.

  Иска admin за писане. Състоянието се вижда и без. }
{$mode objfpc}{$H+}
{$codepage UTF8}
{$APPTYPE CONSOLE}

uses
  Windows, SysUtils, misc;

type
  TStrArr = array of UnicodeString;
  TKind = (kMp, kAsr, kReg, kScripts, kSmart, kUac, kAuditProc);
  TCode = (sOn, sOff, sAudit, sWarn, sUnknown);

  TItem = record
    Id    : UnicodeString;
    Group : Integer;                // 1 Defender · 2 ASR · 3 Windows · 4 Следи
    Title : UnicodeString;
    Note  : UnicodeString;          // странични ефекти; празно, ако няма
    Kind  : TKind;
    Rec   : Boolean;                // влиза в /apply без изрично име
    // kMp: параметър на Set-MpPreference + къде е в регистъра
    Param, SubKey, ValName : UnicodeString;
    Want  : DWORD;                  // стойността "включено"
    AbsentOn : Boolean;             // липсваща стойност значи включено
    // kAsr
    Guid  : UnicodeString;
    // kReg: SubKey/ValName/Want + корен
    Root  : UnicodeString;          // HKLM | HKCU
  end;

  TAuditInfo = record
    SubCat : TGUID;
    Info   : ULONG;
    Cat    : TGUID;
  end;
  PAuditInfo = ^TAuditInfo;

const
  DEF_LOCAL  = 'SOFTWARE\Microsoft\Windows Defender';
  DEF_POLICY = 'SOFTWARE\Policies\Microsoft\Windows Defender';
  ASR_SUB    = '\Windows Defender Exploit Guard\ASR\Rules';
  KEY64      = $0100;               // KEY_WOW64_64KEY
  NOTEPAD_CMD = '"%SystemRoot%\System32\notepad.exe" "%1"';
  ScriptClasses: array[0..6] of UnicodeString =
    ('JSFile', 'JSEFile', 'VBSFile', 'VBEFile', 'WSFFile', 'WSHFile', 'htafile');
  // подкатегорията "Process Creation": по GUID, защото името ѝ е преведено
  GUID_ProcCreation: TGUID = '{0CCE922B-69AE-11D9-BED3-505054503030}';

function AuditQuerySystemPolicy(pGuids: PGUID; Count: ULONG; out ppPolicy: PAuditInfo): ByteBool;
  stdcall; external 'advapi32.dll';
function AuditSetSystemPolicy(pPolicy: PAuditInfo; Count: ULONG): ByteBool;
  stdcall; external 'advapi32.dll';
procedure AuditFree(Buffer: Pointer); stdcall; external 'advapi32.dll';
function OpenSCManagerW_(Machine, Database: PWideChar; Access: DWORD): THandle;
  stdcall; external 'advapi32.dll' name 'OpenSCManagerW';
function OpenServiceW_(hSCM: THandle; Name: PWideChar; Access: DWORD): THandle;
  stdcall; external 'advapi32.dll' name 'OpenServiceW';
function QueryServiceStatus_(hSvc: THandle; Status: Pointer): BOOL;
  stdcall; external 'advapi32.dll' name 'QueryServiceStatus';
function CloseServiceHandle_(h: THandle): BOOL;
  stdcall; external 'advapi32.dll' name 'CloseServiceHandle';
function AdjustTokenPrivileges_(Tok: THandle; DisableAll: BOOL; NewState: Pointer;
  Len: DWORD; Prev: Pointer; RetLen: PDWORD): BOOL;
  stdcall; external 'advapi32.dll' name 'AdjustTokenPrivileges';

var
  Items : array of TItem;
  optDry : Boolean = False;
  optYes : Boolean = False;
  Elevated : Boolean = False;
  UndoPath : UnicodeString;
  UndoLog  : Boolean = True;        // False, докато се изпълнява самото /undo
  UndoHave : TStrArr;               // целите, за които вече има запис
  PsQueue  : UnicodeString = '';    // натрупаните команди за PowerShell
  AsrIds, AsrActs : UnicodeString;
  Changes : Integer = 0;

{ ================= помощни ================= }

function U(i: Int64): UnicodeString;
begin Result := UnicodeString(IntToStr(i)); end;

function Pad(const s: UnicodeString; w: Integer): UnicodeString;
begin
  Result := s;
  while Length(Result) < w do Result := Result + ' ';
end;

function RootKey(const r: UnicodeString): HKEY;
begin
  if r = 'HKCU' then Result := HKEY_CURRENT_USER else Result := HKEY_LOCAL_MACHINE;
end;

function IsElevated: Boolean;
var
  tok: THandle;
  el, sz: DWORD;
begin
  Result := False;
  if OpenProcessToken(GetCurrentProcess, TOKEN_QUERY, tok) then
  begin
    sz := 0;
    el := 0;
    if GetTokenInformation(tok, TOKEN_INFORMATION_CLASS(20), @el, SizeOf(el), sz) then
      Result := el <> 0;
    CloseHandle(tok);
  end;
end;

procedure EnablePrivilege(const Name: UnicodeString);
var
  tok: THandle;
  tp: TTokenPrivileges;
  rl: DWORD;
begin
  if not OpenProcessToken(GetCurrentProcess, TOKEN_ADJUST_PRIVILEGES or TOKEN_QUERY, tok) then Exit;
  tp.PrivilegeCount := 1;
  tp.Privileges[0].Attributes := SE_PRIVILEGE_ENABLED;
  if LookupPrivilegeValueW(nil, PWideChar(Name), tp.Privileges[0].Luid) then
  begin
    rl := 0;
    AdjustTokenPrivileges_(tok, False, @tp, SizeOf(tp), nil, @rl);
  end;
  CloseHandle(tok);
end;

function ExeDir: UnicodeString;
var
  buf: array[0..32767] of WideChar;
  n: DWORD;
begin
  n := GetModuleFileNameW(0, @buf[0], Length(buf));
  SetString(Result, PWideChar(@buf[0]), n);
  Result := ExtractFilePath(Result);
end;

{ ================= регистър ================= }

{ чете стойност като текст; Typ = REG_* или 0, ако я няма }
function RegRead(Root: HKEY; const Key, Val: UnicodeString;
                 out Typ: DWORD; out Data: UnicodeString): Boolean;
var
  h: HKEY;
  sz, d: DWORD;
  buf: array of Byte;
begin
  Result := False;
  Typ := 0;
  Data := '';
  if RegOpenKeyExW(Root, PWideChar(Key), 0, KEY_READ or KEY64, h) <> ERROR_SUCCESS then Exit;
  sz := 0;
  if RegQueryValueExW(h, PWideChar(Val), nil, @Typ, nil, @sz) = ERROR_SUCCESS then
  begin
    SetLength(buf, sz + 4);
    FillChar(buf[0], sz + 4, 0);
    if (sz = 0) or (RegQueryValueExW(h, PWideChar(Val), nil, @Typ, @buf[0], @sz) = ERROR_SUCCESS) then
    begin
      Result := True;
      if Typ = REG_DWORD then
      begin
        d := PDWORD(@buf[0])^;
        Data := U(d);
      end
      else if (Typ = REG_SZ) or (Typ = REG_EXPAND_SZ) then
        Data := UnicodeString(PWideChar(@buf[0]));
    end;
  end;
  if not Result then Typ := 0;
  RegCloseKey(h);
end;

function RegReadNum(Root: HKEY; const Key, Val: UnicodeString; out N: DWORD): Boolean;
var
  typ: DWORD;
  s: UnicodeString;
begin
  N := 0;
  Result := RegRead(Root, Key, Val, typ, s) and (s <> '');
  if Result then N := DWORD(StrToInt64Def(string(s), 0));
end;

{ настройка на Defender: политиката надделява над локалната стойност }
function DefRead(const Sub, Val: UnicodeString; out N: DWORD; out FromPolicy: Boolean): Boolean;
begin
  FromPolicy := RegReadNum(HKEY_LOCAL_MACHINE, DEF_POLICY + Sub, Val, N);
  if FromPolicy then Exit(True);
  Result := RegReadNum(HKEY_LOCAL_MACHINE, DEF_LOCAL + Sub, Val, N);
end;

function RegWriteRaw(Root: HKEY; const Key, Val: UnicodeString; Typ: DWORD;
                     const Data: UnicodeString): Boolean;
var
  h: HKEY;
  d, disp: DWORD;
  rc: LongInt;
begin
  Result := False;
  if RegCreateKeyExW(Root, PWideChar(Key), 0, nil, 0, KEY_WRITE or KEY64, nil, h, @disp)
     <> ERROR_SUCCESS then Exit;
  if Typ = REG_DWORD then
  begin
    d := DWORD(StrToInt64Def(string(Data), 0));
    rc := RegSetValueExW(h, PWideChar(Val), 0, REG_DWORD, @d, 4);
  end
  else
    rc := RegSetValueExW(h, PWideChar(Val), 0, Typ, PWideChar(Data),
                         (Length(Data) + 1) * SizeOf(WideChar));
  Result := rc = ERROR_SUCCESS;
  RegCloseKey(h);
end;

function RegDeleteRaw(Root: HKEY; const Key, Val: UnicodeString): Boolean;
var
  h: HKEY;
begin
  Result := False;
  if RegOpenKeyExW(Root, PWideChar(Key), 0, KEY_WRITE or KEY64, h) <> ERROR_SUCCESS then Exit(True);
  Result := RegDeleteValueW(h, PWideChar(Val)) in [ERROR_SUCCESS, ERROR_FILE_NOT_FOUND];
  RegCloseKey(h);
end;

{ ================= undo ================= }

function Field(const Line: UnicodeString; Index: Integer): UnicodeString;
var
  i, cur, start: Integer;
begin
  Result := '';
  cur := 0;
  start := 1;
  for i := 1 to Length(Line) + 1 do
    if (i > Length(Line)) or (Line[i] = #9) then
    begin
      if cur = Index then Exit(Copy(Line, start, i - start));
      Inc(cur);
      start := i + 1;
    end;
end;


procedure UndoLoadTargets;
var
  f: TextFile;
  raw: RawByteString;
  line: UnicodeString;
begin
  SetLength(UndoHave, 0);
  {$I-}
  AssignFile(f, UndoPath);
  Reset(f);
  {$I+}
  if IOResult <> 0 then Exit;
  while not Eof(f) do
  begin
    ReadLn(f, raw);
    line := UTF8Decode(raw);
    if line = '' then Continue;
    // целта: при reg са първите четири полета, при останалите първите две
    if Field(line, 0) = 'reg' then
      line := Field(line, 0) + #9 + Field(line, 1) + #9 + Field(line, 2) + #9 + Field(line, 3)
    else
      line := Field(line, 0) + #9 + Field(line, 1);
    SetLength(UndoHave, Length(UndoHave) + 1);
    UndoHave[High(UndoHave)] := line;
  end;
  CloseFile(f);
end;

{ записва обратната операция, ако за тази цел още няма запис }
procedure UndoAdd(const Target, OldValue: UnicodeString);
var
  i: Integer;
  h: THandle;
  r: RawByteString;
  w: DWORD;
begin
  if (not UndoLog) or optDry then Exit;
  for i := 0 to High(UndoHave) do
    if UndoHave[i] = Target then Exit;
  SetLength(UndoHave, Length(UndoHave) + 1);
  UndoHave[High(UndoHave)] := Target;
  h := CreateFileW(PWideChar(UndoPath), FILE_APPEND_DATA, FILE_SHARE_READ, nil,
                   OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, 0);
  if h = INVALID_HANDLE_VALUE then
  begin
    ConLn('  !! не мога да запиша ' + UndoPath + ': тази промяна няма да може да се върне с /undo');
    Exit;
  end;
  r := UTF8Encode(Target + #9 + OldValue + #13#10);
  SetFilePointer(h, 0, nil, FILE_END);
  WriteFile(h, r[1], Length(r), w, nil);
  CloseHandle(h);
end;

{ ================= примитивите, през които минава всяка промяна ================= }

procedure DoReg(const Root, Key, Val: UnicodeString; Typ: DWORD; const Data: UnicodeString);
var
  oldTyp: DWORD;
  oldData, shown, tname: UnicodeString;
begin
  if Val = '' then shown := '(по подразбиране)' else shown := Val;
  if Typ = REG_DWORD then tname := 'REG_DWORD'
  else if Typ = REG_EXPAND_SZ then tname := 'REG_EXPAND_SZ' else tname := 'REG_SZ';
  ConLn('  reg  ' + Root + '\' + Key + '  ' + shown + ' = ' + Data + '  (' + tname + ')');
  Inc(Changes);
  if optDry then Exit;
  if RegRead(RootKey(Root), Key, Val, oldTyp, oldData) then
    UndoAdd('reg'#9 + Root + #9 + Key + #9 + Val, U(oldTyp) + #9 + oldData)
  else
    UndoAdd('reg'#9 + Root + #9 + Key + #9 + Val, '0'#9);
  if not RegWriteRaw(RootKey(Root), Key, Val, Typ, Data) then
    ConLn('  !! записът не мина (грешка ' + U(GetLastError) + ')');
end;

procedure DoRegDelete(const Root, Key, Val: UnicodeString);
var
  shown: UnicodeString;
begin
  if Val = '' then shown := '(по подразбиране)' else shown := Val;
  ConLn('  reg  ' + Root + '\' + Key + '  ' + shown + '  -> изтрива се');
  Inc(Changes);
  if optDry then Exit;
  if not RegDeleteRaw(RootKey(Root), Key, Val) then ConLn('  !! изтриването не мина');
end;

procedure DoMp(const It: TItem; NewVal: DWORD);
var
  old: DWORD;
  pol, have: Boolean;
begin
  have := DefRead(It.SubKey, It.ValName, old, pol);
  if have then UndoAdd('mp'#9 + It.Param, U(old))
  else UndoAdd('mp'#9 + It.Param, 'absent');
  PsQueue := PsQueue + ' Set-MpPreference -' + It.Param + ' ' + U(NewVal) + ';';
  Inc(Changes);
end;

function AsrRead(const Guid: UnicodeString; out Act: DWORD; out FromPolicy: Boolean): Boolean;
begin
  FromPolicy := RegReadNum(HKEY_LOCAL_MACHINE, DEF_POLICY + ASR_SUB, Guid, Act);
  if FromPolicy then Exit(True);
  Result := RegReadNum(HKEY_LOCAL_MACHINE, DEF_LOCAL + ASR_SUB, Guid, Act);
end;

function AsrActName(a: DWORD): UnicodeString;
begin
  case a of
    1: Result := 'Enabled';
    2: Result := 'AuditMode';
    6: Result := 'Warn';
  else Result := 'Disabled';
  end;
end;

procedure DoAsr(const Guid: UnicodeString; NewAct: DWORD);
var
  old: DWORD;
  pol: Boolean;
begin
  if AsrRead(Guid, old, pol) then UndoAdd('asr'#9 + Guid, U(old))
  else UndoAdd('asr'#9 + Guid, '0');
  if AsrIds <> '' then begin AsrIds := AsrIds + ','; AsrActs := AsrActs + ','; end;
  AsrIds := AsrIds + Guid;
  AsrActs := AsrActs + AsrActName(NewAct);
  Inc(Changes);
end;

function AuditRead(out Bits: DWORD): Boolean;
var
  p: PAuditInfo;
  g: TGUID;
begin
  Result := False;
  Bits := 0;
  g := GUID_ProcCreation;
  p := nil;
  if AuditQuerySystemPolicy(@g, 1, p) and (p <> nil) then
  begin
    Bits := p^.Info;
    Result := True;
    AuditFree(p);
  end;
end;

procedure DoAudit(NewBits: DWORD);
var
  old: DWORD;
  info: TAuditInfo;
begin
  ConLn('  одит Process Creation = ' + U(NewBits) + '  (1 успех · 2 неуспех · 3 и двете)');
  Inc(Changes);
  if optDry then Exit;
  if AuditRead(old) then UndoAdd('audit'#9'proc', U(old)) else UndoAdd('audit'#9'proc', '0');
  FillChar(info, SizeOf(info), 0);
  info.SubCat := GUID_ProcCreation;
  if NewBits = 0 then info.Info := 4          // POLICY_AUDIT_EVENT_NONE
  else info.Info := NewBits;
  if not AuditSetSystemPolicy(@info, 1) then
    ConLn('  !! одитът не се смени (грешка ' + U(GetLastError) + ')');
end;

{ изпълнява натрупаното за Defender с едно пускане на PowerShell }
function FlushPowerShell: Boolean;
var
  cmd, body: UnicodeString;
  si: TStartupInfoW;
  pi: TProcessInformation;
  buf: PWideChar;
  code: DWORD;
begin
  Result := True;
  body := PsQueue;
  if AsrIds <> '' then
    body := body + ' Add-MpPreference -AttackSurfaceReductionRules_Ids ' + AsrIds +
            ' -AttackSurfaceReductionRules_Actions ' + AsrActs + ';';
  PsQueue := '';
  AsrIds := '';
  AsrActs := '';
  if body = '' then Exit;
  cmd := 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "' +
         '$ErrorActionPreference=''Stop'';' + body + '"';
  ConLn('  ' + cmd);
  if optDry then Exit;
  FillChar(si, SizeOf(si), 0);
  si.cb := SizeOf(si);
  FillChar(pi, SizeOf(pi), 0);
  buf := GetMem((Length(cmd) + 1) * SizeOf(WideChar));
  Move(PWideChar(cmd)^, buf^, (Length(cmd) + 1) * SizeOf(WideChar));
  if CreateProcessW(nil, buf, nil, nil, True, 0, nil, nil, si, pi) then
  begin
    WaitForSingleObject(pi.hProcess, INFINITE);
    code := 1;
    GetExitCodeProcess(pi.hProcess, code);
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    if code <> 0 then
    begin
      ConLn('  !! PowerShell върна ' + U(code) + ': Defender не прие промяната');
      Result := False;
    end;
  end
  else
  begin
    ConLn('  !! не мога да пусна powershell.exe (грешка ' + U(GetLastError) + ')');
    Result := False;
  end;
  FreeMem(buf);
end;

{ ================= таблицата със защитите ================= }

procedure Add(const Id: UnicodeString; Group: Integer; Kind: TKind; Rec: Boolean;
              const Title, Note: UnicodeString);
begin
  SetLength(Items, Length(Items) + 1);
  with Items[High(Items)] do
  begin
    Param := ''; SubKey := ''; ValName := ''; Guid := ''; Root := 'HKLM';
    Want := 1; AbsentOn := False;
  end;
  Items[High(Items)].Id := Id;
  Items[High(Items)].Group := Group;
  Items[High(Items)].Kind := Kind;
  Items[High(Items)].Rec := Rec;
  Items[High(Items)].Title := Title;
  Items[High(Items)].Note := Note;
end;

procedure Mp(const Id: UnicodeString; Rec: Boolean; const Title, Note, Param, Sub, Val: UnicodeString;
             Want: DWORD; AbsentOn: Boolean);
begin
  Add(Id, 1, kMp, Rec, Title, Note);
  Items[High(Items)].Param := Param;
  Items[High(Items)].SubKey := Sub;
  Items[High(Items)].ValName := Val;
  Items[High(Items)].Want := Want;
  Items[High(Items)].AbsentOn := AbsentOn;
end;

procedure Asr(const Id: UnicodeString; Rec: Boolean; const Guid, Title, Note: UnicodeString);
begin
  Add(Id, 2, kAsr, Rec, Title, Note);
  Items[High(Items)].Guid := Guid;
end;

procedure Reg(const Id: UnicodeString; Group: Integer; Rec: Boolean;
              const Title, Note, Root, Key, Val: UnicodeString; Want: DWORD);
begin
  Add(Id, Group, kReg, Rec, Title, Note);
  Items[High(Items)].Root := Root;
  Items[High(Items)].SubKey := Key;
  Items[High(Items)].ValName := Val;
  Items[High(Items)].Want := Want;
end;

procedure BuildTable;
begin
  // ---------- Defender ----------
  Mp('cloud', True, 'Облачна защита (MAPS)', '',
     'MAPSReporting', '\Spynet', 'SpynetReporting', 2, True);
  Mp('cloudlevel', True, 'Облачно блокиране: високо ниво',
     'по-често спира рядко срещани програми, докато облакът ги провери',
     'CloudBlockLevel', '\MpEngine', 'MpCloudBlockLevel', 2, False);
  Mp('pua', True, 'Спиране на нежелани програми (PUA)', '',
     'PUAProtection', '', 'PUAProtection', 1, False);
  Mp('netprot', True, 'Мрежова защита (опасни адреси от всяка програма)', '',
     'EnableNetworkProtection', '\Windows Defender Exploit Guard\Network Protection',
     'EnableNetworkProtection', 1, False);
  Mp('cfa', False, 'Защитени папки срещу криптовируси',
     'непознати програми, и твоите собствени exe-та, няма да могат да пишат в Documents, ' +
     'Desktop и Pictures, докато не ги разрешиш',
     'EnableControlledFolderAccess', '\Windows Defender Exploit Guard\Controlled Folder Access',
     'EnableControlledFolderAccess', 1, False);

  // ---------- ASR ----------
  Asr('asr-mail', True, 'be9ba2d9-53ea-4cdc-84e5-9b1eeee46550',
      'Изпълними файлове от пощата не тръгват', '');
  Asr('asr-office-child', True, 'd4f940ab-401b-4efc-aadc-ad5f3c50688a',
      'Office не пуска други процеси', '');
  Asr('asr-office-exe', True, '3b576869-a4ec-4529-8536-b80a7769e899',
      'Office не записва изпълними файлове', '');
  Asr('asr-office-inject', True, '75668c1f-73b5-4cf0-bb93-3ecf5cb7cc84',
      'Office не инжектира код в други процеси', '');
  Asr('asr-office-api', True, '92e97fa1-2edf-4476-bdd6-9dd0b4dddc7b',
      'Макросите не викат Win32 API', '');
  Asr('asr-outlook-child', True, '26190899-1602-49e8-8b27-eb1d0a1ce869',
      'Outlook не пуска други процеси', '');
  Asr('asr-adobe-child', True, '7674ba52-37eb-4a4f-a9a1-f0f9a1619a2c',
      'Adobe Reader не пуска други процеси', '');
  Asr('asr-script-dl', True, 'd3e037e1-3eb8-44c8-a917-57927947596d',
      'JS и VBS не пускат свалени изпълними файлове', '');
  Asr('asr-obfus', True, '5beb7efe-fd9a-4556-801d-275e5ffc04cc',
      'Замаскираните скриптове не тръгват', '');
  Asr('asr-ransom', True, 'c1db55ab-c21a-4637-bb3f-a12568109d35',
      'Разширена защита от криптовируси', '');
  Asr('asr-lsass', True, '9e6c4e1f-7d60-472f-ba1a-a39ef669e4b2',
      'Никой не чете паметта на lsass (кражба на пароли)', '');
  Asr('asr-usb', True, 'b2b3f03d-6a65-4f7b-a9c7-1c7ef74a9ba4',
      'Неподписано от флашка не тръгва', '');
  Asr('asr-wmi-persist', True, 'e6db77e5-3df2-4cf1-b95a-636979351e5b',
      'Без автостарт през WMI абонаменти', '');
  Asr('asr-drivers', True, '56a863a9-875e-4185-98a7-b882c64b5ce5',
      'Без злоупотреба с уязвими подписани драйвери', '');
  Asr('asr-safemode', True, '33ddedf1-c6e0-47cb-833e-de6133960387',
      'Програма не може да рестартира в Safe Mode', '');
  Asr('asr-fake-tools', True, 'c0033c00-d16d-4114-a5a0-dc9b3a7d2ceb',
      'Копия и имитации на системни тулове не тръгват', '');
  Asr('asr-psexec', False, 'd1e49aac-8f56-4280-b9ba-993a6d77406c',
      'Процеси, създадени през PSExec и WMI, не тръгват',
      'чупи отдалечено администриране и някои инсталатори');
  Asr('asr-prevalence', False, '01443614-cd74-433a-b99e-2ecdc07bfc25',
      'Тръгват само познати, стари или доверени exe-та',
      'ще спира всяко exe, което току-що си компилирал; не е за машина, на която се програмира');

  // ---------- Windows ----------
  Reg('ext', 3, True, 'Разширенията на файловете се виждат', '', 'HKCU',
      'Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced', 'HideFileExt', 0);
  Add('scripts', 3, kScripts, True, 'Двоен клик върху скрипт го отваря в Notepad',
      '.js .jse .vbs .vbe .wsf .wsh .hta вече не се изпълняват с клик; cscript работи както преди');
  Add('smartscreen', 3, kSmart, True, 'SmartScreen за свалени програми', '');
  Add('uac', 3, kUac, True, 'UAC е включен и пита', 'включването от нулата иска рестарт');
  Reg('lsa', 3, False, 'Защита на LSA (lsass като защитен процес)',
      'иска рестарт; неподписани модули за смарт карти и токени спират да се зареждат в lsass. ' +
      'Провери подписването с токена, преди да го оставиш включено', 'HKLM',
      'SYSTEM\CurrentControlSet\Control\Lsa', 'RunAsPPL', 1);

  // ---------- Следи ----------
  Add('audit-proc', 4, kAuditProc, True, 'Всеки пуснат процес се записва (събитие 4688)', '');
  Reg('audit-cmd', 4, True, 'С командния ред в записа', '', 'HKLM',
      'SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System\Audit',
      'ProcessCreationIncludeCmdLine_Enabled', 1);
  Reg('pslog', 4, True, 'PowerShell записва какво изпълнява (събитие 4104)', '', 'HKLM',
      'SOFTWARE\Policies\Microsoft\Windows\PowerShell\ScriptBlockLogging',
      'EnableScriptBlockLogging', 1);
end;

{ ================= четене на състоянието ================= }

function ScriptsState(out Detail: UnicodeString): TCode;
var
  i, n: Integer;
  typ: DWORD;
  cmd: UnicodeString;
begin
  n := 0;
  for i := 0 to High(ScriptClasses) do
    if RegRead(HKEY_LOCAL_MACHINE, 'SOFTWARE\Classes\' + ScriptClasses[i] + '\shell\open\command',
               '', typ, cmd) and (Pos('notepad', WideLowerCase(cmd)) > 0) then Inc(n);
  Detail := U(n) + ' от ' + U(Length(ScriptClasses)) + ' вида';
  if n = Length(ScriptClasses) then Result := sOn
  else if n = 0 then Result := sOff
  else Result := sWarn;
end;

function ItemState(const It: TItem; out Detail: UnicodeString): TCode;
var
  n, a, b: DWORD;
  pol: Boolean;
  typ: DWORD;
  s: UnicodeString;
begin
  Detail := '';
  Result := sUnknown;
  case It.Kind of
    kMp:
      if DefRead(It.SubKey, It.ValName, n, pol) then
      begin
        if It.Param = 'MAPSReporting' then
        begin if n >= 1 then Result := sOn else Result := sOff; end
        else if It.Param = 'CloudBlockLevel' then
        begin if n >= It.Want then Result := sOn else Result := sOff; end
        else if n = 1 then Result := sOn
        else if n = 2 then Result := sAudit
        else Result := sOff;
        Detail := 'стойност ' + U(n);
        if pol then Detail := Detail + ', от политика';
      end
      else if It.AbsentOn then begin Result := sOn; Detail := 'по подразбиране'; end
      else Result := sOff;
    kAsr:
      if AsrRead(It.Guid, n, pol) then
      begin
        case n of
          1: Result := sOn;
          2: Result := sAudit;
          6: Result := sWarn;
        else Result := sOff;
        end;
        if pol then Detail := 'от политика';
      end
      else Result := sOff;
    kReg:
      if RegReadNum(RootKey(It.Root), It.SubKey, It.ValName, n) then
      begin
        if It.Id = 'lsa' then
        begin if n >= 1 then Result := sOn else Result := sOff; end
        else if n = It.Want then Result := sOn else Result := sOff;
      end
      else Result := sOff;
    kScripts:
      Result := ScriptsState(Detail);
    kSmart:
      begin
        Result := sOn;                         // включен е, освен ако нещо го е спряло
        if RegReadNum(HKEY_LOCAL_MACHINE, 'SOFTWARE\Policies\Microsoft\Windows\System',
                      'EnableSmartScreen', n) then
        begin
          if n = 0 then Result := sOff;
          Detail := 'от политика';
        end
        else if RegRead(HKEY_LOCAL_MACHINE, 'SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer',
                        'SmartScreenEnabled', typ, s) then
        begin
          if WideLowerCase(s) = 'off' then Result := sOff;
          Detail := s;
        end;
      end;
    kUac:
      begin
        // липсваща стойност = подразбирането на Windows: включен, пита
        if not RegReadNum(HKEY_LOCAL_MACHINE,
             'SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System', 'EnableLUA', a) then a := 1;
        if not RegReadNum(HKEY_LOCAL_MACHINE,
             'SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System',
             'ConsentPromptBehaviorAdmin', b) then b := 5;
        if a = 0 then begin Result := sOff; Detail := 'изключен изцяло'; end
        else if b = 0 then begin Result := sOff; Detail := 'вдига права, без да пита'; end
        else if b = 2 then begin Result := sOn; Detail := 'пита винаги'; end
        else Result := sOn;
      end;
    kAuditProc:
      if AuditRead(n) then
      begin
        if (n and 1) <> 0 then Result := sOn else Result := sOff;
      end
      else begin Result := sUnknown; Detail := 'иска admin'; end;
  end;
end;

{ ================= включване и изключване ================= }

procedure ApplyItem(const It: TItem; TurnOn: Boolean; AuditOnly: Boolean);
var
  i: Integer;
  n: DWORD;
begin
  case It.Kind of
    kMp:
      if TurnOn then DoMp(It, It.Want) else DoMp(It, 0);
    kAsr:
      if not TurnOn then DoAsr(It.Guid, 0)
      else if AuditOnly then DoAsr(It.Guid, 2)
      else DoAsr(It.Guid, 1);
    kReg:
      if TurnOn then DoReg(It.Root, It.SubKey, It.ValName, REG_DWORD, U(It.Want))
      else if It.Id = 'ext' then DoReg(It.Root, It.SubKey, It.ValName, REG_DWORD, '1')
      else DoReg(It.Root, It.SubKey, It.ValName, REG_DWORD, '0');
    kScripts:
      if TurnOn then
      begin
        for i := 0 to High(ScriptClasses) do
          DoReg('HKLM', 'SOFTWARE\Classes\' + ScriptClasses[i] + '\shell\open\command', '',
                REG_EXPAND_SZ, NOTEPAD_CMD);
      end
      else
        ConLn('  скриптовете се връщат само с /undo: старите команди са записани там');
    kSmart:
      if TurnOn then
        DoReg('HKLM', 'SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer', 'SmartScreenEnabled',
              REG_SZ, 'Warn')
      else
        DoReg('HKLM', 'SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer', 'SmartScreenEnabled',
              REG_SZ, 'Off');
    kUac:
      if TurnOn then
      begin
        DoReg('HKLM', 'SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System', 'EnableLUA',
              REG_DWORD, '1');
        DoReg('HKLM', 'SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System',
              'ConsentPromptBehaviorAdmin', REG_DWORD, '5');
        DoReg('HKLM', 'SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System',
              'PromptOnSecureDesktop', REG_DWORD, '1');
      end
      else
        ConLn('  UAC не го изключвам аз. Ако трябва: Пултът, панели, "Настройки на UAC".');
    kAuditProc:
      begin
        n := 0;
        AuditRead(n);
        if TurnOn then DoAudit(n or 1) else DoAudit(n and not DWORD(1));
      end;
  end;
end;

{ ================= /undo ================= }

function RunUndo: Boolean;
var
  f: TextFile;
  raw: RawByteString;
  line, what: UnicodeString;
  lines: TStrArr;
  i, k: Integer;
  typ: DWORD;
  tmp: TItem;
begin
  Result := False;
  {$I-}
  AssignFile(f, UndoPath);
  Reset(f);
  {$I+}
  if IOResult <> 0 then
  begin
    ConLn('Няма какво да връщам: липсва ' + UndoPath);
    Exit;
  end;
  SetLength(lines, 0);
  while not Eof(f) do
  begin
    ReadLn(f, raw);
    line := UTF8Decode(raw);
    if line <> '' then
    begin
      SetLength(lines, Length(lines) + 1);
      lines[High(lines)] := line;
    end;
  end;
  CloseFile(f);

  UndoLog := False;
  ConLn('Връщам ' + U(Length(lines)) + ' настройки:');
  for i := 0 to High(lines) do
  begin
    what := Field(lines[i], 0);
    if what = 'reg' then
    begin
      // reg  ROOT  KEY  VAL  TYPE  DATA
      typ := DWORD(StrToIntDef(string(Field(lines[i], 4)), 0));
      if typ = 0 then DoRegDelete(Field(lines[i], 1), Field(lines[i], 2), Field(lines[i], 3))
      else DoReg(Field(lines[i], 1), Field(lines[i], 2), Field(lines[i], 3), typ, Field(lines[i], 5));
    end
    else if what = 'mp' then
    begin
      // стойност, която не е съществувала, не може да се "изтрие": връща се на изключено,
      // освен облачната защита, която по подразбиране е включена и не я пипаме
      if Field(lines[i], 2) = 'absent' then
      begin
        if Field(lines[i], 1) <> 'MAPSReporting' then
          PsQueue := PsQueue + ' Set-MpPreference -' + Field(lines[i], 1) + ' 0;';
      end
      else
        PsQueue := PsQueue + ' Set-MpPreference -' + Field(lines[i], 1) + ' ' + Field(lines[i], 2) + ';';
      Inc(Changes);
    end
    else if what = 'asr' then
    begin
      tmp.Guid := Field(lines[i], 1);
      k := StrToIntDef(string(Field(lines[i], 2)), 0);
      if AsrIds <> '' then begin AsrIds := AsrIds + ','; AsrActs := AsrActs + ','; end;
      AsrIds := AsrIds + tmp.Guid;
      AsrActs := AsrActs + AsrActName(DWORD(k));
      Inc(Changes);
    end
    else if what = 'audit' then
      DoAudit(DWORD(StrToIntDef(string(Field(lines[i], 2)), 0)));
  end;
  Result := FlushPowerShell;
  if Result and not optDry then
  begin
    DeleteFileW(PWideChar(UndoPath));
    ConLn('Готово. ' + UndoPath + ' е изтрит.');
  end
  else if not Result then
    ConLn('Не всичко се върна: ' + UndoPath + ' остава, пробвай пак.');
end;

{ ================= състояние ================= }

function ServiceRunning(const Name: UnicodeString): Integer;   // 1 да · 0 не · -1 няма такава
var
  scm, svc: THandle;
  st: array[0..6] of DWORD;
begin
  Result := -1;
  scm := OpenSCManagerW_(nil, nil, $0001);
  if scm = 0 then Exit;
  svc := OpenServiceW_(scm, PWideChar(Name), $0004);
  if svc <> 0 then
  begin
    FillChar(st, SizeOf(st), 0);
    if QueryServiceStatus_(svc, @st[0]) then
    begin
      if st[1] = 4 then Result := 1 else Result := 0;
    end;
    CloseServiceHandle_(svc);
  end;
  CloseServiceHandle_(scm);
end;

function WindowsName: UnicodeString;
var
  typ: DWORD;
  build, ed, ver: UnicodeString;
const
  K = 'SOFTWARE\Microsoft\Windows NT\CurrentVersion';
begin
  RegRead(HKEY_LOCAL_MACHINE, K, 'CurrentBuild', typ, build);
  RegRead(HKEY_LOCAL_MACHINE, K, 'EditionID', typ, ed);
  RegRead(HKEY_LOCAL_MACHINE, K, 'DisplayVersion', typ, ver);
  if StrToIntDef(string(build), 0) >= 22000 then Result := 'Windows 11'
  else Result := 'Windows 10';
  Result := Result + ' ' + ed + ' ' + ver + ' (' + build + ')';
end;

function WinDir: UnicodeString;
var
  buf: array[0..MAX_PATH] of WideChar;
  n: UINT;
begin
  n := GetWindowsDirectoryW(@buf[0], MAX_PATH);
  SetString(Result, PWideChar(@buf[0]), n);
end;

procedure ShowHeader;
var
  n: DWORD;
  s, line: UnicodeString;
  typ: DWORD;
  svc: Integer;
begin
  ConLn('fguard · ' + WindowsName);

  line := '  Defender: ';
  svc := ServiceRunning('WinDefend');
  case svc of
    1:  line := line + 'работи';
    0:  line := line + 'СПРЯН';
  else  line := line + 'няма го';
  end;
  if RegReadNum(HKEY_LOCAL_MACHINE, DEF_LOCAL, 'PassiveMode', n) and (n = 1) then
    line := line + ' (пасивен: друг антивирус е главният, ASR не действа)';
  if RegReadNum(HKEY_LOCAL_MACHINE, DEF_LOCAL + '\Real-Time Protection',
                'DisableRealtimeMonitoring', n) and (n = 1) then
    line := line + ' · защитата в реално време е ИЗКЛЮЧЕНА'
  else if svc = 1 then
    line := line + ' · в реално време';
  if RegReadNum(HKEY_LOCAL_MACHINE, DEF_LOCAL + '\Features', 'TamperProtection', n) then
  begin
    if (n and 1) <> 0 then line := line + ' · Tamper Protection вкл'
    else line := line + ' · Tamper Protection ИЗКЛ (включва се само от Windows Security)';
  end;
  ConLn(line);

  line := '  Smart App Control: ';
  if RegReadNum(HKEY_LOCAL_MACHINE, 'SYSTEM\CurrentControlSet\Control\CI\Policy',
                'VerifiedAndReputablePolicyState', n) then
    case n of
      1: line := line + 'включен';
      2: line := line + 'оценява';
    else line := line + 'изключен (връща се само с преинсталация)';
    end
  else
    line := line + 'няма го на това издание';
  if RegRead(HKEY_LOCAL_MACHINE, 'SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\WindowsSandbox.exe',
             '', typ, s) or
     (GetFileAttributesW(PWideChar(WinDir + '\System32\WindowsSandbox.exe')) <> $FFFFFFFF) then
    line := line + ' · Windows Sandbox: има'
  else
    line := line + ' · Windows Sandbox: не е включен';
  ConLn(line);
  ConLn('');
end;

function Mark(c: TCode): UnicodeString;
begin
  case c of
    sOn:    Result := '[+]';
    sOff:   Result := '[ ]';
    sAudit: Result := '[o]';
    sWarn:  Result := '[~]';
  else      Result := '[?]';
  end;
end;

function CodeText(c: TCode): UnicodeString;
begin
  case c of
    sOn:    Result := 'вкл';
    sOff:   Result := 'изкл';
    sAudit: Result := 'одит';
    sWarn:  Result := 'частично';
  else      Result := 'неизвестно';
  end;
end;

procedure ShowStatus;
const
  GroupName: array[1..4] of UnicodeString =
    ('Defender', 'ASR: намаляване на повърхността', 'Windows', 'Следи');
var
  g, i, offRec: Integer;
  c: TCode;
  d, line: UnicodeString;
begin
  ShowHeader;
  offRec := 0;
  for g := 1 to 4 do
  begin
    ConLn(' ' + GroupName[g]);
    for i := 0 to High(Items) do
      if Items[i].Group = g then
      begin
        c := ItemState(Items[i], d);
        line := '  ' + Mark(c) + ' ' + Pad(Items[i].Id, 18) + ' ' + Pad(Items[i].Title, 52) + ' ' +
                CodeText(c);
        if d <> '' then line := line + ' (' + d + ')';
        if not Items[i].Rec then line := line + '  · по избор';
        ConLn(line);
        if (c <> sOn) and Items[i].Rec then Inc(offRec);
      end;
    ConLn('');
  end;
  ConLn(' [+] включено · [ ] изключено · [o] само одит · [~] частично');
  if offRec > 0 then
    ConLn(' Препоръчани, които не са включени: ' + U(offRec) + '.  Виж какво би станало: fguard /apply /dry')
  else
    ConLn(' Всичко препоръчано е включено.');
  if GetFileAttributesW(PWideChar(UndoPath)) <> $FFFFFFFF then
    ConLn(' Има запис за връщане: ' + UndoPath);
end;

function Ask(const Q: UnicodeString): Boolean;
var
  s: string;
begin
  if optYes or optDry then Exit(True);
  ConOut(Q + ' [y/N] ');
  ReadLn(s);
  s := LowerCase(Trim(s));
  Result := (s = 'y') or (s = 'yes');
end;

function FindItem(const Id: UnicodeString): Integer;
var
  i: Integer;
begin
  for i := 0 to High(Items) do
    if WideLowerCase(Items[i].Id) = WideLowerCase(Id) then Exit(i);
  Result := -1;
end;

{ ================= main ================= }
var
  mode: (mStatus, mApply, mAudit, mOff, mUndo);
  ids: TStrArr;
  i, k, n: Integer;
  arg, d: UnicodeString;
  c: TCode;
  pick: array of Integer;
  ok: Boolean;
begin
  ConInit;
  UndoPath := ExeDir + 'fguard.undo';
  BuildTable;
  Elevated := IsElevated;
  mode := mStatus;
  SetLength(ids, 0);
  for i := 1 to ParamCount do
  begin
    arg := WideLowerCase(UnicodeString(ParamStr(i)));
    if (arg = '/?') or (arg = '-?') or (arg = '/h') then
    begin
      ConLn('fguard                 състояние на защитите');
      ConLn('fguard /apply          включи препоръчаните, които са изключени');
      ConLn('fguard /apply id ...   включи точно тези (и тези "по избор")');
      ConLn('fguard /audit          ASR правилата само да записват, без да спират');
      ConLn('fguard /off id ...     изключи точно тези');
      ConLn('fguard /undo           върни всичко, както беше преди първото /apply');
      ConLn('  /dry   само покажи какво би направил      /y   не питай');
      Halt(0);
    end
    else if arg = '/apply' then mode := mApply
    else if arg = '/audit' then mode := mAudit
    else if arg = '/off' then mode := mOff
    else if arg = '/undo' then mode := mUndo
    else if arg = '/dry' then optDry := True
    else if arg = '/y' then optYes := True
    else
    begin
      SetLength(ids, Length(ids) + 1);
      ids[High(ids)] := arg;
    end;
  end;

  if mode = mStatus then
  begin
    ShowStatus;
    Halt(0);
  end;

  if (not Elevated) and (not optDry) then
  begin
    ConLn('Трябват администраторски права. Без тях върви само състоянието и /dry.');
    Halt(2);
  end;
  EnablePrivilege('SeSecurityPrivilege');
  UndoLoadTargets;

  if mode = mUndo then
  begin
    if not Ask('Връщам всичко, както беше преди първото /apply. Продължавам?') then Halt(1);
    if RunUndo then Halt(0) else Halt(1);
  end;

  // кои защити са засегнати
  SetLength(pick, 0);
  if Length(ids) > 0 then
  begin
    for i := 0 to High(ids) do
    begin
      k := FindItem(ids[i]);
      if k < 0 then
      begin
        ConLn('Няма защита с име "' + ids[i] + '". Имената са в първата колона на: fguard');
        Halt(1);
      end;
      SetLength(pick, Length(pick) + 1);
      pick[High(pick)] := k;
    end;
  end
  else if mode = mOff then
  begin
    ConLn('/off иска поне едно име. Всичко наведнъж се връща с /undo.');
    Halt(1);
  end
  else
    for i := 0 to High(Items) do
    begin
      if not Items[i].Rec then Continue;
      if (mode = mAudit) and (Items[i].Kind <> kAsr) then Continue;
      c := ItemState(Items[i], d);
      if (mode = mApply) and (c = sOn) then Continue;
      if (mode = mAudit) and (c in [sOn, sAudit]) then Continue;   // блокиращо не се сваля до одит
      SetLength(pick, Length(pick) + 1);
      pick[High(pick)] := i;
    end;

  if Length(pick) = 0 then
  begin
    ConLn('Няма какво да правя: всичко от това вече е така.');
    Halt(0);
  end;

  case mode of
    mApply: ConLn('Ще включа:');
    mAudit: ConLn('Ще сложа в режим одит:');
    mOff:   ConLn('Ще изключа:');
  end;
  n := 0;
  for i := 0 to High(pick) do
  begin
    ConLn('  ' + Pad(Items[pick[i]].Id, 18) + ' ' + Items[pick[i]].Title);
    if (Items[pick[i]].Note <> '') and (mode <> mOff) then
    begin
      ConLn('  ' + Pad('', 18) + ' ! ' + Items[pick[i]].Note);
      Inc(n);
    end;
  end;
  ConLn('');
  if not Ask('Продължавам?') then Halt(1);

  for i := 0 to High(pick) do
    ApplyItem(Items[pick[i]], mode <> mOff, mode = mAudit);
  ok := FlushPowerShell;

  ConLn('');
  if optDry then
    ConLn('Това беше проба (/dry): нищо не е променено.')
  else
  begin
    // какво наистина се получи
    Sleep(1500);
    k := 0;
    for i := 0 to High(pick) do
    begin
      c := ItemState(Items[pick[i]], d);
      if ((mode = mApply) and (c <> sOn)) or ((mode = mAudit) and (c <> sAudit)) or
         ((mode = mOff) and (c = sOn)) then
      begin
        if k = 0 then ConLn('Не се приложиха:');
        ConLn('  ' + Pad(Items[pick[i]].Id, 18) + ' сега е: ' + CodeText(c));
        Inc(k);
      end;
    end;
    if k = 0 then ConLn('Готово: ' + U(Length(pick)) + ' защити. Връщане: fguard /undo')
    else
      ConLn('Останалите ' + U(Length(pick) - k) + ' минаха. За неприложените: друг антивирус ' +
            'ли е главният, или настройката идва от политика?');
    if not ok then Halt(1);
  end;
end.

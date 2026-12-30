program fgdid;
{ Чете Windows Global Device Identifier (GDID) - същият, който Microsoft предаде
  на ФБР по делото Scattered Spider (US v. Stokes, N.D. Ill., 2026), за да
  проследи машина през VPN, proxy и три държави.

  GDID = Device PUID, който wlidsvc получава от login.live.com при регистрация
  на устройството срещу Microsoft Account. Server-assigned, никога не се смята
  локално. Стои в открит вид като 16 hex символа в стойността LID:

      \Registry\User\<SID>\Software\Microsoft\IdentityCRL\ExtendedProperties : LID

  В съдебния документ се среща във вид g:<десетично число> - това е същата
  64-битова стойност, само в база 10 (g:6755467234350028 = 0x0018000FC8CB93CC).

  За разлика от опита през RegOpenKeyEx с текущия HKCU, ние обхождаме ЦЕЛИЯ
  \Registry\User native път и вадим LID от всеки зареден hive - защото един
  акаунт може да има няколко GDID-а (footnote в жалбата го признава изрично),
  а SYSTEM/.DEFAULT профилът си държи свой. Чист ntdll, counted UNICODE_STRING.

  Употреба: fgdid [/x]
    /x  - "surface" отчет: другите устойчиви идентификатори (MachineGuid, SQM
          MachineId, ProductId, Advertising ID) + състоянието на reporting
          pipeline-ите (DiagTrack / CDPSvc / DoSvc) и нивото на диагностика.
          Изводът: спирането на класическата телеметрия (DiagTrack) не пипа
          GDID - той се докладва през CDP и Delivery Optimization.

  Бележка: собственият hive се чете без admin; чужди потребителски hive-ове
  искат elevation и да са заредени (влезли са в сесия поне веднъж). }
{$mode objfpc}{$H+}
{$codepage UTF8}

uses
  Windows, SysUtils, Misc, Win_Primitive;

type
  KEY_BASIC_INFORMATION = record
    LastWriteTime: Int64;
    TitleIndex: ULONG;
    NameLength: ULONG;            // в байтове
    Name: array[0..0] of WideChar;
  end;
  PKEY_BASIC_INFORMATION = ^KEY_BASIC_INFORMATION;

  KEY_VALUE_PARTIAL_INFORMATION = record
    TitleIndex: ULONG;
    DataType: ULONG;
    DataLength: ULONG;
    Data: array[0..0] of Byte;
  end;
  PKEY_VALUE_PARTIAL_INFORMATION = ^KEY_VALUE_PARTIAL_INFORMATION;

  SID_IDENTIFIER_AUTHORITY = record
    Value: array[0..5] of Byte;  // big-endian
  end;
  TOKEN_USER = record
    Sid: Pointer;
    Attributes: DWORD;
  end;
  PTOKEN_USER = ^TOKEN_USER;

const
  KEY_ENUMERATE_SUB_KEYS       = $0008;
  KEY_QUERY_VALUE              = $0001;
  KeyBasicInformation          = 0;
  KeyValuePartialInformation   = 2;
  TokenUser                    = 1;

  REG_SZ_        = 1;
  REG_EXPAND_SZ_ = 2;
  REG_BINARY_    = 3;
  REG_DWORD_     = 4;
  REG_QWORD_     = 11;

function NtOpenKey(out KeyHandle: HANDLE; DesiredAccess: ACCESS_MASK;
  ObjectAttributes: POBJECT_ATTRIBUTES): NTSTATUS;
  stdcall; external 'ntdll.dll';

function NtEnumerateKey(KeyHandle: HANDLE; Index: ULONG; KeyInformationClass: ULONG;
  KeyInformation: Pointer; Length: ULONG; out ResultLength: ULONG): NTSTATUS;
  stdcall; external 'ntdll.dll';

function NtQueryValueKey(KeyHandle: HANDLE; ValueName: PUNICODE_STRING;
  KeyValueInformationClass: ULONG; KeyValueInformation: Pointer; Length: ULONG;
  out ResultLength: ULONG): NTSTATUS;
  stdcall; external 'ntdll.dll';

function NtOpenProcessToken(ProcessHandle: HANDLE; DesiredAccess: ACCESS_MASK;
  out TokenHandle: HANDLE): NTSTATUS;
  stdcall; external 'ntdll.dll';

function NtQueryInformationToken(TokenHandle: HANDLE; TokenInformationClass: ULONG;
  TokenInformation: Pointer; TokenInformationLength: ULONG;
  out ReturnLength: ULONG): NTSTATUS;
  stdcall; external 'ntdll.dll';


var
  ShowExtra: Boolean = False;
  FoundCount: Integer = 0;
  MySid: UnicodeString = '';

{ ---------- native open ---------- }

function OpenKey(Root: HANDLE; const Name: UnicodeString; out H: HANDLE): NTSTATUS;
var
  us: UNICODE_STRING;
  oa: OBJECT_ATTRIBUTES;
begin
  us.Buffer        := PWideChar(Name);
  us.Len           := System.Length(Name) * SizeOf(WideChar);
  us.MaximumLength := us.Len;
  FillChar(oa, SizeOf(oa), 0);
  oa.Length        := SizeOf(oa);
  oa.RootDirectory := Root;
  oa.ObjectName    := @us;
  oa.Attributes    := OBJ_CASE_INSENSITIVE;
  Result := NtOpenKey(H, KEY_QUERY_VALUE or KEY_ENUMERATE_SUB_KEYS, @oa);
end;

{ Чете именувана стойност; връща суровия тип + данните в out полетата. }
function ReadValue(H: HANDLE; const ValName: UnicodeString;
  out RegType: ULONG; out Data: TBytes): Boolean;
var
  us: UNICODE_STRING;
  buf: array[0..1023] of Byte;
  rl: ULONG;
  st: NTSTATUS;
  pi: PKEY_VALUE_PARTIAL_INFORMATION;
begin
  Result := False; RegType := 0; Data := nil;
  us.Buffer        := PWideChar(ValName);
  us.Len           := System.Length(ValName) * SizeOf(WideChar);
  us.MaximumLength := us.Len;
  st := NtQueryValueKey(H, @us, KeyValuePartialInformation, @buf, SizeOf(buf), rl);
  if st <> STATUS_SUCCESS then Exit;
  pi := @buf;
  RegType := pi^.DataType;
  SetLength(Data, pi^.DataLength);
  if pi^.DataLength > 0 then
    Move(pi^.Data[0], Data[0], pi^.DataLength);
  Result := True;
end;

{ ---------- превод ---------- }

function TryHexToQWord(const S: UnicodeString; out V: QWord): Boolean;
var i: Integer; c: WideChar; d: Byte; t: UnicodeString;
begin
  V := 0; t := Trim(S);
  if (System.Length(t) > 2) and (t[1] = '0') and ((t[2] = 'x') or (t[2] = 'X')) then
    t := Copy(t, 3, MaxInt);
  if (System.Length(t) = 0) or (System.Length(t) > 16) then Exit(False);
  for i := 1 to System.Length(t) do
  begin
    c := t[i];
    case c of
      '0'..'9': d := Ord(c) - Ord('0');
      'a'..'f': d := Ord(c) - Ord('a') + 10;
      'A'..'F': d := Ord(c) - Ord('A') + 10;
    else Exit(False);
    end;
    V := (V shl 4) or d;
  end;
  Result := True;
end;

function DecStr(V: QWord): UnicodeString;
begin
  if V = 0 then Exit('0');
  Result := '';
  while V > 0 do
  begin
    Result := WideChar(Ord('0') + Integer(V mod 10)) + Result;
    V := V div 10;
  end;
end;

{ Взима LID (какъвто и тип да е) и връща 64-битовата стойност + hex текста. }
function DecodeLID(RegType: ULONG; const Data: TBytes;
  out V: QWord; out Raw: UnicodeString): Boolean;
begin
  Result := False; V := 0; Raw := '';
  case RegType of
    REG_SZ_, REG_EXPAND_SZ_:
      begin
        SetString(Raw, PWideChar(@Data[0]), System.Length(Data) div SizeOf(WideChar));
        Raw := Trim(Raw);
        while (System.Length(Raw) > 0) and (Raw[System.Length(Raw)] = #0) do
          SetLength(Raw, System.Length(Raw) - 1);
        Result := TryHexToQWord(Raw, V);
      end;
    REG_QWORD_:
      if System.Length(Data) >= 8 then
      begin
        Move(Data[0], V, 8);
        Raw := UnicodeString(IntToHex(Int64(V), 16));
        Result := True;
      end;
    REG_DWORD_:
      if System.Length(Data) >= 4 then
      begin
        V := PDWORD(@Data[0])^;
        Raw := UnicodeString(IntToHex(Int64(V), 16));
        Result := True;
      end;
    REG_BINARY_:
      if System.Length(Data) >= 8 then
      begin
        Move(Data[0], V, 8);
        Raw := UnicodeString(IntToHex(Int64(V), 16));
        Result := True;
      end;
  end;
end;

{ ---------- текущ SID (за маркер [текущ]), ръчно форматиране, без advapi32 ---------- }

function CurrentUserSid: UnicodeString;
var
  tok: HANDLE;
  buf: array[0..255] of Byte;
  rl: ULONG;
  tu: PTOKEN_USER;
  sid: PByte;
  auth: Int64;
  subCount, i: Integer;
  subs: PDWORD;
begin
  Result := '';
  if NtOpenProcessToken(THandle(-1){NtCurrentProcess}, TOKEN_QUERY, tok) <> STATUS_SUCCESS then
    Exit;
  try
    if NtQueryInformationToken(tok, TokenUser, @buf, SizeOf(buf), rl) <> STATUS_SUCCESS then
      Exit;
    tu := @buf;
    sid := PByte(tu^.Sid);
    // SID: [0]=Revision [1]=SubAuthCount [2..7]=IdentifierAuthority(BE) [8..]=SubAuth(LE DWORD)
    auth := 0;
    for i := 2 to 7 do auth := (auth shl 8) or sid[i];
    subCount := sid[1];
    Result := 'S-' + DecStr(sid[0]) + '-' + DecStr(QWord(auth));
    subs := PDWORD(@sid[8]);
    for i := 0 to subCount - 1 do
      Result := Result + '-' + DecStr(subs[i]);
  finally
    NtClose(tok);
  end;
end;

{ ---------- изход ---------- }

procedure ReportLID(const AWhere: UnicodeString; RegType: ULONG; const Data: TBytes);
var v: QWord; raw: UnicodeString;
begin
  Inc(FoundCount);
  ConLn('  [' + DecStr(FoundCount) + '] ' + AWhere);
  if DecodeLID(RegType, Data, v, raw) then
  begin
    ConLn('        LID (hex) : ' + raw);
    ConLn('        GDID      : g:' + DecStr(v));
    ConLn('        hex (norm): 0x' + UnicodeString(IntToHex(Int64(v), 16)));
  end
  else
    ConLn('        LID       : <неразпознат тип 0x' +
          UnicodeString(IntToHex(RegType, 2)) + '>');
  ConLn('');
end;

{ Търси LID в ExtendedProperties и едно ниво надолу (per-account подключове). }
procedure ProbeExtProps(const HivePath, Label_: UnicodeString);
var
  epPath: UnicodeString;
  h, childH: HANDLE;
  rt: ULONG;
  data: TBytes;
  buf: array[0..1023] of Byte;
  rl, idx: ULONG;
  ki: PKEY_BASIC_INFORMATION;
  nm: UnicodeString;
begin
  epPath := HivePath + '\Software\Microsoft\IdentityCRL\ExtendedProperties';
  if OpenKey(0, epPath, h) <> STATUS_SUCCESS then Exit;
  try
    if ReadValue(h, 'LID', rt, data) then
      ReportLID(Label_, rt, data);

    // подключове (някои инсталации държат LID per-account)
    idx := 0;
    repeat
      if NtEnumerateKey(h, idx, KeyBasicInformation, @buf, SizeOf(buf), rl) <> STATUS_SUCCESS then
        Break;
      ki := @buf;
      SetString(nm, PWideChar(@ki^.Name[0]), ki^.NameLength div SizeOf(WideChar));
      if OpenKey(h, nm, childH) = STATUS_SUCCESS then
      begin
        if ReadValue(childH, 'LID', rt, data) then
          ReportLID(Label_ + '\' + nm, rt, data);
        NtClose(childH);
      end;
      Inc(idx);
    until False;
  finally
    NtClose(h);
  end;
end;

{ Обхожда всички заредени hive-ове под \Registry\User. }
procedure ScanAllHives;
var
  usersH: HANDLE;
  buf: array[0..1023] of Byte;
  rl, idx: ULONG;
  ki: PKEY_BASIC_INFORMATION;
  sid, lbl: UnicodeString;
begin
  if OpenKey(0, '\Registry\User', usersH) <> STATUS_SUCCESS then
  begin
    ConLn('Не мога да отворя \Registry\User. Пусни като admin.');
    Exit;
  end;
  try
    idx := 0;
    repeat
      if NtEnumerateKey(usersH, idx, KeyBasicInformation, @buf, SizeOf(buf), rl) <> STATUS_SUCCESS then
        Break;
      ki := @buf;
      SetString(sid, PWideChar(@ki^.Name[0]), ki^.NameLength div SizeOf(WideChar));
      Inc(idx);
      // _Classes хайвовете нямат IdentityCRL - прескачаме
      if Pos(UnicodeString('_Classes'), sid) > 0 then Continue;

      lbl := 'HKU\' + sid;
      if (MySid <> '') and SameText(string(sid), string(MySid)) then
        lbl := lbl + '   [текущ потребител]';
      ProbeExtProps('\Registry\User\' + sid, lbl);
    until False;
  finally
    NtClose(usersH);
  end;
end;

{ ---------- допълнителни идентификатори ---------- }

procedure PrintStrVal(const KeyPath, ValName, Label_: UnicodeString);
var h: HANDLE; rt: ULONG; data: TBytes; s: UnicodeString;
begin
  if OpenKey(0, KeyPath, h) <> STATUS_SUCCESS then Exit;
  try
    if ReadValue(h, ValName, rt, data) and (System.Length(data) > 0) and
       ((rt = REG_SZ_) or (rt = REG_EXPAND_SZ_)) then
    begin
      SetString(s, PWideChar(@data[0]), System.Length(data) div SizeOf(WideChar));
      while (System.Length(s) > 0) and (s[System.Length(s)] = #0) do
        SetLength(s, System.Length(s) - 1);
      ConLn('  ' + Label_ + ' : ' + s);
    end;
  finally
    NtClose(h);
  end;
end;

function ReadDword(const KeyPath, ValName: UnicodeString; out V: DWORD): Boolean;
var h: HANDLE; rt: ULONG; data: TBytes;
begin
  Result := False; V := 0;
  if OpenKey(0, KeyPath, h) <> STATUS_SUCCESS then Exit;
  try
    if ReadValue(h, ValName, rt, data) and (rt = REG_DWORD_) and
       (System.Length(data) >= 4) then
    begin
      V := PDWORD(@data[0])^;
      Result := True;
    end;
  finally
    NtClose(h);
  end;
end;

// Services\<x>\Start : 0=boot 1=system 2=auto 3=manual 4=disabled
function StartStr(v: DWORD): UnicodeString;
begin
  case v of
    0: Result := 'boot';
    1: Result := 'system';
    2: Result := 'automatic (активен)';
    3: Result := 'manual (спящ)';
    4: Result := 'disabled (спрян)';
  else Result := '0x' + UnicodeString(IntToHex(v, 8));
  end;
end;

// DataCollection\AllowTelemetry
function TelemStr(v: DWORD): UnicodeString;
begin
  case v of
    0: Result := 'Security (само Enterprise)';
    1: Result := 'Required / Basic';
    2: Result := 'Enhanced';
    3: Result := 'Optional / Full';
  else Result := '0x' + UnicodeString(IntToHex(v, 8));
  end;
end;

procedure PrintService(const Svc, Label_, Note: UnicodeString);
var v: DWORD;
begin
  if ReadDword('\Registry\Machine\SYSTEM\CurrentControlSet\Services\' + Svc,
       'Start', v) then
    ConLn('  ' + Label_ + ' : ' + StartStr(v) + Note)
  else
    ConLn('  ' + Label_ + ' : <няма ключ>' + Note);
end;

procedure ShowExtras;
var v: DWORD; shown: Boolean;
begin
  ConLn('--- други устойчиви идентификатори ---');
  PrintStrVal('\Registry\Machine\SOFTWARE\Microsoft\Cryptography',
              'MachineGuid', 'MachineGuid      ');
  PrintStrVal('\Registry\Machine\SOFTWARE\Microsoft\SQMClient',
              'MachineId', 'SQM MachineId    ');
  PrintStrVal('\Registry\Machine\SOFTWARE\Microsoft\Windows NT\CurrentVersion',
              'ProductId', 'Windows ProductId');
  // Advertising ID (per текущ потребител)
  if (MySid <> '') and ReadDword('\Registry\User\' + MySid +
       '\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo', 'Enabled', v) then
  begin
    if v <> 0 then
      ConLn('  Advertising ID     : включен')
    else
      ConLn('  Advertising ID     : изключен');
  end;
  ConLn('');

  ConLn('--- reporting pipelines (кой път би носил GDID) ---');
  PrintService('DiagTrack', 'DiagTrack (класическа телеметрия)',
               '   <- това спират гайдовете; НЕ носи GDID');
  PrintService('CDPSvc', 'CDPSvc    (Connected Devices)    ',
               '   <- реалният път на GDID (cdp.dll -> DDS)');
  PrintService('DoSvc', 'DoSvc     (Delivery Optimization)',
               '   <- докладва UCDOStatus.GlobalDeviceId');
  // ниво на диагностика: policy има приоритет, после per-device
  shown := False;
  if ReadDword('\Registry\Machine\SOFTWARE\Policies\Microsoft\Windows\DataCollection',
       'AllowTelemetry', v) then
  begin
    ConLn('  Diagnostic data (policy)          : ' + TelemStr(v));
    shown := True;
  end;
  if ReadDword('\Registry\Machine\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\DataCollection',
       'AllowTelemetry', v) then
  begin
    ConLn('  Diagnostic data (device)          : ' + TelemStr(v));
    shown := True;
  end;
  if not shown then
    ConLn('  Diagnostic data                   : <по подразбиране>');
  ConLn('');
  ConLn('  Бележка: дори DiagTrack=disabled, GDID си тръгва през CDPSvc/DoSvc.');
  ConLn('  Единственото, което къса веригата към акаунта, е локален профил');
  ConLn('  (без Microsoft Account) - но не е сигурно, че не пада на анонимен ID.');
  ConLn('');
end;

{ ---------- main ---------- }
var
  i: Integer;
  s: string;
begin
  ConInit;
  for i := 1 to ParamCount do
  begin
    s := ParamStr(i);
    if SameText(s, '/x') then ShowExtra := True;
  end;

  MySid := CurrentUserSid;

  ConLn('Windows GDID reader');
  ConLn('===================');
  ConLn('');
  if MySid <> '' then ConLn('Текущ SID: ' + MySid);
  ConLn('');

  ScanAllHives;

  if FoundCount = 0 then
  begin
    ConLn('  Няма стойност LID в нито един зареден hive.');
    ConLn('  Обикновено значи локален профил без Microsoft Account,');
    ConLn('  или чуждите hive-ове не са заредени / няма admin.');
    ConLn('');
  end
  else
    ConLn('Намерени GDID записи: ' + DecStr(FoundCount));

  ConLn('');
  if ShowExtra then ShowExtras;

  ConLn('Реалният GDID седи и на сървъра на Microsoft - смяната на LID тук');
  ConLn('локално не трие тяхното копие. Не го споделяй публично.');
end.

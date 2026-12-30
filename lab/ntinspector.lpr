program ntinspector;

{$mode objfpc}{$H+}
{$PACKRECORDS C}

uses
  Windows, SysUtils;

// ============================================================
//  ОБЩИ ТИПОВЕ
// ============================================================
type
  NTSTATUS = LongInt;

  UNICODE_STRING = record
    Length: Word;
    MaximumLength: Word;
    Buffer: PWideChar;
  end;
  PUNICODE_STRING = ^UNICODE_STRING;

  // --- клас 5: процеси ---
  PSYSTEM_PROCESS_INFORMATION = ^SYSTEM_PROCESS_INFORMATION;
  SYSTEM_PROCESS_INFORMATION = record
    NextEntryOffset: ULONG;
    NumberOfThreads: ULONG;
    WorkingSetPrivateSize: Int64;
    HardFaultCount: ULONG;
    NumberOfThreadsHighWatermark: ULONG;
    CycleTime: UInt64;
    CreateTime: Int64;
    UserTime: Int64;
    KernelTime: Int64;
    ImageName: UNICODE_STRING;
    BasePriority: LongInt;
    UniqueProcessId: THandle;
    InheritedFromUniqueProcessId: THandle;
    HandleCount: ULONG;
    SessionId: ULONG;
  end;

  // --- клас 16: handle-и ---
  SYSTEM_HANDLE_TABLE_ENTRY_INFO = record
    UniqueProcessId: Word;
    CreatorBackTraceIndex: Word;
    ObjectTypeIndex: Byte;
    HandleAttributes: Byte;
    HandleValue: Word;
    ObjectPtr: Pointer;
    GrantedAccess: ULONG;
  end;
  PSYSTEM_HANDLE_INFORMATION = ^SYSTEM_HANDLE_INFORMATION;
  SYSTEM_HANDLE_INFORMATION = record
    NumberOfHandles: ULONG;
    Handles: array[0..0] of SYSTEM_HANDLE_TABLE_ENTRY_INFO;
  end;

  // --- обектно дърво ---
  OBJECT_ATTRIBUTES = record
    Length: ULONG;
    RootDirectory: THandle;
    ObjectName: PUNICODE_STRING;
    Attributes: ULONG;
    SecurityDescriptor: Pointer;
    SecurityQualityOfService: Pointer;
  end;
  POBJECT_DIRECTORY_INFORMATION = ^OBJECT_DIRECTORY_INFORMATION;
  OBJECT_DIRECTORY_INFORMATION = record
    Name: UNICODE_STRING;
    TypeName: UNICODE_STRING;
  end;

  // --- PEB ---
  PROCESS_BASIC_INFORMATION = record
    ExitStatus: NTSTATUS;
    PebBaseAddress: Pointer;
    AffinityMask: PtrUInt;
    BasePriority: LongInt;
    UniqueProcessId: PtrUInt;
    InheritedFromUniqueProcessId: PtrUInt;
  end;
  PPEB_PARTIAL = ^PEB_PARTIAL;
  PEB_PARTIAL = record
    InheritedAddressSpace: Byte;
    ReadImageFileExecOptions: Byte;
    BeingDebugged: Byte;
    BitField: Byte;
    Mutant: Pointer;
    ImageBaseAddress: Pointer;
    Ldr: Pointer;
    ProcessParameters: Pointer;
  end;
  CURDIR = record
    DosPath: UNICODE_STRING;
    Handle: THandle;
  end;
  PRTL_UPP = ^RTL_USER_PROCESS_PARAMETERS;
  RTL_USER_PROCESS_PARAMETERS = record
    MaximumLength: ULONG;
    Length: ULONG;
    Flags: ULONG;
    DebugFlags: ULONG;
    ConsoleHandle: Pointer;
    ConsoleFlags: ULONG;
    StandardInput: Pointer;
    StandardOutput: Pointer;
    StandardError: Pointer;
    CurrentDirectory: CURDIR;
    DllPath: UNICODE_STRING;
    ImagePathName: UNICODE_STRING;
    CommandLine: UNICODE_STRING;
  end;

  // --- подписи на native функциите ---
  TNtQSI = function(cls: ULONG; info: Pointer; len: ULONG; ret: PULONG): NTSTATUS; stdcall;
  TNtOpenDir = function(DirHandle: Pointer; Access: ULONG; ObjAttr: Pointer): NTSTATUS; stdcall;
  TNtQueryDir = function(DirHandle: THandle; Buffer: Pointer; Length: ULONG;
    SingleEntry: ByteBool; Restart: ByteBool; Context: PULONG; RetLen: PULONG): NTSTATUS; stdcall;
  TNtClose = function(Handle: THandle): NTSTATUS; stdcall;
  TNtQIP = function(ProcHandle: THandle; cls: ULONG; info: Pointer; len: ULONG; ret: PULONG): NTSTATUS; stdcall;

  TProcRec = record
    pid: DWORD;
    name: string;
    threads: DWORD;
    handles: Integer;
    taken: Boolean;
  end;

const
  SystemProcessInformation    = 5;
  SystemHandleInformation     = 16;
  ProcessBasicInformation     = 0;
  STATUS_INFO_LENGTH_MISMATCH = NTSTATUS($C0000004);
  STATUS_MORE_ENTRIES         = NTSTATUS($00000105);
  DIRECTORY_QUERY             = $0001;
  OBJ_CASE_INSENSITIVE        = $0040;
  MAX_DEPTH                   = 2;
  MAX_PER_DIR                 = 15;
  FLG_HEAP_DEBUG              = $10 or $20 or $40;
{$IFDEF CPU64}
  NtGlobalFlagOffset = $BC;
{$ELSE}
  NtGlobalFlagOffset = $68;
{$ENDIF}

// ============================================================
//  ГЛОБАЛНИ
// ============================================================
var
  NtQSI: TNtQSI;
  NtOpenDirectoryObject: TNtOpenDir;
  NtQueryDirectoryObject: TNtQueryDir;
  NtClose: TNtClose;
  NtQIP: TNtQIP;
  procs: array of TProcRec;
  pidIndex: array[0..65535] of Integer;

// ============================================================
//  ПОМОЩНИ
// ============================================================
function USToStr(const us: UNICODE_STRING): string;
begin
  if us.Buffer = nil then Result := ''
  else Result := WideCharLenToString(us.Buffer, us.Length div 2);
end;

function Query(cls: ULONG): Pointer;
var
  len, ret: ULONG;
  st: NTSTATUS;
  buf: Pointer;
begin
  len := 128 * 1024;
  buf := nil;
  repeat
    ReAllocMem(buf, len);
    st := NtQSI(cls, buf, len, @ret);
    if st = STATUS_INFO_LENGTH_MISMATCH then len := len * 2;
  until st <> STATUS_INFO_LENGTH_MISMATCH;
  if st < 0 then
  begin
    FreeMem(buf);
    Writeln('  Грешка при клас ', cls, ': 0x', IntToHex(st, 8));
    Result := nil;
    Exit;
  end;
  Result := buf;
end;

procedure LoadProcessArray;
var
  buf: Pointer;
  spi: PSYSTEM_PROCESS_INFORMATION;
  nm: string;
  i, n: Integer;
begin
  for i := 0 to High(pidIndex) do pidIndex[i] := -1;
  SetLength(procs, 0);
  buf := Query(SystemProcessInformation);
  if buf = nil then Exit;
  spi := buf;
  n := 0;
  repeat
    if spi^.ImageName.Buffer <> nil then
      nm := USToStr(spi^.ImageName)
    else
      nm := '[System Idle]';
    SetLength(procs, n + 1);
    procs[n].pid := DWORD(spi^.UniqueProcessId);
    procs[n].name := nm;
    procs[n].threads := spi^.NumberOfThreads;
    procs[n].handles := 0;
    procs[n].taken := False;
    if procs[n].pid <= 65535 then pidIndex[procs[n].pid] := n;
    Inc(n);
    if spi^.NextEntryOffset = 0 then Break;
    spi := PSYSTEM_PROCESS_INFORMATION(PByte(spi) + spi^.NextEntryOffset);
  until False;
  FreeMem(buf);
end;

// ============================================================
//  РЕЖИМ 1 — списък с процеси
// ============================================================
procedure ShowProcessList;
var
  i: Integer;
begin
  LoadProcessArray;
  Writeln(Format('  %-8s %-7s %s', ['PID', 'Нишки', 'Име']));
  Writeln('  ', StringOfChar('-', 46));
  for i := 0 to High(procs) do
    Writeln(Format('  %-8d %-7d %s', [procs[i].pid, procs[i].threads, procs[i].name]));
  Writeln;
  Writeln('  Общо процеси: ', Length(procs));
end;

// ============================================================
//  РЕЖИМ 2 — класация по отворени handle-и
// ============================================================
procedure ShowHandles;
var
  buf: Pointer;
  hi: PSYSTEM_HANDLE_INFORMATION;
  i, idx, total, pass, best: Integer;
begin
  LoadProcessArray;
  if Length(procs) = 0 then Exit;
  buf := Query(SystemHandleInformation);
  if buf = nil then Exit;
  hi := buf;
  total := hi^.NumberOfHandles;
  for i := 0 to total - 1 do
  begin
    idx := pidIndex[hi^.Handles[i].UniqueProcessId];
    if idx >= 0 then Inc(procs[idx].handles);
  end;
  FreeMem(buf);

  Writeln('  Общо handle-и в системата: ', total);
  Writeln;
  Writeln(Format('  %-8s %-8s %s', ['Handles', 'PID', 'Процес']));
  Writeln('  ', StringOfChar('-', 46));
  for pass := 1 to 20 do
  begin
    best := -1;
    for i := 0 to High(procs) do
      if (not procs[i].taken) then
        if (best = -1) or (procs[i].handles > procs[best].handles) then best := i;
    if best = -1 then Break;
    procs[best].taken := True;
    if procs[best].handles = 0 then Break;
    Writeln(Format('  %-8d %-8d %s', [procs[best].handles, procs[best].pid, procs[best].name]));
  end;
end;

// ============================================================
//  РЕЖИМ 3 — обектното дърво на ядрото
// ============================================================
procedure WalkDir(parent: THandle; const relName: WideString; depth: Integer);
var
  oa: OBJECT_ATTRIBUTES;
  us: UNICODE_STRING;
  nameW: WideString;
  hDir: THandle;
  st: NTSTATUS;
  buf: Pointer;
  ctx, retLen: ULONG;
  restart: ByteBool;
  odi: POBJECT_DIRECTORY_INFORMATION;
  entryName, typeName, indent: string;
  shown: Integer;
begin
  nameW := relName;
  us.Buffer := PWideChar(nameW);
  us.Length := System.Length(nameW) * 2;
  us.MaximumLength := us.Length + 2;

  FillChar(oa, SizeOf(oa), 0);
  oa.Length := SizeOf(oa);
  oa.RootDirectory := parent;
  oa.ObjectName := @us;
  oa.Attributes := OBJ_CASE_INSENSITIVE;

  st := NtOpenDirectoryObject(@hDir, DIRECTORY_QUERY, @oa);
  if st < 0 then Exit;

  indent := '  ' + StringOfChar(' ', depth * 2);
  buf := GetMem(64 * 1024);
  ctx := 0;
  restart := True;
  shown := 0;
  repeat
    st := NtQueryDirectoryObject(hDir, buf, 64 * 1024, False, restart, @ctx, @retLen);
    if st < 0 then Break;
    odi := buf;
    while odi^.Name.Buffer <> nil do
    begin
      entryName := USToStr(odi^.Name);
      typeName := USToStr(odi^.TypeName);
      if shown < MAX_PER_DIR then
      begin
        if typeName = 'Directory' then Writeln(indent, '[', entryName, ']')
        else Writeln(indent, entryName, '   <', typeName, '>');
      end;
      Inc(shown);
      if (typeName = 'Directory') and (depth < MAX_DEPTH) and (shown <= MAX_PER_DIR) then
        WalkDir(hDir, WideString(entryName), depth + 1);
      Inc(odi);
    end;
    restart := False;
  until st <> STATUS_MORE_ENTRIES;
  if shown > MAX_PER_DIR then
    Writeln(indent, '... и още ', shown - MAX_PER_DIR, ' обекта');
  FreeMem(buf);
  NtClose(hDir);
end;

procedure ShowObjectTree;
begin
  Writeln('  \');
  WalkDir(0, '\', 1);
end;

// ============================================================
//  РЕЖИМ 4 — моят PEB
// ============================================================
procedure ShowPeb;
var
  pbi: PROCESS_BASIC_INFORMATION;
  st: NTSTATUS;
  peb: PPEB_PARTIAL;
  upp: PRTL_UPP;
  ntGlobalFlag: ULONG;
begin
  FillChar(pbi, SizeOf(pbi), 0);
  st := NtQIP(GetCurrentProcess, ProcessBasicInformation, @pbi, SizeOf(pbi), nil);
  if st < 0 then
  begin
    Writeln('  Грешка: 0x', IntToHex(st, 8));
    Exit;
  end;
  peb := PPEB_PARTIAL(pbi.PebBaseAddress);
  upp := PRTL_UPP(peb^.ProcessParameters);
  ntGlobalFlag := PULONG(PByte(peb) + NtGlobalFlagOffset)^;

  Writeln('  Адрес на PEB : 0x', IntToHex(PtrUInt(peb), SizeOf(Pointer) * 2));
  Writeln('  PID          : ', pbi.UniqueProcessId);
  Writeln('  Път до .exe  : ', USToStr(upp^.ImagePathName));
  Writeln('  Команден ред : ', USToStr(upp^.CommandLine));
  Writeln;
  Write('  BeingDebugged    : ');
  if peb^.BeingDebugged <> 0 then Writeln('ДА') else Writeln('НЕ');
  Write('  IsDebuggerPresent: ');
  if IsDebuggerPresent then Writeln('ДА') else Writeln('НЕ');
  Writeln('  NtGlobalFlag     : 0x', IntToHex(ntGlobalFlag, 8));
  Write('  Heap-следа от debugger: ');
  if (ntGlobalFlag and FLG_HEAP_DEBUG) <> 0 then Writeln('ДА') else Writeln('НЕ');
end;

// ============================================================
//  МЕНЮ
// ============================================================
procedure LoadNative;
var h: HMODULE;
begin
  h := GetModuleHandle('ntdll.dll');
  Pointer(NtQSI)                  := GetProcAddress(h, 'NtQuerySystemInformation');
  Pointer(NtOpenDirectoryObject)  := GetProcAddress(h, 'NtOpenDirectoryObject');
  Pointer(NtQueryDirectoryObject) := GetProcAddress(h, 'NtQueryDirectoryObject');
  Pointer(NtClose)                := GetProcAddress(h, 'NtClose');
  Pointer(NtQIP)                  := GetProcAddress(h, 'NtQueryInformationProcess');
end;

var
  choice: string;
begin
  LoadNative;
  if not (Assigned(NtQSI) and Assigned(NtOpenDirectoryObject)
          and Assigned(NtQueryDirectoryObject) and Assigned(NtClose)
          and Assigned(NtQIP)) then
  begin
    Writeln('Липсва native функция от ntdll.');
    Halt(1);
  end;

  repeat
    Writeln;
    Writeln('==================== NT ИНСПЕКТОР ====================');
    Writeln('  1  Списък с процеси            (клас 5)');
    Writeln('  2  Класация по handle-и        (клас 5 + 16)');
    Writeln('  3  Обектното дърво на ядрото   (NtQueryDirectoryObject)');
    Writeln('  4  Моят PEB / анти-дебъг       (NtQueryInformationProcess)');
    Writeln('  0  Изход');
    Writeln('=====================================================');
    Write('  Избор: ');
    Readln(choice);
    choice := Trim(choice);
    Writeln;
    if choice = '1' then ShowProcessList
    else if choice = '2' then ShowHandles
    else if choice = '3' then ShowObjectTree
    else if choice = '4' then ShowPeb
    else if choice = '0' then Break
    else Writeln('  Няма такъв избор.');
  until False;

  Writeln('Чао.');
end.

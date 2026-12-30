program nthandles;

{$mode objfpc}{$H+}
{$PACKRECORDS C}

uses
  Windows, SysUtils;

type
  NTSTATUS = LongInt;

  UNICODE_STRING = record
    Length: Word;
    MaximumLength: Word;
    Buffer: PWideChar;
  end;

  // --- клас 5: процесите (същата структура като преди) ---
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

  // --- клас 16: един ред за ВСЕКИ отворен handle в системата ---
  SYSTEM_HANDLE_TABLE_ENTRY_INFO = record
    UniqueProcessId: Word;        // ВНИМАНИЕ: само 16 бита — PID-ът е орязан!
    CreatorBackTraceIndex: Word;
    ObjectTypeIndex: Byte;        // какъв обект е (файл, ключ, събитие...)
    HandleAttributes: Byte;
    HandleValue: Word;
    ObjectPtr: Pointer;           // адресът на обекта в паметта на ядрото
    GrantedAccess: ULONG;
  end;
  PSYSTEM_HANDLE_INFORMATION = ^SYSTEM_HANDLE_INFORMATION;
  SYSTEM_HANDLE_INFORMATION = record
    NumberOfHandles: ULONG;
    Handles: array[0..0] of SYSTEM_HANDLE_TABLE_ENTRY_INFO;  // всъщност е дълъг колкото трябва
  end;

  TNtQSI = function(cls: ULONG; info: Pointer; len: ULONG; ret: PULONG): NTSTATUS; stdcall;

  TProcRec = record
    pid: DWORD;
    name: string;
    handles: Integer;
    taken: Boolean;
  end;

const
  SystemProcessInformation    = 5;
  SystemHandleInformation     = 16;
  STATUS_INFO_LENGTH_MISMATCH = NTSTATUS($C0000004);

var
  NtQSI: TNtQSI;
  procs: array of TProcRec;
  pidIndex: array[0..65535] of Integer;   // бърза карта PID -> индекс в procs[]
  totalHandles: Integer;

// Универсален заявител: дай буфер, разширявай докато спре да се оплаква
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
    if st = STATUS_INFO_LENGTH_MISMATCH then
      len := len * 2;
  until st <> STATUS_INFO_LENGTH_MISMATCH;
  if st < 0 then
  begin
    FreeMem(buf);
    Writeln('Грешка при клас ', cls, ': 0x', IntToHex(st, 8));
    Halt(1);
  end;
  Result := buf;
end;

// Стъпка 1: изграждаме списъка с процеси и имената им
procedure LoadProcesses;
var
  buf: Pointer;
  spi: PSYSTEM_PROCESS_INFORMATION;
  nm: string;
  i, n: Integer;
begin
  for i := 0 to High(pidIndex) do pidIndex[i] := -1;
  buf := Query(SystemProcessInformation);
  spi := buf;
  n := 0;
  repeat
    if spi^.ImageName.Buffer <> nil then
      nm := WideCharLenToString(spi^.ImageName.Buffer, spi^.ImageName.Length div 2)
    else
      nm := '[System Idle]';
    SetLength(procs, n + 1);
    procs[n].pid := DWORD(spi^.UniqueProcessId);
    procs[n].name := nm;
    procs[n].handles := 0;
    procs[n].taken := False;
    if procs[n].pid <= 65535 then
      pidIndex[procs[n].pid] := n;   // запомняме къде е този PID за бързо намиране
    Inc(n);
    if spi^.NextEntryOffset = 0 then Break;
    spi := PSYSTEM_PROCESS_INFORMATION(PByte(spi) + spi^.NextEntryOffset);
  until False;
  FreeMem(buf);
end;

// Стъпка 2: обхождаме ВСЕКИ handle и го приписваме на процеса му
procedure LoadHandles;
var
  buf: Pointer;
  hi: PSYSTEM_HANDLE_INFORMATION;
  i, idx: Integer;
  pid: Word;
begin
  buf := Query(SystemHandleInformation);
  hi := buf;
  totalHandles := hi^.NumberOfHandles;
  for i := 0 to totalHandles - 1 do
  begin
    pid := hi^.Handles[i].UniqueProcessId;
    idx := pidIndex[pid];
    if idx >= 0 then
      Inc(procs[idx].handles);
  end;
  FreeMem(buf);
end;

// Стъпка 3: намираме топ 20 без пълно сортиране — просто 20 пъти "кой е най-голям"
procedure ShowTop(count: Integer);
var
  pass, i, best: Integer;
begin
  Writeln;
  Writeln(Format('%-8s %-8s %s', ['Handles', 'PID', 'Процес']));
  Writeln(StringOfChar('-', 46));
  for pass := 1 to count do
  begin
    best := -1;
    for i := 0 to High(procs) do
      if (not procs[i].taken) then
        if (best = -1) or (procs[i].handles > procs[best].handles) then
          best := i;
    if best = -1 then Break;
    procs[best].taken := True;
    if procs[best].handles = 0 then Break;
    Writeln(Format('%-8d %-8d %s',
      [procs[best].handles, procs[best].pid, procs[best].name]));
  end;
end;

var
  hNtdll: HMODULE;
begin
  hNtdll := GetModuleHandle('ntdll.dll');
  Pointer(NtQSI) := GetProcAddress(hNtdll, 'NtQuerySystemInformation');
  if not Assigned(NtQSI) then
  begin
    Writeln('Няма NtQuerySystemInformation.');
    Halt(1);
  end;

  LoadProcesses;
  LoadHandles;

  Writeln('=== Handle-и, отворени в цялата система в момента ===');
  Writeln;
  Writeln('Общо процеси : ', Length(procs));
  Writeln('Общо handle-и: ', totalHandles);
  ShowTop(20);

  Writeln;
  Writeln('Натисни Enter за изход.');
  Readln;
end.

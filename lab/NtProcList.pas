program NtProcList;

{$mode objfpc}{$H+}
{$PACKRECORDS C}   // ключово: подрежда полетата като в C, иначе offset-ите се разминават

uses
  Windows, SysUtils;

type
  NTSTATUS = LongInt;

  // Как Windows пази низ вътрешно: дължина в БАЙТОВЕ + указател, не нулево-терминиран
  UNICODE_STRING = record
    Length: Word;
    MaximumLength: Word;
    Buffer: PWideChar;
  end;

  PSYSTEM_PROCESS_INFORMATION = ^SYSTEM_PROCESS_INFORMATION;
  SYSTEM_PROCESS_INFORMATION = record
    NextEntryOffset: ULONG;              // отместване до следващия запис (0 = край)
    NumberOfThreads: ULONG;
    WorkingSetPrivateSize: Int64;
    HardFaultCount: ULONG;
    NumberOfThreadsHighWatermark: ULONG;
    CycleTime: UInt64;
    CreateTime: Int64;
    UserTime: Int64;
    KernelTime: Int64;
    ImageName: UNICODE_STRING;           // името на процеса
    BasePriority: LongInt;
    UniqueProcessId: THandle;            // PID (pointer-sized нарочно)
    InheritedFromUniqueProcessId: THandle;
    HandleCount: ULONG;
    SessionId: ULONG;
    // структурата продължава още, но повече не ни трябва
  end;

  // Подписът на недокументираната функция, точно както я вика ntdll
  TNtQuerySystemInformation = function(
    SystemInformationClass: ULONG;
    SystemInformation: Pointer;
    SystemInformationLength: ULONG;
    ReturnLength: PULONG): NTSTATUS; stdcall;

const
  SystemProcessInformation      = 5;                 // класът, който вади процесите
  STATUS_INFO_LENGTH_MISMATCH   = NTSTATUS($C0000004); // "буферът ти е малък"

var
  NtQSI: TNtQuerySystemInformation;
  hNtdll: HMODULE;
  buf: Pointer;
  bufLen, retLen: ULONG;
  status: NTSTATUS;
  spi: PSYSTEM_PROCESS_INFORMATION;
  procName: string;
  total: Integer;
begin
  // 1) ntdll.dll ВИНАГИ е зареден във всеки процес — само вземаме адреса на функцията
  hNtdll := GetModuleHandle('ntdll.dll');
  Pointer(NtQSI) := GetProcAddress(hNtdll, 'NtQuerySystemInformation');
  if not Assigned(NtQSI) then
  begin
    Writeln('Не намерих NtQuerySystemInformation.');
    Halt(1);
  end;

  // 2) Не знаем колко памет ще трябва — питаме, разширяваме, докато спре да се оплаква
  bufLen := 64 * 1024;
  buf := nil;
  repeat
    ReAllocMem(buf, bufLen);
    status := NtQSI(SystemProcessInformation, buf, bufLen, @retLen);
    if status = STATUS_INFO_LENGTH_MISMATCH then
      bufLen := bufLen * 2;
  until status <> STATUS_INFO_LENGTH_MISMATCH;

  if status < 0 then   // всяко отрицателно NTSTATUS = грешка
  begin
    Writeln('Грешка: 0x', IntToHex(status, 8));
    FreeMem(buf);
    Halt(1);
  end;

  // 3) Обхождаме свързания списък: всеки запис ни казва къде е следващият
  spi := buf;
  total := 0;
  Writeln(Format('%-8s %-7s %s', ['PID', 'Нишки', 'Име']));
  Writeln(StringOfChar('-', 46));
  repeat
    if spi^.ImageName.Buffer <> nil then
      procName := WideCharLenToString(spi^.ImageName.Buffer, spi^.ImageName.Length div 2)
    else
      procName := '[System Idle Process]';

    Writeln(Format('%-8d %-7d %s',
      [Int64(spi^.UniqueProcessId), spi^.NumberOfThreads, procName]));
    Inc(total);

    if spi^.NextEntryOffset = 0 then Break;          // 0 = това беше последният
    spi := PSYSTEM_PROCESS_INFORMATION(PByte(spi) + spi^.NextEntryOffset);
  until False;

  FreeMem(buf);
  Writeln;
  Writeln('Общо процеси: ', total);
  Writeln('Натисни Enter за изход.');
  Readln;
end.

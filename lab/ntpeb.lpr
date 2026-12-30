program ntpeb;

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

  // Каквото NtQueryInformationProcess ни връща за клас 0 — водещото е адресът на PEB
  PROCESS_BASIC_INFORMATION = record
    ExitStatus: NTSTATUS;
    PebBaseAddress: Pointer;
    AffinityMask: PtrUInt;
    BasePriority: LongInt;
    UniqueProcessId: PtrUInt;
    InheritedFromUniqueProcessId: PtrUInt;
  end;

  // Само началото на PEB — точно дотам, докъдето ни трябва.
  // С {$PACKRECORDS C} + указатели offset-ите се нагласят сами за 32 и 64 бита.
  PPEB_PARTIAL = ^PEB_PARTIAL;
  PEB_PARTIAL = record
    InheritedAddressSpace: Byte;
    ReadImageFileExecOptions: Byte;
    BeingDebugged: Byte;          // <- ето го флагчето
    BitField: Byte;
    Mutant: Pointer;
    ImageBaseAddress: Pointer;
    Ldr: Pointer;
    ProcessParameters: Pointer;   // -> RTL_USER_PROCESS_PARAMETERS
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
    ImagePathName: UNICODE_STRING;   // истинският път до .exe
    CommandLine: UNICODE_STRING;     // истинският команден ред
  end;

  TNtQIP = function(ProcHandle: THandle; InfoClass: ULONG; Info: Pointer;
    Length: ULONG; RetLength: PULONG): NTSTATUS; stdcall;

const
  ProcessBasicInformation = 0;
{$IFDEF CPU64}
  NtGlobalFlagOffset = $BC;   // позицията на NtGlobalFlag в PEB на 64 бита
{$ELSE}
  NtGlobalFlagOffset = $68;   // ... и на 32 бита
{$ENDIF}
  // Тези heap-флагове ги вдига САМО зареждане под debugger
  FLG_HEAP_DEBUG = $10 or $20 or $40;

function USToStr(const us: UNICODE_STRING): string;
begin
  if us.Buffer = nil then Result := '(празно)'
  else Result := WideCharLenToString(us.Buffer, us.Length div 2);
end;

var
  NtQIP: TNtQIP;
  h: HMODULE;
  pbi: PROCESS_BASIC_INFORMATION;
  st: NTSTATUS;
  peb: PPEB_PARTIAL;
  upp: PRTL_UPP;
  ntGlobalFlag: ULONG;
begin
  h := GetModuleHandle('ntdll.dll');
  Pointer(NtQIP) := GetProcAddress(h, 'NtQueryInformationProcess');
  if not Assigned(NtQIP) then
  begin
    Writeln('Няма NtQueryInformationProcess.');
    Halt(1);
  end;

  // 1) Питаме ядрото: "къде е моят PEB?"
  FillChar(pbi, SizeOf(pbi), 0);
  st := NtQIP(GetCurrentProcess, ProcessBasicInformation, @pbi, SizeOf(pbi), nil);
  if st < 0 then
  begin
    Writeln('Грешка: 0x', IntToHex(st, 8));
    Halt(1);
  end;

  // 2) PEB е в собствената ни памет -> просто го адресираме, без ReadProcessMemory
  peb := PPEB_PARTIAL(pbi.PebBaseAddress);
  upp := PRTL_UPP(peb^.ProcessParameters);
  ntGlobalFlag := PULONG(PByte(peb) + NtGlobalFlagOffset)^;

  Writeln('=== Какво пише в моя PEB ===');
  Writeln;
  Writeln('Адрес на PEB     : 0x', IntToHex(PtrUInt(peb), SizeOf(Pointer) * 2));
  Writeln('PID              : ', pbi.UniqueProcessId);
  Writeln('Роден от PID     : ', pbi.InheritedFromUniqueProcessId);
  Writeln('Път до .exe      : ', USToStr(upp^.ImagePathName));
  Writeln('Команден ред     : ', USToStr(upp^.CommandLine));
  Writeln;

  Write  ('BeingDebugged    : ');
  if peb^.BeingDebugged <> 0 then Writeln('ДА (има закачен debugger)')
                             else Writeln('НЕ');

  Write  ('IsDebuggerPresent: ');
  if IsDebuggerPresent then Writeln('ДА') else Writeln('НЕ');
  Writeln('   ^ тези двете винаги съвпадат — Win32 функцията само чете флага отгоре.');
  Writeln;

  Writeln('NtGlobalFlag     : 0x', IntToHex(ntGlobalFlag, 8));
  Write  ('Heap-следа от debugger: ');
  if (ntGlobalFlag and FLG_HEAP_DEBUG) <> 0 then
    Writeln('ДА — стартиран съм ПРЯКО от debugger')
  else
    Writeln('НЕ');

  Writeln;
  Writeln('Пробвай: пусни ме нормално, после пусни ме с F9 от Lazarus (под дебъгера)');
  Writeln('и виж как трите реда се сменят.');
  Writeln;
  Writeln('Натисни Enter за изход.');
  Readln;
end.

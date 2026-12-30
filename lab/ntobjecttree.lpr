program ntobjecttree;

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
  PUNICODE_STRING = ^UNICODE_STRING;

  // Как ядрото описва "къде да гледам" — коренна папка + име + флагове
  OBJECT_ATTRIBUTES = record
    Length: ULONG;
    RootDirectory: THandle;
    ObjectName: PUNICODE_STRING;
    Attributes: ULONG;
    SecurityDescriptor: Pointer;
    SecurityQualityOfService: Pointer;
  end;

  // Един "ред" от съдържанието на дадена папка: име + тип
  POBJECT_DIRECTORY_INFORMATION = ^OBJECT_DIRECTORY_INFORMATION;
  OBJECT_DIRECTORY_INFORMATION = record
    Name: UNICODE_STRING;
    TypeName: UNICODE_STRING;
  end;

  TNtOpenDir = function(DirHandle: Pointer; Access: ULONG; ObjAttr: Pointer): NTSTATUS; stdcall;
  TNtQueryDir = function(DirHandle: THandle; Buffer: Pointer; Length: ULONG;
    ReturnSingleEntry: ByteBool; RestartScan: ByteBool;
    Context: PULONG; ReturnLength: PULONG): NTSTATUS; stdcall;
  TNtClose = function(Handle: THandle): NTSTATUS; stdcall;

const
  DIRECTORY_QUERY       = $0001;
  OBJ_CASE_INSENSITIVE  = $0040;
  STATUS_MORE_ENTRIES   = NTSTATUS($00000105);
  MAX_DEPTH             = 2;      // колко навътре да слизаме
  MAX_PER_DIR           = 15;     // колко реда да печатаме на папка (иначе залива)

var
  NtOpenDirectoryObject: TNtOpenDir;
  NtQueryDirectoryObject: TNtQueryDir;
  NtClose: TNtClose;

// Построяваме UNICODE_STRING от обикновен низ. w ТРЯБВА да живее по време на ползването.
procedure InitUS(var us: UNICODE_STRING; const w: WideString);
begin
  us.Buffer := PWideChar(w);
  us.Length := System.Length(w) * 2;   // дължина в БАЙТОВЕ
  us.MaximumLength := us.Length + 2;
end;

function USToStr(const us: UNICODE_STRING): string;
begin
  if us.Buffer = nil then Result := ''
  else Result := WideCharLenToString(us.Buffer, us.Length div 2);
end;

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
  // 1) Отваряме папката. Ако имаме родителски handle, името е ОТНОСИТЕЛНО спрямо него.
  nameW := relName;
  InitUS(us, nameW);
  FillChar(oa, SizeOf(oa), 0);
  oa.Length := SizeOf(oa);
  oa.RootDirectory := parent;          // 0 = абсолютно (за корена "\")
  oa.ObjectName := @us;
  oa.Attributes := OBJ_CASE_INSENSITIVE;

  st := NtOpenDirectoryObject(@hDir, DIRECTORY_QUERY, @oa);
  if st < 0 then Exit;                  // няма достъп -> тихо прескачаме

  indent := StringOfChar(' ', depth * 2);
  buf := GetMem(64 * 1024);
  ctx := 0;
  restart := True;
  shown := 0;

  // 2) Четем на партиди. Ядрото пълни колкото събере и ни дава Context за следващата.
  repeat
    st := NtQueryDirectoryObject(hDir, buf, 64 * 1024, False, restart, @ctx, @retLen);
    if st < 0 then Break;

    odi := buf;
    while odi^.Name.Buffer <> nil do    // празен запис = край на партидата
    begin
      entryName := USToStr(odi^.Name);
      typeName  := USToStr(odi^.TypeName);

      if shown < MAX_PER_DIR then
      begin
        if typeName = 'Directory' then
          Writeln(indent, '[', entryName, ']')
        else
          Writeln(indent, entryName, '   <', typeName, '>');
      end;
      Inc(shown);

      // 3) Ако е папка и не сме прекалено дълбоко -> влизаме рекурсивно.
      //    Подаваме ТЕКУЩИЯ handle като корен и относителното име.
      if (typeName = 'Directory') and (depth < MAX_DEPTH) and (shown <= MAX_PER_DIR) then
        WalkDir(hDir, WideString(entryName), depth + 1);

      Inc(odi);   // стъпка напред със SizeOf(структурата) към следващия ред
    end;
    restart := False;
  until st <> STATUS_MORE_ENTRIES;

  if shown > MAX_PER_DIR then
    Writeln(indent, '... и още ', shown - MAX_PER_DIR, ' обекта');

  FreeMem(buf);
  NtClose(hDir);
end;

var
  h: HMODULE;
begin
  h := GetModuleHandle('ntdll.dll');
  Pointer(NtOpenDirectoryObject)  := GetProcAddress(h, 'NtOpenDirectoryObject');
  Pointer(NtQueryDirectoryObject) := GetProcAddress(h, 'NtQueryDirectoryObject');
  Pointer(NtClose)                := GetProcAddress(h, 'NtClose');

  if not (Assigned(NtOpenDirectoryObject) and Assigned(NtQueryDirectoryObject)
          and Assigned(NtClose)) then
  begin
    Writeln('Липсва native функция.');
    Halt(1);
  end;

  Writeln('=== Обектното дърво на ядрото (корен: "\") ===');
  Writeln;
  Writeln('\');
  WalkDir(0, '\', 1);

  Writeln;
  Writeln('Натисни Enter за изход.');
  Readln;
end.

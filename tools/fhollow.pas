program fhollow;
{ Ловец на инжекции. Сравнява кода на всеки зареден модул в паметта на процес
  с файла му на диска и търси още три белега на чужд код:

    ПАТЧ    изпълним раздел в паметта се различава от файла (hook, inline patch,
            занулена функция). Файлът се "зарежда" наум: разделите се подреждат
            по виртуалните си адреси и релокациите се прилагат за истинската
            база, така че ASLR не дава фалшиви разлики.
    ЧАСТНА  изпълнима памет, която не идва от файл. Ако започва с MZ/PE, това е
            ръчно зареден образ (reflective loading).
    НИШКА   нишка, чийто начален адрес не е в зареден модул.
    КУХ     основният образ в паметта не идва от файла, от който е пуснат
            процесът (process hollowing).

  Нищо не се пише в чуждите процеси: само OpenProcess за четене,
  VirtualQueryEx и ReadProcessMemory. Без драйвер.

  Употреба:
    fhollow               всички процеси, показва само подозрителните
    fhollow <PID>         един процес, подробно
    fhollow <име>         процесите, чието име съдържа текста, подробно
  Ключове:
    /v      всички различия, не само първите няколко на модул
    /all    покажи и процесите със слаби белези или без нищо
    /fast   сравнявай само страниците, които вече не са споделени с файла
            (патчната страница става частно копие); многократно по-бързо
    /net    сравнявай и .NET модулите (по подразбиране се пропускат: CLR сам
            пипа кода им)

  Иска admin: SeDebugPrivilege за чуждите процеси. Защитените процеси (PPL)
  остават недостъпни и това се казва в обобщението.

  Само Win64. 32-битовите (WoW64) процеси се четат и сравняват нормално.

  Какво НЕ е доказателство само по себе си:
    - антивирусите и EDR закачат ntdll/kernel32 точно така (jmp към техен модул
      или към трамплин в частна памет);
    - JIT (браузъри, .NET, Java) държи изпълнима частна памет по природа;
    - Delphi/VCL и ATL правят малки RWX thunk-ове за прозорците си;
    - модул, чийто файл е обновен след зареждането, не може да се сравни.
  Затова отчетът казва КЪДЕ сочи всяка кука. Кой стои зад адреса решаваш ти. }
{$mode objfpc}{$H+}
{$codepage UTF8}
{$APPTYPE CONSOLE}
{$R-}{$Q-}          // указателна аритметика върху чужди адреси: без range/overflow

uses
  Windows, SysUtils, misc;

type
  NTSTATUS = LongInt;
  TStrArr = array of UnicodeString;

const
  MEM_COMMIT_  = $1000;
  MEM_FREE_    = $10000;
  MEM_PRIVATE_ = $20000;
  MEM_MAPPED_  = $40000;
  MEM_IMAGE_   = $1000000;
  PAGE_GUARD_  = $100;

  SCN_EXEC    = $20000000;
  SCN_WRITE   = $80000000;
  SCN_DISCARD = $02000000;

  DIR_EXPORT = 0;
  DIR_RELOC  = 5;
  DIR_IAT    = 12;
  DIR_COM    = 14;

  SystemProcessInformation       = 5;
  ProcessBasicInformation        = 0;
  ProcessImageFileName           = 27;
  ThreadQuerySetWin32StartAddress = 9;
  MemoryMappedFilenameInformation = 2;
  STATUS_INFO_LENGTH_MISMATCH    = NTSTATUS($C0000004);

  PROC_QUERY         = $0400;
  PROC_QUERY_LIMITED = $1000;
  PROC_VM_READ       = $0010;
  THREAD_QUERY       = $0040;
  THREAD_QUERY_LIMITED = $0800;

  PAGE = 4096;
  MAX_FILE   = 256 * 1024 * 1024;        // по-голям модул не се чете
  CACHE_CAP  = QWord(1024) * 1024 * 1024; // общо в кеша с файлове
  MAX_RUNS   = 4096;                      // над толкова различия = целият раздел е друг
  SHOW_RUNS  = 6;                         // без /v: толкова на модул

function NtQuerySystemInformation(Cls: ULONG; Info: Pointer; Len: ULONG;
  RetLen: PULONG): NTSTATUS; stdcall; external 'ntdll.dll';
function NtQueryInformationProcess(h: THandle; Cls: ULONG; Info: Pointer;
  Len: ULONG; RetLen: PULONG): NTSTATUS; stdcall; external 'ntdll.dll';
function NtQueryInformationThread(h: THandle; Cls: ULONG; Info: Pointer;
  Len: ULONG; RetLen: PULONG): NTSTATUS; stdcall; external 'ntdll.dll';
function NtQueryVirtualMemory(h: THandle; Base: Pointer; Cls: ULONG;
  Info: Pointer; Len: PtrUInt; RetLen: PPtrUInt): NTSTATUS; stdcall; external 'ntdll.dll';
function OpenThread_(Access: DWORD; Inherit: BOOL; Tid: DWORD): THandle;
  stdcall; external 'kernel32.dll' name 'OpenThread';
function K32QueryWorkingSetEx(h: THandle; pv: Pointer; cb: DWORD): BOOL;
  stdcall; external 'kernel32.dll';
function VirtualQueryEx_(h: THandle; Addr: Pointer; Info: Pointer; Len: PtrUInt): PtrUInt;
  stdcall; external 'kernel32.dll' name 'VirtualQueryEx';
function AdjustTokenPrivileges_(Tok: THandle; DisableAll: BOOL; NewState: Pointer;
  Len: DWORD; Prev: Pointer; RetLen: PDWORD): BOOL;
  stdcall; external 'advapi32.dll' name 'AdjustTokenPrivileges';

type
  TSec = record
    Name : AnsiString;
    VA, VSize, RawPtr, RawSize, Chars : DWORD;
  end;

  TPE = record
    Is64 : Boolean;
    ImageBase : QWord;
    SizeOfImage, SizeOfHeaders, TimeStamp, CheckSum, EntryRVA : DWORD;
    Sec : array of TSec;
    DirRVA, DirSize : array[0..15] of DWORD;
  end;

  TBytes_ = array of Byte;

  PFileEntry = ^TFileEntry;
  TFileEntry = record
    Key   : UnicodeString;            // NT път с малки букви
    OK    : Boolean;
    Data  : TBytes_;
    PE    : TPE;
    ExpBase : QWord;                  // за коя база са строени Exp
    ExpBuilt : Boolean;
    RelocBad : Boolean;
    Exp   : array of TBytes_;         // очакваното съдържание на всеки изпълним раздел
    NamesLoaded : Boolean;
    NameRva : array of DWORD;         // експортите, подредени по RVA
    NameStr : array of AnsiString;
    Next  : Integer;                  // верига в хеш таблицата
  end;

  TRegion = record
    Base, Size, AllocBase : QWord;
    State, Protect, Typ : DWORD;
  end;

  TModule = record
    Base, Size : QWord;
    NtPath, Name : UnicodeString;
  end;

  TProc = record
    Pid  : DWORD;
    Name : UnicodeString;
    Tids : array of DWORD;
  end;

  // MEMORY_BASIC_INFORMATION на x64, изписана изрично (48 байта), за да не
  // зависи от това как се казва полето Type в различните версии на FPC
  TMBI = record
    BaseAddress, AllocationBase : Pointer;
    AllocationProtect, Pad1 : DWORD;
    RegionSize : PtrUInt;
    State, Protect, Typ, Pad2 : DWORD;
  end;

  TWsInfo = record
    VirtualAddress : Pointer;
    Attr : PtrUInt;                   // бит 0 Valid, бит 15 Shared
  end;

var
  optVerbose : Boolean = False;
  optAll     : Boolean = False;
  optFast    : Boolean = False;
  optNet     : Boolean = False;
  optSingle  : Boolean = False;       // подаден е PID или име

  // кеш с файлове
  Files   : array of PFileEntry;
  FileCnt : Integer = 0;
  Buckets : array[0..4095] of Integer;
  CacheBytes : QWord = 0;

  // \Device\HarddiskVolumeN -> C:
  DevName, DevLetter : TStrArr;

  // състоянието на текущо сканирания процес
  Regs  : array of TRegion;
  RegCnt: Integer;
  Mods  : array of TModule;
  ModCnt: Integer;
  Rep   : TStrArr;                    // редовете на отчета за процеса
  RepCnt: Integer;
  Sev   : Integer;                    // 0 чисто · 1 слаб белег · 2 подозрително · 3 силно
  IsJit : Boolean;
  IsChromium : Boolean;               // пясъчникът му сам закача ntdll
  StModules, StSkippedNet, StNoFile, StChanged : Integer;
  StBytes : QWord;

  // едни и същи промени в много процеси = системни (зареждащата програма
  // или нещо, което закача всички: антивирус, overlay)
  SeenKey : TStrArr;
  SeenCnt : array of Integer;
  SeenPid : array of DWORD;           // последният процес, броен за този ключ
  SeenN   : Integer = 0;
  CurPid  : DWORD = 0;

  // обща статистика
  TotProcs, TotScanned, TotDenied, TotFlagged, TotWeak : Integer;
  TotBytes : QWord;

{ ================= дребни помощници ================= }

function W16(p: PByte; off: PtrUInt): Word; inline;
begin Result := PWord(p + off)^; end;

function D32(p: PByte; off: PtrUInt): DWORD; inline;
begin Result := PDWORD(p + off)^; end;

function Q64(p: PByte; off: PtrUInt): QWord; inline;
begin Result := PQWord(p + off)^; end;

function U(i: Int64): UnicodeString;
begin Result := UnicodeString(IntToStr(i)); end;

function Hx(q: QWord): UnicodeString;
begin Result := '0x' + UnicodeString(IntToHex(q, 1)); end;

function HexBytes(p: PByte; n: Integer): UnicodeString;
var i: Integer;
begin
  Result := '';
  for i := 0 to n - 1 do
  begin
    if i > 0 then Result := Result + ' ';
    Result := Result + UnicodeString(IntToHex(p[i], 2));
  end;
end;

function Pad(const s: UnicodeString; w: Integer): UnicodeString;
begin
  Result := s;
  while Length(Result) < w do Result := Result + ' ';
end;

function SizeStr(q: QWord): UnicodeString;
begin
  if q >= 1024 * 1024 then Result := U(q div (1024 * 1024)) + ' MB'
  else Result := U((q + 1023) div 1024) + ' KB';
end;

function IsExecProt(p: DWORD): Boolean; inline;
begin Result := (p and $F0) <> 0; end;

function ProtStr(p: DWORD): UnicodeString;
begin
  case p and $FF of
    $10: Result := '--X';
    $20: Result := 'R-X';
    $40: Result := 'RWX';
    $80: Result := 'RCX';
    $02: Result := 'R--';
    $04: Result := 'RW-';
    $08: Result := 'RC-';
    $01: Result := '---';
  else   Result := '?';
  end;
  if (p and PAGE_GUARD_) <> 0 then Result := Result + '+G';
end;

procedure Say(const s: UnicodeString; Severity: Integer);
begin
  if RepCnt > High(Rep) then SetLength(Rep, (RepCnt + 16) * 2);
  Rep[RepCnt] := s;
  Inc(RepCnt);
  if Severity > Sev then Sev := Severity;
end;

procedure NoteSeen(const ModName: UnicodeString; rva: DWORD);
var
  key: UnicodeString;
  i: Integer;
begin
  key := WideLowerCase(ModName) + '+' + Hx(rva);
  for i := 0 to SeenN - 1 do
    if SeenKey[i] = key then
    begin
      if SeenPid[i] <> CurPid then begin Inc(SeenCnt[i]); SeenPid[i] := CurPid; end;
      Exit;
    end;
  if SeenN >= 20000 then Exit;
  if SeenN > High(SeenKey) then
  begin
    SetLength(SeenKey, (SeenN + 64) * 2);
    SetLength(SeenCnt, Length(SeenKey));
    SetLength(SeenPid, Length(SeenKey));
  end;
  SeenKey[SeenN] := key;
  SeenCnt[SeenN] := 1;
  SeenPid[SeenN] := CurPid;
  Inc(SeenN);
end;

{ ================= привилегия ================= }

function EnableDebugPrivilege: Boolean;
var
  tok: THandle;
  tp: TTokenPrivileges;
  rl: DWORD;
begin
  Result := False;
  if not OpenProcessToken(GetCurrentProcess, TOKEN_ADJUST_PRIVILEGES or TOKEN_QUERY, tok) then Exit;
  tp.PrivilegeCount := 1;
  tp.Privileges[0].Attributes := SE_PRIVILEGE_ENABLED;
  if LookupPrivilegeValueW(nil, 'SeDebugPrivilege', tp.Privileges[0].Luid) then
  begin
    rl := 0;
    // успехът на самото извикване не значи нищо: гледа се GetLastError
    if AdjustTokenPrivileges_(tok, False, @tp, SizeOf(tp), nil, @rl) then
      Result := GetLastError = ERROR_SUCCESS;
  end;
  CloseHandle(tok);
end;

{ ================= пътища ================= }

procedure BuildDeviceMap;
var
  c: WideChar;
  drv: UnicodeString;
  buf: array[0..1023] of WideChar;
begin
  SetLength(DevName, 0);
  SetLength(DevLetter, 0);
  for c := 'A' to 'Z' do
  begin
    drv := UnicodeString(c) + ':';
    if QueryDosDeviceW(PWideChar(drv), @buf[0], Length(buf)) <> 0 then
    begin
      SetLength(DevName, Length(DevName) + 1);
      SetLength(DevLetter, Length(DevLetter) + 1);
      DevName[High(DevName)] := UnicodeString(PWideChar(@buf[0]));
      DevLetter[High(DevLetter)] := drv;
    end;
  end;
end;

{ \Device\HarddiskVolume3\Windows\x.dll -> C:\Windows\x.dll; '' ако не става }
function NtToDos(const nt: UnicodeString): UnicodeString;
var
  i, n: Integer;
begin
  Result := '';
  if Copy(nt, 1, 4) = '\??\' then Exit(Copy(nt, 5, MaxInt));
  for i := 0 to High(DevName) do
  begin
    n := Length(DevName[i]);
    if (Length(nt) > n) and (nt[n + 1] = '\') and
       (WideCompareText(Copy(nt, 1, n), DevName[i]) = 0) then
      Exit(DevLetter[i] + Copy(nt, n + 1, MaxInt));
  end;
end;

function ReadWholeFile(const nt: UnicodeString; out Data: TBytes_): Boolean;
var
  h: THandle;
  dos: UnicodeString;
  szLo, szHi, got: DWORD;
begin
  Result := False;
  Data := nil;
  h := INVALID_HANDLE_VALUE;
  dos := NtToDos(nt);
  if dos <> '' then
    h := CreateFileW(PWideChar(dos), GENERIC_READ,
           FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE, nil,
           OPEN_EXISTING, 0, 0);
  if h = INVALID_HANDLE_VALUE then
    // том без буква: през корена на обектното пространство
    h := CreateFileW(PWideChar('\\?\GLOBALROOT' + nt), GENERIC_READ,
           FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE, nil,
           OPEN_EXISTING, 0, 0);
  if h = INVALID_HANDLE_VALUE then Exit;
  szHi := 0;
  szLo := GetFileSize(h, @szHi);
  if (szHi = 0) and (szLo > 0) and (szLo <= MAX_FILE) then
  begin
    SetLength(Data, szLo);
    got := 0;
    if ReadFile(h, Data[0], szLo, got, nil) and (got = szLo) then Result := True
    else Data := nil;
  end;
  CloseHandle(h);
end;

{ ================= PE ================= }

function ParsePE(p: PByte; len: PtrUInt; out pe: TPE): Boolean;
var
  lfa, opt, optsz, dirs, so: PtrUInt;
  nsec, ndirs, i: Integer;
  magic: Word;
  nm: array[0..8] of AnsiChar;
begin
  Result := False;
  pe.Sec := nil;
  FillChar(pe.DirRVA, SizeOf(pe.DirRVA), 0);
  FillChar(pe.DirSize, SizeOf(pe.DirSize), 0);
  if len < $40 then Exit;
  if W16(p, 0) <> $5A4D then Exit;
  lfa := D32(p, $3C);
  if (lfa > len) or (lfa + 24 + 2 > len) then Exit;
  if D32(p, lfa) <> $00004550 then Exit;
  nsec := W16(p, lfa + 6);
  pe.TimeStamp := D32(p, lfa + 8);
  optsz := W16(p, lfa + 20);
  opt := lfa + 24;
  if (optsz < 96) or (opt + optsz > len) then Exit;
  magic := W16(p, opt);
  if magic = $20B then
  begin
    if optsz < 112 then Exit;
    pe.Is64 := True;
    pe.ImageBase := Q64(p, opt + 24);
    ndirs := Integer(D32(p, opt + 108));
    dirs := opt + 112;
  end
  else if magic = $10B then
  begin
    pe.Is64 := False;
    pe.ImageBase := D32(p, opt + 28);
    ndirs := Integer(D32(p, opt + 92));
    dirs := opt + 96;
  end
  else Exit;
  pe.EntryRVA      := D32(p, opt + 16);
  pe.SizeOfImage   := D32(p, opt + 56);
  pe.SizeOfHeaders := D32(p, opt + 60);
  pe.CheckSum      := D32(p, opt + 64);
  if (ndirs < 0) or (ndirs > 16) then ndirs := 16;
  for i := 0 to ndirs - 1 do
    if dirs + PtrUInt(i) * 8 + 8 <= opt + optsz then
    begin
      pe.DirRVA[i]  := D32(p, dirs + PtrUInt(i) * 8);
      pe.DirSize[i] := D32(p, dirs + PtrUInt(i) * 8 + 4);
    end;
  so := opt + optsz;
  if (nsec <= 0) or (nsec > 96) then Exit;
  if so + PtrUInt(nsec) * 40 > len then Exit;
  SetLength(pe.Sec, nsec);
  for i := 0 to nsec - 1 do
  begin
    FillChar(nm, SizeOf(nm), 0);
    Move((p + so + PtrUInt(i) * 40)^, nm[0], 8);
    pe.Sec[i].Name    := AnsiString(PAnsiChar(@nm[0]));
    pe.Sec[i].VSize   := D32(p, so + PtrUInt(i) * 40 + 8);
    pe.Sec[i].VA      := D32(p, so + PtrUInt(i) * 40 + 12);
    pe.Sec[i].RawSize := D32(p, so + PtrUInt(i) * 40 + 16);
    pe.Sec[i].RawPtr  := D32(p, so + PtrUInt(i) * 40 + 20);
    pe.Sec[i].Chars   := D32(p, so + PtrUInt(i) * 40 + 36);
  end;
  Result := True;
end;

{ RVA -> отместване във файла; -1 ако не лежи в суровите данни }
function RvaToOff(const pe: TPE; rva: DWORD; fileLen: PtrUInt): Int64;
var
  i: Integer;
begin
  Result := -1;
  for i := 0 to High(pe.Sec) do
    if (rva >= pe.Sec[i].VA) and (rva - pe.Sec[i].VA < pe.Sec[i].RawSize) then
    begin
      Result := Int64(pe.Sec[i].RawPtr) + (rva - pe.Sec[i].VA);
      if Result >= fileLen then Result := -1;
      Exit;
    end;
  if (rva < pe.SizeOfHeaders) and (rva < fileLen) then Result := rva;
end;

function SecWanted(const s: TSec): Boolean; inline;
begin
  Result := ((s.Chars and SCN_EXEC) <> 0) and ((s.Chars and SCN_WRITE) = 0) and
            ((s.Chars and SCN_DISCARD) = 0) and (s.VSize > 0) and (s.VSize <= MAX_FILE);
end;

{ ================= кеш с файлове ================= }

function HashOf(const s: UnicodeString): Integer;
var
  i: Integer;
  h: DWORD;
begin
  h := 2166136261;
  for i := 1 to Length(s) do h := (h xor Ord(s[i])) * 16777619;
  Result := Integer(h and 4095);
end;

procedure FlushCache;
var
  i: Integer;
begin
  for i := 0 to FileCnt - 1 do Dispose(Files[i]);
  FileCnt := 0;
  CacheBytes := 0;
  for i := 0 to High(Buckets) do Buckets[i] := -1;
end;

function GetFile(const NtPath: UnicodeString): PFileEntry;
var
  key: UnicodeString;
  b, i: Integer;
  e: PFileEntry;
begin
  key := WideLowerCase(NtPath);
  b := HashOf(key);
  i := Buckets[b];
  while i >= 0 do
  begin
    if Files[i]^.Key = key then Exit(Files[i]);
    i := Files[i]^.Next;
  end;

  if CacheBytes > CACHE_CAP then
  begin
    FlushCache;
    b := HashOf(key);
  end;

  New(e);
  e^.Key := key;
  e^.ExpBuilt := False;
  e^.ExpBase := 0;
  e^.RelocBad := False;
  e^.NamesLoaded := False;
  e^.OK := ReadWholeFile(NtPath, e^.Data);
  if e^.OK then
  begin
    e^.OK := ParsePE(@e^.Data[0], Length(e^.Data), e^.PE);
    if not e^.OK then e^.Data := nil;
  end;
  CacheBytes := CacheBytes + QWord(Length(e^.Data));
  if FileCnt > High(Files) then SetLength(Files, (FileCnt + 64) * 2);
  Files[FileCnt] := e;
  e^.Next := Buckets[b];
  Buckets[b] := FileCnt;
  Inc(FileCnt);
  Result := e;
end;

{ Зарежда файла "наум" за дадена база: изпълнимите раздели на виртуалните
  им места, с приложени релокации. Това трябва да стои в паметта, ако никой
  не е пипал. }
procedure BuildExpected(e: PFileEntry; Base: QWord);
var
  i, k, n, cur: Integer;
  cp: PtrUInt;
  delta: QWord;
  roff: Int64;
  rsize, pos, pageRva, bsz, rva: DWORD;
  ent: Word;
  flen: PtrUInt;
  d: PByte;

  procedure Patch(r: DWORD; width: Integer);
  var
    s, q: Integer;
    o: DWORD;
  begin
    // повечето релокации идат подред в един и същи раздел
    if (cur >= 0) and (e^.Exp[cur] <> nil) and (r >= e^.PE.Sec[cur].VA) and
       (r - e^.PE.Sec[cur].VA + DWORD(width) <= DWORD(Length(e^.Exp[cur]))) then
      s := cur
    else
    begin
      s := -1;
      for q := 0 to High(e^.PE.Sec) do
        if (e^.Exp[q] <> nil) and (r >= e^.PE.Sec[q].VA) and
           (r - e^.PE.Sec[q].VA + DWORD(width) <= DWORD(Length(e^.Exp[q]))) then
        begin s := q; Break; end;
      cur := s;
      if s < 0 then Exit;
    end;
    o := r - e^.PE.Sec[s].VA;
    if width = 8 then
      PQWord(@e^.Exp[s][o])^ := PQWord(@e^.Exp[s][o])^ + delta
    else
      PDWORD(@e^.Exp[s][o])^ := PDWORD(@e^.Exp[s][o])^ + DWORD(delta);
  end;

begin
  flen := Length(e^.Data);
  d := @e^.Data[0];
  SetLength(e^.Exp, Length(e^.PE.Sec));
  for i := 0 to High(e^.PE.Sec) do
  begin
    e^.Exp[i] := nil;
    if not SecWanted(e^.PE.Sec[i]) then Continue;
    SetLength(e^.Exp[i], e^.PE.Sec[i].VSize);          // нулирано от SetLength
    cp := e^.PE.Sec[i].RawSize;
    if cp > e^.PE.Sec[i].VSize then cp := e^.PE.Sec[i].VSize;
    if e^.PE.Sec[i].RawPtr >= flen then cp := 0
    else if e^.PE.Sec[i].RawPtr + cp > flen then cp := flen - e^.PE.Sec[i].RawPtr;
    if cp > 0 then Move((d + e^.PE.Sec[i].RawPtr)^, e^.Exp[i][0], cp);
  end;

  e^.RelocBad := False;
  delta := Base - e^.PE.ImageBase;
  if delta <> 0 then
  begin
    rsize := e^.PE.DirSize[DIR_RELOC];
    roff := -1;
    if (e^.PE.DirRVA[DIR_RELOC] <> 0) and (rsize >= 8) then
      roff := RvaToOff(e^.PE, e^.PE.DirRVA[DIR_RELOC], flen);
    if (roff < 0) or (QWord(roff) + rsize > flen) then
      e^.RelocBad := True              // преместен е, а няма с какво да го преместим и ние
    else
    begin
      cur := -1;
      pos := 0;
      while pos + 8 <= rsize do
      begin
        pageRva := D32(d, roff + pos);
        bsz := D32(d, roff + pos + 4);
        if (bsz < 8) or (pos + bsz > rsize) then Break;
        n := (bsz - 8) div 2;
        for k := 0 to n - 1 do
        begin
          ent := W16(d, roff + pos + 8 + DWORD(k) * 2);
          rva := pageRva + (ent and $FFF);
          case ent shr 12 of
            3:  Patch(rva, 4);          // HIGHLOW
            10: Patch(rva, 8);          // DIR64
          end;
        end;
        pos := pos + bsz;
      end;
    end;
  end;
  e^.ExpBase := Base;
  e^.ExpBuilt := True;
end;

procedure LoadNames(e: PFileEntry);
var
  flen: PtrUInt;
  d: PByte;
  eoff, onames, oords, ofuncs, o: Int64;
  nnames, nfuncs, i, j, cnt, k: Integer;
  ord_: Word;
  frva, tr: DWORD;
  ts: AnsiString;
  nm: PAnsiChar;
begin
  e^.NamesLoaded := True;
  e^.NameRva := nil;
  e^.NameStr := nil;
  flen := Length(e^.Data);
  d := @e^.Data[0];
  if e^.PE.DirRVA[DIR_EXPORT] = 0 then Exit;
  eoff := RvaToOff(e^.PE, e^.PE.DirRVA[DIR_EXPORT], flen);
  if (eoff < 0) or (eoff + 40 > flen) then Exit;
  nfuncs := Integer(D32(d, eoff + 20));
  nnames := Integer(D32(d, eoff + 24));
  if (nnames <= 0) or (nnames > 100000) or (nfuncs <= 0) or (nfuncs > 100000) then Exit;
  ofuncs := RvaToOff(e^.PE, D32(d, eoff + 28), flen);
  onames := RvaToOff(e^.PE, D32(d, eoff + 32), flen);
  oords  := RvaToOff(e^.PE, D32(d, eoff + 36), flen);
  if (ofuncs < 0) or (onames < 0) or (oords < 0) then Exit;
  if (ofuncs + Int64(nfuncs) * 4 > flen) or (onames + Int64(nnames) * 4 > flen) or
     (oords + Int64(nnames) * 2 > flen) then Exit;
  SetLength(e^.NameRva, nnames);
  SetLength(e^.NameStr, nnames);
  cnt := 0;
  for i := 0 to nnames - 1 do
  begin
    ord_ := W16(d, oords + i * 2);
    if ord_ >= nfuncs then Continue;
    frva := D32(d, ofuncs + Int64(ord_) * 4);
    // forwarder: "RVA-то" сочи в самата експортна таблица
    if (frva >= e^.PE.DirRVA[DIR_EXPORT]) and
       (frva < e^.PE.DirRVA[DIR_EXPORT] + e^.PE.DirSize[DIR_EXPORT]) then Continue;
    o := RvaToOff(e^.PE, D32(d, onames + i * 4), flen);
    if o < 0 then Continue;
    nm := PAnsiChar(d + o);
    k := 0;
    while (o + k < flen) and (nm[k] <> #0) and (k < 200) do Inc(k);
    e^.NameRva[cnt] := frva;
    SetString(e^.NameStr[cnt], nm, k);
    Inc(cnt);
  end;
  SetLength(e^.NameRva, cnt);
  SetLength(e^.NameStr, cnt);
  // по RVA (вмъкване: имената в повечето DLL вече са почти подредени по адрес... не са,
  // но са няколко хиляди и се прави веднъж на файл)
  for i := 1 to cnt - 1 do
  begin
    tr := e^.NameRva[i];
    ts := e^.NameStr[i];
    j := i - 1;
    while (j >= 0) and (e^.NameRva[j] > tr) do
    begin
      e^.NameRva[j + 1] := e^.NameRva[j];
      e^.NameStr[j + 1] := e^.NameStr[j];
      Dec(j);
    end;
    e^.NameRva[j + 1] := tr;
    e^.NameStr[j + 1] := ts;
  end;
end;

{ най-близкият експорт под даден RVA: "NtCreateFile+0x0" }
function NearestExport(e: PFileEntry; rva: DWORD; out IsStart: Boolean): UnicodeString;
var
  lo, hi, mid, best: Integer;
begin
  Result := '';
  IsStart := False;
  if not e^.NamesLoaded then LoadNames(e);
  if Length(e^.NameRva) = 0 then Exit;
  lo := 0;
  hi := High(e^.NameRva);
  best := -1;
  while lo <= hi do
  begin
    mid := (lo + hi) div 2;
    if e^.NameRva[mid] <= rva then begin best := mid; lo := mid + 1; end
    else hi := mid - 1;
  end;
  if best < 0 then Exit;
  if rva - e^.NameRva[best] > $2000 then Exit;      // твърде далеч, за да значи нещо
  IsStart := rva = e^.NameRva[best];
  Result := UnicodeString(e^.NameStr[best]) + '+' + Hx(rva - e^.NameRva[best]);
end;

{ ================= паметта на процеса ================= }

function ReadMem(h: THandle; addr: QWord; buf: Pointer; size: PtrUInt): Boolean;
var
  got: PtrUInt;
begin
  got := 0;
  Result := ReadProcessMemory(h, Pointer(PtrUInt(addr)), buf, size, got) and (got = size);
end;

{ чете колкото може: на парчета, а при неуспех страница по страница.
  Good[i] казва дали страница i е прочетена. }
procedure ReadLoose(h: THandle; addr: QWord; var buf: TBytes_; size: PtrUInt;
                    var Good: array of Boolean);
const
  CHUNK = 64 * 1024;
var
  off, n, p: PtrUInt;
  i: Integer;
begin
  for i := 0 to High(Good) do Good[i] := False;
  off := 0;
  while off < size do
  begin
    n := size - off;
    if n > CHUNK then n := CHUNK;
    if ReadMem(h, addr + off, @buf[off], n) then
    begin
      p := off;
      while p < off + n do begin Good[p div PAGE] := True; Inc(p, PAGE); end;
    end
    else
    begin
      p := off;
      while p < off + n do
      begin
        if p + PAGE <= size then
          Good[p div PAGE] := ReadMem(h, addr + p, @buf[p], PAGE)
        else
          Good[p div PAGE] := ReadMem(h, addr + p, @buf[p], size - p);
        Inc(p, PAGE);
      end;
    end;
    Inc(off, n);
  end;
end;

procedure EnumRegions(h: THandle);
var
  mbi: TMBI;
  addr, maxAddr, next: QWord;
  si: TSystemInfo;
begin
  RegCnt := 0;
  GetSystemInfo(si);
  maxAddr := QWord(PtrUInt(si.lpMaximumApplicationAddress));
  addr := 0;
  while addr < maxAddr do
  begin
    if VirtualQueryEx_(h, Pointer(PtrUInt(addr)), @mbi, SizeOf(mbi)) <> SizeOf(mbi) then Break;
    if mbi.State <> MEM_FREE_ then
    begin
      if RegCnt > High(Regs) then SetLength(Regs, (RegCnt + 256) * 2);
      Regs[RegCnt].Base := QWord(PtrUInt(mbi.BaseAddress));
      Regs[RegCnt].Size := mbi.RegionSize;
      Regs[RegCnt].AllocBase := QWord(PtrUInt(mbi.AllocationBase));
      Regs[RegCnt].State := mbi.State;
      Regs[RegCnt].Protect := mbi.Protect;
      Regs[RegCnt].Typ := mbi.Typ;
      Inc(RegCnt);
    end;
    next := QWord(PtrUInt(mbi.BaseAddress)) + mbi.RegionSize;
    if next <= addr then Break;
    addr := next;
  end;
end;

function FindRegion(addr: QWord): Integer;
var
  lo, hi, mid: Integer;
begin
  Result := -1;
  lo := 0;
  hi := RegCnt - 1;
  while lo <= hi do
  begin
    mid := (lo + hi) div 2;
    if addr < Regs[mid].Base then hi := mid - 1
    else if addr >= Regs[mid].Base + Regs[mid].Size then lo := mid + 1
    else Exit(mid);
  end;
end;

function FindModule(addr: QWord): Integer;
var
  i: Integer;
begin
  for i := 0 to ModCnt - 1 do
    if (addr >= Mods[i].Base) and (addr < Mods[i].Base + Mods[i].Size) then Exit(i);
  Result := -1;
end;

function MappedName(h: THandle; base: QWord): UnicodeString;
var
  buf: array[0..2047] of Byte;
  len: Word;
  p: PWideChar;
begin
  Result := '';
  FillChar(buf, SizeOf(buf), 0);
  if NtQueryVirtualMemory(h, Pointer(PtrUInt(base)), MemoryMappedFilenameInformation,
       @buf[0], SizeOf(buf), nil) < 0 then Exit;
  len := PWord(@buf[0])^;
  p := PPWideChar(@buf[8])^;            // UNICODE_STRING.Buffer на x64
  if (p <> nil) and (len > 0) then SetString(Result, p, len div 2);
end;

procedure EnumModules(h: THandle);
var
  i: Integer;
  last: QWord;
begin
  ModCnt := 0;
  last := QWord(-1);
  for i := 0 to RegCnt - 1 do
    if Regs[i].Typ = MEM_IMAGE_ then
    begin
      if Regs[i].AllocBase <> last then
      begin
        if ModCnt > High(Mods) then SetLength(Mods, (ModCnt + 64) * 2);
        last := Regs[i].AllocBase;
        Mods[ModCnt].Base := last;
        Mods[ModCnt].Size := 0;
        Mods[ModCnt].NtPath := MappedName(h, last);
        Mods[ModCnt].Name := BaseName(Mods[ModCnt].NtPath);
        if Mods[ModCnt].Name = '' then Mods[ModCnt].Name := '(без име)';
        Inc(ModCnt);
      end;
      Mods[ModCnt - 1].Size := Regs[i].Base + Regs[i].Size - last;
    end;
end;

{ на кого е този адрес: "ntdll.dll+0x1234" или "частна памет RWX" }
function WhoOwns(addr: QWord; out InImage: Boolean): UnicodeString;
var
  m, r: Integer;
begin
  InImage := False;
  m := FindModule(addr);
  if m >= 0 then
  begin
    InImage := True;
    Exit(Mods[m].Name + '+' + Hx(addr - Mods[m].Base));
  end;
  r := FindRegion(addr);
  if r < 0 then Exit('невалиден адрес');
  if Regs[r].State <> MEM_COMMIT_ then Exit('резервирана, незаета памет');
  if Regs[r].Typ = MEM_MAPPED_ then
    Result := 'споделена памет ' + ProtStr(Regs[r].Protect)
  else
    Result := 'частна памет ' + ProtStr(Regs[r].Protect);
end;

{ ================= ПАТЧ: модул срещу файл ================= }

{ какво представлява промяната, ако е позната форма на кука }
function Describe(h: THandle; p: PByte; avail: Integer; va: QWord; Is64: Boolean;
                  out Strong: Boolean): UnicodeString;
var
  target, ptr: QWord;
  have, inImg: Boolean;
  d32_: DWORD;
begin
  Result := '';
  Strong := False;
  have := False;
  target := 0;
  if avail < 1 then Exit;

  if (p[0] = $E9) and (avail >= 5) then
  begin
    target := va + 5 + QWord(Int64(LongInt(D32(p, 1))));
    if not Is64 then target := target and $FFFFFFFF;
    have := True;
    Result := 'jmp';
  end
  else if (p[0] = $FF) and (avail >= 6) and (p[1] = $25) then
  begin
    if Is64 then ptr := va + 6 + QWord(Int64(LongInt(D32(p, 2))))
    else ptr := D32(p, 2);
    Result := 'jmp [' + Hx(ptr) + ']';
    if Is64 then have := ReadMem(h, ptr, @target, 8)
    else
    begin
      d32_ := 0;
      have := ReadMem(h, ptr, @d32_, 4);
      target := d32_;
    end;
  end
  else if (avail >= 12) and (p[0] = $48) and (p[1] = $B8) and (p[10] = $FF) and (p[11] = $E0) then
  begin
    target := Q64(p, 2);
    have := True;
    Result := 'mov rax; jmp rax';
  end
  else if (avail >= 13) and (p[0] = $49) and (p[1] = $BB) and (p[10] = $41) and
          (p[11] = $FF) and (p[12] = $E3) then
  begin
    target := Q64(p, 2);
    have := True;
    Result := 'mov r11; jmp r11';
  end
  else if (avail >= 6) and (p[0] = $68) and (p[5] = $C3) then
  begin
    target := D32(p, 1);
    have := True;
    Result := 'push; ret';
  end
  else if p[0] = $C3 then
    Exit('ret: функцията е занулена')
  else if (avail >= 6) and (p[0] = $B8) and (p[5] = $C3) then
    Exit('mov eax, ' + Hx(D32(p, 1)) + '; ret: функцията връща константа')
  else if (avail >= 3) and ((p[0] = $33) or (p[0] = $31)) and (p[1] = $C0) and (p[2] = $C3) then
    Exit('xor eax, eax; ret: функцията връща 0')
  else if p[0] = $CC then
    Exit('int3: точка на прекъсване (debugger?)')
  else if p[0] = $90 then
    Exit('nop: кодът е изтрит')
  else
    Exit('');

  if have then
  begin
    Result := Result + ' -> ' + Hx(target) + ' (' + WhoOwns(target, inImg) + ')';
    Strong := not inImg;
  end;
end;

procedure CheckModule(h: THandle; const M: TModule);
var
  e: PFileEntry;
  hdr: array[0..PAGE - 1] of Byte;
  memPE: TPE;
  si, n, i, j, runStart, runEnd, shown, nRuns, k, show: Integer;
  mem: TBytes_;
  good: array of Boolean;
  ws: array of TWsInfo;
  exp: PByte;
  diffBytes, cmpBytes: QWord;
  iatLo, iatHi, rva: DWORD;
  runs: array of record Off, Len: Integer; end;
  line, nm, desc: UnicodeString;
  isStart, strong, anyStrong, blind: Boolean;
  sevHere: Integer;
begin
  if M.NtPath = '' then Exit;
  e := GetFile(M.NtPath);
  if not e^.OK then
  begin
    Inc(StNoFile);
    if optVerbose then
      Say('  ~      ' + M.Name + ': файлът не се чете или не е PE (' + M.NtPath + ')', 0);
    Exit;
  end;

  // същият ли е файлът на диска, от който е зареден образът?
  if ReadMem(h, M.Base, @hdr[0], PAGE) and ParsePE(@hdr[0], PAGE, memPE) then
  begin
    if (memPE.TimeStamp <> e^.PE.TimeStamp) or (memPE.SizeOfImage <> e^.PE.SizeOfImage) or
       (memPE.CheckSum <> e^.PE.CheckSum) then
    begin
      Inc(StChanged);
      Say('  ~      ' + M.Name + ': файлът на диска вече е друг (обновен след зареждането ' +
          'или подменен); не може да се сравни', 1);
      Exit;
    end;
  end
  else
    Say('  ГЛАВА  ' + M.Name + ' @ ' + Hx(M.Base) +
        ': PE заглавката в паметта е изтрита или повредена', 2);

  if (e^.PE.DirRVA[DIR_COM] <> 0) and not optNet then
  begin
    Inc(StSkippedNet);
    Exit;
  end;

  if (not e^.ExpBuilt) or (e^.ExpBase <> M.Base) then BuildExpected(e, M.Base);
  if e^.RelocBad then
  begin
    if optVerbose then
      Say('  ~      ' + M.Name + ': преместен е, а файлът няма релокации; не може да се сравни', 0);
    Exit;
  end;
  Inc(StModules);

  iatLo := e^.PE.DirRVA[DIR_IAT];
  iatHi := iatLo + e^.PE.DirSize[DIR_IAT];

  for si := 0 to High(e^.PE.Sec) do
  begin
    if e^.Exp[si] = nil then Continue;
    if e^.PE.Sec[si].VA >= M.Size then Continue;
    n := Length(e^.Exp[si]);
    if QWord(e^.PE.Sec[si].VA) + QWord(n) > M.Size then n := Integer(M.Size - e^.PE.Sec[si].VA);
    if n <= 0 then Continue;

    SetLength(mem, n);
    SetLength(good, (n + PAGE - 1) div PAGE);

    if optFast then
    begin
      // страница, която още е споделена с файла, няма как да е патчната
      SetLength(ws, Length(good));
      for i := 0 to High(ws) do
      begin
        ws[i].VirtualAddress := Pointer(PtrUInt(M.Base + e^.PE.Sec[si].VA + QWord(i) * PAGE));
        ws[i].Attr := 0;
      end;
      if K32QueryWorkingSetEx(h, @ws[0], Length(ws) * SizeOf(TWsInfo)) then
      begin
        for i := 0 to High(good) do
        begin
          good[i] := False;
          // Valid и Shared -> пропускаме; иначе четем и сравняваме
          if not (((ws[i].Attr and 1) <> 0) and ((ws[i].Attr and $8000) <> 0)) then
          begin
            k := i * PAGE;
            j := PAGE;
            if k + j > n then j := n - k;
            good[i] := ReadMem(h, M.Base + e^.PE.Sec[si].VA + QWord(k), @mem[k], j);
          end;
        end;
      end
      else
        ReadLoose(h, M.Base + e^.PE.Sec[si].VA, mem, n, good);
    end
    else
      ReadLoose(h, M.Base + e^.PE.Sec[si].VA, mem, n, good);

    exp := @e^.Exp[si][0];
    diffBytes := 0;
    cmpBytes := 0;
    nRuns := 0;
    SetLength(runs, 0);
    blind := False;
    i := 0;
    while i < n do
    begin
      if not good[i div PAGE] then
      begin
        i := (i div PAGE + 1) * PAGE;
        Continue;
      end;
      Inc(cmpBytes);
      if mem[i] = exp[i] then begin Inc(i); Continue; end;
      rva := e^.PE.Sec[si].VA + DWORD(i);
      if (rva >= iatLo) and (rva < iatHi) then begin Inc(i); Continue; end;   // IAT в кода
      // начало на участък: слепваме различия, разделени от до 3 еднакви байта
      runStart := i;
      runEnd := i;
      j := i + 1;
      while (j < n) and (j - runEnd <= 4) and good[j div PAGE] do
      begin
        if mem[j] <> exp[j] then runEnd := j;
        Inc(j);
      end;
      for k := runStart to runEnd do
        if mem[k] <> exp[k] then Inc(diffBytes);
      Inc(cmpBytes, runEnd - runStart);
      if nRuns < MAX_RUNS then
      begin
        if nRuns > High(runs) then SetLength(runs, (nRuns + 16) * 2);
        runs[nRuns].Off := runStart;
        runs[nRuns].Len := runEnd - runStart + 1;
      end
      else
        blind := True;
      Inc(nRuns);
      i := runEnd + 1;
    end;
    StBytes := StBytes + cmpBytes;
    if nRuns = 0 then Continue;

    // целият раздел е друг: пакер, самомодифициращ се код или не е този файл
    if blind or ((cmpBytes > 0) and (diffBytes * 4 > cmpBytes)) then
    begin
      Say('  ПАТЧ   ' + Pad(M.Name, 22) + ' ' + UnicodeString(e^.PE.Sec[si].Name) + '  ' +
          U(diffBytes) + ' от ' + U(cmpBytes) + ' байта са различни: разделът е ' +
          'пренаписан целият (пакер, самомодифициращ се код или подменен образ)', 2);
      Continue;
    end;

    anyStrong := False;
    sevHere := 2;
    Say('  ПАТЧ   ' + Pad(M.Name, 22) + ' ' + UnicodeString(e^.PE.Sec[si].Name) + '  ' +
        U(nRuns) + ' места, ' + U(diffBytes) + ' байта', sevHere);
    if optVerbose then show := nRuns else show := SHOW_RUNS;
    shown := 0;
    for k := 0 to nRuns - 1 do
    begin
      rva := e^.PE.Sec[si].VA + DWORD(runs[k].Off);
      desc := Describe(h, @mem[runs[k].Off], n - runs[k].Off,
                       M.Base + rva, e^.PE.Is64, strong);
      nm := NearestExport(e, rva, isStart);
      if k < 64 then NoteSeen(M.Name, rva);
      // пясъчникът на Chromium закача ntdll в собствените си процеси с
      // трамплини в частна памет: изглежда като инжекция, а е по замисъл
      if strong and IsChromium and (WideLowerCase(M.Name) = 'ntdll.dll') then
      begin
        strong := False;
        desc := desc + ' [вероятно пясъчникът на Chromium]';
      end;
      if strong then anyStrong := True;
      // заслепяване на ETW/AMSI: първият байт на точно тези функции
      if isStart and ((Pos('Etw', nm) = 1) or (Pos('Amsi', nm) = 1) or (Pos('NtTrace', nm) = 1)) then
      begin
        anyStrong := True;
        if desc <> '' then desc := desc + ' ';
        desc := desc + '[заслепяване на ETW/AMSI]';
      end;
      if shown < show then
      begin
        j := runs[k].Len;
        if j > 8 then j := 8;
        line := '           +' + Pad(Hx(rva), 9) + ' ' + Pad(nm, 30) + ' диск ' +
                Pad(HexBytes(exp + runs[k].Off, j), 23) + ' памет ' +
                Pad(HexBytes(@mem[runs[k].Off], j), 23);
        if desc <> '' then line := line + ' ' + desc;
        Say(line, 0);
        Inc(shown);
      end;
    end;
    if nRuns > shown then
      Say('           ... и още ' + U(nRuns - shown) + ' (всички: /v)', 0);
    if anyStrong and (Sev < 3) then Sev := 3;
  end;
end;

{ ================= ЧАСТНА: изпълнима памет без файл ================= }

procedure CheckPrivateExec(h: THandle);
var
  i, j, weak, shown: Integer;
  base, size, ab: QWord;
  prot, typ: DWORD;
  buf: array[0..PAGE - 1] of Byte;
  pe: TPE;
  hasPE: Boolean;
  kind: UnicodeString;
  weakBytes: QWord;
begin
  weak := 0;
  weakBytes := 0;
  shown := 0;
  i := 0;
  while i < RegCnt do
  begin
    if (Regs[i].State <> MEM_COMMIT_) or (Regs[i].Typ = MEM_IMAGE_) or
       not IsExecProt(Regs[i].Protect) or ((Regs[i].Protect and PAGE_GUARD_) <> 0) then
    begin
      Inc(i);
      Continue;
    end;
    base := Regs[i].Base;
    size := Regs[i].Size;
    ab := Regs[i].AllocBase;
    prot := Regs[i].Protect;
    typ := Regs[i].Typ;
    j := i + 1;
    while (j < RegCnt) and (Regs[j].AllocBase = ab) and (Regs[j].Base = base + size) and
          (Regs[j].State = MEM_COMMIT_) and IsExecProt(Regs[j].Protect) do
    begin
      size := size + Regs[j].Size;
      if (Regs[j].Protect and $FF) = $40 then prot := Regs[j].Protect;   // RWX надделява
      Inc(j);
    end;
    i := j;

    // PE образ? гледаме началото на цялото заделяне и началото на самия участък
    hasPE := False;
    if ReadMem(h, ab, @buf[0], PAGE) and ParsePE(@buf[0], PAGE, pe) then hasPE := True
    else if (base <> ab) and ReadMem(h, base, @buf[0], PAGE) and ParsePE(@buf[0], PAGE, pe) then
      hasPE := True;

    if typ = MEM_MAPPED_ then kind := 'споделена' else kind := 'частна';
    if hasPE then
      Say('  ЧАСТНА ' + Pad(Hx(base), 16) + ' ' + Pad(SizeStr(size), 8) + ' ' + ProtStr(prot) +
          '  ' + kind + ', съдържа PE образ: ръчно зареден модул (reflective loading)', 3)
    else
    begin
      Inc(weak);
      weakBytes := weakBytes + size;
      if (optSingle or optVerbose) and ((shown < 12) or optVerbose) then
      begin
        Say('  частна ' + Pad(Hx(base), 16) + ' ' + Pad(SizeStr(size), 8) + ' ' + ProtStr(prot) +
            '  ' + kind + ', изпълнима, без файл зад нея', 0);
        Inc(shown);
      end;
    end;
  end;
  if weak > 0 then
  begin
    if IsJit then
      Say('  частна ' + U(weak) + ' изпълними участъка без файл, общо ' + SizeStr(weakBytes) +
          ' (процесът има JIT: очаквано)', 0)
    else
      Say('  частна ' + U(weak) + ' изпълними участъка без файл, общо ' + SizeStr(weakBytes) +
          ' (слаб белег: thunk-ове, трамплини на антивирус или shellcode)', 1);
  end;
end;

{ ================= НИШКА: начало извън модул ================= }

procedure CheckThreads(const P: TProc);
var
  i, r: Integer;
  ht: THandle;
  start: QWord;
  inImg: Boolean;
  who: UnicodeString;
begin
  for i := 0 to High(P.Tids) do
  begin
    ht := OpenThread_(THREAD_QUERY, False, P.Tids[i]);
    if ht = 0 then ht := OpenThread_(THREAD_QUERY_LIMITED, False, P.Tids[i]);
    if ht = 0 then Continue;
    start := 0;
    if (NtQueryInformationThread(ht, ThreadQuerySetWin32StartAddress, @start, 8, nil) >= 0)
       and (start <> 0) then
    begin
      r := FindRegion(start);
      if (r < 0) or (Regs[r].Typ <> MEM_IMAGE_) then
      begin
        who := WhoOwns(start, inImg);
        Say('  НИШКА  TID ' + Pad(U(P.Tids[i]), 7) + ' тръгва от ' + Hx(start) + ': ' + who, 3);
      end;
    end;
    CloseHandle(ht);
  end;
end;

{ ================= КУХ: основният образ ================= }

procedure CheckHollow(h: THandle);
var
  pbi: array[0..5] of PtrUInt;          // PROCESS_BASIC_INFORMATION на x64: 48 байта
  peb, imgBase: QWord;
  buf: array[0..2047] of Byte;
  len: Word;
  p: PWideChar;
  procPath, mapped: UnicodeString;
  r: Integer;
begin
  FillChar(pbi, SizeOf(pbi), 0);
  if NtQueryInformationProcess(h, ProcessBasicInformation, @pbi[0], SizeOf(pbi), nil) < 0 then Exit;
  peb := pbi[1];
  if peb = 0 then Exit;                 // минимален процес (Registry, MemCompression)
  imgBase := 0;
  if not ReadMem(h, peb + $10, @imgBase, 8) then Exit;
  if imgBase = 0 then Exit;

  r := FindRegion(imgBase);
  if (r < 0) or (Regs[r].Typ <> MEM_IMAGE_) then
  begin
    Say('  КУХ    основният образ @ ' + Hx(imgBase) + ' не е зареден от файл ' +
        '(паметта е била освободена и заделена наново)', 3);
    Exit;
  end;

  FillChar(buf, SizeOf(buf), 0);
  if NtQueryInformationProcess(h, ProcessImageFileName, @buf[0], SizeOf(buf), nil) < 0 then Exit;
  len := PWord(@buf[0])^;
  p := PPWideChar(@buf[8])^;
  if (p = nil) or (len = 0) then Exit;
  SetString(procPath, p, len div 2);
  mapped := MappedName(h, imgBase);
  if (mapped <> '') and (WideCompareText(mapped, procPath) <> 0) then
    Say('  КУХ    процесът е пуснат от ' + procPath + ', а основният образ в паметта идва от ' +
        mapped, 3);
end;

{ ================= един процес ================= }

function LooksJit: Boolean;
const
  Jit: array[0..20] of UnicodeString = (
    'clr.dll', 'coreclr.dll', 'clrjit.dll', 'mscorwks.dll', 'jvm.dll', 'v8.dll',
    'chrome.dll', 'msedge.dll', 'xul.dll', 'libcef.dll', 'node.dll', 'jscript9.dll',
    'jscript9legacy.dll', 'chakra.dll', 'chakracore.dll', 'qt6webenginecore.dll',
    'qt5webenginecore.dll', 'qt6qml.dll', 'qt5qml.dll', 'ffmpeg.dll', 'node.exe');
var
  i, k: Integer;
  n: UnicodeString;
begin
  Result := False;
  for i := 0 to ModCnt - 1 do
  begin
    n := WideLowerCase(Mods[i].Name);
    for k := 0 to High(Jit) do
      if n = Jit[k] then Exit(True);
  end;
end;

function HasModule(const names: array of UnicodeString): Boolean;
var
  i, k: Integer;
  n: UnicodeString;
begin
  Result := False;
  for i := 0 to ModCnt - 1 do
  begin
    n := WideLowerCase(Mods[i].Name);
    for k := 0 to High(names) do
      if n = names[k] then Exit(True);
  end;
end;

{ връща False, ако процесът не може да се отвори }
function ScanProcess(const P: TProc): Boolean;
var
  h: THandle;
  i: Integer;
  mark: UnicodeString;
begin
  Result := False;
  h := OpenProcess(PROC_QUERY or PROC_VM_READ, False, P.Pid);
  if h = 0 then h := OpenProcess(PROC_QUERY_LIMITED or PROC_VM_READ, False, P.Pid);
  if h = 0 then Exit;
  Result := True;

  RepCnt := 0;
  Sev := 0;
  StModules := 0;
  StSkippedNet := 0;
  StNoFile := 0;
  StChanged := 0;
  StBytes := 0;

  EnumRegions(h);
  EnumModules(h);
  IsJit := LooksJit;
  IsChromium := HasModule(['chrome.dll', 'msedge.dll', 'libcef.dll', 'chrome_elf.dll',
                           'msedge_elf.dll', 'electron.exe']);
  CurPid := P.Pid;

  CheckHollow(h);
  for i := 0 to ModCnt - 1 do CheckModule(h, Mods[i]);
  CheckPrivateExec(h);
  CheckThreads(P);
  CloseHandle(h);

  TotBytes := TotBytes + StBytes;
  if Sev >= 2 then Inc(TotFlagged)
  else if Sev = 1 then Inc(TotWeak);

  if (Sev >= 2) or optAll or optSingle then
  begin
    case Sev of
      3: mark := '[!!]';
      2: mark := '[! ]';
      1: mark := '[~ ]';
    else mark := '[ok]';
    end;
    ConLn(mark + ' ' + Pad(U(P.Pid), 6) + ' ' + P.Name);
    for i := 0 to RepCnt - 1 do ConLn(Rep[i]);
    if optSingle or optVerbose then
    begin
      mark := '       сравнени ' + U(StModules) + ' модула, ' + SizeStr(StBytes) + ' код';
      if StSkippedNet > 0 then mark := mark + ' · пропуснати .NET: ' + U(StSkippedNet);
      if StNoFile > 0 then mark := mark + ' · без четим файл: ' + U(StNoFile);
      if StChanged > 0 then mark := mark + ' · с обновен файл: ' + U(StChanged);
      ConLn(mark);
    end;
    if (RepCnt > 0) or optSingle then ConLn('');
  end;
end;

{ ================= списък на процесите ================= }

var
  AllProcs: array of TProc;

function LoadProcesses: Integer;
var
  buf: PByte;
  size, rl: ULONG;
  st: NTSTATUS;
  off: PtrUInt;
  p: PByte;
  next, nthr: DWORD;
  i, n: Integer;
  nameLen: Word;
  namePtr: PWideChar;
begin
  Result := 0;
  size := 1024 * 1024;
  buf := nil;
  repeat
    if buf <> nil then FreeMem(buf);
    buf := GetMem(size);
    rl := 0;
    st := NtQuerySystemInformation(SystemProcessInformation, buf, size, @rl);
    if st = STATUS_INFO_LENGTH_MISMATCH then
    begin
      if rl > size then size := rl + 256 * 1024 else size := size * 2;
    end;
  until st <> STATUS_INFO_LENGTH_MISMATCH;
  if st < 0 then
  begin
    FreeMem(buf);
    Exit;
  end;

  n := 0;
  off := 0;
  repeat
    p := buf + off;
    next := D32(p, 0);
    nthr := D32(p, 4);
    if n > High(AllProcs) then SetLength(AllProcs, (n + 64) * 2);
    AllProcs[n].Pid := DWORD(Q64(p, $50));
    nameLen := W16(p, $38);
    namePtr := PPWideChar(p + $40)^;
    if (namePtr <> nil) and (nameLen > 0) then
      SetString(AllProcs[n].Name, namePtr, nameLen div 2)
    else if AllProcs[n].Pid = 0 then AllProcs[n].Name := 'System Idle'
    else AllProcs[n].Name := '(без име)';
    if nthr > 100000 then nthr := 0;
    SetLength(AllProcs[n].Tids, nthr);
    for i := 0 to Integer(nthr) - 1 do
      AllProcs[n].Tids[i] := DWORD(Q64(p, $100 + PtrUInt(i) * $50 + $30));
    Inc(n);
    off := off + next;
  until next = 0;
  FreeMem(buf);
  SetLength(AllProcs, n);
  Result := n;
end;

{ ================= main ================= }
var
  i, n, wantPid: Integer;
  arg, want, lname: UnicodeString;
  me: DWORD;
  t0: QWord;
  priv: Boolean;
begin
  ConInit;
  TotProcs := 0; TotScanned := 0; TotDenied := 0; TotFlagged := 0; TotWeak := 0;
  TotBytes := 0;
  want := '';
  wantPid := -1;
  for i := 1 to ParamCount do
  begin
    arg := UnicodeString(ParamStr(i));
    if (arg = '/?') or (arg = '-?') or (WideLowerCase(arg) = '/h') then
    begin
      ConLn('fhollow [PID | име] [/v] [/all] [/fast] [/net]');
      ConLn('  без аргумент    всички процеси, показва само подозрителните');
      ConLn('  PID или име     един процес (или всички с това в името), подробно');
      ConLn('  /v              всички различия, не само първите на модул');
      ConLn('  /all            покажи и процесите със слаби белези или без нищо');
      ConLn('  /fast           само страниците, които вече не са споделени с файла');
      ConLn('  /net            сравнявай и .NET модулите');
      Halt(0);
    end
    else if WideLowerCase(arg) = '/v' then optVerbose := True
    else if WideLowerCase(arg) = '/all' then optAll := True
    else if WideLowerCase(arg) = '/fast' then optFast := True
    else if WideLowerCase(arg) = '/net' then optNet := True
    else
    begin
      want := WideLowerCase(arg);
      wantPid := StrToIntDef(string(arg), -1);
      optSingle := True;
    end;
  end;

  {$IFNDEF CPU64}
  ConLn('fhollow е само за Win64.');
  Halt(2);
  {$ENDIF}

  for i := 0 to High(Buckets) do Buckets[i] := -1;
  priv := EnableDebugPrivilege;
  BuildDeviceMap;
  n := LoadProcesses;
  if n = 0 then
  begin
    ConLn('Не мога да взема списъка с процесите.');
    Halt(1);
  end;
  if not priv then
    ConLn('Без SeDebugPrivilege (не си администратор): ще видя само твоите процеси.');

  me := GetCurrentProcessId;
  t0 := GetTickCount64;
  for i := 0 to n - 1 do
  begin
    if (AllProcs[i].Pid = 0) or (AllProcs[i].Pid = me) then Continue;
    if optSingle then
    begin
      lname := WideLowerCase(AllProcs[i].Name);
      if wantPid >= 0 then
      begin
        if AllProcs[i].Pid <> DWORD(wantPid) then Continue;
      end
      else if Pos(want, lname) = 0 then Continue;
    end;
    Inc(TotProcs);
    if ScanProcess(AllProcs[i]) then Inc(TotScanned)
    else
    begin
      Inc(TotDenied);
      if optSingle or optAll then
        ConLn('[--] ' + Pad(U(AllProcs[i].Pid), 6) + ' ' + AllProcs[i].Name +
              '  недостъпен (защитен процес или липсват права)');
    end;
  end;

  if optSingle and (TotProcs = 0) then
  begin
    ConLn('Няма такъв процес: ' + want);
    Halt(1);
  end;

  ConLn('fhollow · ' + U(TotProcs) + ' процеса · проверени ' + U(TotScanned) +
        ' · недостъпни ' + U(TotDenied) + ' · сравнен код ' + SizeStr(TotBytes) + ' · ' +
        U((GetTickCount64 - t0) div 1000) + ' s');
  if TotFlagged = 0 then
    ConLn('Подозрителни: няма.')
  else
    ConLn('Подозрителни: ' + U(TotFlagged) + '  ([!!] силен белег · [! ] виж къде сочи)');
  if (TotWeak > 0) and not (optAll or optSingle) then
    ConLn('Само със слаби белези: ' + U(TotWeak) + '  (покажи ги с /all)');
  // една и съща промяна в повечето процеси не е инжекция в един от тях
  if (not optSingle) and (TotScanned >= 5) then
  begin
    n := 0;
    for i := 0 to SeenN - 1 do
      if (SeenCnt[i] >= 5) and (SeenCnt[i] * 2 >= TotScanned) then
      begin
        if n = 0 then
          ConLn('Еднакви промени в повечето процеси (системни: зареждащата програма, ' +
                'антивирус или overlay, а не инжекция в един процес):');
        if n < 20 then ConLn('  ' + Pad(SeenKey[i], 34) + ' в ' + U(SeenCnt[i]) + ' процеса');
        Inc(n);
      end;
    if n > 20 then ConLn('  ... и още ' + U(n - 20));
  end;
  if TotFlagged > 0 then Halt(3);
end.

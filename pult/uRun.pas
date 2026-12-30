unit uRun;
{ ---------------------------------------------------------
  uRun - стрийминг изпълнител за Пулта.

  Тръгнал е от uRun на dismtui (анонимна тръба, non-blocking
  изпомпване, callback-и). Тук е обобщен за произволен тул:

    * UTF-16 изход (sfc, wsl) се разпознава по първите байтове и се
      превежда в движение; преди редовете му се губеха
    * 8-битов изход: валиден UTF-8 -> UTF-8, иначе OEM (или ANSI, ако
      редът прилича на такъв) - детето няма конзола и повечето
      тулове падат на OEM кодовата страница
    * ред, завършил със самотен CR и без процент, не се изхвърля:
      подава се на OnLine с RunLineIsLive = True, за да може UI-ят
      да го презапише върху предишния (ping -t, curl, броячи)
    * прогрес е само "[ ... 42% ... ]" или CR-фрагмент с процент;
      обикновен ред с '%' и '[' вече не изчезва в лентата
    * stdin на детето е NUL: тул, който пита Y/N, получава край на
      файла и се отказва, вместо да увисне
    * детето влиза в Job object: прекъсването убива и внуците
      (cmd /c a | b)
    * RunLastError пази GetLastError при неуспешен старт
      (740 = иска администратор)
  --------------------------------------------------------- }
{$mode objfpc}{$H+}

interface

uses
  Windows, SysUtils;

type
  TLineCB = procedure(const S: UnicodeString);
  TProgCB = procedure(Pct: Integer);
  TPollCB = function: Boolean;          { True => искаме прекъсване }

var
  RunLastError  : DWORD = 0;
  RunLineIsLive : Boolean = False;

{ Пуска Cmd (директен CreateProcessW, без шел), стриймва изхода.
  Връща True ако процесът е стартиран; ExitCode = кодът за изход,
  DWORD(-2) ако е прекъснат от OnPoll. }
function RunStreaming(const Cmd: UnicodeString;
  OnLine: TLineCB; OnProgress: TProgCB; OnPoll: TPollCB;
  out ExitCode: DWORD): Boolean;

implementation

function CreateJobObjectW_(lpAttr: Pointer; lpName: PWideChar): THandle;
  stdcall; external 'kernel32.dll' name 'CreateJobObjectW';
function AssignProcessToJobObject_(hJob, hProcess: THandle): BOOL;
  stdcall; external 'kernel32.dll' name 'AssignProcessToJobObject';
function TerminateJobObject_(hJob: THandle; uExitCode: UINT): BOOL;
  stdcall; external 'kernel32.dll' name 'TerminateJobObject';

function ValidUTF8(const s: RawByteString): Boolean;
var
  i, n, need: Integer;
  b: Byte;
begin
  Result := False;
  i := 1;
  n := Length(s);
  while i <= n do
  begin
    b := Byte(s[i]);
    if b < $80 then need := 0
    else if (b >= $C2) and (b <= $DF) then need := 1
    else if (b >= $E0) and (b <= $EF) then need := 2
    else if (b >= $F0) and (b <= $F4) then need := 3
    else Exit;
    if i + need > n then Exit;
    while need > 0 do
    begin
      Inc(i);
      if (Byte(s[i]) and $C0) <> $80 then Exit;
      Dec(need);
    end;
    Inc(i);
  end;
  Result := True;
end;

function FromCodePage(const s: RawByteString; cp: UINT): UnicodeString;
var
  n: Integer;
begin
  Result := '';
  if s = '' then Exit;
  n := MultiByteToWideChar(cp, 0, PAnsiChar(s), Length(s), nil, 0);
  if n <= 0 then Exit;
  SetLength(Result, n);
  MultiByteToWideChar(cp, 0, PAnsiChar(s), Length(s), PWideChar(Result), n);
end;

{ 8-битов ред -> текст. Чист ASCII и UTF-8 минават направо. Иначе OEM,
  освен ако редът няма нито един байт от $80..$BF, а има от $F0..$FF:
  на кирилица това е ANSI (р..я), а не OEM (където там са Ё и символи). }
function DecodeLine(const a: RawByteString): UnicodeString;
var
  i: Integer;
  b: Byte;
  low, high: Boolean;
begin
  if ValidUTF8(a) then
  begin
    Result := UTF8Decode(a);
    Exit;
  end;
  low := False;
  high := False;
  for i := 1 to Length(a) do
  begin
    b := Byte(a[i]);
    if (b >= $80) and (b <= $BF) then low := True
    else if b >= $F0 then high := True;
  end;
  if high and not low and (GetACP <> GetOEMCP) then
    Result := FromCodePage(a, CP_ACP)
  else
    Result := FromCodePage(a, CP_OEMCP);
end;

{ числото вляво от първия '%'; -1 ако няма }
function PercentOf(const frag: RawByteString): Integer;
var
  i, j: Integer;
  num: RawByteString;
begin
  Result := -1;
  i := Pos('%', frag);
  if i < 2 then Exit;
  num := '';
  j := i - 1;
  while (j >= 1) and (frag[j] = ' ') do Dec(j);
  while (j >= 1) and (frag[j] in ['0'..'9', '.', ',']) do
  begin
    num := frag[j] + num;
    Dec(j);
  end;
  j := Pos('.', num);
  if j = 0 then j := Pos(',', num);
  if j > 0 then num := Copy(num, 1, j - 1);
  if num = '' then Exit;
  Result := StrToIntDef(string(num), -1);
  if Result > 100 then Result := 100;
end;

{ "[=====   20.0%   ]" - лента на DISM, завършена с LF вместо със самотен CR }
function IsBarLine(const f: RawByteString): Boolean;
var
  t: RawByteString;
begin
  t := Trim(f);
  Result := (Length(t) >= 3) and (t[1] = '[') and (t[Length(t)] = ']')
            and (Pos('%', t) > 0);
end;

function RunStreaming(const Cmd: UnicodeString;
  OnLine: TLineCB; OnProgress: TProgCB; OnPoll: TPollCB;
  out ExitCode: DWORD): Boolean;
var
  sa: TSecurityAttributes;
  hRead, hWrite, hNul, hJob: THandle;
  si: TStartupInfoW;
  pi: TProcessInformation;
  cmdBuf: PWideChar;
  buf: array[0..8191] of Byte;
  avail, got: DWORD;
  pending, chunk, frag, carry: RawByteString;
  p10, p13: Integer;
  alive, cancelled, inJob: Boolean;
  enc: Integer;            { 0 = още не знаем, 1 = 8-битов, 2 = UTF-16LE }

  procedure EmitLine(const f: RawByteString; Live: Boolean);
  begin
    if not Assigned(OnLine) then Exit;
    RunLineIsLive := Live;
    OnLine(DecodeLine(f));
    RunLineIsLive := False;
  end;

  procedure EmitLF(const f: RawByteString);
  var pct: Integer;
  begin
    if IsBarLine(f) then
    begin
      pct := PercentOf(f);
      if (pct >= 0) and Assigned(OnProgress) then begin OnProgress(pct); Exit; end;
    end;
    EmitLine(f, False);
  end;

  procedure EmitCR(const f: RawByteString);
  var pct: Integer;
  begin
    pct := PercentOf(f);
    if (pct >= 0) and Assigned(OnProgress) then OnProgress(pct);
    { текстът се показва и когато има процент: "Stage: 5%; ETA: 0:02" }
    if Trim(f) <> '' then
      if not IsBarLine(f) then EmitLine(f, True);
  end;

  { UTF-16LE ли е началото на потока? Гледаме старшия байт на всяка двойка:
    при латиница, гръцки и кирилица той е 0..5, а в 8-битов текст такива
    байтове практически няма (CR, LF и TAB са над 5). Така се хваща и
    изход, който започва направо с кирилица. }
  function LooksUTF16(const d: RawByteString): Boolean;
  var
    i, pairs, low: Integer;
  begin
    pairs := Length(d) div 2;
    if pairs > 64 then pairs := 64;
    low := 0;
    for i := 1 to pairs do
      if Byte(d[i * 2]) <= 5 then Inc(low);
    Result := (pairs > 0) and (low * 5 >= pairs * 4);
  end;

  { суровите байтове от тръбата -> pending (винаги 8-битов поток).
    Без нито едно събиране на низове с различна кодова страница: FPC
    тихо би ги превел през ANSI и кирилицата би се развалила. }
  procedure Feed(const raw: RawByteString);
  var
    data, tmp: RawByteString;
    n, m: Integer;
  begin
    data := carry + raw;
    carry := '';
    if enc = 0 then
    begin
      if Length(data) < 2 then begin carry := data; Exit; end;
      if (data[1] = #$FF) and (data[2] = #$FE) then
      begin enc := 2; Delete(data, 1, 2); end
      else if LooksUTF16(data) then enc := 2
      else enc := 1;
    end;
    if enc = 2 then
    begin
      n := Length(data) div 2;
      if Odd(Length(data)) then carry := data[Length(data)];
      if n = 0 then Exit;
      m := WideCharToMultiByte(CP_UTF8, 0, PWideChar(@data[1]), n, nil, 0, nil, nil);
      if m <= 0 then Exit;
      SetLength(tmp, m);
      WideCharToMultiByte(CP_UTF8, 0, PWideChar(@data[1]), n, PAnsiChar(@tmp[1]), m, nil, nil);
      SetCodePage(tmp, StringCodePage(pending), False);
      pending := pending + tmp;
    end
    else
      pending := pending + data;
  end;

  procedure Split;
  begin
    while True do
    begin
      p10 := Pos(#10, pending);
      p13 := Pos(#13, pending);
      if (p10 = 0) and (p13 = 0) then Break;

      if (p10 <> 0) and ((p13 = 0) or (p10 < p13)) then
      begin
        frag := Copy(pending, 1, p10 - 1);
        Delete(pending, 1, p10);
        EmitLF(frag);
      end
      else
      begin
        { CR е пръв }
        if p13 = Length(pending) then Break;     { чакаме: може да дойде LF }
        frag := Copy(pending, 1, p13 - 1);
        if pending[p13 + 1] = #10 then
        begin
          Delete(pending, 1, p13 + 1);
          EmitLF(frag);
        end
        else if (pending[p13 + 1] = #13) and (p13 + 2 <= Length(pending))
                and (pending[p13 + 2] = #10) then
        begin
          { CR CR LF - някои тулове така завършват реда }
          Delete(pending, 1, p13 + 2);
          EmitLF(frag);
        end
        else if (pending[p13 + 1] = #13) and (p13 + 1 = Length(pending)) then
          Break                                  { CR CR в края: изчакай }
        else
        begin
          Delete(pending, 1, p13);
          EmitCR(frag);
        end;
      end;
    end;
  end;

  procedure Drain;
  begin
    while PeekNamedPipe(hRead, nil, 0, nil, @avail, nil) and (avail > 0) do
    begin
      if avail > SizeOf(buf) then avail := SizeOf(buf);
      if not (ReadFile(hRead, buf[0], avail, got, nil) and (got > 0)) then Break;
      SetString(chunk, PAnsiChar(@buf[0]), got);
      Feed(chunk);
      Split;
    end;
  end;

begin
  Result := False;
  ExitCode := 0;
  RunLastError := 0;
  RunLineIsLive := False;
  cancelled := False;
  enc := 0;
  carry := '';
  pending := '';

  sa.nLength := SizeOf(sa);
  sa.lpSecurityDescriptor := nil;
  sa.bInheritHandle := True;
  if not CreatePipe(hRead, hWrite, @sa, 0) then
  begin
    RunLastError := GetLastError;
    Exit;
  end;
  SetHandleInformation(hRead, HANDLE_FLAG_INHERIT, 0);

  hNul := CreateFileW('NUL', GENERIC_READ, FILE_SHARE_READ or FILE_SHARE_WRITE,
                      @sa, OPEN_EXISTING, 0, 0);

  FillChar(si, SizeOf(si), 0);
  si.cb := SizeOf(si);
  si.dwFlags := STARTF_USESTDHANDLES;
  if hNul <> INVALID_HANDLE_VALUE then si.hStdInput := hNul
  else si.hStdInput := GetStdHandle(STD_INPUT_HANDLE);
  si.hStdOutput := hWrite;
  si.hStdError  := hWrite;
  FillChar(pi, SizeOf(pi), 0);

  cmdBuf := GetMem((Length(Cmd) + 1) * SizeOf(WideChar));
  Move(PWideChar(Cmd)^, cmdBuf^, (Length(Cmd) + 1) * SizeOf(WideChar));

  if not CreateProcessW(nil, cmdBuf, nil, nil, True,
       CREATE_NO_WINDOW or CREATE_SUSPENDED, nil, nil, si, pi) then
  begin
    RunLastError := GetLastError;
    FreeMem(cmdBuf);
    CloseHandle(hRead);
    CloseHandle(hWrite);
    if hNul <> INVALID_HANDLE_VALUE then CloseHandle(hNul);
    Exit;
  end;
  FreeMem(cmdBuf);

  { Job object преди процесът да е мръднал: каквото роди, влиза вътре }
  hJob := CreateJobObjectW_(nil, nil);
  inJob := (hJob <> 0) and AssignProcessToJobObject_(hJob, pi.hProcess);
  ResumeThread(pi.hThread);

  { родителят ЗАДЪЛЖИТЕЛНО затваря пишещия край, иначе няма EOF }
  CloseHandle(hWrite);
  if hNul <> INVALID_HANDLE_VALUE then CloseHandle(hNul);
  Result := True;

  repeat
    if (not cancelled) and Assigned(OnPoll) and OnPoll() then
    begin
      if inJob then TerminateJobObject_(hJob, 1)
      else TerminateProcess(pi.hProcess, 1);
      cancelled := True;
    end;

    Drain;

    alive := WaitForSingleObject(pi.hProcess, 0) = WAIT_TIMEOUT;
    if not alive then
    begin
      Drain;
      Break;
    end;
    Sleep(10);
  until False;

  { един самотен байт, по който кодировката така и не се реши }
  if (enc = 0) and (carry <> '') then
  begin
    pending := pending + carry;
    carry := '';
  end;

  { остатък без завършващ нов ред }
  if (pending <> '') and (pending[Length(pending)] = #13) then
    SetLength(pending, Length(pending) - 1);
  if pending <> '' then EmitLF(pending);
  pending := '';

  if not GetExitCodeProcess(pi.hProcess, ExitCode) then ExitCode := DWORD(-1);
  if cancelled then ExitCode := DWORD(-2);

  CloseHandle(pi.hThread);
  CloseHandle(pi.hProcess);
  CloseHandle(hRead);
  if hJob <> 0 then CloseHandle(hJob);
end;

end.

unit uRun;
{ ---------------------------------------------------------
  uRun - стрийминг изпълнител за DISM TUI.

  За разлика от shilo.uMenu.RunCommand (офскрийн буфер, таван 2000
  реда, блокиращ WaitForSingleObject зад статична кутия), тук:

    * анонимна тръба вместо console screen buffer  -> няма таван
    * non-blocking изпомпване (PeekNamedPipe)      -> UI-ят диша
    * split по #10 (ред) И по самотен #13 (прогрес) -> хващаме [==%==]
    * callback-и: OnLine / OnProgress / OnPoll      -> UI-ят е отделен

  OnPoll се вика на всяка итерация; върне ли True -> TerminateProcess.
  --------------------------------------------------------- }
{$mode objfpc}{$H+}

interface

uses
  Windows, SysUtils;

type
  TLineCB = procedure(const S: UnicodeString);
  TProgCB = procedure(Pct: Integer);
  TPollCB = function: Boolean;          { True => искаме прекъсване }

{ Пуска Cmd (директен CreateProcessW, без шел), стриймва изхода.
  Връща True ако процесът е стартиран; ExitCode = кодът за изход. }
function RunStreaming(const Cmd: UnicodeString;
  OnLine: TLineCB; OnProgress: TProgCB; OnPoll: TPollCB;
  out ExitCode: DWORD): Boolean;

implementation

{ #0 се маха (де-UTF16 за ASCII, ако тулът пише widечар), после UTF-8 }
function DecodeFrag(const a: RawByteString): UnicodeString;
var
  s: RawByteString;
  k: Integer;
begin
  s := '';
  for k := 1 to Length(a) do
    if a[k] <> #0 then s := s + a[k];
  Result := UTF8Decode(s);
  if (Result = '') and (s <> '') then Result := UnicodeString(s);
end;

procedure EmitProgress(const frag: RawByteString; OnProgress: TProgCB);
var
  u: UnicodeString;
  i, j, pct: Integer;
  num: UnicodeString;
  c: WideChar;
begin
  if not Assigned(OnProgress) then Exit;
  u := DecodeFrag(frag);
  i := Pos('%', u);
  if i < 2 then Exit;
  { изчети числото наляво от '%' }
  num := '';
  j := i - 1;
  while j >= 1 do
  begin
    c := u[j];
    if ((c >= '0') and (c <= '9')) or (c = '.') then
    begin num := c + num; Dec(j); end
    else Break;
  end;
  { отрежи дробната част }
  j := Pos('.', num);
  if j > 0 then num := Copy(num, 1, j - 1);
  if num = '' then Exit;
  pct := StrToIntDef(string(num), -1);
  if pct < 0 then Exit;
  if pct > 100 then pct := 100;
  OnProgress(pct);
end;

{ DISM понякога затваря прогрес-лентата с LF/CRLF, не със самотен CR.
  Разпознаваме я по формата [ ... % ... ] и я пращаме в бара, не в лога. }
function LooksLikeProgress(const f: RawByteString): Boolean;
begin
  Result := (Pos('%', f) > 0) and (Pos('[', f) > 0);
end;

function RunStreaming(const Cmd: UnicodeString;
  OnLine: TLineCB; OnProgress: TProgCB; OnPoll: TPollCB;
  out ExitCode: DWORD): Boolean;
var
  sa: TSecurityAttributes;
  hRead, hWrite: THandle;
  si: TStartupInfoW;
  pi: TProcessInformation;
  cmdBuf: PWideChar;
  buf: array[0..8191] of Byte;
  avail, got: DWORD;
  pending, chunk, frag: RawByteString;
  p10, p13: Integer;
  alive, cancelled: Boolean;

  procedure Drain;
  begin
    { изпразни всичко налично в тръбата сега }
    while PeekNamedPipe(hRead, nil, 0, nil, @avail, nil) and (avail > 0) do
    begin
      if avail > SizeOf(buf) then avail := SizeOf(buf);
      if not (ReadFile(hRead, buf[0], avail, got, nil) and (got > 0)) then Break;
      SetString(chunk, PAnsiChar(@buf[0]), got);
      pending := pending + chunk;

      { разбий натрупаното на редове (#10) и прогрес-фрагменти (самотен #13) }
      while True do
      begin
        p10 := Pos(#10, pending);
        p13 := Pos(#13, pending);
        if (p10 = 0) and (p13 = 0) then Break;

        if (p10 <> 0) and ((p13 = 0) or (p10 < p13)) then
        begin
          { LF-терминиран фрагмент: прогрес-лента или истински ред }
          frag := Copy(pending, 1, p10 - 1);
          Delete(pending, 1, p10);
          if LooksLikeProgress(frag) then EmitProgress(frag, OnProgress)
          else if Assigned(OnLine) then OnLine(DecodeFrag(frag));
        end
        else
        begin
          { CR е пръв }
          if p13 < Length(pending) then
          begin
            if pending[p13 + 1] = #10 then
            begin
              { CRLF-терминиран: прогрес-лента или истински ред }
              frag := Copy(pending, 1, p13 - 1);
              Delete(pending, 1, p13 + 1);
              if LooksLikeProgress(frag) then EmitProgress(frag, OnProgress)
              else if Assigned(OnLine) then OnLine(DecodeFrag(frag));
            end
            else
            begin
              { самотен CR -> прогрес пре-рисуване }
              frag := Copy(pending, 1, p13 - 1);
              Delete(pending, 1, p13);
              EmitProgress(frag, OnProgress);
            end;
          end
          else
            Break;   { CR е последен байт: изчакай (може да дойде LF) }
        end;
      end;
    end;
  end;

begin
  Result := False;
  ExitCode := 0;
  cancelled := False;

  sa.nLength := SizeOf(sa);
  sa.lpSecurityDescriptor := nil;
  sa.bInheritHandle := True;
  if not CreatePipe(hRead, hWrite, @sa, 0) then Exit;
  { четящият край да НЕ се наследява от детето }
  SetHandleInformation(hRead, HANDLE_FLAG_INHERIT, 0);

  FillChar(si, SizeOf(si), 0);
  si.cb := SizeOf(si);
  si.dwFlags := STARTF_USESTDHANDLES;
  si.hStdInput  := GetStdHandle(STD_INPUT_HANDLE);
  si.hStdOutput := hWrite;
  si.hStdError  := hWrite;
  FillChar(pi, SizeOf(pi), 0);

  cmdBuf := GetMem((Length(Cmd) + 1) * SizeOf(WideChar));
  Move(PWideChar(Cmd)^, cmdBuf^, (Length(Cmd) + 1) * SizeOf(WideChar));

  if not CreateProcessW(nil, cmdBuf, nil, nil, True,
       CREATE_NO_WINDOW, nil, nil, si, pi) then
  begin
    FreeMem(cmdBuf);
    CloseHandle(hRead);
    CloseHandle(hWrite);
    Exit;
  end;
  { родителят ЗАДЪЛЖИТЕЛНО затваря пишещия край, иначе ReadFile не вижда EOF }
  CloseHandle(hWrite);
  FreeMem(cmdBuf);
  Result := True;

  pending := '';
  repeat
    if Assigned(OnPoll) and OnPoll() then
    begin
      TerminateProcess(pi.hProcess, 1);
      cancelled := True;
    end;

    Drain;

    alive := WaitForSingleObject(pi.hProcess, 0) = WAIT_TIMEOUT;
    if not alive then
    begin
      Drain;   { финално източване след края }
      Break;
    end;
    Sleep(10);
  until False;

  { остатък без завършващ нов ред }
  if pending <> '' then
  begin
    if LooksLikeProgress(pending) then EmitProgress(pending, OnProgress)
    else if Assigned(OnLine) then OnLine(DecodeFrag(pending));
    pending := '';
  end;

  if not GetExitCodeProcess(pi.hProcess, ExitCode) then ExitCode := DWORD(-1);
  if cancelled then ExitCode := DWORD(-2);

  CloseHandle(pi.hThread);
  CloseHandle(pi.hProcess);
  CloseHandle(hRead);
end;

end.

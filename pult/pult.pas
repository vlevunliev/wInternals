program pult;
{ ---------------------------------------------------------
  Пулт - един текстов интерфейс за всички конзолни тулове на Windows.

  Обобщен dismtui: таблицата с операции вече не е в кода, а в
  menus\*.menu (формата е описан в uMenuFile.pas). Три колони:
  категория (файл) -> тул -> операция.

    fpc -Twin64 -O2 -Fu..\common pult.pas

  Стъпва върху uScreen/uInput/uViewer на Шило (непроменени) и
  върху uRun (обобщен, виж бележката в него).

  Ключове:
    pult /check   провери менютата и изпиши проблемите (без UI)
    pult /list    изсипи всички команди като TAB-разделен текст
  --------------------------------------------------------- }
{$mode objfpc}{$H+}
{$codepage UTF8}
{$APPTYPE CONSOLE}

uses
  Windows, SysUtils, uScreen, uInput, uViewer, uRun, uMenuFile;

function ShellExecuteW_(wnd: HWND; lpOperation, lpFile, lpParameters,
  lpDirectory: PWideChar; nShowCmd: Integer): PtrInt;
  stdcall; external 'shell32.dll' name 'ShellExecuteW';

const
  cTokenElevation = 20;
  MaxLog  = 50000;        { таван на лога за "живи" тулове (ping -t) }
  DropLog = 10000;
type
  TTokenElevation = record TokenIsElevated: DWORD; end;

  TRef = record
    c, t, o : Integer;
    Hay     : UnicodeString;     { всичко търсимо, с малки букви }
  end;

var
  Cats     : TCatArr;
  Problems : TStrArr;
  ExeDir, MenuDir : UnicodeString;
  Elevated : Boolean = False;

  Focus  : Integer = 0;          { 0 категории · 1 тулове · 2 операции }
  CurCat : Integer = 0;
  TopCat : Integer = 0;
  Status : UnicodeString = '';   { еднократно съобщение в долния ред }

  Index  : array of TRef;

  { състояние на текущото изпълнение (виждано от callback-ите) }
  gLog      : array of UnicodeString;
  gLogCount : Integer = 0;
  gLastLive : Boolean = False;
  gDropped  : Boolean = False;
  gProgress : Integer = -1;
  gTitle    : UnicodeString = '';
  gCmdShown : UnicodeString = '';
  gSpin     : Integer = 0;
  gLastDraw : QWord = 0;

  { параметри: помнени стойности за сесията + питаните в текущата операция }
  gMemKey, gMemVal : TStrArr;
  gAskKey, gAskVal : TStrArr;

{ ================= помощни ================= }

function U(i: Int64): UnicodeString;
begin
  Result := UnicodeString(IntToStr(i));
end;

function IsElevated: Boolean;
var
  hTok: THandle;
  el: TTokenElevation;
  sz: DWORD;
begin
  Result := False;
  if OpenProcessToken(GetCurrentProcess, TOKEN_QUERY, hTok) then
  begin
    sz := 0;
    if GetTokenInformation(hTok, TOKEN_INFORMATION_CLASS(cTokenElevation),
                           @el, SizeOf(el), sz) then
      Result := el.TokenIsElevated <> 0;
    CloseHandle(hTok);
  end;
end;

function ModuleDir: UnicodeString;
var
  buf: array[0..32767] of WideChar;
  n: DWORD;
begin
  n := GetModuleFileNameW(0, @buf[0], Length(buf));
  SetString(Result, PWideChar(@buf[0]), n);
  Result := ExtractFilePath(Result);
end;

function ModulePath: UnicodeString;
var
  buf: array[0..32767] of WideChar;
  n: DWORD;
begin
  n := GetModuleFileNameW(0, @buf[0], Length(buf));
  SetString(Result, PWideChar(@buf[0]), n);
end;

function ExpandEnv(const S: UnicodeString): UnicodeString;
var
  n: DWORD;
begin
  Result := S;
  if Pos('%', S) = 0 then Exit;
  n := ExpandEnvironmentStringsW(PWideChar(S), nil, 0);
  if n = 0 then Exit;
  SetLength(Result, n);
  n := ExpandEnvironmentStringsW(PWideChar(S), PWideChar(Result), n);
  if n = 0 then begin Result := S; Exit; end;
  SetLength(Result, n - 1);
end;

function FileThere(const P: UnicodeString): Boolean;
var a: DWORD;
begin
  a := GetFileAttributesW(PWideChar(P));
  Result := (a <> $FFFFFFFF) and ((a and FILE_ATTRIBUTE_DIRECTORY) = 0);
end;

function DirThere(const P: UnicodeString): Boolean;
var a: DWORD;
begin
  a := GetFileAttributesW(PWideChar(P));
  Result := (a <> $FFFFFFFF) and ((a and FILE_ATTRIBUTE_DIRECTORY) <> 0);
end;

{ | < > & извън кавички => трябва шел }
function HasShellMeta(const S: UnicodeString): Boolean;
var
  i: Integer;
  inQ: Boolean;
begin
  Result := True;
  inQ := False;
  for i := 1 to Length(S) do
    if S[i] = '"' then inQ := not inQ
    else if (not inQ) and ((S[i] = '|') or (S[i] = '<') or (S[i] = '>') or (S[i] = '&')) then
      Exit;
  Result := False;
end;

{ командата така, както я получава CreateProcessW }
function PrepareCmd(const Raw: UnicodeString): UnicodeString;
begin
  if HasShellMeta(Raw) then
    Result := 'cmd.exe /d /s /c "' + Raw + '"'      { cmd сам разгъва %VAR% }
  else
    Result := ExpandEnv(Raw);
end;

function Wrap(const S: UnicodeString; W: Integer): TStrArr;
var
  rest, part: UnicodeString;
  cut: Integer;
begin
  Result := nil;
  if W < 8 then W := 8;
  rest := Trim(S);
  while rest <> '' do
  begin
    if Length(rest) <= W then
    begin part := rest; rest := ''; end
    else
    begin
      cut := W;
      while (cut > W div 2) and (rest[cut] <> ' ') do Dec(cut);
      if rest[cut] <> ' ' then cut := W;
      part := TrimRight(Copy(rest, 1, cut));
      rest := TrimLeft(Copy(rest, cut + 1, MaxInt));
    end;
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := part;
  end;
end;

function Fit(const S: UnicodeString; W: Integer): UnicodeString;
begin
  Result := S;
  if W < 1 then begin Result := ''; Exit; end;
  if Length(Result) > W then Result := Copy(Result, 1, W - 1) + WideChar($2026);
  while Length(Result) < W do Result := Result + ' ';
end;

{ плосък изход за /check и /list: към конзола - UTF-16, към файл - UTF-8 }
procedure OutLn(const S: UnicodeString);
var
  h: THandle;
  m, w: DWORD;
  t: UnicodeString;
  r: RawByteString;
begin
  h := GetStdHandle(STD_OUTPUT_HANDLE);
  if GetConsoleMode(h, @m) then
  begin
    t := S + #13#10;
    WriteConsoleW(h, PWideChar(t), Length(t), w, nil);
  end
  else
  begin
    r := UTF8Encode(S + #13#10);
    WriteFile(h, r[1], Length(r), w, nil);
  end;
end;

{ ================= диалози ================= }

function Confirm(const Title, Text: UnicodeString;
                 const Extra: UnicodeString = ''): Boolean;
var
  bw, bx, by, bh, i, nText: Integer;
  lines, more: TStrArr;
  E: TKeyEvent;
  a, ay: Word;
begin
  Result := False;
  repeat
    bw := ScrW - 8;
    if bw > 76 then bw := 76;
    if bw < 30 then bw := 30;
    lines := Wrap(Text, bw - 6);
    nText := Length(lines);
    if Extra <> '' then
    begin
      more := Wrap(Extra, bw - 6);
      SetLength(lines, nText + 1 + Length(more));
      lines[nText] := '';
      for i := 0 to High(more) do lines[nText + 1 + i] := more[i];
    end;
    bh := Length(lines) + 4;
    bx := (ScrW - bw) div 2;
    by := (ScrH - bh) div 2;
    if by < 0 then by := 0;
    a  := Attr(clWhite, clRed);
    ay := Attr(clYellow, clRed);
    FillRect(bx, by, bx + bw, by + bh, ' ', a);
    Box(bx, by, bx + bw, by + bh, a, True);
    PutStr(bx + 2, by, ' ' + Title + ' ', ay);
    for i := 0 to High(lines) do
      if i < nText then PutStr(bx + 3, by + 1 + i, lines[i], a)
      else PutStr(bx + 3, by + 1 + i, lines[i], ay);
    PutStr(bx + 3, by + bh - 1, 'Enter = Да     Esc = Не', ay);
    Flush;
    ReadKey(E);
    case E.Kind of
      kkSpecial:
        case E.Code of
          kEnter: begin Result := True;  Exit; end;
          kEsc:   begin Result := False; Exit; end;
        end;
      kkChar:
        case E.Ch of
          'y','Y','д','Д': begin Result := True;  Exit; end;
          'n','N','н','Н': begin Result := False; Exit; end;
        end;
      kkResize: ScrSync;
    end;
  until False;
end;

function InputBox(const Title, Prompt: UnicodeString;
                  var Value: UnicodeString): Boolean;
var
  bw, bx, by, ix, iw: Integer;
  E: TKeyEvent;
  a, ia: Word;
  s: UnicodeString;
begin
  Result := False;
  repeat
    bw := ScrW - 8;
    if bw > 72 then bw := 72;
    if bw < 30 then bw := 30;
    bx := (ScrW - bw) div 2;
    by := ScrH div 2 - 3;
    ix := bx + 2;
    iw := bw - 4;
    a  := Attr(clWhite, clBlue);
    ia := Attr(clYellow, clBlack);
    FillRect(bx, by, bx + bw, by + 5, ' ', a);
    Box(bx, by, bx + bw, by + 5, a, True);
    PutStr(bx + 2, by, ' ' + Copy(Title, 1, bw - 6) + ' ', Attr(clYellow, clBlue));
    PutStr(bx + 2, by + 1, Copy(Prompt, 1, iw), a);
    s := Value;
    if Length(s) > iw - 1 then s := Copy(s, Length(s) - iw + 2, iw);
    PutStr(ix, by + 2, Fit(s, iw), ia);
    PutStr(bx + 2, by + 4, Copy('Enter приеми · Del изчисти · Esc отказ', 1, iw),
           Attr(clLtCyan, clBlue));
    ShowCursor(True);
    GotoXY(ix + Length(s), by + 2);
    Flush;

    ReadKey(E);
    case E.Kind of
      kkChar:
        if E.Ctrl and (E.Ch = 'u') then Value := ''
        else Value := Value + E.Ch;
      kkSpecial:
        case E.Code of
          kBack:  if Length(Value) > 0 then SetLength(Value, Length(Value) - 1);
          kDel:   Value := '';
          kEnter: begin Result := True;  Break; end;
          kEsc:   begin Result := False; Break; end;
        end;
      kkResize: ScrSync;
    end;
  until False;
  ShowCursor(False);
end;

procedure Msg(const Title: UnicodeString; const Lines: array of UnicodeString);
begin
  ShowText(Title, Lines);
end;

{ ================= параметри: процент + къдрави скоби ================= }

function AskParam(const OpTitle, Spec: UnicodeString;
                  out Val: UnicodeString): Boolean;
var
  prompt, def: UnicodeString;
  i, k: Integer;
begin
  k := Pos('=', Spec);
  if k > 0 then
  begin
    prompt := Trim(Copy(Spec, 1, k - 1));
    def := Copy(Spec, k + 1, MaxInt);
  end
  else
  begin
    prompt := Trim(Spec);
    def := '';
  end;

  { същата подкана в рамките на една операция се пита веднъж }
  for i := 0 to High(gAskKey) do
    if gAskKey[i] = prompt then begin Val := gAskVal[i]; Exit(True); end;

  Val := def;
  for i := 0 to High(gMemKey) do
    if gMemKey[i] = prompt then begin Val := gMemVal[i]; Break; end;

  Result := InputBox(OpTitle, prompt + ':', Val);
  if not Result then Exit;

  SetLength(gAskKey, Length(gAskKey) + 1);
  SetLength(gAskVal, Length(gAskVal) + 1);
  gAskKey[High(gAskKey)] := prompt;
  gAskVal[High(gAskVal)] := Val;

  for i := 0 to High(gMemKey) do
    if gMemKey[i] = prompt then begin gMemVal[i] := Val; Exit; end;
  SetLength(gMemKey, Length(gMemKey) + 1);
  SetLength(gMemVal, Length(gMemVal) + 1);
  gMemKey[High(gMemKey)] := prompt;
  gMemVal[High(gMemVal)] := Val;
end;

// %{...} -> стойност от потребителя; %% -> %; всичко друго остава (%windir%)
function Substitute(const OpTitle, Cmd: UnicodeString;
                    out Res: UnicodeString): Boolean;
var
  i, j: Integer;
  spec, val: UnicodeString;
begin
  Result := False;
  Res := '';
  i := 1;
  while i <= Length(Cmd) do
  begin
    if (Cmd[i] = '%') and (i < Length(Cmd)) then
    begin
      if Cmd[i + 1] = '%' then
      begin Res := Res + '%'; Inc(i, 2); Continue; end;
      if Cmd[i + 1] = '{' then
      begin
        j := i + 2;
        spec := '';
        while (j <= Length(Cmd)) and (Cmd[j] <> '}') do
        begin spec := spec + Cmd[j]; Inc(j); end;
        if not AskParam(OpTitle, spec, val) then Exit;
        Res := Res + val;
        i := j + 1;
        Continue;
      end;
    end;
    Res := Res + Cmd[i];
    Inc(i);
  end;
  Result := True;
end;

{ ================= run-view (от dismtui) ================= }

procedure DrawBar(x, y, w, pct: Integer);
var
  i, fillw: Integer;
  aEmpty, aFull, aBrk: Word;
begin
  aBrk   := Attr(clWhite,   clBlack);
  aEmpty := Attr(clDkGray,  clBlack);
  aFull  := Attr(clLtGreen, clBlack);
  PutCh(x, y, '[', aBrk);
  PutCh(x + w + 1, y, ']', aBrk);
  if pct < 0 then
  begin
    for i := 0 to w - 1 do PutCh(x + 1 + i, y, WideChar($2591), aEmpty);
    PutCh(x + 1 + (gSpin mod w), y, WideChar($2588), aFull);
  end
  else
  begin
    fillw := (pct * w) div 100;
    for i := 0 to w - 1 do
      if i < fillw then PutCh(x + 1 + i, y, WideChar($2588), aFull)
      else PutCh(x + 1 + i, y, WideChar($2591), aEmpty);
  end;
end;

procedure DrawRunView(Force: Boolean);
var
  now: QWord;
  bx1, by1, bx2, by2, innerW, innerH, row, idx, start, barW: Integer;
  s: UnicodeString;
begin
  now := GetTickCount64;
  if (not Force) and (now - gLastDraw < 33) then Exit;   { ~30 fps таван }
  gLastDraw := now;
  Inc(gSpin);

  ScrClear(Attr(clLtGray, clBlack));

  FillRect(0, 0, ScrW - 1, 0, ' ', Attr(clBlack, clCyan));
  PutStr(1, 0, Copy(' Пулт · ' + gTitle, 1, ScrW - 2), Attr(clBlack, clCyan));
  PutStr(2, 1, Copy('> ' + gCmdShown, 1, ScrW - 4), Attr(clDkGray, clBlack));

  PutStr(2, 2, 'Прогрес:', Attr(clWhite, clBlack));
  barW := ScrW - 11 - 8;
  if barW < 10 then barW := 10;
  DrawBar(11, 2, barW, gProgress);
  if gProgress >= 0 then
    PutStr(ScrW - 6, 2, UnicodeString(Format('%3d%%', [gProgress])), Attr(clYellow, clBlack))
  else
    PutStr(ScrW - 6, 2, '…', Attr(clYellow, clBlack));

  bx1 := 1; by1 := 4; bx2 := ScrW - 2; by2 := ScrH - 2;
  Box(bx1, by1, bx2, by2, Attr(clLtGray, clBlack), False);
  PutStr(bx1 + 2, by1, ' Изход · редове: ' + U(gLogCount) + ' ', Attr(clWhite, clBlack));
  innerW := bx2 - bx1 - 1;
  innerH := by2 - by1 - 1;
  if innerH < 1 then innerH := 1;
  start := gLogCount - innerH;
  if start < 0 then start := 0;
  for row := 0 to innerH - 1 do
  begin
    idx := start + row;
    if idx >= gLogCount then Break;
    s := gLog[idx];
    if Length(s) > innerW then s := Copy(s, 1, innerW);
    PutStr(bx1 + 1, by1 + 1 + row, s, Attr(clLtGray, clBlack));
  end;

  FillRect(0, ScrH - 1, ScrW - 1, ScrH - 1, ' ', Attr(clBlack, clCyan));
  PutStr(1, ScrH - 1, ' Esc = прекъсни · работи…', Attr(clBlack, clCyan));

  Flush;
end;

{ табове -> интервали, ESC последователности и control байтове вън }
function Sanitize(const S: UnicodeString): UnicodeString;
var
  i: Integer;
  c: WideChar;
begin
  Result := '';
  i := 1;
  while i <= Length(S) do
  begin
    c := S[i];
    if c = #27 then
    begin
      Inc(i);
      if (i <= Length(S)) and (S[i] = '[') then
      begin
        Inc(i);
        while (i <= Length(S)) and not (((S[i] >= 'A') and (S[i] <= 'Z')) or
              ((S[i] >= 'a') and (S[i] <= 'z'))) do Inc(i);
      end;
      Inc(i);
      Continue;
    end;
    if c = #9 then
      repeat Result := Result + ' ' until (Length(Result) mod 8) = 0
    else if c >= #32 then
      Result := Result + c;
    Inc(i);
  end;
end;

procedure LogAdd(const S: UnicodeString; Live: Boolean);
var
  i: Integer;
begin
  if Live and gLastLive and (gLogCount > 0) then
    gLog[gLogCount - 1] := S                      { CR: презапиши живия ред }
  else
  begin
    if gLogCount >= MaxLog then
    begin
      for i := 0 to gLogCount - DropLog - 1 do gLog[i] := gLog[i + DropLog];
      Dec(gLogCount, DropLog);
      gDropped := True;
    end;
    if gLogCount > High(gLog) then SetLength(gLog, (gLogCount + 1) * 2);
    gLog[gLogCount] := S;
    Inc(gLogCount);
  end;
  gLastLive := Live;
end;

procedure CBLine(const S: UnicodeString);
begin
  LogAdd(Sanitize(S), RunLineIsLive);
  DrawRunView(False);
end;

procedure CBProgress(Pct: Integer);
begin
  gProgress := Pct;
  DrawRunView(False);
end;

function PollEsc: Boolean;
var
  hIn: THandle;
  n, got: DWORD;
  rec: TInputRecord;
begin
  Result := False;
  hIn := GetStdHandle(STD_INPUT_HANDLE);
  n := 0;
  GetNumberOfConsoleInputEvents(hIn, n);
  while n > 0 do
  begin
    if not ReadConsoleInputW(hIn, rec, 1, got) then Break;
    Dec(n);
    if rec.EventType = WINDOW_BUFFER_SIZE_EVENT then
    begin ScrSync; DrawRunView(True); end
    else if (rec.EventType = KEY_EVENT) and rec.Event.KeyEvent.bKeyDown
            and (rec.Event.KeyEvent.wVirtualKeyCode = VK_ESCAPE) then
      Result := True;
  end;
end;

function CBPoll: Boolean;
begin
  Result := False;
  if PollEsc then
  begin
    Result := Confirm('Прекъсване',
      'Да спра ли процеса? Ако тулът пише по диска или по системата, ' +
      'прекъсването може да го остави наполовина.');
    DrawRunView(True);
  end
  else
    DrawRunView(False);        { върти индикатора и когато тулът мълчи }
end;

{ ================= изпълнение ================= }

{ Пуска командите една след друга в общ лог. Shown[i] е това, което се
  показва на човека, Lines[i] - това, което получава CreateProcessW. }
procedure RunCaptured(const Title: UnicodeString; const Shown, Lines: TStrArr);
var
  code: DWORD;
  ok: Boolean;
  view: array of UnicodeString;
  i, k: Integer;
  many: Boolean;
begin
  gTitle := Title;
  gLogCount := 0;
  gLastLive := False;
  gDropped := False;
  SetLength(gLog, 256);
  gLastDraw := 0;
  many := Length(Lines) > 1;

  for k := 0 to High(Lines) do
  begin
    gCmdShown := Shown[k];
    gProgress := -1;
    if many then LogAdd('>>> ' + Shown[k], False);
    DrawRunView(True);

    ok := RunStreaming(Lines[k], @CBLine, @CBProgress, @CBPoll, code);

    if ok and (gProgress >= 0) then gProgress := 100;
    DrawRunView(True);

    if not many then LogAdd('', False);
    if not ok then
    begin
      case RunLastError of
        740: LogAdd('!!! Тулът иска администраторски права. F9 пуска Пулта с права.', False);
        2, 3: LogAdd('!!! Не намирам програмата. Има ли я на тази машина и в PATH?', False);
      else
        LogAdd('!!! Не успях да стартирам процеса · грешка ' + U(RunLastError), False);
      end;
      LogAdd('    ' + Lines[k], False);
    end
    else if code = DWORD(-2) then
    begin
      LogAdd('=== ПРЕКЪСНАТО от потребителя ===', False);
      Break;
    end
    else if code > $FFFF then
      LogAdd('=== Готово · код за изход: ' + U(LongInt(code)) + ' (0x' +
             UnicodeString(IntToHex(code, 8)) + ') ===', False)
    else
      LogAdd('=== Готово · код за изход: ' + U(code) + ' ===', False);
    if many then LogAdd('', False);
  end;
  if gDropped then
    LogAdd('(изходът беше твърде дълъг: най-старите редове са изпуснати)', False);

  SetLength(view, gLogCount);
  for i := 0 to gLogCount - 1 do view[i] := gLog[i];
  ShowText(Title, view);
end;

procedure ConWrite(const S: UnicodeString);
var
  w: DWORD;
begin
  WriteConsoleW(GetStdHandle(STD_OUTPUT_HANDLE), PWideChar(S), Length(S), w, nil);
end;

procedure ClearRealConsole;
var
  h: THandle;
  csbi: TConsoleScreenBufferInfo;
  origin: TCoord;
  cells, w: DWORD;
begin
  h := GetStdHandle(STD_OUTPUT_HANDLE);
  if not GetConsoleScreenBufferInfo(h, csbi) then Exit;
  origin.X := 0;
  origin.Y := 0;
  cells := DWORD(csbi.dwSize.X) * DWORD(csbi.dwSize.Y);
  FillConsoleOutputCharacterW(h, ' ', cells, origin, w);
  FillConsoleOutputAttribute(h, 7, cells, origin, w);
  SetConsoleCursorPosition(h, origin);
  SetConsoleTextAttribute(h, 7);
end;

{ интерактивен тул: получава истинската конзола, ние чакаме }
procedure RunOnConsole(const Shown, Lines: TStrArr);
var
  si: TStartupInfoW;
  pi: TProcessInformation;
  buf: PWideChar;
  code, err: DWORD;
  E: TKeyEvent;
  ok: Boolean;
  k: Integer;
begin
  ScrSuspend;
  ClearRealConsole;
  for k := 0 to High(Lines) do
  begin
    ConWrite('> ' + Shown[k] + #13#10#13#10);
    FillChar(si, SizeOf(si), 0);
    si.cb := SizeOf(si);
    FillChar(pi, SizeOf(pi), 0);
    buf := GetMem((Length(Lines[k]) + 1) * SizeOf(WideChar));
    Move(PWideChar(Lines[k])^, buf^, (Length(Lines[k]) + 1) * SizeOf(WideChar));
    code := 0;
    ok := CreateProcessW(nil, buf, nil, nil, True, 0, nil, nil, si, pi);
    err := GetLastError;
    FreeMem(buf);
    if ok then
    begin
      WaitForSingleObject(pi.hProcess, INFINITE);
      GetExitCodeProcess(pi.hProcess, code);
      CloseHandle(pi.hThread);
      CloseHandle(pi.hProcess);
      ConWrite(#13#10'--- код за изход: ' + U(LongInt(code)) + ' ---'#13#10);
    end
    else if err = 740 then
      ConWrite('Тулът иска администраторски права (F9 в Пулта).'#13#10)
    else if (err = 2) or (err = 3) then
      ConWrite('Не намирам програмата.'#13#10)
    else
      ConWrite('Не успях да го пусна · грешка ' + U(err) + #13#10);
  end;
  ConWrite('Натисни клавиш, за да се върнеш в Пулта.');

  FlushConsoleInputBuffer(GetStdHandle(STD_INPUT_HANDLE));
  repeat
    ReadKey(E);
  until E.Kind in [kkChar, kkSpecial];
  ScrResume;
end;

{ GUI: ShellExecute, за да минат и .cpl/.msc/ms-settings: и UAC подканата }
procedure RunGui(const Raw: UnicodeString);
var
  s, fileName, params: UnicodeString;
  i: Integer;
  r: PtrInt;
  pParams: PWideChar;
begin
  s := Trim(ExpandEnv(Raw));
  if s = '' then Exit;
  if s[1] = '"' then
  begin
    i := 2;
    while (i <= Length(s)) and (s[i] <> '"') do Inc(i);
    fileName := Copy(s, 2, i - 2);
    params := Trim(Copy(s, i + 1, MaxInt));
  end
  else
  begin
    i := 1;
    while (i <= Length(s)) and (s[i] <> ' ') do Inc(i);
    fileName := Copy(s, 1, i - 1);
    params := Trim(Copy(s, i + 1, MaxInt));
  end;
  if params = '' then pParams := nil else pParams := PWideChar(params);
  r := ShellExecuteW_(0, nil, PWideChar(fileName), pParams, nil, SW_SHOWNORMAL);
  if r <= 32 then
    Msg('Грешка', ['Не успях да отворя:', '', '  ' + s, '',
                   'ShellExecute върна ' + U(r) + '.'])
  else
    Status := 'Пуснато: ' + s;
end;

procedure RunOp(const Tool: TTool; const Op: TOp);
var
  cmds, lines: TStrArr;
  i: Integer;
  title, shown: UnicodeString;
begin
  if Length(Op.Cmds) = 0 then Exit;
  SetLength(gAskKey, 0);
  SetLength(gAskVal, 0);
  SetLength(cmds, Length(Op.Cmds));
  for i := 0 to High(Op.Cmds) do
    if not Substitute(Op.Title, Op.Cmds[i], cmds[i]) then Exit;

  shown := cmds[0];
  if Length(cmds) > 1 then shown := shown + '  (и още ' + U(Length(cmds) - 1) + ')';

  if Op.Danger then
    if not Confirm('ВНИМАНИЕ', Op.Warn, shown) then Exit;

  if Tool.Exe <> '' then title := Tool.Exe + ' · ' + Op.Title
  else title := Op.Title;

  if Op.Mode = omGui then
  begin
    for i := 0 to High(cmds) do RunGui(cmds[i]);
    Exit;
  end;

  { няколко реда = няколко процеса един след друг, без временен .cmd }
  SetLength(lines, Length(cmds));
  for i := 0 to High(cmds) do lines[i] := PrepareCmd(cmds[i]);

  if Op.Mode = omConsole then RunOnConsole(cmds, lines)
  else RunCaptured(title, cmds, lines);
end;

{ F2: тулът с ръчно написани аргументи }
procedure RunManual(const Tool: TTool);
var
  s: UnicodeString;
  op: TOp;
begin
  s := Tool.Exe;
  if s <> '' then s := s + ' ';
  if not InputBox('Ръчна команда', '@ пред командата = GUI · ~ = на конзолата', s) then Exit;
  s := Trim(s);
  if s = '' then Exit;
  op.Title := 'ръчна команда';
  op.Danger := False;
  op.Warn := '';
  op.IsHelp := False;
  op.Mode := omCapture;
  if s[1] = '@' then begin op.Mode := omGui; s := Trim(Copy(s, 2, MaxInt)); end
  else if s[1] = '~' then begin op.Mode := omConsole; s := Trim(Copy(s, 2, MaxInt)); end;
  if s = '' then Exit;
  SetLength(op.Cmds, 1);
  op.Cmds[0] := s;
  // подкани в ръчна команда не се тълкуват: каквото си написал, това тръгва
  SetLength(gAskKey, 0);
  SetLength(gAskVal, 0);
  if op.Mode = omGui then RunGui(s)
  else if op.Mode = omConsole then RunOnConsole([s], [PrepareCmd(s)])
  else RunCaptured(Tool.Exe + ' · ръчна команда', [s], [PrepareCmd(s)]);
end;

{ ================= зареждане ================= }

procedure BuildIndex;
var
  c, t, o, k, n: Integer;
  h: UnicodeString;
begin
  n := 0;
  SetLength(Index, 256);
  for c := 0 to High(Cats) do
    for t := 0 to High(Cats[c].Tools) do
      for o := 0 to High(Cats[c].Tools[t].Ops) do
      begin
        if Cats[c].Tools[t].Ops[o].IsHelp then Continue;
        h := Cats[c].Title + ' ' + Cats[c].Tools[t].Exe + ' ' +
             Cats[c].Tools[t].Desc + ' ' + Cats[c].Tools[t].Ops[o].Title;
        for k := 0 to High(Cats[c].Tools[t].Ops[o].Cmds) do
          h := h + ' ' + Cats[c].Tools[t].Ops[o].Cmds[k];
        if n > High(Index) then SetLength(Index, n * 2);
        Index[n].c := c;
        Index[n].t := t;
        Index[n].o := o;
        Index[n].Hay := WideLowerCase(h);
        Inc(n);
      end;
  SetLength(Index, n);
end;

procedure LoadAll;
begin
  SetLength(Problems, 0);
  LoadMenuDir(MenuDir, Cats, Problems);
  BuildIndex;
  if CurCat > High(Cats) then CurCat := High(Cats);
  if CurCat < 0 then CurCat := 0;
end;

procedure CountAll(out nTools, nOps: Integer);
var
  c, t, o: Integer;
begin
  nTools := 0;
  nOps := 0;
  for c := 0 to High(Cats) do
  begin
    Inc(nTools, Length(Cats[c].Tools));
    for t := 0 to High(Cats[c].Tools) do
      for o := 0 to High(Cats[c].Tools[t].Ops) do
        if not Cats[c].Tools[t].Ops[o].IsHelp then Inc(nOps);
  end;
end;

{ ================= главен екран ================= }

function HaveCat: Boolean;
begin
  Result := (CurCat >= 0) and (CurCat <= High(Cats));
end;

function HaveTool: Boolean;
begin
  Result := HaveCat and (Cats[CurCat].Sel >= 0) and
            (Cats[CurCat].Sel <= High(Cats[CurCat].Tools));
end;

function HaveOp: Boolean;
begin
  Result := HaveTool and
    (Cats[CurCat].Tools[Cats[CurCat].Sel].Sel >= 0) and
    (Cats[CurCat].Tools[Cats[CurCat].Sel].Sel <=
       High(Cats[CurCat].Tools[Cats[CurCat].Sel].Ops));
end;

procedure Clamp(var Sel, Top: Integer; Count, H: Integer);
begin
  if Sel >= Count then Sel := Count - 1;
  if Sel < 0 then Sel := 0;
  if Sel < Top then Top := Sel;
  if Sel >= Top + H then Top := Sel - H + 1;
  if Top > Count - H then Top := Count - H;
  if Top < 0 then Top := 0;
end;

procedure Frame(xa, ya, xb, yb: Integer; const Title: UnicodeString; Active: Boolean);
var
  a, at: Word;
begin
  if Active then begin a := Attr(clWhite, clBlack); at := Attr(clBlack, clCyan); end
  else begin a := Attr(clDkGray, clBlack); at := Attr(clLtGray, clBlack); end;
  Box(xa, ya, xb, yb, a, Active);
  PutStr(xa + 2, ya, Copy(' ' + Title + ' ', 1, xb - xa - 3), at);
end;

function RowAttr(Selected, Active: Boolean): Word;
begin
  if Selected and Active then Result := Attr(clBlack, clCyan)
  else if Selected then Result := Attr(clWhite, clDkGray)
  else Result := Attr(clLtGray, clBlack);
end;

procedure DrawMain;
var
  w1, w2, x2, x3, yb, h, row, i, nT, nO, iw: Integer;
  a: Word;
  s, mark: UnicodeString;
  wr: TStrArr;
  tool: ^TTool;
  op: ^TOp;
begin
  ScrClear(Attr(clLtGray, clBlack));

  if ScrW >= 100 then begin w1 := 29; w2 := 28; end
  else begin w1 := 22; w2 := 24; end;
  x2 := w1;
  x3 := w1 + w2;
  yb := ScrH - 6;
  if yb < 3 then yb := 3;
  h := yb - 2;                      { вътрешни редове в колоните }
  if h < 1 then h := 1;

  { заглавен ред }
  CountAll(nT, nO);
  FillRect(0, 0, ScrW - 1, 0, ' ', Attr(clBlack, clCyan));
  PutStr(1, 0, ' Пулт · ' + U(nT) + ' тула · ' + U(nO) + ' операции',
         Attr(clBlack, clCyan));
  if Elevated then s := ' администратор '
  else s := ' без права · F9 ';
  if Elevated then a := Attr(clBlack, clCyan) else a := Attr(clWhite, clRed);
  PutStr(ScrW - Length(s) - 1, 0, s, a);

  { колона 1: категории }
  Frame(0, 1, x2 - 1, yb, 'Категории', Focus = 0);
  Clamp(CurCat, TopCat, Length(Cats), h);
  iw := x2 - 2;
  for row := 0 to h - 1 do
  begin
    i := TopCat + row;
    if i > High(Cats) then Break;
    PutStr(1, 2 + row, Fit(' ' + Cats[i].Title, iw), RowAttr(i = CurCat, Focus = 0));
  end;

  { колона 2: тулове }
  Frame(x2, 1, x3 - 1, yb, 'Тулове', Focus = 1);
  tool := nil;
  if HaveCat then
  begin
    Clamp(Cats[CurCat].Sel, Cats[CurCat].Top, Length(Cats[CurCat].Tools), h);
    iw := x3 - x2 - 2;
    for row := 0 to h - 1 do
    begin
      i := Cats[CurCat].Top + row;
      if i > High(Cats[CurCat].Tools) then Break;
      s := Cats[CurCat].Tools[i].Exe;
      if s = '' then s := '(общи)';
      PutStr(x2 + 1, 2 + row, Fit(' ' + s, iw),
             RowAttr(i = Cats[CurCat].Sel, Focus = 1));
    end;
    if HaveTool then tool := @Cats[CurCat].Tools[Cats[CurCat].Sel];
  end;

  { колона 3: операции }
  Frame(x3, 1, ScrW - 1, yb, 'Операции', Focus = 2);
  op := nil;
  if tool <> nil then
  begin
    Clamp(tool^.Sel, tool^.Top, Length(tool^.Ops), h);
    iw := ScrW - x3 - 2;
    for row := 0 to h - 1 do
    begin
      i := tool^.Top + row;
      if i > High(tool^.Ops) then Break;
      if tool^.Ops[i].IsHelp then mark := ' ? '
      else if tool^.Ops[i].Danger then mark := ' ! '
      else if tool^.Ops[i].Mode = omGui then mark := ' @ '
      else if tool^.Ops[i].Mode = omConsole then mark := ' ~ '
      else mark := '   ';
      a := RowAttr(i = tool^.Sel, Focus = 2);
      PutStr(x3 + 1, 2 + row, Fit(mark + tool^.Ops[i].Title, iw), a);
      if tool^.Ops[i].Danger and (i <> tool^.Sel) then
        PutStr(x3 + 1, 2 + row, ' ! ', Attr(clLtRed, clBlack));
    end;
    if HaveOp then op := @tool^.Ops[tool^.Sel];
  end;

  { информация: описание на тула + командата }
  if tool <> nil then
  begin
    s := tool^.Desc;
    if s = '' then s := tool^.Exe;
    PutStr(1, yb + 1, Copy(s, 1, ScrW - 2), Attr(clYellow, clBlack));
  end;
  if op <> nil then
  begin
    s := '';
    for i := 0 to High(op^.Cmds) do
    begin
      if i > 0 then s := s + '  ;  ';
      s := s + op^.Cmds[i];
    end;
    wr := Wrap(s, ScrW - 4);
    for i := 0 to High(wr) do
    begin
      if i > 2 then Break;
      PutStr(2, yb + 2 + i, wr[i], Attr(clLtGreen, clBlack));
    end;
    if op^.Danger then
      PutStr(2, ScrH - 2, Copy('! ' + op^.Warn, 1, ScrW - 4), Attr(clLtRed, clBlack));
  end;

  { подсказка / еднократно съобщение }
  FillRect(0, ScrH - 1, ScrW - 1, ScrH - 1, ' ', Attr(clBlack, clCyan));
  if Status <> '' then
    PutStr(1, ScrH - 1, Copy(' ' + Status, 1, ScrW - 2), Attr(clBlack, clCyan))
  else
    PutStr(1, ScrH - 1, Copy(' ←→ колона · Enter пусни · F1 помощ · F2 ръчно · ' +
      'F4 редактор · F5 презареди · F7 търси · F9 права · Esc', 1, ScrW - 2),
      Attr(clBlack, clCyan));
  Status := '';
  Flush;
end;

procedure MoveSel(Delta: Integer; Absolute: Boolean);
var
  p: ^Integer;
begin
  p := nil;
  case Focus of
    0: p := @CurCat;
    1: if HaveCat then p := @Cats[CurCat].Sel;
    2: if HaveTool then p := @Cats[CurCat].Tools[Cats[CurCat].Sel].Sel;
  end;
  if p = nil then Exit;
  if Absolute then p^ := Delta else p^ := p^ + Delta;
  if p^ < 0 then p^ := 0;
  { горната граница я слага Clamp при рисуването }
end;

{ буква -> следващият ред в активната колона, който започва с нея }
procedure SpeedJump(Ch: WideChar);
var
  n, cur, k, i: Integer;
  name, want: UnicodeString;
begin
  want := WideLowerCase(UnicodeString(Ch));
  case Focus of
    0: begin n := Length(Cats); cur := CurCat; end;
    1: begin
         if not HaveCat then Exit;
         n := Length(Cats[CurCat].Tools);
         cur := Cats[CurCat].Sel;
       end;
  else
    begin
      if not HaveTool then Exit;
      n := Length(Cats[CurCat].Tools[Cats[CurCat].Sel].Ops);
      cur := Cats[CurCat].Tools[Cats[CurCat].Sel].Sel;
    end;
  end;
  for k := 1 to n do
  begin
    i := (cur + k) mod n;
    case Focus of
      0: name := Cats[i].Title;
      1: name := Cats[CurCat].Tools[i].Exe;
    else
      name := Cats[CurCat].Tools[Cats[CurCat].Sel].Ops[i].Title;
    end;
    if WideLowerCase(Copy(name, 1, 1)) = want then
    begin
      MoveSel(i, True);
      Exit;
    end;
  end;
end;

{ ================= търсене (F7) ================= }

function Matches(const Hay, Query: UnicodeString): Boolean;
var
  q, term: UnicodeString;
  k: Integer;
begin
  Result := False;
  q := Trim(Query);
  while q <> '' do
  begin
    k := Pos(' ', q);
    if k = 0 then begin term := q; q := ''; end
    else begin term := Copy(q, 1, k - 1); q := Trim(Copy(q, k + 1, MaxInt)); end;
    if Pos(term, Hay) = 0 then Exit;
  end;
  Result := True;
end;

function SearchScreen(out Hit: Integer): Boolean;
var
  query, s: UnicodeString;
  found: array of Integer;
  n, sel, top, h, row, i, k: Integer;
  E: TKeyEvent;
  r: ^TRef;
  wr: TStrArr;
begin
  Result := False;
  Hit := -1;
  query := '';
  sel := 0;
  top := 0;
  repeat
    n := 0;
    SetLength(found, Length(Index));
    s := WideLowerCase(query);
    for i := 0 to High(Index) do
      if Matches(Index[i].Hay, s) then begin found[n] := i; Inc(n); end;

    h := ScrH - 9;
    if h < 1 then h := 1;
    Clamp(sel, top, n, h);

    ScrClear(Attr(clLtGray, clBlack));
    FillRect(0, 0, ScrW - 1, 0, ' ', Attr(clBlack, clCyan));
    PutStr(1, 0, ' Пулт · търсене · ' + U(n) + ' от ' + U(Length(Index)),
           Attr(clBlack, clCyan));
    PutStr(2, 2, 'Търси:', Attr(clWhite, clBlack));
    PutStr(9, 2, Fit(query, ScrW - 12), Attr(clYellow, clBlue));
    Frame(0, 3, ScrW - 1, 4 + h, 'Намерени', True);
    for row := 0 to h - 1 do
    begin
      i := top + row;
      if i >= n then Break;
      r := @Index[found[i]];
      s := ' ' + Fit(Cats[r^.c].Tools[r^.t].Exe, 22) + ' ' +
           Cats[r^.c].Tools[r^.t].Ops[r^.o].Title;
      PutStr(1, 4 + row, Fit(s, ScrW - 2), RowAttr(i = sel, True));
    end;
    if (n > 0) and (sel < n) then
    begin
      r := @Index[found[sel]];
      PutStr(1, 5 + h, Copy(Cats[r^.c].Title + ' › ' + Cats[r^.c].Tools[r^.t].Desc,
             1, ScrW - 2), Attr(clYellow, clBlack));
      s := '';
      for k := 0 to High(Cats[r^.c].Tools[r^.t].Ops[r^.o].Cmds) do
      begin
        if k > 0 then s := s + '  ;  ';
        s := s + Cats[r^.c].Tools[r^.t].Ops[r^.o].Cmds[k];
      end;
      wr := Wrap(s, ScrW - 4);
      for k := 0 to High(wr) do
      begin
        if k > 1 then Break;
        PutStr(2, 6 + h + k, wr[k], Attr(clLtGreen, clBlack));
      end;
    end;
    FillRect(0, ScrH - 1, ScrW - 1, ScrH - 1, ' ', Attr(clBlack, clCyan));
    PutStr(1, ScrH - 1, Copy(' пиши думи (и на кирилица, и от командата) · ↑↓ · ' +
           'Enter отиди там · Esc', 1, ScrW - 2), Attr(clBlack, clCyan));
    ShowCursor(True);
    GotoXY(9 + Length(query), 2);
    Flush;

    ReadKey(E);
    case E.Kind of
      kkChar:
        begin query := query + E.Ch; sel := 0; top := 0; end;
      kkSpecial:
        case E.Code of
          kBack: begin
                   if query <> '' then SetLength(query, Length(query) - 1);
                   sel := 0; top := 0;
                 end;
          kDel:  begin query := ''; sel := 0; top := 0; end;
          kUp:   Dec(sel);
          kDown: Inc(sel);
          kPgUp: Dec(sel, h);
          kPgDn: Inc(sel, h);
          kHome: sel := 0;
          kEnd:  sel := n - 1;
          kEnter:
            if (n > 0) and (sel >= 0) and (sel < n) then
            begin
              Hit := found[sel];
              Result := True;
              Break;
            end;
          kEsc: Break;
        end;
      kkResize: ScrSync;
    end;
  until False;
  ShowCursor(False);
end;

{ ================= служебни действия ================= }

procedure EditCurrentMenu;
var
  editor, target: UnicodeString;
  r: PtrInt;
begin
  if HaveCat then target := MenuDir + Cats[CurCat].FileName
  else target := MenuDir;
  editor := ExeDir + 'trpad.exe';
  if not FileThere(editor) then editor := ExeDir + '..\trpad\trpad.exe';
  if not FileThere(editor) then editor := 'notepad.exe';
  r := ShellExecuteW_(0, nil, PWideChar(editor), PWideChar('"' + target + '"'),
                      nil, SW_SHOWNORMAL);
  if r <= 32 then
    Msg('Грешка', ['Не успях да пусна редактора:', '  ' + editor])
  else
    Status := 'Отворих ' + target + ' · F5 презарежда менютата';
end;

procedure Elevate;
var
  r: PtrInt;
  me: UnicodeString;
begin
  if Elevated then begin Status := 'Вече си администратор.'; Exit; end;
  me := ModulePath;
  r := ShellExecuteW_(0, 'runas', PWideChar(me), nil, PWideChar(ExeDir), SW_SHOWNORMAL);
  if r > 32 then
  begin
    ScrDone;
    Halt(0);
  end;
  Status := 'Не получих права (отказана UAC подкана?).';
end;

procedure ShowProblems;
var
  lines: TStrArr;
  i: Integer;
begin
  SetLength(lines, Length(Problems) + 2);
  lines[0] := 'Менютата се заредиха, но с проблеми:';
  lines[1] := '';
  for i := 0 to High(Problems) do lines[i + 2] := '  ' + Problems[i];
  ShowText('Проблеми в менютата', lines);
end;

function CtrlHandler(dwCtrlType: DWORD): BOOL; stdcall;
begin
  { Ctrl+C е за детето (ping, ssh), не за нас }
  Result := (dwCtrlType = CTRL_C_EVENT) or (dwCtrlType = CTRL_BREAK_EVENT);
end;

{ ================= /check и /list ================= }

function ModeName(m: TOpMode): UnicodeString;
begin
  case m of
    omGui:     Result := 'gui';
    omConsole: Result := 'console';
  else
    Result := 'capture';
  end;
end;

procedure DoList;
var
  c, t, o, k: Integer;
  d: UnicodeString;
begin
  for c := 0 to High(Cats) do
    for t := 0 to High(Cats[c].Tools) do
      for o := 0 to High(Cats[c].Tools[t].Ops) do
        for k := 0 to High(Cats[c].Tools[t].Ops[o].Cmds) do
        begin
          if Cats[c].Tools[t].Ops[o].Danger then d := '!' else d := '-';
          OutLn(Cats[c].FileName + #9 + Cats[c].Tools[t].Exe + #9 +
                ModeName(Cats[c].Tools[t].Ops[o].Mode) + #9 + d + #9 +
                Cats[c].Tools[t].Ops[o].Title + #9 +
                Cats[c].Tools[t].Ops[o].Cmds[k]);
        end;
end;

function DoCheck: Integer;
var
  c, nT, nO, i: Integer;
begin
  OutLn('Папка с менюта: ' + MenuDir);
  for c := 0 to High(Cats) do
    OutLn('  ' + Cats[c].FileName + '  ' + Cats[c].Title + '  · ' +
          U(Length(Cats[c].Tools)) + ' тула');
  CountAll(nT, nO);
  OutLn('Общо: ' + U(Length(Cats)) + ' файла · ' + U(nT) + ' тула · ' +
        U(nO) + ' операции');
  for i := 0 to High(Problems) do OutLn('ПРОБЛЕМ: ' + Problems[i]);
  if Length(Problems) = 0 then OutLn('Няма проблеми.');
  if (Length(Problems) = 0) and (Length(Cats) > 0) then Result := 0
  else Result := 1;
end;

{ ================= main ================= }
var
  E: TKeyEvent;
  hit: Integer;
  quit: Boolean;
  arg: UnicodeString;
begin
  ExeDir := ModuleDir;
  MenuDir := ExeDir + 'menus\';
  if not DirThere(MenuDir) then MenuDir := ExeDir;
  LoadAll;

  arg := WideLowerCase(UnicodeString(ParamStr(1)));
  if arg = '/check' then Halt(DoCheck);
  if arg = '/list' then begin DoList; Halt(0); end;

  if not ScrInit then
  begin
    Writeln('Не мога да инициализирам конзолата.');
    Halt(1);
  end;
  ShowCursor(False);
  SetConsoleCtrlHandler(@CtrlHandler, True);
  SetConsoleTitleW('Пулт');
  Elevated := IsElevated;

  if Length(Cats) = 0 then
    Msg('Няма менюта', ['Не намерих нито един .menu файл в:', '', '  ' + MenuDir, '',
        'Сложи папката menus до pult.exe и натисни F5.'])
  else if Length(Problems) > 0 then
    ShowProblems;

  quit := False;
  repeat
    DrawMain;
    ReadKey(E);
    case E.Kind of
      kkResize: ScrSync;

      kkSpecial:
        case E.Code of
          kUp:    MoveSel(-1, False);
          kDown:  MoveSel(1, False);
          kPgUp:  MoveSel(-(ScrH - 8), False);
          kPgDn:  MoveSel(ScrH - 8, False);
          kHome:  MoveSel(0, True);
          kEnd:   MoveSel(MaxInt div 2, True);
          kLeft:  if Focus > 0 then Dec(Focus);
          kRight: if (Focus < 2) and HaveCat then Inc(Focus);
          kTab:
            if E.Shift then begin if Focus > 0 then Dec(Focus); end
            else if HaveCat then Focus := (Focus + 1) mod 3;
          kEnter:
            if Focus < 2 then begin if HaveCat then Inc(Focus); end
            else if HaveOp then
              RunOp(Cats[CurCat].Tools[Cats[CurCat].Sel],
                    Cats[CurCat].Tools[Cats[CurCat].Sel].Ops[
                      Cats[CurCat].Tools[Cats[CurCat].Sel].Sel]);
          kEsc:
            if Focus > 0 then Dec(Focus) else quit := True;
          kF1:
            if HaveTool then
            begin
              { помощта минава през RunOp, за да важи и предупреждението на файла }
              if (Length(Cats[CurCat].Tools[Cats[CurCat].Sel].Ops) > 0) and
                 Cats[CurCat].Tools[Cats[CurCat].Sel].Ops[0].IsHelp then
                RunOp(Cats[CurCat].Tools[Cats[CurCat].Sel],
                      Cats[CurCat].Tools[Cats[CurCat].Sel].Ops[0])
              else
                Status := 'За тази група няма помощ.';
            end;
          kF2:  if HaveTool then RunManual(Cats[CurCat].Tools[Cats[CurCat].Sel]);
          kF4:  EditCurrentMenu;
          kF5:
            begin
              LoadAll;
              if Length(Problems) > 0 then ShowProblems
              else Status := 'Менютата са презаредени.';
            end;
          kF7:
            if SearchScreen(hit) then
            begin
              CurCat := Index[hit].c;
              Cats[CurCat].Sel := Index[hit].t;
              Cats[CurCat].Tools[Index[hit].t].Sel := Index[hit].o;
              Focus := 2;
            end;
          kF9:  Elevate;
          kF10: quit := True;
        end;

      kkChar:
        if E.Ch = '/' then
        begin
          if SearchScreen(hit) then
          begin
            CurCat := Index[hit].c;
            Cats[CurCat].Sel := Index[hit].t;
            Cats[CurCat].Tools[Index[hit].t].Sel := Index[hit].o;
            Focus := 2;
          end;
        end
        else if not (E.Ctrl or E.Alt) then
          SpeedJump(E.Ch);
    end;
  until quit;

  ScrDone;
end.

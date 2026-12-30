program dismtui;
{ ---------------------------------------------------------
  dismtui - текстов интерфейс за DISM (и SFC), стъпил върху
  интерфейса на shilo: uScreen (framebuffer), uInput (клавиши),
  uViewer (скролиращ overlay). Изпълнението е стрийм-нато през
  uRun -> жив прогрес-бар и лог, UI-ят диша по време на работа.

    fpc -Twin64 -O2 -Fu..\common dismtui.pas        (или -Twin32)

  Изисква администраторски права (DISM/SFC).
  --------------------------------------------------------- }
{$mode objfpc}{$H+}
{$codepage UTF8}
{$APPTYPE CONSOLE}

uses
  Windows, SysUtils, uScreen, uInput, uViewer, uRun;

{ ---- TokenElevation не е гарантирано в стария Windows unit: локално ---- }
const
  cTokenElevation = 20;
type
  TTokenElevation = record TokenIsElevated: DWORD; end;

type
  TOp = record
    Title       : UnicodeString;
    Cmd         : UnicodeString;
    Destructive : Boolean;
    ConfirmMsg  : UnicodeString;
  end;

const
  Ops: array[0..7] of TOp = (
    (Title: 'Анализ на component store';
     Cmd: 'dism.exe /Online /Cleanup-Image /AnalyzeComponentStore';
     Destructive: False; ConfirmMsg: ''),
    (Title: 'StartComponentCleanup';
     Cmd: 'dism.exe /Online /Cleanup-Image /StartComponentCleanup';
     Destructive: False; ConfirmMsg: ''),
    (Title: 'Cleanup + ResetBase (без връщане!)';
     Cmd: 'dism.exe /Online /Cleanup-Image /StartComponentCleanup /ResetBase';
     Destructive: True;
     ConfirmMsg: 'ResetBase трие ВСИЧКИ стари версии. После НЕ можеш да деинсталираш updates. Продължавам?'),
    (Title: 'CheckHealth (бърза)';
     Cmd: 'dism.exe /Online /Cleanup-Image /CheckHealth';
     Destructive: False; ConfirmMsg: ''),
    (Title: 'ScanHealth (бавна)';
     Cmd: 'dism.exe /Online /Cleanup-Image /ScanHealth';
     Destructive: False; ConfirmMsg: ''),
    (Title: 'RestoreHealth (бавна, поправя)';
     Cmd: 'dism.exe /Online /Cleanup-Image /RestoreHealth';
     Destructive: False; ConfirmMsg: ''),
    (Title: 'Features (маркирай · enable/disable) →';
     Cmd: '';
     Destructive: False; ConfirmMsg: ''),
    (Title: 'SFC /scannow (проверка на системни файлове)';
     Cmd: 'sfc.exe /scannow';
     Destructive: False; ConfirmMsg: '')
  );

var
  { състояние на текущото изпълнение (виждано от callback-ите) }
  gLog      : array of UnicodeString;
  gLogCount : Integer = 0;
  gProgress : Integer = -1;          { -1 = неопределен (marquee) }
  gTitle    : UnicodeString = '';
  gSpin     : Integer = 0;
  gLastDraw : QWord = 0;

  { features екран }
  gCollect  : array of UnicodeString;   { суров изход от Get-Features }
  gCollectN : Integer = 0;

type
  TStrArr = array of UnicodeString;

  TFeat = record
    Name   : UnicodeString;
    State  : UnicodeString;
    Marked : Boolean;
  end;

var
  gFeat  : array of TFeat;
  gFeatN : Integer = 0;

const
  IDX_FEATURES = 6;

{ ================= помощни ================= }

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

{ ================= диалози ================= }

function Confirm(const Title, Text: UnicodeString): Boolean;
var
  bw, bx, by: Integer;
  E: TKeyEvent;
  a: Word;
begin
  Result := False;
  bw := Length(Text) + 6;
  if bw < 34 then bw := 34;
  if bw > ScrW - 4 then bw := ScrW - 4;
  repeat
    bx := (ScrW - bw) div 2;
    by := ScrH div 2 - 2;
    a := Attr(clWhite, clRed);
    FillRect(bx, by, bx + bw, by + 4, ' ', a);
    Box(bx, by, bx + bw, by + 4, a, True);
    PutStr(bx + 2, by, ' ' + Title + ' ', Attr(clYellow, clRed));
    PutStr(bx + 3, by + 1, Copy(Text, 1, bw - 5), a);
    PutStr(bx + 3, by + 3, 'Enter = Да     Esc = Не', Attr(clYellow, clRed));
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

{ ================= run-view рисуване ================= }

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

  { заглавен ред }
  FillRect(0, 0, ScrW - 1, 0, ' ', Attr(clBlack, clCyan));
  s := ' DISM TUI · ' + gTitle;
  PutStr(1, 0, Copy(s, 1, ScrW - 2), Attr(clBlack, clCyan));

  { прогрес }
  PutStr(2, 2, 'Прогрес:', Attr(clWhite, clBlack));
  barW := ScrW - 11 - 8;
  if barW < 10 then barW := 10;
  DrawBar(11, 2, barW, gProgress);
  if gProgress >= 0 then
    PutStr(ScrW - 6, 2, UnicodeString(Format('%3d%%', [gProgress])), Attr(clYellow, clBlack))
  else
    PutStr(ScrW - 6, 2, '…', Attr(clYellow, clBlack));

  { лог рамка + опашка }
  bx1 := 1; by1 := 4; bx2 := ScrW - 2; by2 := ScrH - 2;
  Box(bx1, by1, bx2, by2, Attr(clLtGray, clBlack), False);
  PutStr(bx1 + 2, by1, ' Изход ', Attr(clWhite, clBlack));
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

  { подсказка }
  FillRect(0, ScrH - 1, ScrW - 1, ScrH - 1, ' ', Attr(clBlack, clCyan));
  PutStr(1, ScrH - 1, ' Esc = прекъсни (рисковано) · моля изчакайте…', Attr(clBlack, clCyan));

  Flush;
end;

{ ================= callback-и за uRun ================= }

procedure CBLine(const S: UnicodeString);
begin
  if gLogCount > High(gLog) then SetLength(gLog, (gLogCount + 1) * 2);
  gLog[gLogCount] := S;
  Inc(gLogCount);
  DrawRunView(False);
end;

procedure CBProgress(Pct: Integer);
begin
  gProgress := Pct;
  DrawRunView(False);
end;

{ non-blocking: източва наличните input събития, търси Esc/resize }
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
    Result := Confirm('Прекъсване',
      'Спиране сега може да остави store в непоследователно състояние. Наистина?');
  DrawRunView(True);   { върни run-view след евентуалния диалог }
end;

{ ================= пускане на операция ================= }

procedure RunOp(const Op: TOp);
var
  code: DWORD;
  ok: Boolean;
  view: array of UnicodeString;
  i: Integer;
begin
  if Op.Destructive then
    if not Confirm('ВНИМАНИЕ', Op.ConfirmMsg) then Exit;

  gTitle := Op.Title;
  gLogCount := 0;
  SetLength(gLog, 256);
  gProgress := -1;
  gLastDraw := 0;
  DrawRunView(True);

  ok := RunStreaming(Op.Cmd, @CBLine, @CBProgress, @CBPoll, code);

  if ok and (gProgress >= 0) then gProgress := 100;
  DrawRunView(True);

  { обобщителен ред в лога }
  CBLine('');
  if not ok then
    CBLine('!!! Не успях да стартирам процеса (dism/sfc в PATH?).')
  else if code = DWORD(-2) then
    CBLine('=== ПРЕКЪСНАТО от потребителя ===')
  else
    CBLine('=== Готово · код за изход: ' +
           UnicodeString(IntToStr(Integer(code))) + ' ===');

  { пълен изход за скролиране (твоят uViewer) }
  SetLength(view, gLogCount);
  for i := 0 to gLogCount - 1 do view[i] := gLog[i];
  ShowText('Изход · ' + Op.Title, view);
end;

{ ================= features екран ================= }

{ callback само за събиране на редове (Get-Features) }
procedure CBCollect(const S: UnicodeString);
begin
  if gCollectN > High(gCollect) then SetLength(gCollect, (gCollectN + 1) * 2);
  gCollect[gCollectN] := S;
  Inc(gCollectN);
end;

{ пуска Get-Features (форсиран английски за стабилен парсинг) и разбива на записи }
procedure LoadFeatures;
var
  code: DWORD;
  i, p: Integer;
  ln, key, val, nm: UnicodeString;
  haveName: Boolean;
begin
  { малка кутия „чета…", защото е кратко, но не мигновено }
  ScrClear(Attr(clLtGray, clBlack));
  Box(ScrW div 2 - 16, ScrH div 2 - 1, ScrW div 2 + 16, ScrH div 2 + 1,
      Attr(clWhite, clBlue), True);
  PutStr(ScrW div 2 - 12, ScrH div 2, 'Чета списъка с features…', Attr(clYellow, clBlue));
  Flush;

  gCollectN := 0;
  SetLength(gCollect, 512);
  RunStreaming('dism.exe /English /Online /Get-Features', @CBCollect, nil, nil, code);

  gFeatN := 0;
  SetLength(gFeat, 256);
  nm := '';
  haveName := False;
  for i := 0 to gCollectN - 1 do
  begin
    ln := Trim(gCollect[i]);
    p := Pos(':', ln);
    if p = 0 then Continue;
    key := Trim(Copy(ln, 1, p - 1));
    val := Trim(Copy(ln, p + 1, Length(ln)));
    if key = 'Feature Name' then
    begin nm := val; haveName := True; end
    else if (key = 'State') and haveName then
    begin
      if gFeatN > High(gFeat) then SetLength(gFeat, (gFeatN + 1) * 2);
      gFeat[gFeatN].Name := nm;
      gFeat[gFeatN].State := val;
      gFeat[gFeatN].Marked := False;
      Inc(gFeatN);
      haveName := False;
    end;
  end;
end;

function FeatMarkedCount: Integer;
var i: Integer;
begin
  Result := 0;
  for i := 0 to gFeatN - 1 do if gFeat[i].Marked then Inc(Result);
end;

{ целите за действие: маркираните, или текущия ако няма маркирани }
function FeatTargets(cur: Integer): TStrArr;
var i, n: Integer;
begin
  Result := nil;
  if FeatMarkedCount = 0 then
  begin
    if (cur >= 0) and (cur < gFeatN) then
    begin SetLength(Result, 1); Result[0] := gFeat[cur].Name; end;
    Exit;
  end;
  SetLength(Result, FeatMarkedCount);
  n := 0;
  for i := 0 to gFeatN - 1 do
    if gFeat[i].Marked then begin Result[n] := gFeat[i].Name; Inc(n); end;
end;

{ пуска enable/disable последователно за всяко име, с жив прогрес на всяко }
procedure RunFeatureAction(enable, remove: Boolean; const names: TStrArr);
var
  i, k: Integer;
  code: DWORD;
  verb, extra, cmd: UnicodeString;
  view: array of UnicodeString;
begin
  if Length(names) = 0 then Exit;
  if enable then begin verb := 'Enable-Feature'; extra := ''; end
  else
  begin
    verb := 'Disable-Feature';
    if remove then extra := ' /Remove' else extra := '';
  end;

  gTitle := verb;
  gLogCount := 0;
  SetLength(gLog, 256);
  gLastDraw := 0;

  for i := 0 to High(names) do
  begin
    gProgress := -1;
    CBLine('>>> ' + verb + ': ' + names[i]);
    cmd := 'dism.exe /English /Online /' + verb +
           ' /FeatureName:' + names[i] + extra + ' /NoRestart';
    if not RunStreaming(cmd, @CBLine, @CBProgress, @CBPoll, code) then
      CBLine('!!! не стартира')
    else if code = DWORD(-2) then
    begin CBLine('=== ПРЕКЪСНАТО ==='); Break; end
    else
      CBLine('--- код за изход: ' + UnicodeString(IntToStr(Integer(code))));
    CBLine('');
    DrawRunView(True);
  end;
  gProgress := 100;
  DrawRunView(True);

  SetLength(view, gLogCount);
  for k := 0 to gLogCount - 1 do view[k] := gLog[k];
  ShowText('Резултат · ' + verb, view);
end;

procedure DrawFeatures(cur, top, innerH: Integer);
var
  x1, y1, x2, y2, innerW, row, idx, y, maxn: Integer;
  f: TFeat;
  rowA, markA, stA: Word;
  markCh: WideChar;
  st, nm, s: UnicodeString;
begin
  x1 := 1; y1 := 1; x2 := ScrW - 2; y2 := ScrH - 2;
  ScrClear(Attr(clLtGray, clBlack));
  Box(x1, y1, x2, y2, Attr(clWhite, clCyan), True);
  s := ' Features · ' + UnicodeString(IntToStr(gFeatN)) + ' общо · ' +
       UnicodeString(IntToStr(FeatMarkedCount)) + ' марк. ';
  PutStr(x1 + 2, y1, s, Attr(clYellow, clCyan));
  innerW := x2 - x1 - 1;

  for row := 0 to innerH - 1 do
  begin
    idx := top + row;
    if idx >= gFeatN then Break;
    f := gFeat[idx];
    y := y1 + 1 + row;

    if idx = cur then rowA := Attr(clBlack, clCyan)
    else rowA := Attr(clLtGray, clBlack);
    FillRect(x1 + 1, y, x2 - 1, y, ' ', rowA);

    if f.Marked then markCh := WideChar($2022) else markCh := ' ';   { • }
    if idx = cur then markA := rowA else markA := Attr(clYellow, clBlack);
    PutStr(x1 + 1, y, ' [', rowA);
    PutCh(x1 + 3, y, markCh, markA);
    PutStr(x1 + 4, y, '] ', rowA);

    st := f.State;
    if Length(st) > 18 then st := Copy(st, 1, 18);
    while Length(st) < 20 do st := st + ' ';
    if idx = cur then stA := rowA
    else if Pos('Enable', f.State) = 1 then stA := Attr(clLtGreen, clBlack)
    else if Pos('Disable', f.State) = 1 then stA := Attr(clDkGray, clBlack)
    else stA := Attr(clYellow, clBlack);
    PutStr(x1 + 6, y, st, stA);

    nm := f.Name;
    maxn := innerW - 27;
    if maxn < 4 then maxn := 4;
    if Length(nm) > maxn then nm := Copy(nm, 1, maxn - 1) + WideChar($2026);
    PutStr(x1 + 27, y, nm, rowA);
  end;

  { подсказка }
  FillRect(0, ScrH - 1, ScrW - 1, ScrH - 1, ' ', Attr(clBlack, clCyan));
  PutStr(1, ScrH - 1,
    ' Space márk · +/− вс./нищо · E вкл · D изкл · R изкл+трий · F5 презареди · Esc',
    Attr(clBlack, clCyan));
  Flush;
end;

procedure FeaturesScreen;
var
  cur, top, innerH, i: Integer;
  E: TKeyEvent;
  names: TStrArr;
begin
  LoadFeatures;
  cur := 0;
  top := 0;
  repeat
    innerH := (ScrH - 2) - 1 - 1;      { рамка горе/долу вътре в кутията }
    if innerH < 1 then innerH := 1;
    { клампинг на курсора и скрола }
    if cur < 0 then cur := 0;
    if cur >= gFeatN then cur := gFeatN - 1;
    if cur < 0 then cur := 0;
    if cur < top then top := cur;
    if cur >= top + innerH then top := cur - innerH + 1;
    if top < 0 then top := 0;

    DrawFeatures(cur, top, innerH);
    ReadKey(E);

    case E.Kind of
      kkSpecial:
        case E.Code of
          kUp:    Dec(cur);
          kDown:  Inc(cur);
          kPgUp:  Dec(cur, innerH);
          kPgDn:  Inc(cur, innerH);
          kHome:  cur := 0;
          kEnd:   cur := gFeatN - 1;
          kIns:
            begin
              if (cur >= 0) and (cur < gFeatN) then
                gFeat[cur].Marked := not gFeat[cur].Marked;
              Inc(cur);
            end;
          kF5:    begin LoadFeatures; cur := 0; top := 0; end;
          kEsc:   Exit;
        end;

      kkChar:
        case E.Ch of
          ' ':
            begin
              if (cur >= 0) and (cur < gFeatN) then
                gFeat[cur].Marked := not gFeat[cur].Marked;
              Inc(cur);
            end;
          '+':
            for i := 0 to gFeatN - 1 do gFeat[i].Marked := True;
          '-':
            for i := 0 to gFeatN - 1 do gFeat[i].Marked := False;
          'e', 'E', 'у', 'У':
            begin
              names := FeatTargets(cur);
              if (Length(names) > 0) and
                 Confirm('Enable', 'Включвам ' +
                   UnicodeString(IntToStr(Length(names))) + ' feature(s)?') then
              begin
                RunFeatureAction(True, False, names);
                LoadFeatures;
              end;
            end;
          'd', 'D', 'в', 'В':
            begin
              names := FeatTargets(cur);
              if (Length(names) > 0) and
                 Confirm('Disable', 'Изключвам ' +
                   UnicodeString(IntToStr(Length(names))) + ' feature(s)?') then
              begin
                RunFeatureAction(False, False, names);
                LoadFeatures;
              end;
            end;
          'r', 'R', 'к', 'К':
            begin
              names := FeatTargets(cur);
              if (Length(names) > 0) and
                 Confirm('Disable + Remove',
                   'Изключвам И трия payload на ' +
                   UnicodeString(IntToStr(Length(names))) +
                   ' feature(s)? (връщане само от Windows Update)') then
              begin
                RunFeatureAction(False, True, names);
                LoadFeatures;
              end;
            end;
          'q', 'Q':
            Exit;
        end;

      kkResize: ScrSync;
    end;
  until False;
end;

{ ================= меню ================= }

function RunMenu: Integer;
{ връща индекс на избраната операция, или -1 за изход }
var
  mw, mh, mx, my, sel, row, i: Integer;
  E: TKeyEvent;
  a, ah, hi: Word;
  s: UnicodeString;
begin
  Result := -1;
  mw := 52;
  mh := Length(Ops) + 4;
  sel := 0;
  repeat
    a  := Attr(clBlack, clCyan);
    ah := Attr(clBlack, clLtGray);
    hi := Attr(clYellow, clCyan);
    mx := (ScrW - mw) div 2;
    my := (ScrH - mh) div 2;

    ScrClear(Attr(clLtGray, clBlack));
    FillRect(mx, my, mx + mw, my + mh, ' ', a);
    Box(mx, my, mx + mw, my + mh, Attr(clWhite, clCyan), True);
    PutStr(mx + 2, my, ' DISM TUI ', hi);

    for row := 0 to High(Ops) do
    begin
      s := ' ' + UnicodeString(IntToStr(row + 1)) + '  ' + Ops[row].Title;
      while Length(s) < mw - 1 do s := s + ' ';
      if Length(s) > mw - 1 then s := Copy(s, 1, mw - 1);
      if row = sel then PutStr(mx + 1, my + 1 + row, s, ah)
                   else PutStr(mx + 1, my + 1 + row, s, a);
    end;

    s := ' ↑↓ избор · Enter пусни · Esc/0 изход ';
    PutStr(mx + 2, my + mh, s, Attr(clWhite, clCyan));
    Flush;

    ReadKey(E);
    case E.Kind of
      kkSpecial:
        case E.Code of
          kUp:    if sel > 0 then Dec(sel) else sel := High(Ops);
          kDown:  if sel < High(Ops) then Inc(sel) else sel := 0;
          kHome:  sel := 0;
          kEnd:   sel := High(Ops);
          kEnter: begin Result := sel; Exit; end;
          kEsc:   begin Result := -1; Exit; end;
        end;
      kkChar:
        begin
          if (E.Ch = '0') or (E.Ch = 'q') or (E.Ch = 'Q') then
          begin Result := -1; Exit; end;
          i := Ord(E.Ch) - Ord('1');
          if (i >= 0) and (i <= High(Ops)) then
          begin Result := i; Exit; end;
        end;
      kkResize: ScrSync;
    end;
  until False;
end;

{ ================= main ================= }
var
  choice: Integer;
begin
  if not ScrInit then
  begin
    Writeln('Не мога да инициализирам конзолата.');
    Halt(1);
  end;
  ShowCursor(False);

  if not IsElevated then
  begin
    SetLength(gLog, 4);
    gLog[0] := 'Не си пуснат като администратор.';
    gLog[1] := '';
    gLog[2] := 'DISM и SFC ще откажат с грешка за права.';
    gLog[3] := 'Затвори и пусни конзолата „като администратор".';
    ShowText('Внимание', Copy(gLog, 0, 4));
  end;

  repeat
    choice := RunMenu;
    if choice = IDX_FEATURES then FeaturesScreen
    else if choice >= 0 then RunOp(Ops[choice]);
  until choice < 0;

  ScrDone;
end.

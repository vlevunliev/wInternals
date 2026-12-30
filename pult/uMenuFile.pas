unit uMenuFile;
{ ---------------------------------------------------------
  uMenuFile - четец на .menu файловете на Пулта.

  Без нито един Win32 call: само SysUtils и файлов вход/изход, за да
  може парсерът да се тества и извън Windows.

  Формат (UTF-8, редовете с команди започват с TAB или интервал):

    # коментар
    :Заглавие на категорията            (веднъж, най-горе)
    !предупреждение за целия файл       (по избор; всяка операция пита)

    [exe] описание на тула              (заглавка на тул)
    	? помощна команда               (по избор; иначе "<exe> /?"; "? -" = няма)

    Заглавие на операция                (в колона 0)
    	! текст за потвърждение          (по избор: операцията е опасна)
    	команда %(Подкана=стойност)      (една или няколко; в файла скобите са къдрави)

  Префикс пред командата:
    @  GUI - пуска се през ShellExecute, без изчакване и без захват
    ~  интерактивна - получава истинската конзола (diskpart, ssh, ...)
       без префикс - изходът се захваща и се показва в прозореца

  В скобите на заглавката може да има и подкоманда: [netsh wlan].
  Тогава помощта по подразбиране е "netsh wlan /?".
  --------------------------------------------------------- }
{$mode objfpc}{$H+}
{$codepage UTF8}

interface

uses
  SysUtils;

type
  TOpMode = (omCapture, omGui, omConsole);
  TStrArr = array of UnicodeString;

  TOp = record
    Title  : UnicodeString;
    Cmds   : TStrArr;
    Mode   : TOpMode;
    Danger : Boolean;
    Warn   : UnicodeString;
    IsHelp : Boolean;          { автоматично добавената "Помощ" }
  end;

  TTool = record
    Exe, Desc, HelpCmd : UnicodeString;
    Ops : array of TOp;
    Sel, Top : Integer;        { състояние на UI-я }
  end;

  TCat = record
    Title, FileName : UnicodeString;
    WarnAll : UnicodeString;       { '!' в колона 0: важи за целия файл }
    Tools : array of TTool;
    Sel, Top : Integer;
  end;

  TCatArr = array of TCat;

const
  HelpTitle = 'Помощ за тула';

{ Зарежда един файл. False само ако файлът не се отваря. }
function LoadMenuFile(const Path: UnicodeString; out Cat: TCat;
                      var Problems: TStrArr): Boolean;

{ Зарежда всички *.menu от папка, подредени по име. Връща броя. }
function LoadMenuDir(const Dir: UnicodeString; out Cats: TCatArr;
                     var Problems: TStrArr): Integer;

{ Първата дума на команда (без @ ~ и без кавички) - името на exe-то. }
function FirstToken(const Cmd: UnicodeString): UnicodeString;

implementation

procedure AddProblem(var P: TStrArr; const S: UnicodeString);
begin
  SetLength(P, Length(P) + 1);
  P[High(P)] := S;
end;

function ReadAllBytes(const Path: UnicodeString; out Data: RawByteString): Boolean;
var
  f: File;
  sz, got: Int64;
  oldMode: Byte;
begin
  Result := False;
  Data := '';
  oldMode := FileMode;
  FileMode := 0;                       { само четене }
  {$I-}
  Assign(f, Path);
  Reset(f, 1);
  {$I+}
  FileMode := oldMode;
  if IOResult <> 0 then Exit;
  sz := FileSize(f);
  SetLength(Data, sz);
  got := 0;
  {$I-}
  if sz > 0 then BlockRead(f, Data[1], sz, got);
  Close(f);
  {$I+}
  if IOResult <> 0 then ;
  SetLength(Data, got);
  Result := True;
end;

function FirstToken(const Cmd: UnicodeString): UnicodeString;
var
  s: UnicodeString;
  i: Integer;
begin
  s := Trim(Cmd);
  if (s <> '') and ((s[1] = '@') or (s[1] = '~')) then
    s := Trim(Copy(s, 2, MaxInt));
  { скоба от "(echo a& echo b) | tool" не е име на програма }
  while (s <> '') and (s[1] = '(') do s := Trim(Copy(s, 2, MaxInt));
  Result := '';
  if s = '' then Exit;
  if s[1] = '"' then
  begin
    i := 2;
    while (i <= Length(s)) and (s[i] <> '"') do Inc(i);
    Result := Copy(s, 2, i - 2);
  end
  else
  begin
    i := 1;
    while (i <= Length(s)) and (s[i] > ' ') do Inc(i);
    Result := Copy(s, 1, i - 1);
  end;
end;

function LoadMenuFile(const Path: UnicodeString; out Cat: TCat;
                      var Problems: TStrArr): Boolean;
var
  raw: RawByteString;
  text, line, t, rest, where: UnicodeString;
  lineNo, p, start, ti, oi, k: Integer;
  haveOp: Boolean;
  mode: TOpMode;
  help: TOp;

  procedure Complain(const Msg: UnicodeString);
  begin
    AddProblem(Problems, where + '(' + UnicodeString(IntToStr(lineNo)) + '): ' + Msg);
  end;

  procedure NewTool(const AExe, ADesc: UnicodeString);
  begin
    SetLength(Cat.Tools, Length(Cat.Tools) + 1);
    ti := High(Cat.Tools);
    Cat.Tools[ti].Exe := AExe;
    Cat.Tools[ti].Desc := ADesc;
    Cat.Tools[ti].HelpCmd := '';
    Cat.Tools[ti].Sel := 0;
    Cat.Tools[ti].Top := 0;
    SetLength(Cat.Tools[ti].Ops, 0);
    haveOp := False;
  end;

begin
  Cat.Title := '';
  Cat.WarnAll := '';
  Cat.FileName := UnicodeString(ExtractFileName(Path));
  Cat.Sel := 0;
  Cat.Top := 0;
  SetLength(Cat.Tools, 0);
  where := Cat.FileName;
  Result := ReadAllBytes(Path, raw);
  if not Result then Exit;

  { UTF-8 BOM (Notepad го слага) }
  if (Length(raw) >= 3) and (raw[1] = #$EF) and (raw[2] = #$BB) and (raw[3] = #$BF) then
    Delete(raw, 1, 3);
  text := UTF8Decode(raw);

  ti := -1;
  oi := -1;
  haveOp := False;
  lineNo := 0;
  start := 1;
  p := 1;
  while p <= Length(text) + 1 do
  begin
    if (p > Length(text)) or (text[p] = #10) then
    begin
      Inc(lineNo);
      line := Copy(text, start, p - start);
      start := p + 1;
      if (line <> '') and (line[Length(line)] = #13) then
        SetLength(line, Length(line) - 1);
      t := Trim(line);

      if (t = '') or (line[1] = '#') then
        { празен ред или коментар }
      else if line[1] = ':' then
        Cat.Title := Trim(Copy(line, 2, MaxInt))
      else if line[1] = '!' then
      begin
        if Cat.WarnAll <> '' then Cat.WarnAll := Cat.WarnAll + ' ';
        Cat.WarnAll := Cat.WarnAll + Trim(Copy(line, 2, MaxInt));
      end
      else if line[1] = '[' then
      begin
        k := Pos(']', line);
        if k = 0 then Complain('заглавка без затваряща скоба: ' + t)
        else
        begin
          if Trim(Copy(line, 2, k - 2)) = '' then Complain('празно име на тул');
          NewTool(Trim(Copy(line, 2, k - 2)), Trim(Copy(line, k + 1, MaxInt)));
        end;
      end
      else if (line[1] = ' ') or (line[1] = #9) then
      begin
        if t[1] = '?' then
        begin
          if (ti < 0) or haveOp then
            Complain('"?" е позволено само веднага след заглавка на тул')
          else
            Cat.Tools[ti].HelpCmd := Trim(Copy(t, 2, MaxInt));
        end
        else if (ti < 0) or not haveOp then
          Complain('команда без операция над нея: ' + t)
        else if t[1] = '!' then
        begin
          Cat.Tools[ti].Ops[oi].Danger := True;
          rest := Trim(Copy(t, 2, MaxInt));
          if Cat.Tools[ti].Ops[oi].Warn <> '' then
            Cat.Tools[ti].Ops[oi].Warn := Cat.Tools[ti].Ops[oi].Warn + ' ';
          Cat.Tools[ti].Ops[oi].Warn := Cat.Tools[ti].Ops[oi].Warn + rest;
        end
        else
        begin
          mode := omCapture;
          rest := t;
          if rest[1] = '@' then begin mode := omGui; rest := Trim(Copy(rest, 2, MaxInt)); end
          else if rest[1] = '~' then begin mode := omConsole; rest := Trim(Copy(rest, 2, MaxInt)); end;
          if rest = '' then Complain('празна команда')
          else
          begin
            if Length(Cat.Tools[ti].Ops[oi].Cmds) = 0 then
              Cat.Tools[ti].Ops[oi].Mode := mode
            else if Cat.Tools[ti].Ops[oi].Mode <> mode then
              Complain('смесени режими (@ ~) в една операция');
            SetLength(Cat.Tools[ti].Ops[oi].Cmds, Length(Cat.Tools[ti].Ops[oi].Cmds) + 1);
            Cat.Tools[ti].Ops[oi].Cmds[High(Cat.Tools[ti].Ops[oi].Cmds)] := rest;
          end;
        end;
      end
      else
      begin
        { заглавие на операция }
        if ti < 0 then NewTool('', '');
        SetLength(Cat.Tools[ti].Ops, Length(Cat.Tools[ti].Ops) + 1);
        oi := High(Cat.Tools[ti].Ops);
        Cat.Tools[ti].Ops[oi].Title := t;
        SetLength(Cat.Tools[ti].Ops[oi].Cmds, 0);
        Cat.Tools[ti].Ops[oi].Mode := omCapture;
        Cat.Tools[ti].Ops[oi].Danger := False;
        Cat.Tools[ti].Ops[oi].Warn := '';
        Cat.Tools[ti].Ops[oi].IsHelp := False;
        haveOp := True;
      end;
    end;
    Inc(p);
  end;

  if Cat.Title = '' then
  begin
    Cat.Title := Cat.FileName;
    k := Length(Cat.Title);
    while (k > 0) and (Cat.Title[k] <> '.') do Dec(k);
    if k > 1 then SetLength(Cat.Title, k - 1);
  end;

  { проверки + автоматичната "Помощ" като първа операция }
  lineNo := 0;
  for ti := 0 to High(Cat.Tools) do
  begin
    for oi := 0 to High(Cat.Tools[ti].Ops) do
      if Length(Cat.Tools[ti].Ops[oi].Cmds) = 0 then
        AddProblem(Problems, where + ': операция без команда: [' +
          Cat.Tools[ti].Exe + '] ' + Cat.Tools[ti].Ops[oi].Title);

    if Cat.Tools[ti].HelpCmd = '' then
    begin
      if Cat.Tools[ti].Exe <> '' then
        Cat.Tools[ti].HelpCmd := Cat.Tools[ti].Exe + ' /?'
      else
        Cat.Tools[ti].HelpCmd := '-';
    end;

    if Cat.Tools[ti].HelpCmd <> '-' then
    begin
      help.Title := HelpTitle;
      SetLength(help.Cmds, 1);
      help.Cmds[0] := Cat.Tools[ti].HelpCmd;
      help.Mode := omCapture;
      help.Danger := False;
      help.Warn := '';
      help.IsHelp := True;
      SetLength(Cat.Tools[ti].Ops, Length(Cat.Tools[ti].Ops) + 1);
      for k := High(Cat.Tools[ti].Ops) downto 1 do
        Cat.Tools[ti].Ops[k] := Cat.Tools[ti].Ops[k - 1];
      Cat.Tools[ti].Ops[0] := help;
      SetLength(help.Cmds, 0);
    end
    else if Length(Cat.Tools[ti].Ops) = 0 then
      AddProblem(Problems, where + ': тул без операции и без помощ: [' +
        Cat.Tools[ti].Exe + ']');
  end;
  if Cat.WarnAll <> '' then
    for ti := 0 to High(Cat.Tools) do
      for oi := 0 to High(Cat.Tools[ti].Ops) do
        if not Cat.Tools[ti].Ops[oi].Danger then
        begin
          Cat.Tools[ti].Ops[oi].Danger := True;
          Cat.Tools[ti].Ops[oi].Warn := Cat.WarnAll;
        end;
  if Length(Cat.Tools) = 0 then
    AddProblem(Problems, where + ': файлът няма нито един тул');
end;

function LoadMenuDir(const Dir: UnicodeString; out Cats: TCatArr;
                     var Problems: TStrArr): Integer;
var
  sr: TUnicodeSearchRec;
  names: TStrArr;
  i, j: Integer;
  tmp, base: UnicodeString;
begin
  SetLength(Cats, 0);
  SetLength(names, 0);
  base := Dir;
  if (base <> '') and (base[Length(base)] <> PathDelim) then base := base + PathDelim;

  if FindFirst(base + '*.menu', faAnyFile, sr) = 0 then
  begin
    repeat
      if (sr.Attr and faDirectory) = 0 then
      begin
        SetLength(names, Length(names) + 1);
        names[High(names)] := sr.Name;
      end;
    until FindNext(sr) <> 0;
    FindClose(sr);
  end;

  for i := 0 to High(names) - 1 do
    for j := i + 1 to High(names) do
      if WideCompareText(names[j], names[i]) < 0 then
      begin tmp := names[i]; names[i] := names[j]; names[j] := tmp; end;

  for i := 0 to High(names) do
  begin
    SetLength(Cats, Length(Cats) + 1);
    if not LoadMenuFile(base + names[i], Cats[High(Cats)], Problems) then
    begin
      AddProblem(Problems, names[i] + ': не мога да го отворя');
      SetLength(Cats, Length(Cats) - 1);
    end;
  end;
  Result := Length(Cats);
end;

end.

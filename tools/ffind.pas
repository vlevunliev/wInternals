program ffind;
{ Моментално търсене на файл по име през директно четене на $MFT.
  Everything-класа: реди порядъци по-бързо от dir /s или where, защото минава
  целия MFT в един последователен прочит вместо да обхожда дървото. Иска admin.
  Употреба: ffind <текст> [/d X]
    <текст> - подниз от името (case-insensitive)
    /d X    - буква на дял (по подразбиране C) }
{$mode objfpc}{$H+}
{$codepage UTF8}

uses
  Windows, SysUtils, Misc, ntmft;

var
  V: TMftVolume;
  st: TMftStatus;
  i: Integer;
  s, pattern, pat: UnicodeString;
  drive: WideChar = 'C';
  idx: LongWord;
  found: Integer = 0;
  t0: QWord;
begin
  ConInit;
  pattern := '';
  i := 1;
  while i <= ParamCount do
  begin
    s := UnicodeString(ParamStr(i));
    if SameText(string(s), '/d') and (i < ParamCount) then
    begin
      if not DriveArg(UnicodeString(ParamStr(i + 1)), drive) then
      begin
        ConLn('Невалиден дял: ' + UnicodeString(ParamStr(i + 1)));
        Halt(1);
      end;
      Inc(i);
    end
    else if pattern = '' then pattern := s;
    Inc(i);
  end;
  if pattern = '' then begin ConLn('Употреба: ffind <текст> [/d X]'); Halt(1); end;
  pat := Lo(pattern);

  t0 := GetTickCount64;
  V := TMftVolume.Create;
  st := V.Load(drive);
  if st <> msOk then
  begin
    ConLn(MftStatusText(st, V));
    Halt(Ord(st));
  end;

  for idx := 0 to V.Count - 1 do
    if V.InUse[idx] and (System.Pos(pat, Lo(V.Names[idx])) > 0) then
    begin
      ConLn(V.Path(idx));
      Inc(found);
    end;

  ConLn('');
  ConLn(UnicodeString(IntToStr(found)) + ' съвпадения за "' + pattern + '" за ' +
        UnicodeString(IntToStr(GetTickCount64 - t0)) + ' ms.');
  V.Free;
end.

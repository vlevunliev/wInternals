program fdu;
{ Disk usage по WizTree метода - чете директно $MFT на NTFS вместо да обхожда
  дървото. Един последователен прочит на MFT-а -> размерът на всеки файл наведнъж,
  без нито един CreateFile. Затова е порядъци по-бързо от du/tree/Explorer.
  Иска admin (volume handle).
  Употреба: fdu [C] [/n N]
    C    - буква на дял (по подразбиране C)
    /n N - брой редове в класациите (по подразбиране 30) }
{$mode objfpc}{$H+}
{$codepage UTF8}

uses
  Windows, SysUtils, misc, ntmft;

var
  V: TMftVolume;
  fTotal: array of Int64;                  // рекурсивен сбор за папки

{ ---- top-N колектор -------------------------------------------------------- }
type
  TTop = record idx: LongWord; val: Int64; end;
var
  topN: Integer = 30;

procedure TopInsert(var arr: array of TTop; cnt: Integer; idx: LongWord; val: Int64);
var j: Integer;
begin
  if val <= arr[cnt - 1].val then Exit;
  j := cnt - 1;
  while (j > 0) and (arr[j - 1].val < val) do
  begin
    arr[j] := arr[j - 1]; Dec(j);
  end;
  arr[j].idx := idx; arr[j].val := val;
end;

const
  ROOT = 5;

var
  i: Integer;
  s: UnicodeString;
  d: WideChar;
  drive: WideChar = 'C';
  st: TMftStatus;
  idx, fr: LongWord;
  depth: Integer;
  topDirs, topFiles: array of TTop;
  t0: QWord;
begin
  ConInit;
  i := 1;
  while i <= ParamCount do
  begin
    s := UnicodeString(ParamStr(i));
    if SameText(string(s), '/n') and (i < ParamCount) then
    begin
      topN := StrToIntDef(ParamStr(i + 1), 30);
      if topN < 1 then topN := 1;
      Inc(i);
    end
    else if DriveArg(s, d) then drive := d
    else
    begin
      ConLn('Употреба: fdu [C] [/n N]');
      Halt(1);
    end;
    Inc(i);
  end;

  t0 := GetTickCount64;
  V := TMftVolume.Create;
  st := V.Load(drive);
  if st <> msOk then
  begin
    ConLn(MftStatusText(st, V));
    Halt(Ord(st));
  end;

  ConLn('Дял ' + UnicodeString(drive) + ': | клъстер ' + UnicodeString(IntToStr(V.ClusterSize)) +
        ' B | MFT записи ~' + UnicodeString(IntToStr(V.Count)) + ' | зает ' +
        HumanSize((V.TotalClusters - V.FreeClusters) * V.ClusterSize) + ' от ' +
        HumanSize(V.TotalClusters * V.ClusterSize));

  V.OnDisk[8] := 0;                        // $BadClus: "голям" колкото целия дял

  // всеки файл добавя размера си към всичките си предци
  SetLength(fTotal, V.Count);
  for idx := 0 to V.Count - 1 do
  begin
    if (not V.InUse[idx]) or V.IsDir[idx] or (V.OnDisk[idx] <= 0) then Continue;
    fr := V.Parents[idx];
    depth := 0;
    while (fr < V.Count) and (depth < 256) do
    begin
      Inc(fTotal[fr], V.OnDisk[idx]);
      if (fr = ROOT) or (V.Parents[fr] = fr) then Break;
      fr := V.Parents[fr];
      Inc(depth);
    end;
  end;

  SetLength(topDirs, topN);
  SetLength(topFiles, topN);
  for i := 0 to topN - 1 do begin topDirs[i].val := -1; topFiles[i].val := -1; end;
  for idx := 0 to V.Count - 1 do
    if V.InUse[idx] then
      if V.IsDir[idx] then TopInsert(topDirs, topN, idx, fTotal[idx])
      else TopInsert(topFiles, topN, idx, V.OnDisk[idx]);

  ConLn('');
  ConLn('=== Най-големи папки (рекурсивно) ===');
  for i := 0 to topN - 1 do
    if topDirs[i].val > 0 then
      ConLn(HumanSize(topDirs[i].val) + '  ' + V.Path(topDirs[i].idx));

  ConLn('');
  ConLn('=== Най-големи файлове ===');
  for i := 0 to topN - 1 do
    if topFiles[i].val > 0 then
      ConLn(HumanSize(topFiles[i].val) + '  ' + V.Path(topFiles[i].idx));

  ConLn('');
  ConLn('Сканирани ' + UnicodeString(IntToStr(V.Count)) + ' записа за ' +
        UnicodeString(IntToStr(GetTickCount64 - t0)) + ' ms.');
  V.Free;
end.

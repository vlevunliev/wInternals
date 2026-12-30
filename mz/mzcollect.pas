unit mzcollect;
{ MFT-базиран събирач на файлове за adminzip. Заменя FindFirst/FindNext дървовия
  обход с един последователен прочит на $MFT (Everything-клас скорост), после
  филтрира по корен-префикс + wildcard маска + рекурсия. Връща пълни пътища.

  Стъпва на същия достъп като ffind/fraw: volume handle + FSCTL_GET_NTFS_VOLUME_DATA
  през TMftVolume от ntmft. Иска admin. Ако няма admin (volume не се
  отваря), CollectMFT връща False и извикващият пада на стария FindNext.

  Публично:
    CollectMFT(root, mask, recurse, out list): Boolean
      root    - коренова папка (напр. 'C:\Проект'); буквата задава тома
      mask    - wildcard върху ИМЕТО ('*.pas', 'invoice?.pdf', '*' за всичко)
      recurse - True: цялото поддърво под root; False: само директните файлове
      list    - пълните пътища на съвпадащите ФАЙЛОВЕ (не директории)
    WildMatch(name, mask): Boolean  - чист * / ? matcher, case-insensitive }

{$mode objfpc}{$H+}
{$codepage UTF8}

interface

uses
  Windows, SysUtils, Classes, Misc, ntmft;

function CollectMFT(const root, mask: UnicodeString; recurse: Boolean;
  list: TStrings): Boolean;
function WildMatch(const name, mask: UnicodeString): Boolean;

implementation

{ ---- чист wildcard matcher: * (произволно), ? (един знак), без 8.3 -------- }
function WildMatch(const name, mask: UnicodeString): Boolean;
var
  n, m: UnicodeString;
  i, j, star, mark: Integer;
begin
  n := Lo(name);
  m := Lo(mask);
  i := 1; j := 1; star := -1; mark := 0;
  while i <= System.Length(n) do
  begin
    if (j <= System.Length(m)) and ((m[j] = '?') or (m[j] = n[i])) then
    begin Inc(i); Inc(j); end
    else if (j <= System.Length(m)) and (m[j] = '*') then
    begin star := j; mark := i; Inc(j); end
    else if star >= 0 then
    begin j := star + 1; Inc(mark); i := mark; end
    else
      Exit(False);
  end;
  while (j <= System.Length(m)) and (m[j] = '*') do Inc(j);
  Result := (j > System.Length(m));
end;

{ rootN е без крайна '\' ("C:" за корена на дяла) }
function UnderRoot(const full, rootN: UnicodeString; recurse: Boolean): Boolean;
var
  tail: UnicodeString;
begin
  if Lo(Copy(full, 1, System.Length(rootN))) <> Lo(rootN) then Exit(False);
  tail := Copy(full, System.Length(rootN) + 1, MaxInt);
  if (tail = '') or (tail[1] <> '\') then Exit(False);
  Result := recurse or (System.Pos('\', Copy(tail, 2, MaxInt)) = 0);
end;

function CollectMFT(const root, mask: UnicodeString; recurse: Boolean;
  list: TStrings): Boolean;
var
  V: TMftVolume;
  d: WideChar;
  rootN, full: UnicodeString;
  idx: LongWord;
begin
  Result := False;
  if not DriveArg(Copy(root, 1, 2), d) then Exit;

  V := TMftVolume.Create;
  try
    if V.Load(d) <> msOk then Exit;                // няма admin -> извикващият пада на FindNext
    rootN := root;
    while (rootN <> '') and (rootN[System.Length(rootN)] = '\') do
      SetLength(rootN, System.Length(rootN) - 1);

    for idx := 16 to V.Count - 1 do                // 0..15 са метаданни на NTFS
      if V.InUse[idx] and (not V.IsDir[idx]) and (V.Names[idx] <> '') and
         WildMatch(V.Names[idx], mask) then
      begin
        full := V.Path(idx);
        if UnderRoot(full, rootN, recurse) then list.Add(string(full));
      end;
    Result := True;
  finally
    V.Free;
  end;
end;

end.

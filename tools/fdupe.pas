program fdupe;
{ Намира дублирани файлове. MFT сканът ги групира по размер (бързо), после
  хешва само файловете с еднакъв размер (BCrypt SHA-256, нула OpenSSL) за да
  потвърди истинските дубли. Показва пропиляното място. Иска admin.
  Употреба: fdupe [/d X] [/min N] [/link]
    /d X   - буква на дял (по подразбиране C)
    /min N - минимален размер в MB (по подразбиране 4)
    /link  - замени копията с hardlink към първото намерено }
{$mode objfpc}{$H+}
{$codepage UTF8}

uses
  Windows, SysUtils, misc, win_primitive, ntmft;

const
  CHUNK = 1 shl 20;

var
  V: TMftVolume;

{ ---- BCrypt SHA-256 -------------------------------------------------------- }
type TSHA256 = array[0..31] of Byte;
var hAlg: Pointer; objLen: ULONG;

procedure HashInit;
var cb: ULONG;
begin
  BCryptOpenAlgorithmProvider(hAlg, 'SHA256', nil, 0);
  BCryptGetProperty(hAlg, 'ObjectLength', @objLen, SizeOf(objLen), cb, 0);
end;

function HashFile(const path: UnicodeString; out dig: TSHA256): Boolean;
var h: HANDLE; hHash, ho, buf: Pointer; rd: DWORD;
begin
  Result := False;
  h := CreateFileW(PWideChar(path), GENERIC_READ,
         FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE, nil,
         OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, 0);
  if h = INVALID_HANDLE_VALUE then Exit;
  ho := GetMem(objLen); buf := GetMem(CHUNK);
  if BCryptCreateHash(hAlg, hHash, ho, objLen, nil, 0, 0) = 0 then
  begin
    while ReadFile(h, buf^, CHUNK, rd, nil) and (rd > 0) do
      BCryptHashData(hHash, buf, rd, 0);
    Result := BCryptFinishHash(hHash, @dig[0], 32, 0) = 0;
    BCryptDestroyHash(hHash);
  end;
  FreeMem(ho); FreeMem(buf); CloseHandle(h);
end;

function SameDig(const a, b: TSHA256): Boolean;
var i: Integer;
begin
  for i := 0 to 31 do if a[i] <> b[i] then Exit(False);
  Result := True;
end;
{ --------------------------------------------------------------------------- }

// Безопасно: преименува копието настрани, прави hardlink, и чак при успех трие
// временното. При провал връща оригинала непокътнат - нищо не се губи.
function ReplaceCopyWithLink(const target, keep: UnicodeString): Boolean;
var tmp: UnicodeString;
begin
  Result := False;
  tmp := target + '.fduptmp';
  if not MoveFileW(PWideChar(target), PWideChar(tmp)) then Exit;
  if MyCreateHardLink(PWideChar(target), PWideChar(keep), nil) then
  begin
    DeleteFileW(PWideChar(tmp));            // успех -> махни старото копие
    Result := True;
  end
  else
    MoveFileW(PWideChar(tmp), PWideChar(target));   // провал -> върни оригинала
end;

// quicksort на индекси по V.Size[] намаляващо
procedure QSort(var a: array of LongWord; lo, hi: Integer);
var
  i, j: Integer;
  piv: Int64;
  t: LongWord;
begin
  i := lo; j := hi; piv := V.Size[a[(lo + hi) div 2]];
  repeat
    while V.Size[a[i]] > piv do Inc(i);
    while V.Size[a[j]] < piv do Dec(j);
    if i <= j then
    begin
      t := a[i];
      a[i] := a[j];
      a[j] := t;
      Inc(i);
      Dec(j);
    end;
  until i > j;
  if lo < j then QSort(a, lo, j);
  if i < hi then QSort(a, i, hi);
end;

var
  i: Integer;
  s: UnicodeString;
  minMB: Integer = 4;
  DoLink: Boolean = False;
  minBytes: Int64;
  st: TMftStatus;
  drive: WideChar = 'C';
  globalIdx: LongWord;
  cand: array of LongWord; nc: Integer;
  gi, gj, a, b: Integer;
  digs: array of TSHA256; ok: array of Boolean;
  used: array of Boolean;
  groupShown: Boolean;
  wasted: Int64; dupGroups: Integer;
  reclaimed: Int64; linkErr: Integer;
  pathA, pathB: UnicodeString;
  t0: QWord;
begin
  ConInit; HashInit;
  i := 1;
  while i <= ParamCount do
  begin
    s := UnicodeString(ParamStr(i));
    if SameText(string(s), '/d') and (i < ParamCount) then 
    begin
      if not DriveArg(UnicodeString(ParamStr(i+1)), drive) then
      begin ConLn('Невалиден дял: ' + UnicodeString(ParamStr(i+1))); Halt(1); end;
      Inc(i);
    end
    else if SameText(string(s), '/min') and (i < ParamCount) then begin minMB := StrToIntDef(ParamStr(i+1), 4); Inc(i); end
    else if SameText(string(s), '/link') then DoLink := True;
    Inc(i);
  end;
  minBytes := Int64(minMB) * (1 shl 20);

  t0 := GetTickCount64;
  V := TMftVolume.Create;
  st := V.Load(drive);
  if st <> msOk then
  begin
    ConLn(MftStatusText(st, V));
    Halt(Ord(st));
  end;

  // кандидати: файлове >= minBytes
  SetLength(cand, 0); nc := 0;
  for globalIdx := 16 to V.Count - 1 do          // 0..15 са метаданни на NTFS
    if V.InUse[globalIdx] and (not V.IsDir[globalIdx]) and (V.Size[globalIdx] >= minBytes) then
    begin
      if nc >= Length(cand) then SetLength(cand, nc * 2 + 1024);
      cand[nc] := globalIdx; Inc(nc); end;

  if nc > 1 then QSort(cand, 0, nc - 1);

  ConLn('Кандидати (>= ' + UnicodeString(IntToStr(minMB)) + ' MB): ' +
        UnicodeString(IntToStr(nc)) + '. Хеширам групите с еднакъв размер...');
  if DoLink then
    ConLn('РЕЖИМ /link: дублите се заменят с hardlink. Безопасно за read-only/' +
          'executables; за файлове, които редактираш - пипаш едно, пипаш всички.');
  ConLn('');

  wasted := 0; dupGroups := 0; reclaimed := 0; linkErr := 0;
  gi := 0;
  while gi < nc do
  begin
    gj := gi;
    while (gj < nc) and (V.Size[cand[gj]] = V.Size[cand[gi]]) do Inc(gj);
    if gj - gi >= 2 then     // >=2 файла с еднакъв размер -> хешвай
    begin
      SetLength(digs, gj - gi); SetLength(ok, gj - gi); SetLength(used, gj - gi);
      for a := 0 to (gj - gi) - 1 do
      begin
        ok[a] := HashFile(V.Path(cand[gi + a]), digs[a]); used[a] := False;
      end;
      for a := 0 to (gj - gi) - 1 do
      begin
        if used[a] or (not ok[a]) then Continue;
        groupShown := False;
        pathA := V.Path(cand[gi + a]);
        for b := a + 1 to (gj - gi) - 1 do
          if (not used[b]) and ok[b] and SameDig(digs[a], digs[b]) then
          begin
            if not groupShown then
            begin
              Inc(dupGroups);
              ConLn('--- ' + HumanSize(V.Size[cand[gi + a]]) + ' x идентични ---');
              ConLn('  ' + pathA + '  [пазя]');
              groupShown := True; used[a] := True;
            end;
            pathB := V.Path(cand[gi + b]);
            used[b] := True;
            wasted := wasted + V.Size[cand[gi + a]];
            if DoLink then
            begin
              if ReplaceCopyWithLink(pathB, pathA) then
              begin
                reclaimed := reclaimed + V.Size[cand[gi + a]];
                ConLn('  ' + pathB + '  -> hardlink (+' + HumanSize(V.Size[cand[gi + a]]) + ')');
              end
              else
              begin
                Inc(linkErr);
                ConLn('  ' + pathB + '  -> ВНИМАНИЕ: не успях, оставено непокътнато');
              end;
            end
            else
              ConLn('  ' + pathB);
          end;
      end;
    end;
    gi := gj;
  end;

  ConLn('');
  ConLn(UnicodeString(IntToStr(dupGroups)) + ' групи дубли, пропиляно място: ' +
        HumanSize(wasted) + ' за ' + UnicodeString(IntToStr(GetTickCount64 - t0)) + ' ms.');
  if DoLink then
  begin
    ConLn('Освободено чрез hardlink: ' + HumanSize(reclaimed));
    if linkErr > 0 then ConLn('Неуспешни замени: ' + UnicodeString(IntToStr(linkErr)));
  end;
end.

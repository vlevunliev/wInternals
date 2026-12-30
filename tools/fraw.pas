program fraw;
{ Прочит на файл директно през суровите NTFS клъстери, заобикаляйки всякаква
  ключалка. Взима MFT записа на файла (по FRN или по номер), намира неименувания
  $DATA, и:
    - resident  -> байтовете са в самия запис, копира ги наготово;
    - non-resident -> декодира data run-овете и чете клъстерите директно от
      volume handle-а. Файлът никога не се отваря за четене, затова минава и
      върху заключени/държани от процес неща (жив registry hive, файл, отворен
      с exclusive share) - без CreateFile върху самата цел.
    - фрагментиран с $ATTRIBUTE_LIST -> run-овете живеят в разширени записи;
      листата се парсва, всеки $80 фрагмент се дърпа по своя запис и се слепва
      по StartingVCN в един подреден run-списък.
  Иска admin (volume handle).

  Употреба: fraw <източник> [цел] [/rec N] [/d X]
    <източник> - път до файла (напр. C:\Windows\System32\config\SOFTWARE)
    [цел]      - изходен файл; ако липсва или е "-", суровият поток отива на
                 stdout (fcat стил: fraw hive.dat - > copy.dat)
    /rec N     - пропусни отварянето, чети MFT запис N директно. За файлове, на
                 които дори query-open се проваля. Изисква /d за буквата.
    /d X       - буква на дял (по подразбиране: от източника, иначе C)

  Граници:
    - non-resident $ATTRIBUTE_LIST (самата листа е на диска, не в записа) -
      засича се и се предупреждава; изключително рядко.
    - NTFS-компресирани файлове ($DATA компресиран на диска) - суровият прочит
      дава компресираните байтове; засича се и се предупреждава. WOF прозрачната
      компресия НЕ е този случай (fcompact я слага, $DATA е sparse + WofUtil).
    - sparse дупки се попълват с нули коректно. }
{$mode objfpc}{$H+}
{$codepage UTF8}
{$APPTYPE CONSOLE}

uses
  Windows, SysUtils, misc, win_primitive, ntmft;

const
  MASK48 = QWord($0000FFFFFFFFFFFF);
  CHUNK  = 1 shl 20;                 // 1 MB прочит/запис на стъпка

type
  TRun = record
    lcn, count: Int64;
    sparse: Boolean;
  end;
  TRuns = array of TRun;

  TFrag = record
    vcn: Int64;                      // StartingVCN на фрагмента
    frn: Int64;                      // MFT запис, който го държи
  end;
  TFrags = array of TFrag;

var
  StreamMode: Boolean = False;
  hDst: HANDLE = INVALID_HANDLE_VALUE;
  bytesPerSector, bytesPerCluster, recSize: DWORD;

{ ---- статус: на stderr в stream режим, иначе на конзолата ------------------- }
procedure Msg(const S: UnicodeString);
var u: UTF8String; written: DWORD; he: HANDLE;
begin
  if StreamMode then
  begin
    he := GetStdHandle(STD_ERROR_HANDLE);
    u := UTF8Encode(S + #13#10);
    WriteFile(he, u[1], DWORD(System.Length(u)), written, nil);
  end
  else
    ConLn(S);
end;

{ ---- запис на буфер към целта (файл или stdout) --------------------------- }
function WriteOut(buf: Pointer; count: DWORD): Boolean;
var written: DWORD;
begin
  if count = 0 then Exit(True);
  Result := WriteFile(hDst, buf^, count, written, nil) and (written = count);
end;

{ ---- декодира run-листа на non-resident атрибут, sparse-aware, добавя в runs - }
procedure DecodeRunsInto(ap: PByte; alen: DWORD; var runs: TRuns);
var
  runOff: Word; p: PByte;
  hdr, lenSz, offSz: Byte; rl, ro, lcn: Int64; k, n: Integer;
begin
  n := System.Length(runs);
  runOff := PWord(ap + $20)^;
  p := ap + runOff;
  lcn := 0;
  while (PtrUInt(p) < PtrUInt(ap) + alen) and (p^ <> 0) do
  begin
    hdr := p^; Inc(p);
    lenSz := hdr and $0F;
    offSz := (hdr shr 4) and $0F;
    rl := 0;
    for k := 0 to lenSz - 1 do rl := rl or (Int64(p[k]) shl (8 * k));
    Inc(p, lenSz);
    SetLength(runs, n + 1);
    if offSz = 0 then
    begin                                  // sparse дупка: lcn не мърда
      runs[n].lcn := 0; runs[n].count := rl; runs[n].sparse := True;
    end
    else
    begin
      ro := 0;
      for k := 0 to offSz - 1 do ro := ro or (Int64(p[k]) shl (8 * k));
      if (p[offSz - 1] and $80) <> 0 then  // знаково разширение на delta-та
        ro := ro or (Int64(-1) shl (8 * offSz));
      Inc(p, offSz);
      lcn := lcn + ro;
      runs[n].lcn := lcn; runs[n].count := rl; runs[n].sparse := False;
    end;
    Inc(n);
  end;
end;

{ ---- чете MFT запис по номер през FSCTL; валидира "FILE" + fixup ----------- }
function ReadRec(hv: HANDLE; frn: Int64; buf: PByte; bufSize: DWORD;
  out rec: PByte; out recLen: DWORD): Boolean;
var inb: Int64; ret: DWORD;
begin
  Result := False;
  inb := frn;
  if not DeviceIoControl(hv, FSCTL_GET_NTFS_FILE_RECORD, @inb, SizeOf(inb),
       buf, bufSize, ret, nil) then Exit;
  recLen := PDWORD(buf + 8)^;
  rec := buf + 12;
  if PDWORD(rec)^ <> $454C4946 then Exit;         // 'FILE'
  ApplyFixup(rec, bytesPerSector);
  if recLen > recSize then recLen := recSize;
  Result := True;
end;

{ ---- намира неименувания $80 в запис; по избор с точен StartingVCN ---------- }
function FindDataAttr(rec: PByte; recLen: DWORD; wantVCN: Int64;
  out ap: PByte; out alen: DWORD; out nonRes: Byte): Boolean;
var
  ao: Word; cur: PByte; atype, al: DWORD; nr, nameLen: Byte; sv: Int64;
begin
  Result := False; ap := nil; alen := 0; nonRes := 0;
  ao := PWord(rec + $14)^;
  cur := rec + ao;
  while (PtrUInt(cur) + 8 <= PtrUInt(rec) + recLen) do
  begin
    atype := PDWORD(cur)^;
    if atype = $FFFFFFFF then Break;
    al := PDWORD(cur + 4)^;
    if (al = 0) or (PtrUInt(cur) + al > PtrUInt(rec) + recLen) then Break;
    nr := PByte(cur + 8)^; nameLen := PByte(cur + 9)^;
    if (atype = $80) and (nameLen = 0) then
    begin
      if nr = 0 then sv := 0 else sv := PInt64(cur + $10)^;
      if (wantVCN < 0) or (sv = wantVCN) then
      begin ap := cur; alen := al; nonRes := nr; Exit(True); end;
    end;
    Inc(cur, al);
  end;
end;

procedure AddFrag(var f: TFrags; vcn, frn: Int64);
var n: Integer;
begin
  n := System.Length(f); SetLength(f, n + 1);
  f[n].vcn := vcn; f[n].frn := frn;
end;

procedure SortFrags(var f: TFrags);           // insertion sort по vcn
var i, j: Integer; tmp: TFrag;
begin
  for i := 1 to System.Length(f) - 1 do
  begin
    tmp := f[i]; j := i - 1;
    while (j >= 0) and (f[j].vcn > tmp.vcn) do begin f[j+1] := f[j]; Dec(j); end;
    f[j+1] := tmp;
  end;
end;

var
  i, cp: Integer;
  s, src, dst, volPath, wantStream, srcDisp: UnicodeString;
  attrName: UnicodeString;
  drive: WideChar = 'C';
  driveSet: Boolean = False;
  useRec: Boolean = False;
  recNum: Int64 = 0;
  hf, hv: HANDLE;
  bhfi: TByHandleFileInformation;
  frn, inBuf: Int64;
  outBuf, outBuf2: array[0..4095] of Byte;
  ret, recLen, recLen2: DWORD;
  rec, rec2, ap, listStart, ep, dataAp: PByte;
  ao: Word;
  atype, alen, alen2, listLen: DWORD;
  nonRes, nameLen, nr2: Byte;
  vb: array[0..1023] of Byte;
  residentData, baseNonres, hasAttrList: Boolean;
  resPtr: PByte; resLen: DWORD;
  baseAp: PByte; baseAlen: DWORD;
  listAp: PByte; listNonRes: Byte;
  realSize, remaining, diskPos: Int64;
  runs: TRuns;
  frags: TFrags;
  buf, zero, residCopy: PByte;
  r: Integer;
  runBytes, off: Int64;
  thisChunk, w: DWORD;
  written: Int64;
  eType: DWORD; eRecLen: Word; eNameLen: Byte; eVCN, eRef: Int64;
  fromList: Boolean = False;
  fragRecs: Integer;
begin
  ConInit;
  residCopy := nil;

  // ---- параметри ----------------------------------------------------------
  src := ''; dst := '';
  i := 1;
  while i <= ParamCount do
  begin
    s := UnicodeString(ParamStr(i));
    if SameText(string(s), '/rec') and (i < ParamCount) then
    begin recNum := StrToInt64Def(ParamStr(i + 1), -1); useRec := True; Inc(i); end
    else if SameText(string(s), '/d') and (i < ParamCount) then
    begin
      driveSet := DriveArg(UnicodeString(ParamStr(i + 1)), drive);
      if not driveSet then begin ConLn('Невалиден дял: ' + UnicodeString(ParamStr(i + 1))); Halt(1); end;
      Inc(i);
    end
    else if src = '' then src := s
    else if dst = '' then dst := s;
    Inc(i);
  end;

  if (src = '') and (not useRec) then
  begin
    ConLn('Употреба: fraw <източник> [цел] [/rec N] [/d X]');
    ConLn('  fraw C:\Windows\System32\config\SOFTWARE soft.hive');
    ConLn('  fraw заключен.dat - > copy.dat        (поток към stdout)');
    ConLn('  fraw wtest.exe:WofCompressedData wof.bin   (именуван ADS поток)');
    ConLn('  fraw /d C /rec 12345 out.bin          (по номер на MFT запис)');
    Halt(1);
  end;

  StreamMode := (dst = '') or (dst = '-');

  // отдели ":поток" ако има - но не бъркай с буквата на дяла (C:) или C:\
  wantStream := '';
  if (src <> '') and (not useRec) then
  begin
    cp := 0;
    for i := System.Length(src) downto 1 do
      if src[i] = ':' then begin cp := i; Break; end;
    if cp > 0 then
    begin
      // двоеточие на позиция 2 след буква + (край или \) = буква на дял, не поток
      if (cp = 2) and (System.Length(src) >= 1) and
         (((src[1] >= 'A') and (src[1] <= 'Z')) or ((src[1] >= 'a') and (src[1] <= 'z')))
         and ((System.Length(src) = 2) or (src[3] = '\')) then
        { само буква на дял - без поток }
      else
      begin
        wantStream := Copy(src, cp + 1, MaxInt);
        src := Copy(src, 1, cp - 1);
      end;
    end;
    src := UnicodeString(ExpandFileName(string(src)));
  end;

  if wantStream <> '' then srcDisp := src + ':' + wantStream else srcDisp := src;

  if not driveSet then
  begin
    if (System.Length(src) >= 2) and (src[2] = ':') then
      drive := UpCase(WideChar(src[1]))
    else
      drive := 'C';
  end;

  // ---- FRN: по отваряне (query-only) или директно по номер ----------------
  if useRec then
  begin
    if recNum < 0 then begin Msg('Невалиден /rec номер.'); Halt(1); end;
    frn := recNum;
  end
  else
  begin
    hf := CreateFileW(PWideChar(LP(src)), 0,
            FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE, nil,
            OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, 0);
    if hf = INVALID_HANDLE_VALUE then
    begin Msg('Не мога дори да заявя файла (грешка ' +
          UnicodeString(IntToStr(GetLastError)) +
          '). Пробвай /rec N с номера на записа.'); Halt(1); end;
    if not GetFileInformationByHandle(hf, bhfi) then
    begin Msg('GetFileInformationByHandle грешка.'); CloseHandle(hf); Halt(1); end;
    frn := (Int64(bhfi.nFileIndexHigh) shl 32) or bhfi.nFileIndexLow;
    CloseHandle(hf);
  end;

  // ---- volume handle + геометрия -----------------------------------------
  volPath := '\\.\' + drive + ':';
  hv := CreateFileW(PWideChar(volPath), GENERIC_READ,
          FILE_SHARE_READ or FILE_SHARE_WRITE, nil, OPEN_EXISTING, 0, 0);
  if hv = INVALID_HANDLE_VALUE then
  begin Msg('Не мога да отворя ' + volPath + ' (трябва admin).'); Halt(2); end;

  if not DeviceIoControl(hv, FSCTL_GET_NTFS_VOLUME_DATA, nil, 0, @vb, SizeOf(vb),
       ret, nil) then
  begin Msg('GET_NTFS_VOLUME_DATA грешка (NTFS ли е дялът?).');
    CloseHandle(hv); Halt(2); end;
  bytesPerSector  := PDWORD(@vb[$28])^;
  bytesPerCluster := PDWORD(@vb[$2C])^;
  recSize         := PDWORD(@vb[$30])^;

  // ---- базовият запис -----------------------------------------------------
  if not ReadRec(hv, frn, @outBuf, SizeOf(outBuf), rec, recLen) then
  begin Msg('Не прочетох базовия MFT запис (грешка ' +
        UnicodeString(IntToStr(GetLastError)) + ').'); CloseHandle(hv); Halt(3); end;

  // сканирай базовия запис: resident $DATA? nonres $DATA? $ATTRIBUTE_LIST?
  residentData := False; baseNonres := False; hasAttrList := False;
  resPtr := nil; resLen := 0; baseAp := nil; baseAlen := 0;
  listAp := nil; listNonRes := 0; realSize := 0;

  ao := PWord(rec + $14)^;
  ap := rec + ao;
  while (PtrUInt(ap) + 8 <= PtrUInt(rec) + recLen) do
  begin
    atype := PDWORD(ap)^;
    if atype = $FFFFFFFF then Break;
    alen := PDWORD(ap + 4)^;
    if (alen = 0) or (PtrUInt(ap) + alen > PtrUInt(rec) + recLen) then Break;
    nonRes := PByte(ap + 8)^; nameLen := PByte(ap + 9)^;

    if atype = $20 then
    begin hasAttrList := True; listAp := ap; listNonRes := nonRes; end
    else if atype = $80 then
    begin
      attrName := '';
      if nameLen > 0 then
        SetString(attrName, PWideChar(ap + PWord(ap + $0A)^), nameLen);
      if SameText(string(attrName), string(wantStream)) then
      begin
        if nonRes = 0 then
        begin
          residentData := True;
          resLen := PDWORD(ap + $10)^;
          resPtr := ap + PWord(ap + $14)^;
        end
        else
        begin
          baseNonres := True; baseAp := ap; baseAlen := alen;
          realSize := PInt64(ap + $30)^;
        end;
      end;
    end;
    Inc(ap, alen);
  end;

  // ---- избери стратегия ---------------------------------------------------
  runs := nil; fragRecs := 0;

  if residentData then
    realSize := resLen                          // resident => целият поток, VCN0
  else if (wantStream = '') and hasAttrList then
  begin
    // фрагментиран: сглоби run-овете от разширените записи по $ATTRIBUTE_LIST
    if listNonRes = 1 then
    begin
      Msg('  [!] $ATTRIBUTE_LIST е non-resident - още не се поддържа.');
      CloseHandle(hv); Halt(4);
    end;
    listStart := listAp + PWord(listAp + $14)^;
    listLen   := PDWORD(listAp + $10)^;

    frags := nil;
    ep := listStart;
    while PtrUInt(ep) + $18 <= PtrUInt(listStart) + listLen do
    begin
      eType   := PDWORD(ep)^;
      eRecLen := PWord(ep + 4)^;
      if eRecLen = 0 then Break;
      eNameLen := PByte(ep + 6)^;
      eVCN     := PInt64(ep + 8)^;
      eRef     := PInt64(ep + $10)^ and MASK48;
      if (eType = $80) and (eNameLen = 0) then AddFrag(frags, eVCN, eRef);
      Inc(ep, eRecLen);
    end;

    if System.Length(frags) = 0 then
    begin Msg('$ATTRIBUTE_LIST не изброи $DATA фрагменти.'); CloseHandle(hv); Halt(4); end;

    SortFrags(frags);
    realSize := -1;
    fromList := True;

    for i := 0 to System.Length(frags) - 1 do
    begin
      if not ReadRec(hv, frags[i].frn, @outBuf2, SizeOf(outBuf2), rec2, recLen2) then
      begin Msg('  [!] Не прочетох разширен запис ' +
            UnicodeString(IntToStr(frags[i].frn)) + ' (VCN ' +
            UnicodeString(IntToStr(frags[i].vcn)) + ').'); Continue; end;

      if not FindDataAttr(rec2, recLen2, frags[i].vcn, dataAp, alen2, nr2) then
      begin Msg('  [!] $DATA @VCN ' + UnicodeString(IntToStr(frags[i].vcn)) +
            ' липсва в запис ' + UnicodeString(IntToStr(frags[i].frn)) + '.'); Continue; end;

      if nr2 = 0 then
      begin
        // resident $DATA в разширен запис => целият файл е тук (VCN0). Копирай
        // веднага, защото outBuf2 ще се презапише.
        resLen := PDWORD(dataAp + $10)^;
        residCopy := GetMem(resLen);
        Move((dataAp + PWord(dataAp + $14)^)^, residCopy^, resLen);
        residentData := True; resPtr := residCopy; realSize := resLen;
        Break;
      end
      else
      begin
        if frags[i].vcn = 0 then realSize := PInt64(dataAp + $30)^;
        DecodeRunsInto(dataAp, alen2, runs);
        Inc(fragRecs);
      end;
    end;

    if (not residentData) and (realSize < 0) then
      Msg('  [!] Не намерих фрагмента с VCN 0 - реалният размер е неизвестен, '
        + 'изходът може да е с грешна дължина.');
  end
  else if baseNonres then
    DecodeRunsInto(baseAp, baseAlen, runs)
  else if (wantStream <> '') and hasAttrList then
  begin
    Msg('  [!] Потокът "' + wantStream + '" е фрагментиран през $ATTRIBUTE_LIST'
      + ' - още не се поддържа.');
    CloseHandle(hv); Halt(4);
  end
  else
  begin
    if wantStream <> '' then
      Msg('Няма поток "' + wantStream + '" в този файл.')
    else
      Msg('Няма неименуван $DATA (папка? само ADS?). Нищо за вадене.');
    CloseHandle(hv); Halt(4);
  end;

  // ---- отвори целта -------------------------------------------------------
  if StreamMode then
    hDst := hOut
  else
  begin
    hDst := CreateFileW(PWideChar(LP(UnicodeString(ExpandFileName(string(dst))))),
              GENERIC_WRITE, FILE_SHARE_READ, nil, CREATE_ALWAYS,
              FILE_ATTRIBUTE_NORMAL, 0);
    if hDst = INVALID_HANDLE_VALUE then
    begin Msg('Не мога да създам целта (грешка ' +
          UnicodeString(IntToStr(GetLastError)) + ').'); CloseHandle(hv); Halt(5); end;
  end;

  if not StreamMode then
  begin
    if fromList then
      Msg('Файл: ' + srcDisp + '  ->  ' + dst + '   (' + HumanSize(realSize) +
          ', сглобен от $ATTRIBUTE_LIST: ' +
          UnicodeString(IntToStr(System.Length(runs))) + ' run-а от ' +
          UnicodeString(IntToStr(fragRecs)) + ' записа)')
    else if residentData then
      Msg('Файл: ' + srcDisp + '  ->  ' + dst + '   (' + HumanSize(realSize) + ', resident)')
    else
      Msg('Файл: ' + srcDisp + '  ->  ' + dst + '   (' + HumanSize(realSize) + ', ' +
          UnicodeString(IntToStr(System.Length(runs))) + ' run-а)');
  end;

  // ---- излей данните ------------------------------------------------------
  remaining := realSize;
  written := 0;

  if residentData then
  begin
    if not WriteOut(resPtr, DWORD(realSize)) then
    begin Msg('Грешка при запис.'); if not StreamMode then CloseHandle(hDst);
      CloseHandle(hv); Halt(6); end;
    written := realSize; remaining := 0;
  end
  else
  begin
    buf  := GetMem(CHUNK);
    zero := GetMem(CHUNK); FillChar(zero^, CHUNK, 0);
    for r := 0 to System.Length(runs) - 1 do
    begin
      if remaining <= 0 then Break;
      runBytes := runs[r].count * bytesPerCluster;
      off := 0;
      if runs[r].sparse then
      begin
        while (off < runBytes) and (remaining > 0) do
        begin
          if runBytes - off < CHUNK then thisChunk := DWORD(runBytes - off)
          else thisChunk := CHUNK;
          if Int64(thisChunk) > remaining then w := DWORD(remaining) else w := thisChunk;
          if not WriteOut(zero, w) then begin Msg('Грешка при запис (sparse).'); Break; end;
          Inc(off, thisChunk); Dec(remaining, w); Inc(written, w);
        end;
      end
      else
      begin
        diskPos := runs[r].lcn * bytesPerCluster;
        while (off < runBytes) and (remaining > 0) do
        begin
          if runBytes - off < CHUNK then thisChunk := DWORD(runBytes - off)
          else thisChunk := CHUNK;
          if not ReadAt(hv, diskPos + off, buf, thisChunk) then
          begin Msg('Грешка при прочит от диска @LCN ' +
                UnicodeString(IntToStr(runs[r].lcn)) + '.'); Break; end;
          if Int64(thisChunk) > remaining then w := DWORD(remaining) else w := thisChunk;
          if not WriteOut(buf, w) then begin Msg('Грешка при запис.'); Break; end;
          Inc(off, thisChunk); Dec(remaining, w); Inc(written, w);
        end;
      end;
    end;
    FreeMem(buf); FreeMem(zero);
  end;

  CloseHandle(hv);
  if not StreamMode then CloseHandle(hDst);
  if residCopy <> nil then FreeMem(residCopy);

  if (remaining > 0) or (realSize < 0) then
  begin
    Msg('  [!] Записани ' + HumanSize(written) + ' от ' + HumanSize(realSize) +
        ' - изходът е непълен (виж бележките горе).');
    Halt(7);
  end
  else if not StreamMode then
    Msg('Готово: ' + HumanSize(written) + '.');
end.

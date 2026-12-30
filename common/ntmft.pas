unit ntmft;

{ Споделен MFT скенер за Шило.
    ReadAt / ApplyFixup / DecodeMftRuns  - ниското ниво (fmft, fraw)
    TMftVolume                           - целият дял наведнъж (fdu, fdupe, ffind, mz)

  Файл с много атрибути има и допълнителни записи; данните и имената от тях се
  приписват на основния. Името и родителят винаги са от един и същ $FILE_NAME,
  така че пътят е истински и при няколко hardlink-а. }

{$mode ObjFPC}{$H+}
{$codepage UTF8}

interface

uses
  Windows, Win_Primitive;

type
  TRun = record lcn, count: Int64; end;
  TRunArray = array of TRun;

  TMftStatus = (msOk, msNoAccess, msNotNtfs, msReadError);

  TMftVolume = class
  private
    FNameRank: array of ShortInt;          // -1 няма · 0 DOS 8.3 · 1 истинско име
    FRecSize, FSector: DWORD;
    procedure Parse(rec: PByte; idx: LongWord);
  public
    Drive: WideChar;
    Count: LongWord;                       // брой записи
    ClusterSize: DWORD;
    TotalClusters, FreeClusters: Int64;
    LastError: DWORD;
    Names:   array of UnicodeString;
    Parents: array of LongWord;
    InUse:   array of Boolean;
    IsDir:   array of Boolean;
    OnDisk:  array of Int64;               // заето място, всички потоци
    Size:    array of Int64;               // дължина на основния поток
    // отваря \\.\X: и чете целия $MFT; иска admin
    function Load(ADrive: WideChar): TMftStatus;
    // същото върху вече отворен том или негов образ, с подадена геометрия
    function LoadFrom(h: HANDLE; MftOffset, MftBytes: Int64;
                      ACluster, ARecSize, ASector: DWORD): TMftStatus;
    function Path(idx: LongWord): UnicodeString;
  end;

// Текст за грешката при Load; '' при msOk
function MftStatusText(St: TMftStatus; V: TMftVolume): UnicodeString;

// Raw прочит на offset байта от volume handle-а.
function ReadAt(h: HANDLE; offset: Int64; buf: Pointer; size: DWORD): Boolean;
// USA fixup: възстановява последните 2 байта на всеки сектор от MFT записа.
procedure ApplyFixup(rec: PByte; sectorSize: DWORD);
// Декодира data run-овете на първото неименувано non-resident $DATA в записа.
function DecodeMftRuns(rec: PByte; recSize: DWORD): TRunArray;

implementation

function ReadAt(h: HANDLE; offset: Int64; buf: Pointer; size: DWORD): Boolean;
var rd: DWORD;
begin
  Result := SetFilePointerEx(h, offset, nil, FILE_BEGIN) and
            ReadFile(h, buf^, size, rd, nil) and (rd = size);
end;

procedure ApplyFixup(rec: PByte; sectorSize: DWORD);
var usaOff, usaCnt: Word; i: Integer;
begin
  usaOff := PWord(rec + 4)^;
  usaCnt := PWord(rec + 6)^;
  if usaCnt < 2 then Exit;
  for i := 1 to usaCnt - 1 do
    PWord(rec + DWORD(i) * sectorSize - 2)^ := PWord(rec + usaOff + i * 2)^;
end;

function DecodeMftRuns(rec: PByte; recSize: DWORD): TRunArray;
var
  ao: Word; ap: PByte; atype, alen: DWORD;
  nonRes, nameLen: Byte; runOff: Word; p: PByte;
  hdr, lenSz, offSz: Byte; rl, ro, lcn: Int64; k, n: Integer;
begin
  Result := nil; n := 0;
  ao := PWord(rec + $14)^;
  ap := rec + ao;
  while (PtrUInt(ap) + 8 <= PtrUInt(rec) + recSize) do
  begin
    atype := PDWORD(ap)^;
    if atype = $FFFFFFFF then Break;
    alen := PDWORD(ap + 4)^;
    if alen = 0 then Break;
    nonRes  := PByte(ap + 8)^;
    nameLen := PByte(ap + 9)^;
    if (atype = $80) and (nonRes = 1) and (nameLen = 0) then
    begin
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
        ro := 0;
        for k := 0 to offSz - 1 do ro := ro or (Int64(p[k]) shl (8 * k));
        if (offSz > 0) and ((p[offSz - 1] and $80) <> 0) then    // знаково разширение
          ro := ro or (Int64(-1) shl (8 * offSz));
        Inc(p, offSz);
        lcn := lcn + ro;
        SetLength(Result, n + 1);
        Result[n].lcn := lcn; Result[n].count := rl; Inc(n);
      end;
      Exit;
    end;
    Inc(ap, alen);
  end;
end;

{ ================= TMftVolume ================= }

const
  MFT_CHUNK = 1 shl 20;                    // 1 MB на прочит
  MFT_ROOT  = 5;

procedure TMftVolume.Parse(rec: PByte; idx: LongWord);
var
  flags: Word;
  target: QWord;
  ap, fn: PByte;
  atype, alen: DWORD;
  nonRes, nameLen, ns: Byte;
  rank: ShortInt;
begin
  if PDWORD(rec)^ <> $454C4946 then Exit;          // "FILE"
  ApplyFixup(rec, FSector);
  flags := PWord(rec + $16)^;
  if (flags and 1) = 0 then Exit;                  // не е в употреба

  target := PQWord(rec + $20)^ and $0000FFFFFFFFFFFF;
  if target = 0 then
  begin
    target := idx;
    InUse[idx] := True;
    IsDir[idx] := (flags and 2) <> 0;
  end;
  if target >= Count then Exit;                    // допълнителен запис на нищо познато

  ap := rec + PWord(rec + $14)^;
  while PtrUInt(ap) + 16 <= PtrUInt(rec) + FRecSize do
  begin
    atype := PDWORD(ap)^;
    if atype = $FFFFFFFF then Break;
    alen := PDWORD(ap + 4)^;
    if (alen < 16) or (PtrUInt(ap) + alen > PtrUInt(rec) + FRecSize) then Break;
    nonRes  := PByte(ap + 8)^;
    nameLen := PByte(ap + 9)^;

    case atype of
      $30:                                         // $FILE_NAME, винаги resident
        begin
          fn := ap + PWord(ap + $14)^;
          ns := PByte(fn + $41)^;
          if ns = 2 then rank := 0 else rank := 1;
          if rank > FNameRank[target] then
          begin
            SetString(Names[target], PWideChar(fn + $42), PByte(fn + $40)^);
            Parents[target] := LongWord(PQWord(fn)^ and $0000FFFFFFFFFFFF);
            FNameRank[target] := rank;
          end;
        end;

      $80:                                         // $DATA
        if nonRes = 0 then
        begin
          Inc(OnDisk[target], PDWORD(ap + $10)^);
          if nameLen = 0 then Size[target] := PDWORD(ap + $10)^;
        end
        else if (alen >= $40) and (PInt64(ap + $10)^ = 0) then
        begin
          // размерите важат само в парчето, което почва от VCN 0
          if ((PWord(ap + $0C)^ and $8001) <> 0) and (PWord(ap + $20)^ >= $48) then
            Inc(OnDisk[target], PInt64(ap + $40)^)   // компресиран/sparse: реално заетото
          else
            Inc(OnDisk[target], PInt64(ap + $28)^);
          if nameLen = 0 then Size[target] := PInt64(ap + $30)^;
        end;
    end;
    Inc(ap, alen);
  end;
end;

function TMftVolume.LoadFrom(h: HANDLE; MftOffset, MftBytes: Int64;
  ACluster, ARecSize, ASector: DWORD): TMftStatus;
var
  runs: TRunArray;
  buf: PByte;
  idx: LongWord;
  r, k: Integer;
  pos, runBytes, runDisk: Int64;
  chunk: DWORD;
begin
  ClusterSize := ACluster;
  FRecSize := ARecSize;
  FSector := ASector;
  Count := LongWord(MftBytes div ARecSize);
  LastError := 0;
  Result := msReadError;
  if Count = 0 then Exit;

  // запис 0 е самата $MFT: от неговите runs се знае къде е останалото
  buf := GetMem(MFT_CHUNK);
  try
    if not ReadAt(h, MftOffset, buf, ARecSize) then begin LastError := GetLastError; Exit; end;
    ApplyFixup(buf, ASector);
    runs := DecodeMftRuns(buf, ARecSize);
    if System.Length(runs) = 0 then Exit;

    Names := nil; Parents := nil; InUse := nil; IsDir := nil;
    OnDisk := nil; Size := nil; FNameRank := nil;
    SetLength(Names, Count);
    SetLength(Parents, Count);
    SetLength(InUse, Count);
    SetLength(IsDir, Count);
    SetLength(OnDisk, Count);
    SetLength(Size, Count);
    SetLength(FNameRank, Count);
    for idx := 0 to Count - 1 do
    begin
      Parents[idx] := idx;
      FNameRank[idx] := -1;
    end;

    idx := 0;
    for r := 0 to System.Length(runs) - 1 do
    begin
      runBytes := runs[r].count * ACluster;
      runDisk  := runs[r].lcn * ACluster;
      pos := 0;
      while (pos < runBytes) and (idx < Count) do
      begin
        chunk := MFT_CHUNK;
        if runBytes - pos < chunk then chunk := runBytes - pos;
        // непрочетено парче не бива да мести номерата на следващите записи
        if not ReadAt(h, runDisk + pos, buf, chunk) then
        begin
          LastError := GetLastError;
          Inc(idx, chunk div ARecSize);
        end
        else
          for k := 0 to Integer(chunk div ARecSize) - 1 do
          begin
            if idx >= Count then Break;
            Parse(buf + DWORD(k) * ARecSize, idx);
            Inc(idx);
          end;
        Inc(pos, chunk);
      end;
    end;
    Result := msOk;
  finally
    FreeMem(buf);
  end;
end;

function TMftVolume.Load(ADrive: WideChar): TMftStatus;
var
  h: HANDLE;
  vb: array[0..1023] of Byte;
  ret: DWORD;
begin
  Drive := UpCase(ADrive);
  h := CreateFileW(PWideChar(UnicodeString('\\.\') + Drive + ':'), GENERIC_READ,
         FILE_SHARE_READ or FILE_SHARE_WRITE, nil, OPEN_EXISTING, 0, 0);
  if h = INVALID_HANDLE_VALUE then
  begin
    LastError := GetLastError;
    Exit(msNoAccess);
  end;
  try
    ret := 0;
    if not DeviceIoControl(h, FSCTL_GET_NTFS_VOLUME_DATA, nil, 0, @vb, SizeOf(vb), ret, nil) then
    begin
      LastError := GetLastError;
      Exit(msNotNtfs);
    end;
    TotalClusters := PInt64(@vb[$10])^;
    FreeClusters  := PInt64(@vb[$18])^;
    Result := LoadFrom(h, PInt64(@vb[$40])^ * PDWORD(@vb[$2C])^, PInt64(@vb[$38])^,
                PDWORD(@vb[$2C])^, PDWORD(@vb[$30])^, PDWORD(@vb[$28])^);
  finally
    CloseHandle(h);
  end;
end;

function TMftVolume.Path(idx: LongWord): UnicodeString;
var
  n: Integer;
begin
  if idx = MFT_ROOT then Exit(UnicodeString(Drive) + ':\');
  Result := '';
  n := 0;
  while (idx <> MFT_ROOT) and (idx < Count) and (n < 256) do
  begin
    Result := '\' + Names[idx] + Result;
    if Parents[idx] = idx then Break;
    idx := Parents[idx];
    Inc(n);
  end;
  Result := UnicodeString(Drive) + ':' + Result;
end;

function MftStatusText(St: TMftStatus; V: TMftVolume): UnicodeString;
var
  e, d: UnicodeString;
begin
  Str(V.LastError, e);
  d := UnicodeString(V.Drive) + ':';
  case St of
    msNoAccess:  Result := 'Не мога да отворя ' + d + ' (грешка ' + e + '). Трябва admin.';
    msNotNtfs:   Result := d + ' не е NTFS дял (грешка ' + e + ').';
    msReadError: Result := 'Не мога да прочета $MFT на ' + d + ' (грешка ' + e + ').';
  else
    Result := '';
  end;
end;

end.

program fres;
{ Изсипва вградените ресурси от .NET assembly - без CLR, без изпълнение.
  Managed ресурсите (сред тях вградените DLL/EXE: costura бъндъли, embedded
  assembly-та) седят в "Resources" региона на CLI хедъра, наредени като
  [дължина:4][данни]...  fres разхожда региона и изсипва всеки блоб, като го
  разпознава по magic. Файлът не е заключен - чете се нормално.

  Без имена: истинските имена на ресурсите живеят в ManifestResource таблицата
  + #Strings heap-а, което иска пълен metadata parser (друг инструмент, fnet).
  Тук вадим самите байтове - за RE обикновено това е важното.

  Употреба:
    fres <файл.exe|dll>          - изброй вградените блобове
    fres <файл.exe|dll> /dump    - + запиши всеки като res_NNN.<тип>

  Покрива: costura (gzip), raw embedded assembly-та (MZ), .resources контейнери.
  НЕ покрива: single-file бъндъли (те са долепени СЛЕД PE-то, друг формат). }
{$mode objfpc}{$H+}
{$codepage UTF8}
{$APPTYPE CONSOLE}

uses
  Windows, SysUtils, misc;

function ReadWhole(const p: UnicodeString; out buf: PByte; out size: DWORD): Boolean;
var h: HANDLE; hi, lo, rd: DWORD;
begin
  Result := False; buf := nil; size := 0;
  h := CreateFileW(PWideChar(LP(p)), GENERIC_READ,
         FILE_SHARE_READ or FILE_SHARE_WRITE, nil, OPEN_EXISTING, 0, 0);
  if h = INVALID_HANDLE_VALUE then Exit;
  hi := 0; lo := GetFileSize(h, @hi);
  if (lo = INVALID_FILE_SIZE) or (hi <> 0) or (lo = 0) then begin CloseHandle(h); Exit; end;
  buf := GetMem(lo);
  if (not ReadFile(h, buf^, lo, rd, nil)) or (rd <> lo) then
  begin FreeMem(buf); buf := nil; CloseHandle(h); Exit; end;
  CloseHandle(h); size := lo; Result := True;
end;

var
  fbuf: PByte; fsize: DWORD;
  peOff, optOff, dirBase, nSect, sectOff: DWORD;
  isPE32Plus: Boolean;

// RVA -> файлов offset през section таблицата
function Rva2Off(rva: DWORD): DWORD;
var i: Integer; sh: PByte; va, vs, rawSz, rawPtr: DWORD;
begin
  Result := 0;
  for i := 0 to nSect - 1 do
  begin
    sh := fbuf + sectOff + DWORD(i) * 40;
    va     := PDWORD(sh + $0C)^;
    vs     := PDWORD(sh + $08)^;
    rawSz  := PDWORD(sh + $10)^;
    rawPtr := PDWORD(sh + $14)^;
    if vs < rawSz then vs := rawSz;              // покрий по-голямото
    if (rva >= va) and (rva < va + vs) then
      Exit(rawPtr + (rva - va));
  end;
end;

function Magic(p: PByte; len: DWORD; out ext: UnicodeString): UnicodeString;
begin
  ext := 'bin';
  if len >= 4 then
  begin
    if (p[0] = $4D) and (p[1] = $5A) then
    begin ext := 'dll'; Exit('PE (MZ) - вградено assembly!'); end;
    if (p[0] = $1F) and (p[1] = $8B) then
    begin ext := 'gz'; Exit('gzip (costura? -> gunzip после)'); end;
    if (p[0] = $50) and (p[1] = $4B) and (p[2] = $03) and (p[3] = $04) then
    begin ext := 'zip'; Exit('zip архив'); end;
    if (p[0] = $CE) and (p[1] = $CA) and (p[2] = $EF) and (p[3] = $BE) then
    begin ext := 'resources'; Exit('.resources (ResourceManager контейнер)'); end;
  end;
  Result := 'данни';
end;

var
  path: UnicodeString;
  doDump: Boolean = False;
  comRva, comOff, resRva, resOff, resSize: DWORD;
  metaRva: DWORD;
  pos, blobLen, idx: DWORD;
  blob: PByte;
  desc, ext: UnicodeString;
  hf: HANDLE; wr: DWORD; outName: UnicodeString;
begin
  ConInit;
  if ParamCount < 1 then
  begin
    ConLn('Употреба: fres <файл.exe|dll> [/dump]');
    ConLn('  fres app.exe          - изброй вградените ресурси');
    ConLn('  fres app.exe /dump    - + запиши res_NNN.<тип>');
    Halt(1);
  end;
  path := UnicodeString(ExpandFileName(ParamStr(1)));
  if (ParamCount >= 2) and SameText(ParamStr(2), '/dump') then doDump := True;

  if not ReadWhole(path, fbuf, fsize) then
  begin ConLn('Не мога да прочета файла.'); Halt(2); end;

  if (fsize < $40) or (PWord(fbuf)^ <> $5A4D) then      // 'MZ'
  begin ConLn('Не е PE файл.'); Halt(2); end;
  peOff := PDWORD(fbuf + $3C)^;
  if (peOff + $18 > fsize) or (PDWORD(fbuf + peOff)^ <> $00004550) then  // 'PE\0\0'
  begin ConLn('Липсва PE подпис.'); Halt(2); end;

  optOff := peOff + 4 + 20;
  nSect  := PWord(fbuf + peOff + 6)^;
  case PWord(fbuf + optOff)^ of
    $10B: begin isPE32Plus := False; dirBase := optOff + 96;  end;
    $20B: begin isPE32Plus := True;  dirBase := optOff + 112; end;
  else
    begin ConLn('Непознат Optional Header magic.'); Halt(2); end;
  end;
  sectOff := optOff + PWord(fbuf + peOff + 20)^;        // + SizeOfOptionalHeader

  // Data Directory #14 = COM Descriptor (CLI хедър)
  comRva := PDWORD(fbuf + dirBase + 14 * 8)^;
  if comRva = 0 then
  begin ConLn('Не е .NET (няма COM Descriptor директория).'); Halt(3); end;
  comOff := Rva2Off(comRva);
  if (comOff = 0) or (comOff + 32 > fsize) then
  begin ConLn('CLI хедърът не се мапна коректно (комъпнат RVA?).'); FreeMem(fbuf); Halt(3); end;

  // CLI хедър: +8 MetaData(RVA,Size), +24 Resources(RVA,Size)
  metaRva := PDWORD(fbuf + comOff + 8)^;
  resRva  := PDWORD(fbuf + comOff + 24)^;
  resSize := PDWORD(fbuf + comOff + 28)^;

  if isPE32Plus then desc := 'PE32+/64-bit' else desc := 'PE32/32-bit';
  ConLn('Файл:        ' + path + '   (.NET, ' + desc + ')');
  ConLn('Metadata RVA: ' + UnicodeString(Format('0x%x', [metaRva])));

  if (resRva = 0) or (resSize = 0) then
  begin ConLn('Няма вградени ресурси (Resources регионът е празен).'); FreeMem(fbuf); Halt(0); end;

  resOff := Rva2Off(resRva);
  ConLn('Resources:   ' + HumanSize(resSize) + ' @ файлов offset 0x' +
        UnicodeString(Format('%x', [resOff])));
  ConLn('');
  ConLn('#    Размер        Тип');
  ConLn('---  ------------  --------------------------------------------');

  pos := 0; idx := 0;
  while pos + 4 <= resSize do
  begin
    blobLen := PDWORD(fbuf + resOff + pos)^;
    pos := pos + 4;
    if (blobLen = 0) or (pos + blobLen > resSize) then Break;
    if resOff + pos + blobLen > fsize then Break;      // и не извън файла
    blob := fbuf + resOff + pos;

    desc := Magic(blob, blobLen, ext);
    ConLn(UnicodeString(Format('%-3d  %12s  ', [idx, string(HumanSize(blobLen))])) + desc);

    if doDump then
    begin
      outName := UnicodeString(Format('res_%.3d.%s', [idx, string(ext)]));
      hf := CreateFileW(PWideChar(LP(outName)), GENERIC_WRITE, FILE_SHARE_READ, nil,
              CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, 0);
      if hf <> INVALID_HANDLE_VALUE then
      begin WriteFile(hf, blob^, blobLen, wr, nil); CloseHandle(hf); end;
    end;

    pos := pos + blobLen;
    Inc(idx);
  end;

  ConLn('');
  ConLn(UnicodeString(IntToStr(idx)) + ' вградени блоба.');
  if doDump then ConLn('Изсипани като res_NNN.<тип> в текущата папка.');
  FreeMem(fbuf);
end.

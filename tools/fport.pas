program fport;
{ Кой процес кой порт държи - локална снимка от самата система, без нито един
  пакет по мрежата. Пита iphlpapi (GetExtendedTcp/UdpTable) за TCP/UDP таблиците
  с PID на собственика, после превежда PID -> име като fhandle.

  По подразбиране: TCP портове в LISTEN + всички UDP (какво слушаш).
  /all - добавя и установените TCP връзки (като netstat -ano).

  Употреба:
    fport            - какво слушам (TCP listen + UDP)
    fport /all       - + установените TCP връзки
  Admin помага за имената на системните процеси, но не е задължителен. }
{$mode objfpc}{$H+}
{$codepage UTF8}
{$APPTYPE CONSOLE}

uses
  Windows, SysUtils, misc;

const
  AF_INET  = 2;
  AF_INET6 = 23;
  TCP_TABLE_OWNER_PID_ALL = 5;
  UDP_TABLE_OWNER_PID     = 1;
  ERROR_INSUFFICIENT_BUFFER = 122;
  MIB_TCP_STATE_LISTEN = 2;
  PROC_QUERY_LIMITED = $1000;

type
  TcpRow4 = packed record
    dwState, dwLocalAddr, dwLocalPort, dwRemoteAddr, dwRemotePort, dwPid: DWORD;
  end;
  PTcpRow4 = ^TcpRow4;
  UdpRow4 = packed record
    dwLocalAddr, dwLocalPort, dwPid: DWORD;
  end;
  PUdpRow4 = ^UdpRow4;
  TcpRow6 = packed record
    ucLocalAddr: array[0..15] of Byte;
    dwLocalScope, dwLocalPort: DWORD;
    ucRemoteAddr: array[0..15] of Byte;
    dwRemoteScope, dwRemotePort, dwState, dwPid: DWORD;
  end;
  PTcpRow6 = ^TcpRow6;
  UdpRow6 = packed record
    ucLocalAddr: array[0..15] of Byte;
    dwLocalScope, dwLocalPort, dwPid: DWORD;
  end;
  PUdpRow6 = ^UdpRow6;

  TRow = record
    proto: UnicodeString;
    addr: UnicodeString;
    port: Word;
    pid: DWORD;
    listen: Boolean;
  end;

function GetExtendedTcpTable(pTable: Pointer; pdwSize: PDWORD; bOrder: BOOL;
  ulAf: ULONG; TableClass: DWORD; Reserved: DWORD): DWORD; stdcall;
  external 'iphlpapi.dll';
function GetExtendedUdpTable(pTable: Pointer; pdwSize: PDWORD; bOrder: BOOL;
  ulAf: ULONG; TableClass: DWORD; Reserved: DWORD): DWORD; stdcall;
  external 'iphlpapi.dll';
function MyQueryFullProcessImageName(hProcess: HANDLE; dwFlags: DWORD;
  lpExeName: PWideChar; lpdwSize: PDWORD): BOOL;
  stdcall; external 'kernel32' name 'QueryFullProcessImageNameW';

// ---- PID -> име (кеширано, като в fhandle) --------------------------------
var
  pnPid: array of DWORD;
  pnName: array of UnicodeString;
  pnCnt: Integer = 0;

function ProcName(pid: DWORD): UnicodeString;
var i: Integer; h: HANDLE; buf: array[0..MAX_PATH] of WideChar; sz: DWORD; nm: UnicodeString;
begin
  if pid = 0 then Exit('System Idle');
  if pid = 4 then Exit('System');
  for i := 0 to pnCnt - 1 do if pnPid[i] = pid then Exit(pnName[i]);
  nm := '?';
  h := OpenProcess(PROC_QUERY_LIMITED, False, pid);
  if h <> 0 then
  begin
    sz := MAX_PATH;
    if MyQueryFullProcessImageName(h, 0, @buf[0], @sz) then
      nm := BaseName(PWideChar(@buf[0]));
    CloseHandle(h);
  end;
  if pnCnt >= System.Length(pnPid) then
  begin SetLength(pnPid, (pnCnt + 16) * 2); SetLength(pnName, (pnCnt + 16) * 2); end;
  pnPid[pnCnt] := pid; pnName[pnCnt] := nm; Inc(pnCnt);
  Result := nm;
end;

// ---- порт от network-byte-order DWORD (само младшите 2 байта) --------------
function NPort(d: DWORD): Word;
begin
  Result := ((d and $FF) shl 8) or ((d shr 8) and $FF);
end;

function IP4(a: DWORD): UnicodeString;
begin
  Result := UnicodeString(Format('%d.%d.%d.%d',
    [a and $FF, (a shr 8) and $FF, (a shr 16) and $FF, (a shr 24) and $FF]));
end;

function IP6(const b: array of Byte): UnicodeString;
var
  g: array[0..7] of Word;
  i, bestStart, bestLen, curStart, curLen: Integer;
  s: UnicodeString;
begin
  for i := 0 to 7 do g[i] := (b[i*2] shl 8) or b[i*2+1];
  // намери най-дългата поредица нули за ::
  bestStart := -1; bestLen := 0; curStart := -1; curLen := 0;
  for i := 0 to 7 do
    if g[i] = 0 then
    begin
      if curStart < 0 then begin curStart := i; curLen := 1; end else Inc(curLen);
      if curLen > bestLen then begin bestLen := curLen; bestStart := curStart; end;
    end
    else curStart := -1;
  if bestLen < 2 then begin bestStart := -1; bestLen := 0; end;  // :: само за 2+

  s := '';
  i := 0;
  while i <= 7 do
  begin
    if i = bestStart then
    begin
      s := s + '::';                 // :: носи разделителите си
      Inc(i, bestLen);
    end
    else
    begin
      if (System.Length(s) > 0) and (s[System.Length(s)] <> ':') then s := s + ':';
      s := s + UnicodeString(LowerCase(Format('%x', [g[i]])));
      Inc(i);
    end;
  end;
  Result := '[' + s + ']';
end;

// ---- известни портове -> кратък етикет ------------------------------------
function Known(p: Word): UnicodeString;
begin
  case p of
    22:   Result := 'ssh';
    53:   Result := 'dns';
    80:   Result := 'http';
    88:   Result := 'kerberos';
    135:  Result := 'rpc';
    137:  Result := 'netbios-ns';
    138:  Result := 'netbios-dgm';
    139:  Result := 'netbios-ssn';
    443:  Result := 'https';
    445:  Result := 'smb';
    500:  Result := 'isakmp';
    1900: Result := 'ssdp';
    3389: Result := 'rdp';
    5353: Result := 'mdns';
    5355: Result := 'llmnr';
  else    Result := '';
  end;
end;

// ---- динамичен списък от редове -------------------------------------------
var
  rows: array of TRow;
  rowCnt: Integer = 0;

procedure Add(const proto, addr: UnicodeString; port: Word; pid: DWORD; listen: Boolean);
begin
  if rowCnt >= System.Length(rows) then SetLength(rows, (rowCnt + 32) * 2);
  rows[rowCnt].proto := proto; rows[rowCnt].addr := addr;
  rows[rowCnt].port := port; rows[rowCnt].pid := pid; rows[rowCnt].listen := listen;
  Inc(rowCnt);
end;

var
  showAll: Boolean = False;

procedure CollectTcp4;
var sz, n, k: DWORD; buf: PByte; row: PTcpRow4;
begin
  sz := 0;
  if GetExtendedTcpTable(nil, @sz, False, AF_INET, TCP_TABLE_OWNER_PID_ALL, 0)
     <> ERROR_INSUFFICIENT_BUFFER then Exit;
  buf := GetMem(sz);
  try
    if GetExtendedTcpTable(buf, @sz, False, AF_INET, TCP_TABLE_OWNER_PID_ALL, 0) <> 0 then Exit;
    n := PDWORD(buf)^;
    if n > 0 then for k := 0 to n - 1 do
    begin
      row := PTcpRow4(buf + 4 + k * SizeOf(TcpRow4));
      if (row^.dwState = MIB_TCP_STATE_LISTEN) or showAll then
        Add('TCP', IP4(row^.dwLocalAddr), NPort(row^.dwLocalPort), row^.dwPid,
            row^.dwState = MIB_TCP_STATE_LISTEN);
    end;
  finally FreeMem(buf); end;
end;

procedure CollectTcp6;
var sz, n, k: DWORD; buf: PByte; row: PTcpRow6;
begin
  sz := 0;
  if GetExtendedTcpTable(nil, @sz, False, AF_INET6, TCP_TABLE_OWNER_PID_ALL, 0)
     <> ERROR_INSUFFICIENT_BUFFER then Exit;
  buf := GetMem(sz);
  try
    if GetExtendedTcpTable(buf, @sz, False, AF_INET6, TCP_TABLE_OWNER_PID_ALL, 0) <> 0 then Exit;
    n := PDWORD(buf)^;
    if n > 0 then for k := 0 to n - 1 do
    begin
      row := PTcpRow6(buf + 4 + k * SizeOf(TcpRow6));
      if (row^.dwState = MIB_TCP_STATE_LISTEN) or showAll then
        Add('TCP6', IP6(row^.ucLocalAddr), NPort(row^.dwLocalPort), row^.dwPid,
            row^.dwState = MIB_TCP_STATE_LISTEN);
    end;
  finally FreeMem(buf); end;
end;

procedure CollectUdp4;
var sz, n, k: DWORD; buf: PByte; row: PUdpRow4;
begin
  sz := 0;
  if GetExtendedUdpTable(nil, @sz, False, AF_INET, UDP_TABLE_OWNER_PID, 0)
     <> ERROR_INSUFFICIENT_BUFFER then Exit;
  buf := GetMem(sz);
  try
    if GetExtendedUdpTable(buf, @sz, False, AF_INET, UDP_TABLE_OWNER_PID, 0) <> 0 then Exit;
    n := PDWORD(buf)^;
    if n > 0 then for k := 0 to n - 1 do
    begin
      row := PUdpRow4(buf + 4 + k * SizeOf(UdpRow4));
      Add('UDP', IP4(row^.dwLocalAddr), NPort(row^.dwLocalPort), row^.dwPid, True);
    end;
  finally FreeMem(buf); end;
end;

procedure CollectUdp6;
var sz, n, k: DWORD; buf: PByte; row: PUdpRow6;
begin
  sz := 0;
  if GetExtendedUdpTable(nil, @sz, False, AF_INET6, UDP_TABLE_OWNER_PID, 0)
     <> ERROR_INSUFFICIENT_BUFFER then Exit;
  buf := GetMem(sz);
  try
    if GetExtendedUdpTable(buf, @sz, False, AF_INET6, UDP_TABLE_OWNER_PID, 0) <> 0 then Exit;
    n := PDWORD(buf)^;
    if n > 0 then for k := 0 to n - 1 do
    begin
      row := PUdpRow6(buf + 4 + k * SizeOf(UdpRow6));
      Add('UDP6', IP6(row^.ucLocalAddr), NPort(row^.dwLocalPort), row^.dwPid, True);
    end;
  finally FreeMem(buf); end;
end;

var
  i, j: Integer; tmp: TRow;
  ep, lbl: UnicodeString;
begin
  ConInit;
  if (ParamCount >= 1) and SameText(ParamStr(1), '/all') then showAll := True;

  CollectTcp4; CollectTcp6; CollectUdp4; CollectUdp6;

  // сортирай по порт, после протокол (insertion sort)
  for i := 1 to rowCnt - 1 do
  begin
    tmp := rows[i]; j := i - 1;
    while (j >= 0) and ((rows[j].port > tmp.port) or
          ((rows[j].port = tmp.port) and (rows[j].proto > tmp.proto))) do
    begin rows[j+1] := rows[j]; Dec(j); end;
    rows[j+1] := tmp;
  end;

  ConLn('Proto  Локален адрес              Порт   PID    Процес');
  ConLn('-----  ------------------------  -----  -----  --------------------');
  for i := 0 to rowCnt - 1 do
  begin
    ep := rows[i].addr;
    lbl := Known(rows[i].port);
    if lbl <> '' then lbl := '  (' + lbl + ')';
    ConLn(UnicodeString(Format('%-5s  %-24s  %5d  %5d  ',
      [string(rows[i].proto), string(ep), rows[i].port, rows[i].pid])) +
      ProcName(rows[i].pid) + lbl);
  end;
  ConLn('');
  if showAll then ep := 'listen + всички връзки' else ep := 'само listen/UDP';
  ConLn(UnicodeString(IntToStr(rowCnt)) + ' записа   (' + ep + ')');
end.

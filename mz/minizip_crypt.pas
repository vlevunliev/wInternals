unit minizip_crypt;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, zlib;

const
  CRC32TAB_SIZE = 256;

type
  uLong = Cardinal;
  
var
  crc_32_tab: array[0..CRC32TAB_SIZE-1] of uLong;

procedure init_keys(password: PAnsiChar; var pkeys: array of uLong);
function update_keys(var pkeys: array of uLong; c: Integer): Integer;
function decrypt_byte(var pkeys: array of uLong): Byte;
function zencode(var pkeys: array of uLong; c: Integer): Integer;
function zdecode(var pkeys: array of uLong; c: Integer): Integer;

implementation

const
  CRCPoly = $edb88320;

procedure make_crc_table;
var
  n, k: Integer;
  c: uLong;
begin
  for n := 0 to 255 do
  begin
    c := uLong(n);
    for k := 0 to 7 do
    begin
      if (c and 1) <> 0 then
        c := CRCPoly xor (c shr 1)
      else
        c := c shr 1;
    end;
    crc_32_tab[n] := c;
  end;
end;

function CRC32(c: uLong; b: Byte): uLong; inline;
begin
  Result := crc_32_tab[((c) xor (b)) and $ff] xor ((c) shr 8);
end;

procedure init_keys(password: PAnsiChar; var pkeys: array of uLong);
var
  c: Integer;
begin
  pkeys[0] := 305419896;
  pkeys[1] := 591751049;
  pkeys[2] := 878082192;
  
  while password^ <> #0 do
  begin
    c := Byte(password^);
    update_keys(pkeys, c);
    Inc(password);
  end;
end;

function update_keys(var pkeys: array of uLong; c: Integer): Integer;
begin
  pkeys[0] := CRC32(pkeys[0], Byte(c));
  pkeys[1] := pkeys[1] + (pkeys[0] and $000000ff);
  pkeys[1] := pkeys[1] * 134775813 + 1;
  pkeys[2] := CRC32(pkeys[2], Byte(pkeys[1] shr 24));
  Result := c;
end;

function decrypt_byte(var pkeys: array of uLong): Byte;
var
  temp: Word;
begin
  temp := Word(pkeys[2]) or 2;
  Result := Byte(((temp * (temp xor 1)) shr 8) and $ff);
end;

function zencode(var pkeys: array of uLong; c: Integer): Integer;
var
  t: Integer;
begin
  t := decrypt_byte(pkeys);
  update_keys(pkeys, c);
  Result := t xor c;
end;

{ обратното на zencode: ключовете се въртят с ЯВНИЯ байт }
function zdecode(var pkeys: array of uLong; c: Integer): Integer;
begin
  Result := decrypt_byte(pkeys) xor Byte(c);
  update_keys(pkeys, Result);
end;

initialization
  make_crc_table;

end.

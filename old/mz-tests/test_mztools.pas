program test_mztools;

{$mode objfpc}{$H+}

uses
  SysUtils, mztools, zlibpas;

var
  nRecovered, bytesRecovered: Cardinal;
  err: Integer;
begin
  WriteLn('MiniZip Tools - ZIP Repair Utility');
  WriteLn('===================================');
  WriteLn;
  
  if ParamCount < 2 then
  begin
    WriteLn('Usage: test_mztools <damaged.zip> <repaired.zip>');
    WriteLn;
    WriteLn('This tool attempts to repair a damaged ZIP archive by:');
    WriteLn('  1. Scanning for valid file entries');
    WriteLn('  2. Rebuilding the central directory');
    WriteLn('  3. Creating a new valid ZIP file');
    Halt(1);
  end;
  
  WriteLn('Input file:  ', ParamStr(1));
  WriteLn('Output file: ', ParamStr(2));
  WriteLn('Temp file:   ', ParamStr(2) + '.tmp');
  WriteLn;
  WriteLn('Repairing...');
  
  nRecovered := 0;
  bytesRecovered := 0;
  
  err := unzRepair(
    PAnsiChar(AnsiString(ParamStr(1))),
    PAnsiChar(AnsiString(ParamStr(2))),
    PAnsiChar(AnsiString(ParamStr(2) + '.tmp')),
    @nRecovered,
    @bytesRecovered
  );
  
  WriteLn;
  
  case err of
    Z_OK:
      begin
        WriteLn('SUCCESS!');
        WriteLn('  Recovered entries: ', nRecovered);
        WriteLn('  Recovered bytes:   ', bytesRecovered);
        WriteLn;
        WriteLn('Repaired ZIP file saved to: ', ParamStr(2));
      end;
    Z_ERRNO:
      WriteLn('ERROR: File I/O error');
    Z_STREAM_ERROR:
      WriteLn('ERROR: Cannot open input or output file');
    Z_MEM_ERROR:
      WriteLn('ERROR: Out of memory');
  else
    WriteLn('ERROR: Unknown error (', err, ')');
  end;
  
  if err = Z_OK then
    Halt(0)
  else
    Halt(1);
end.

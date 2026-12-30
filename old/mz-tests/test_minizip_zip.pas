program test_minizip_zip;

{$mode objfpc}{$H+}

uses
  SysUtils, minizip_zip, zlibpas;

procedure CreateTestZip;
var
  zf: zipFile;
  zipfi: TZipFileInfo;
  err: Integer;
  content: AnsiString;
begin
  WriteLn('Creating test.zip...');
  
  zf := zipOpen('test.zip', APPEND_STATUS_CREATE);
  if zf = nil then
  begin
    WriteLn('Error: Cannot create test.zip');
    Exit;
  end;
  
  try
    FillChar(zipfi, SizeOf(zipfi), 0);
    with zipfi.tmz_date do
    begin
      tm_sec := 0;
      tm_min := 30;
      tm_hour := 14;
      tm_mday := 15;
      tm_mon := 10;
      tm_year := 2024;
    end;
    zipfi.external_fa := 0;
    
    WriteLn('Adding file1.txt...');
    err := zipOpenNewFileInZip(zf, 'file1.txt', @zipfi, nil, 0, nil, 0, 
                               'First test file', Z_DEFLATED, Z_DEFAULT_COMPRESSION);
    if err <> ZIP_OK then
    begin
      WriteLn('Error opening file1.txt in zip');
      Exit;
    end;
    
    content := 'This is the content of file1.txt' + LineEnding +
               'It has multiple lines.' + LineEnding +
               'Created by minizip Pascal translation.';
    err := zipWriteInFileInZip(zf, PChar(content), Length(content));
    if err <> ZIP_OK then
    begin
      WriteLn('Error writing file1.txt');
      Exit;
    end;
    
    err := zipCloseFileInZip(zf);
    if err <> ZIP_OK then
    begin
      WriteLn('Error closing file1.txt');
      Exit;
    end;
    
    WriteLn('Adding file2.txt...');
    err := zipOpenNewFileInZip(zf, 'file2.txt', @zipfi, nil, 0, nil, 0,
                               'Second test file', Z_DEFLATED, Z_BEST_COMPRESSION);
    if err <> ZIP_OK then
    begin
      WriteLn('Error opening file2.txt in zip');
      Exit;
    end;
    
    content := 'Second file content here.' + LineEnding +
               'Using maximum compression.';
    err := zipWriteInFileInZip(zf, PChar(content), Length(content));
    if err <> ZIP_OK then
    begin
      WriteLn('Error writing file2.txt');
      Exit;
    end;
    
    err := zipCloseFileInZip(zf);
    if err <> ZIP_OK then
    begin
      WriteLn('Error closing file2.txt');
      Exit;
    end;
    
    WriteLn('Adding subfolder/file3.txt...');
    err := zipOpenNewFileInZip(zf, 'subfolder/file3.txt', @zipfi, nil, 0, nil, 0,
                               'File in subfolder', Z_DEFLATED, Z_DEFAULT_COMPRESSION);
    if err <> ZIP_OK then
    begin
      WriteLn('Error opening subfolder/file3.txt in zip');
      Exit;
    end;
    
    content := 'File in a subdirectory.';
    err := zipWriteInFileInZip(zf, PChar(content), Length(content));
    if err <> ZIP_OK then
    begin
      WriteLn('Error writing subfolder/file3.txt');
      Exit;
    end;
    
    err := zipCloseFileInZip(zf);
    if err <> ZIP_OK then
    begin
      WriteLn('Error closing subfolder/file3.txt');
      Exit;
    end;
    
    WriteLn('All files added successfully!');
    
  finally
    err := zipClose(zf, 'Test ZIP created by minizip Pascal');
    if err <> ZIP_OK then
      WriteLn('Error closing ZIP file')
    else
      WriteLn('test.zip created successfully!');
  end;
end;

procedure AddFileToZip(const zipFilename, fileToAdd, filenameInZip: string);
var
  zf: zipFile;
  zipfi: TZipFileInfo;
  err: Integer;
  f: File;
  buffer: array[0..8191] of Byte;
  bytesRead: Integer;
begin
  WriteLn('Adding ', fileToAdd, ' to ', zipFilename, '...');
  
  if not FileExists(fileToAdd) then
  begin
    WriteLn('Error: File ', fileToAdd, ' does not exist');
    Exit;
  end;
  
  zf := zipOpen(PChar(zipFilename), APPEND_STATUS_ADDINZIP);
  if zf = nil then
  begin
    WriteLn('Error: Cannot open ', zipFilename);
    Exit;
  end;
  
  try
    FillChar(zipfi, SizeOf(zipfi), 0);
    with zipfi.tmz_date do
    begin
      tm_sec := 0;
      tm_min := 0;
      tm_hour := 12;
      tm_mday := 15;
      tm_mon := 10;
      tm_year := 2024;
    end;
    
    err := zipOpenNewFileInZip(zf, PChar(filenameInZip), @zipfi, nil, 0, nil, 0,
                               nil, Z_DEFLATED, Z_DEFAULT_COMPRESSION);
    if err <> ZIP_OK then
    begin
      WriteLn('Error opening ', filenameInZip, ' in zip');
      Exit;
    end;
    
    AssignFile(f, fileToAdd);
    Reset(f, 1);
    try
      while not Eof(f) do
      begin
        BlockRead(f, buffer, SizeOf(buffer), bytesRead);
        if bytesRead > 0 then
        begin
          err := zipWriteInFileInZip(zf, @buffer[0], bytesRead);
          if err <> ZIP_OK then
          begin
            WriteLn('Error writing data');
            Break;
          end;
        end;
      end;
    finally
      CloseFile(f);
    end;
    
    err := zipCloseFileInZip(zf);
    if err <> ZIP_OK then
      WriteLn('Error closing file in zip');
      
  finally
    err := zipClose(zf, nil);
    if err <> ZIP_OK then
      WriteLn('Error closing ZIP')
    else
      WriteLn('File added successfully!');
  end;
end;

begin
  WriteLn('=== minizip ZIP Creation Test ===');
  WriteLn;
  
  CreateTestZip;
  WriteLn;
  
  WriteLn('Done!');
  ReadLn;
end.

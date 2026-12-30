program test_minizip_unzip;

{$mode objfpc}{$H+}

uses
  SysUtils, minizip_unzip, minizip_ioapi, zlibpas;

procedure ListZipContents(const zipFilename: string);
var
  uf: unzFile;
  gi: unz_global_info;
  fi: unz_file_info;
  err: Integer;
  i: uLong;
  filename: array[0..255] of Char;
  comment: array[0..255] of Char;
begin
  WriteLn('=== ZIP Contents: ', zipFilename, ' ===');
  WriteLn;
  
  uf := unzOpen(PChar(zipFilename));
  if uf = nil then
  begin
    WriteLn('Error: Cannot open ', zipFilename);
    Exit;
  end;
  
  try
    err := unzGetGlobalInfo(uf, gi);
    if err <> UNZ_OK then
    begin
      WriteLn('Error getting global info');
      Exit;
    end;
    
    WriteLn('Number of entries: ', gi.number_entry);
    WriteLn;
    
    for i := 0 to gi.number_entry - 1 do
    begin
      err := unzGetCurrentFileInfo(uf, fi, @filename[0], SizeOf(filename),
                                    nil, 0, @comment[0], SizeOf(comment));
      if err <> UNZ_OK then
      begin
        WriteLn('Error getting file info');
        Break;
      end;
      
      WriteLn('File: ', filename);
      WriteLn('  Compressed size: ', fi.compressed_size, ' bytes');
      WriteLn('  Uncompressed size: ', fi.uncompressed_size, ' bytes');
      WriteLn('  Compression method: ', fi.compression_method);
      if comment[0] <> #0 then
        WriteLn('  Comment: ', comment);
      WriteLn;
      
      if (i + 1) < gi.number_entry then
      begin
        err := unzGoToNextFile(uf);
        if err <> UNZ_OK then
        begin
          WriteLn('Error going to next file');
          Break;
        end;
      end;
    end;
    
  finally
    unzClose(uf);
  end;
end;

procedure ExtractFile(const zipFilename, fileToExtract, destFilename: string);
var
  uf: unzFile;
  err: Integer;
  fi: unz_file_info;
  filename: array[0..255] of Char;
  buffer: array[0..8191] of Byte;
  bytesRead: Integer;
  f: File;
begin
  WriteLn('Extracting "', fileToExtract, '" from ', zipFilename, '...');
  
  uf := unzOpen(PChar(zipFilename));
  if uf = nil then
  begin
    WriteLn('Error: Cannot open ', zipFilename);
    Exit;
  end;
  
  try
    err := unzLocateFile(uf, PChar(fileToExtract), 0);
    if err <> UNZ_OK then
    begin
      WriteLn('Error: File "', fileToExtract, '" not found in archive');
      Exit;
    end;
    
    err := unzGetCurrentFileInfo(uf, fi, @filename[0], SizeOf(filename), nil, 0, nil, 0);
    if err <> UNZ_OK then
    begin
      WriteLn('Error getting file info');
      Exit;
    end;
    
    WriteLn('Found: ', filename);
    WriteLn('Uncompressed size: ', fi.uncompressed_size, ' bytes');
    
    err := unzOpenCurrentFile(uf);
    if err <> UNZ_OK then
    begin
      WriteLn('Error opening file in ZIP');
      Exit;
    end;
    
    AssignFile(f, destFilename);
    Rewrite(f, 1);
    try
      repeat
        bytesRead := unzReadCurrentFile(uf, @buffer[0], SizeOf(buffer));
        if bytesRead > 0 then
          BlockWrite(f, buffer, bytesRead);
      until bytesRead <= 0;
      
      if bytesRead < 0 then
        WriteLn('Error reading file: ', bytesRead)
      else
        WriteLn('Extracted to: ', destFilename);
        
    finally
      CloseFile(f);
    end;
    
    unzCloseCurrentFile(uf);
    
  finally
    unzClose(uf);
  end;
end;

procedure ExtractAll(const zipFilename, destDir: string);
var
  uf: unzFile;
  gi: unz_global_info;
  fi: unz_file_info;
  err: Integer;
  i: uLong;
  filename: array[0..255] of Char;
  buffer: array[0..8191] of Byte;
  bytesRead: Integer;
  f: File;
  destPath: string;
begin
  WriteLn('Extracting all files from ', zipFilename, ' to ', destDir);
  WriteLn;
  
  if not DirectoryExists(destDir) then
    ForceDirectories(destDir);
  
  uf := unzOpen(PChar(zipFilename));
  if uf = nil then
  begin
    WriteLn('Error: Cannot open ', zipFilename);
    Exit;
  end;
  
  try
    err := unzGetGlobalInfo(uf, gi);
    if err <> UNZ_OK then
    begin
      WriteLn('Error getting global info');
      Exit;
    end;
    
    for i := 0 to gi.number_entry - 1 do
    begin
      err := unzGetCurrentFileInfo(uf, fi, @filename[0], SizeOf(filename), nil, 0, nil, 0);
      if err <> UNZ_OK then
      begin
        WriteLn('Error getting file info');
        Break;
      end;
      
      WriteLn('Extracting: ', filename);
      
      destPath := IncludeTrailingPathDelimiter(destDir) + filename;
      
      // Create directory if needed
      ForceDirectories(ExtractFileDir(destPath));
      
      err := unzOpenCurrentFile(uf);
      if err <> UNZ_OK then
      begin
        WriteLn('  Error opening file');
        Continue;
      end;
      
      AssignFile(f, destPath);
      Rewrite(f, 1);
      try
        repeat
          bytesRead := unzReadCurrentFile(uf, @buffer[0], SizeOf(buffer));
          if bytesRead > 0 then
            BlockWrite(f, buffer, bytesRead);
        until bytesRead <= 0;
        
        if bytesRead < 0 then
          WriteLn('  Error reading: ', bytesRead)
        else
          WriteLn('  OK');
          
      finally
        CloseFile(f);
      end;
      
      unzCloseCurrentFile(uf);
      
      if (i + 1) < gi.number_entry then
        unzGoToNextFile(uf);
    end;
    
    WriteLn;
    WriteLn('Extraction complete!');
    
  finally
    unzClose(uf);
  end;
end;

var
  zipFile: string;
begin
  WriteLn('=== minizip UNZIP Test ===');
  WriteLn;
  
  zipFile := 'test.zip';
  
  if not FileExists(zipFile) then
  begin
    WriteLn('Error: ', zipFile, ' not found');
    WriteLn('Please run test_minizip_zip first to create it');
    ReadLn;
    Exit;
  end;
  
  // Test 1: List contents
  ListZipContents(zipFile);
  
  WriteLn('Press Enter to extract a file...');
  ReadLn;
  
  // Test 2: Extract single file
  ExtractFile(zipFile, 'file1.txt', 'extracted_file1.txt');
  WriteLn;
  
  WriteLn('Press Enter to extract all files...');
  ReadLn;
  
  // Test 3: Extract all
  ExtractAll(zipFile, 'extracted');
  
  WriteLn;
  WriteLn('Done!');
  ReadLn;
end.

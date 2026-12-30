program zip_example;

{$mode objfpc}{$H+}

uses
  SysUtils, Classes, zlibwapi;

// Помощна функция за добавяне на файл в ZIP архив
function AddFileToZip(zf: zipFile; const FileName: String; const ZipPath: String): Boolean;
var
  fileInfo: zip_fileinfo;
  fs: TFileStream;
  buffer: array[0..8191] of Byte;
  bytesRead: Integer;
  ret: Integer;
begin
  Result := False;
  
  if not FileExists(FileName) then
  begin
    WriteLn('File not found: ', FileName);
    Exit;
  end;
  
  // Подготовка на информацията за файла
  FillChar(fileInfo, SizeOf(fileInfo), 0);
  
  // Отваряне на нов файл в ZIP-а
  ret := zipOpenNewFileInZip(zf, PAnsiChar(AnsiString(ZipPath)), @fileInfo,
                             nil, 0, nil, 0, nil,
                             Z_DEFLATED, Z_DEFAULT_COMPRESSION);
  
  if ret <> ZIP_OK then
  begin
    WriteLn('Failed to add file to ZIP: ', ZipPath);
    Exit;
  end;
  
  try
    // Отваряне и четене на файла
    fs := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
    try
      repeat
        bytesRead := fs.Read(buffer, SizeOf(buffer));
        if bytesRead > 0 then
        begin
          ret := zipWriteInFileInZip(zf, @buffer[0], bytesRead);
          if ret <> ZIP_OK then
          begin
            WriteLn('Error writing to ZIP');
            Exit;
          end;
        end;
      until bytesRead = 0;
      
      Result := True;
      WriteLn('  Added: ', ZipPath, ' (', fs.Size, ' bytes)');
    finally
      fs.Free;
    end;
  finally
    zipCloseFileInZip(zf);
  end;
end;

// Помощна функция за извличане на файл от ZIP архив
function ExtractFileFromZip(uf: unzFile; const OutputPath: String): Boolean;
var
  fs: TFileStream;
  buffer: array[0..8191] of Byte;
  bytesRead: Integer;
  ret: Integer;
  outputDir: String;
begin
  Result := False;
  
  // Създаване на директория ако е необходимо
  outputDir := ExtractFilePath(OutputPath);
  if (outputDir <> '') and not DirectoryExists(outputDir) then
    ForceDirectories(outputDir);
  
  ret := unzOpenCurrentFile(uf);
  if ret <> UNZ_OK then
  begin
    WriteLn('Failed to open file in ZIP');
    Exit;
  end;
  
  try
    fs := TFileStream.Create(OutputPath, fmCreate);
    try
      repeat
        bytesRead := unzReadCurrentFile(uf, @buffer[0], SizeOf(buffer));
        if bytesRead > 0 then
          fs.Write(buffer, bytesRead)
        else if bytesRead < 0 then
        begin
          WriteLn('Error reading from ZIP');
          Exit;
        end;
      until bytesRead = 0;
      
      Result := True;
      WriteLn('  Extracted: ', OutputPath, ' (', fs.Size, ' bytes)');
    finally
      fs.Free;
    end;
  finally
    unzCloseCurrentFile(uf);
  end;
end;

// Създаване на ZIP архив
procedure CreateZipArchive(const ZipFileName: String; const FilesToAdd: array of String);
var
  zf: zipFile;
  i: Integer;
  zipPath: String;
begin
  WriteLn('Creating ZIP archive: ', ZipFileName);
  
  zf := zipOpen(PAnsiChar(AnsiString(ZipFileName)), APPEND_STATUS_CREATE);
  if zf = nil then
  begin
    WriteLn('ERROR: Failed to create ZIP file');
    Exit;
  end;
  
  try
    for i := 0 to High(FilesToAdd) do
    begin
      // Използваме само името на файла за път в ZIP-а
      zipPath := ExtractFileName(FilesToAdd[i]);
      AddFileToZip(zf, FilesToAdd[i], zipPath);
    end;
    
    WriteLn('ZIP archive created successfully');
  finally
    zipClose(zf, nil);
  end;
end;

// Извличане на всички файлове от ZIP архив
procedure ExtractZipArchive(const ZipFileName: String; const OutputDir: String);
var
  uf: unzFile;
  globalInfo: unz_global_info;
  fileInfo: unz_file_info;
  filename: array[0..511] of AnsiChar;
  ret: Integer;
  i: Integer;
  outputPath: String;
begin
  WriteLn('Extracting ZIP archive: ', ZipFileName);
  
  if not FileExists(ZipFileName) then
  begin
    WriteLn('ERROR: ZIP file not found');
    Exit;
  end;
  
  uf := unzOpen(PAnsiChar(AnsiString(ZipFileName)));
  if uf = nil then
  begin
    WriteLn('ERROR: Failed to open ZIP file');
    Exit;
  end;
  
  try
    // Получаване на информация за архива
    ret := unzGetGlobalInfo(uf, @globalInfo);
    if ret <> UNZ_OK then
    begin
      WriteLn('ERROR: Failed to get ZIP info');
      Exit;
    end;
    
    WriteLn('Files in archive: ', globalInfo.number_entry);
    
    // Създаване на изходна директория
    if not DirectoryExists(OutputDir) then
      ForceDirectories(OutputDir);
    
    // Обхождане на всички файлове
    ret := unzGoToFirstFile(uf);
    i := 0;
    while ret = UNZ_OK do
    begin
      Inc(i);
      
      // Получаване на информация за текущия файл
      ret := unzGetCurrentFileInfo(uf, @fileInfo, @filename[0], 
                                    SizeOf(filename), nil, 0, nil, 0);
      if ret = UNZ_OK then
      begin
        outputPath := IncludeTrailingPathDelimiter(OutputDir) + 
                     String(PAnsiChar(@filename[0]));
        
        WriteLn(Format('[%d/%d]', [i, globalInfo.number_entry]));
        ExtractFileFromZip(uf, outputPath);
      end;
      
      ret := unzGoToNextFile(uf);
    end;
    
    WriteLn('Extraction completed');
  finally
    unzClose(uf);
  end;
end;

// Показване на съдържанието на ZIP архив
procedure ListZipContents(const ZipFileName: String);
var
  uf: unzFile;
  globalInfo: unz_global_info;
  fileInfo: unz_file_info;
  filename: array[0..511] of AnsiChar;
  ret: Integer;
  totalSize, totalCompressed: QWord;
begin
  WriteLn('Listing contents of: ', ZipFileName);
  WriteLn;
  
  if not FileExists(ZipFileName) then
  begin
    WriteLn('ERROR: ZIP file not found');
    Exit;
  end;
  
  uf := unzOpen(PAnsiChar(AnsiString(ZipFileName)));
  if uf = nil then
  begin
    WriteLn('ERROR: Failed to open ZIP file');
    Exit;
  end;
  
  try
    ret := unzGetGlobalInfo(uf, @globalInfo);
    if ret <> UNZ_OK then
    begin
      WriteLn('ERROR: Failed to get ZIP info');
      Exit;
    end;
    
    WriteLn('Total files: ', globalInfo.number_entry);
    WriteLn;
    WriteLn('Filename                                  Size      Compressed  Ratio');
    WriteLn('------------------------------------------------------------------------');
    
    totalSize := 0;
    totalCompressed := 0;
    
    ret := unzGoToFirstFile(uf);
    while ret = UNZ_OK do
    begin
      ret := unzGetCurrentFileInfo(uf, @fileInfo, @filename[0], 
                                    SizeOf(filename), nil, 0, nil, 0);
      if ret = UNZ_OK then
      begin
        totalSize := totalSize + fileInfo.uncompressed_size;
        totalCompressed := totalCompressed + fileInfo.compressed_size;
        
        WriteLn(Format('%-40s %10d  %10d  %5.1f%%',
          [String(PAnsiChar(@filename[0])),
           fileInfo.uncompressed_size,
           fileInfo.compressed_size,
           (1 - fileInfo.compressed_size / fileInfo.uncompressed_size) * 100]));
      end;
      
      ret := unzGoToNextFile(uf);
    end;
    
    WriteLn('------------------------------------------------------------------------');
    WriteLn(Format('Total:                                   %10d  %10d  %5.1f%%',
      [totalSize, totalCompressed, (1 - totalCompressed / totalSize) * 100]));
  finally
    unzClose(uf);
  end;
end;

// Демо функция
procedure Demo;
var
  testFiles: array[0..2] of String;
begin
  WriteLn('=== ZIP Archive Demo ===');
  WriteLn;
  
  // Създаване на тестови файлове
  WriteLn('Creating test files...');
  testFiles[0] := 'test1.txt';
  testFiles[1] := 'test2.txt';
  testFiles[2] := 'test3.txt';
  
  with TStringList.Create do
  try
    Text := 'This is test file 1' + LineEnding + 'With multiple lines';
    SaveToFile(testFiles[0]);
    
    Text := 'Test file 2 content' + LineEnding + 'Some more data here';
    SaveToFile(testFiles[1]);
    
    Text := 'Third test file' + LineEnding + 'Different content' + LineEnding + 'Even more lines';
    SaveToFile(testFiles[2]);
  finally
    Free;
  end;
  WriteLn('Test files created');
  WriteLn;
  
  // Създаване на ZIP архив
  CreateZipArchive('demo.zip', testFiles);
  WriteLn;
  
  // Показване на съдържанието
  ListZipContents('demo.zip');
  WriteLn;
  
  // Извличане
  ExtractZipArchive('demo.zip', 'extracted');
  WriteLn;
  
  WriteLn('Demo completed!');
end;

var
  version: PAnsiChar;

begin
  WriteLn('ZIP Archive Example');
  WriteLn('===================');
  WriteLn;
  
  // Зареждане на библиотеката
  if not LoadZLibWAPI then
  begin
    WriteLn('ERROR: Failed to load zlibwapi.dll');
    WriteLn('Make sure zlibwapi.dll is in the same folder or in system PATH');
    ReadLn;
    Exit;
  end;
  
  version := zlibVersion();
  WriteLn('Using zlib version: ', version);
  WriteLn;
  
  try
    Demo;
  finally
    UnloadZLibWAPI;
    WriteLn;
    WriteLn('Press Enter to exit...');
    ReadLn;
  end;
end.

program zlibwapi_test;

{$mode objfpc}{$H+}

uses
  SysUtils, zlibwapi;

procedure TestBasicCompression;
var
  source: array[0..255] of Byte;
  dest: array[0..511] of Byte;
  sourceLen, destLen: Cardinal;
  i: Integer;
  ret: Integer;
begin
  WriteLn('=== Test 1: Basic Compression ===');
  
  // Подготовка на входни данни
  sourceLen := 256;
  for i := 0 to 255 do
    source[i] := i;
  
  destLen := 512;
  
  // Компресиране
  ret := compress(@dest[0], destLen, @source[0], sourceLen);
  if ret = Z_OK then
  begin
    WriteLn('Compression successful!');
    WriteLn('Original size: ', sourceLen, ' bytes');
    WriteLn('Compressed size: ', destLen, ' bytes');
    WriteLn('Compression ratio: ', (100 - (destLen * 100 div sourceLen)), '%');
  end
  else
    WriteLn('Compression failed with error: ', ret);
  
  WriteLn;
end;

procedure TestDecompression;
var
  source: array[0..255] of Byte;
  compressed: array[0..511] of Byte;
  decompressed: array[0..255] of Byte;
  sourceLen, compLen, decompLen: Cardinal;
  i: Integer;
  ret: Integer;
  match: Boolean;
begin
  WriteLn('=== Test 2: Compression + Decompression ===');
  
  // Подготовка на входни данни
  sourceLen := 256;
  for i := 0 to 255 do
    source[i] := (i * 7) mod 256;
  
  compLen := 512;
  
  // Компресиране
  ret := compress2(@compressed[0], compLen, @source[0], sourceLen, Z_BEST_COMPRESSION);
  if ret = Z_OK then
  begin
    WriteLn('Compression OK');
    WriteLn('Original: ', sourceLen, ' bytes, Compressed: ', compLen, ' bytes');
    
    // Декомпресиране
    decompLen := 256;
    ret := uncompress(@decompressed[0], decompLen, @compressed[0], compLen);
    
    if ret = Z_OK then
    begin
      WriteLn('Decompression OK');
      WriteLn('Decompressed size: ', decompLen, ' bytes');
      
      // Проверка дали данните са еднакви
      match := True;
      if decompLen = sourceLen then
      begin
        for i := 0 to Integer(sourceLen) - 1 do
          if source[i] <> decompressed[i] then
          begin
            match := False;
            Break;
          end;
      end
      else
        match := False;
      
      if match then
        WriteLn('Data matches - SUCCESS!')
      else
        WriteLn('Data mismatch - FAILED!');
    end
    else
      WriteLn('Decompression failed with error: ', ret);
  end
  else
    WriteLn('Compression failed with error: ', ret);
  
  WriteLn;
end;

procedure TestCRC32;
var
  data: AnsiString;
  crc: Cardinal;
begin
  WriteLn('=== Test 3: CRC32 ===');
  
  data := 'Hello, World!';
  crc := crc32(0, PBytef(PAnsiChar(data)), Length(data));
  
  WriteLn('Data: "', data, '"');
  WriteLn('CRC32: $', IntToHex(crc, 8));
  WriteLn;
end;

procedure TestAdler32;
var
  data: AnsiString;
  adler: Cardinal;
begin
  WriteLn('=== Test 4: Adler32 ===');
  
  data := 'Hello, World!';
  adler := adler32(1, PBytef(PAnsiChar(data)), Length(data));
  
  WriteLn('Data: "', data, '"');
  WriteLn('Adler32: $', IntToHex(adler, 8));
  WriteLn;
end;

procedure TestGzFile;
var
  f: gzFile;
  testData: AnsiString;
  buffer: array[0..255] of AnsiChar;
  ret: Integer;
begin
  WriteLn('=== Test 5: GZ File Operations ===');
  
  testData := 'This is a test string for gzip compression.' + LineEnding +
              'It contains multiple lines.' + LineEnding +
              'And some repeated data data data.' + LineEnding;
  
  // Записване в gz файл
  f := gzopen('test.gz', 'wb');
  if f <> nil then
  begin
    ret := gzwrite(f, PAnsiChar(testData), Length(testData));
    WriteLn('Written ', ret, ' bytes to test.gz');
    gzclose(f);
    
    // Четене от gz файл
    f := gzopen('test.gz', 'rb');
    if f <> nil then
    begin
      FillChar(buffer, SizeOf(buffer), 0);
      ret := gzread(f, @buffer[0], SizeOf(buffer) - 1);
      WriteLn('Read ', ret, ' bytes from test.gz');
      
      if ret > 0 then
      begin
        buffer[ret] := #0;
        WriteLn('Content:');
        WriteLn(buffer);
      end;
      
      gzclose(f);
    end
    else
      WriteLn('Failed to open test.gz for reading');
  end
  else
    WriteLn('Failed to open test.gz for writing');
  
  WriteLn;
end;

procedure TestZipOperations;
var
  zf: zipFile;
  uf: unzFile;
  fileInfo: zip_fileinfo;
  unzInfo: unz_global_info;
  unzFileInfo: unz_file_info;
  ret: Integer;
  testData: AnsiString;
  buffer: array[0..255] of AnsiChar;
  filename: array[0..255] of AnsiChar;
begin
  WriteLn('=== Test 6: ZIP Operations ===');
  
  // Създаване на ZIP архив
  FillChar(fileInfo, SizeOf(fileInfo), 0);
  testData := 'Test content for ZIP file!';
  
  zf := zipOpen('test.zip', APPEND_STATUS_CREATE);
  if zf <> nil then
  begin
    ret := zipOpenNewFileInZip(zf, 'testfile.txt', @fileInfo, nil, 0, nil, 0, nil, Z_DEFLATED, Z_DEFAULT_COMPRESSION);
    if ret = ZIP_OK then
    begin
      ret := zipWriteInFileInZip(zf, PAnsiChar(testData), Length(testData));
      WriteLn('Written ', Length(testData), ' bytes to ZIP');
      zipCloseFileInZip(zf);
    end
    else
      WriteLn('Failed to add file to ZIP: ', ret);
    
    zipClose(zf, nil);
    WriteLn('ZIP file created: test.zip');
  end
  else
    WriteLn('Failed to create ZIP file');
  
  // Четене от ZIP архив
  uf := unzOpen('test.zip');
  if uf <> nil then
  begin
    ret := unzGetGlobalInfo(uf, unzInfo);
    if ret = UNZ_OK then
      WriteLn('ZIP contains ', unzInfo.number_entry, ' file(s)');
    
    ret := unzGoToFirstFile(uf);
    if ret = UNZ_OK then
    begin
      ret := unzGetCurrentFileInfo(uf, unzFileInfo, @filename[0], SizeOf(filename), nil, 0, nil, 0);
      if ret = UNZ_OK then
      begin
        WriteLn('File: ', PAnsiChar(@filename[0]));
        WriteLn('Compressed size: ', unzFileInfo.compressed_size);
        WriteLn('Uncompressed size: ', unzFileInfo.uncompressed_size);
        
        ret := unzOpenCurrentFile(uf);
        if ret = UNZ_OK then
        begin
          FillChar(buffer, SizeOf(buffer), 0);
          ret := unzReadCurrentFile(uf, @buffer[0], SizeOf(buffer) - 1);
          if ret > 0 then
          begin
            buffer[ret] := #0;
            WriteLn('Content: ', PAnsiChar(@buffer[0]));
          end;
          unzCloseCurrentFile(uf);
        end;
      end;
    end;
    
    unzClose(uf);
  end
  else
    WriteLn('Failed to open ZIP file for reading');
  
  WriteLn;
end;

procedure TestStreamCompression;
var
  strm: z_stream;
  input: AnsiString;
  output: array[0..511] of Byte;
  ret: Integer;
  have: Cardinal;
begin
  WriteLn('=== Test 7: Stream Compression (Low-Level API) ===');
  
  input := 'This is a test of stream compression using the low-level deflate API. ' +
           'It allows for more control over the compression process.';
  
  FillChar(strm, SizeOf(strm), 0);
  strm.zalloc := nil;
  strm.zfree := nil;
  strm.opaque := nil;
  
  ret := deflateInit(strm, Z_DEFAULT_COMPRESSION);
  if ret <> Z_OK then
  begin
    WriteLn('deflateInit failed: ', ret);
    Exit;
  end;
  
  strm.avail_in := Length(input);
  strm.next_in := PBytef(PAnsiChar(input));
  strm.avail_out := SizeOf(output);
  strm.next_out := @output[0];
  
  ret := deflate(strm, Z_FINISH);
  if ret <> Z_STREAM_END then
  begin
    WriteLn('deflate failed: ', ret);
    deflateEnd(strm);
    Exit;
  end;
  
  have := SizeOf(output) - strm.avail_out;
  
  WriteLn('Original size: ', Length(input), ' bytes');
  WriteLn('Compressed size: ', have, ' bytes');
  WriteLn('Compression ratio: ', (100 - (have * 100 div Cardinal(Length(input)))), '%');
  
  deflateEnd(strm);
  WriteLn;
end;

var
  version: PAnsiChar;

begin
  WriteLn('zlibwapi.dll Pascal Wrapper Test');
  WriteLn('=================================');
  WriteLn;
  
  // Зареждане на библиотеката
  if not LoadZLibWAPI then
  begin
    WriteLn('ERROR: Failed to load zlibwapi.dll');
    WriteLn('Make sure zlibwapi.dll is in the same folder or in system PATH');
    ReadLn;
    Exit;
  end;
  
  WriteLn('zlibwapi.dll loaded successfully');
  
  // Показване на версията
  version := zlibVersion();
  WriteLn('zlib version: ', version);
  WriteLn;
  
  try
    // Изпълняване на тестовете
    TestBasicCompression;
    TestDecompression;
    TestCRC32;
    TestAdler32;
    TestGzFile;
    TestZipOperations;
    TestStreamCompression;
    
    WriteLn('All tests completed!');
  finally
    UnloadZLibWAPI;
    WriteLn;
    WriteLn('Press Enter to exit...');
    ReadLn;
  end;
end.

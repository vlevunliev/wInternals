(* mztools.pas -- Additional tools for Minizip
 * Pascal translation of mztools.c
 * Code: Xavier Roche '2004
 * Pascal translation: 2025
 * License: Same as ZLIB (www.gzip.org)
 *)

unit mztools;

{$mode objfpc}{$H+}

interface

uses
  zlibpas;

// Repair a damaged ZIP file
function unzRepair(const filename: PAnsiChar; 
                   const fileOut: PAnsiChar;
                   const fileOutTmp: PAnsiChar;
                   nRecovered: PCardinal;
                   bytesRecovered: PCardinal): Integer;

implementation

uses
  SysUtils;

// Helper macros for reading little-endian data
function READ_8(p: PByte): Byte; inline;
begin
  Result := p^;
end;

function READ_16(p: PByte): Word; inline;
begin
  Result := p^ or (Word(PByte(PtrUInt(p) + 1)^) shl 8);
end;

function READ_32(p: PByte): Cardinal; inline;
begin
  Result := READ_16(p) or (Cardinal(READ_16(PByte(PtrUInt(p) + 2))) shl 16);
end;

// Helper procedures for writing little-endian data
procedure WRITE_8(buff: PByte; n: Byte); inline;
begin
  buff^ := n and $FF;
end;

procedure WRITE_16(buff: PByte; n: Word); inline;
begin
  WRITE_8(buff, Byte(n));
  WRITE_8(PByte(PtrUInt(buff) + 1), Byte(n shr 8));
end;

procedure WRITE_32(buff: PByte; n: Cardinal); inline;
begin
  WRITE_16(buff, Word(n and $FFFF));
  WRITE_16(PByte(PtrUInt(buff) + 2), Word(n shr 16));
end;

function unzRepair(const filename: PAnsiChar;
                   const fileOut: PAnsiChar;
                   const fileOutTmp: PAnsiChar;
                   nRecovered: PCardinal;
                   bytesRecovered: PCardinal): Integer;
var
  err: Integer;
  fpZip, fpOut, fpOutCD: File;
  entries: Integer;
  totalBytes: Cardinal;
  header: array[0..45] of Byte;
  filename_buf: array[0..1023] of AnsiChar;
  extra: array[0..1023] of Byte;
  offset, offsetCD: Integer;
  currentOffset: Integer;
  version, gpflag, method, filetime, filedate: Word;
  crc, cpsize, uncpsize: Cardinal;
  fnsize, extsize: Word;
  dataSize: Integer;
  data: PByte;
  nRead, nWritten: Integer;
  comment: PAnsiChar;
  comsize: Integer;
  entriesZip: Word;
  buffer: array[0..8191] of Byte;
begin
  err := Z_OK;
  entries := 0;
  totalBytes := 0;
  offset := 0;
  offsetCD := 0;
  
  // Open files
  try
    AssignFile(fpZip, filename);
    Reset(fpZip, 1);
  except
    Exit(Z_STREAM_ERROR);
  end;
  
  try
    AssignFile(fpOut, fileOut);
    Rewrite(fpOut, 1);
  except
    CloseFile(fpZip);
    Exit(Z_STREAM_ERROR);
  end;
  
  try
    AssignFile(fpOutCD, fileOutTmp);
    Rewrite(fpOutCD, 1);
  except
    CloseFile(fpZip);
    CloseFile(fpOut);
    Exit(Z_STREAM_ERROR);
  end;
  
  // Process ZIP entries
  while True do
  begin
    // Read local file header (30 bytes)
    BlockRead(fpZip, header[0], 30, nRead);
    if nRead <> 30 then
      Break;
    
    currentOffset := offset;
    
    // Check local file header signature (0x04034b50)
    if READ_32(@header[0]) <> $04034B50 then
      Break;
    
    // Parse header
    version := READ_16(@header[4]);
    gpflag := READ_16(@header[6]);
    method := READ_16(@header[8]);
    filetime := READ_16(@header[10]);
    filedate := READ_16(@header[12]);
    crc := READ_32(@header[14]);
    cpsize := READ_32(@header[18]);
    uncpsize := READ_32(@header[22]);
    fnsize := READ_16(@header[26]);
    extsize := READ_16(@header[28]);
    
    FillChar(filename_buf, SizeOf(filename_buf), 0);
    FillChar(extra, SizeOf(extra), 0);
    
    // Write header to output
    BlockWrite(fpOut, header[0], 30, nWritten);
    if nWritten <> 30 then
    begin
      err := Z_ERRNO;
      Break;
    end;
    Inc(offset, 30);
    
    // Read and write filename
    if fnsize > 0 then
    begin
      if fnsize >= SizeOf(filename_buf) then
      begin
        err := Z_ERRNO;
        Break;
      end;
      
      BlockRead(fpZip, filename_buf[0], fnsize, nRead);
      if nRead <> Integer(fnsize) then
      begin
        err := Z_ERRNO;
        Break;
      end;
      
      BlockWrite(fpOut, filename_buf[0], fnsize, nWritten);
      if nWritten <> Integer(fnsize) then
      begin
        err := Z_ERRNO;
        Break;
      end;
      Inc(offset, fnsize);
    end
    else
    begin
      err := Z_STREAM_ERROR;
      Break;
    end;
    
    // Read and write extra field
    if extsize > 0 then
    begin
      if extsize >= SizeOf(extra) then
      begin
        err := Z_ERRNO;
        Break;
      end;
      
      BlockRead(fpZip, extra[0], extsize, nRead);
      if nRead <> Integer(extsize) then
      begin
        err := Z_ERRNO;
        Break;
      end;
      
      BlockWrite(fpOut, extra[0], extsize, nWritten);
      if nWritten <> Integer(extsize) then
      begin
        err := Z_ERRNO;
        Break;
      end;
      Inc(offset, extsize);
    end;
    
    // Read and write compressed data
    dataSize := Integer(cpsize);
    if dataSize = 0 then
      dataSize := Integer(uncpsize);
    
    if dataSize > 0 then
    begin
      GetMem(data, dataSize);
      try
        BlockRead(fpZip, data^, dataSize, nRead);
        if nRead <> dataSize then
        begin
          err := Z_ERRNO;
          Break;
        end;
        
        BlockWrite(fpOut, data^, dataSize, nWritten);
        if nWritten <> dataSize then
        begin
          err := Z_ERRNO;
          Break;
        end;
        
        Inc(offset, dataSize);
        Inc(totalBytes, Cardinal(dataSize));
      finally
        FreeMem(data);
      end;
      
      if err <> Z_OK then
        Break;
    end;
    
    // Write central directory entry (46 bytes + variable)
    comment := '';
    comsize := Length(comment);
    
    FillChar(header, 46, 0);
    WRITE_32(@header[0], $02014B50);
    WRITE_16(@header[4], version);
    WRITE_16(@header[6], version);
    WRITE_16(@header[8], gpflag);
    WRITE_16(@header[10], method);
    WRITE_16(@header[12], filetime);
    WRITE_16(@header[14], filedate);
    WRITE_32(@header[16], crc);
    WRITE_32(@header[20], cpsize);
    WRITE_32(@header[24], uncpsize);
    WRITE_16(@header[28], fnsize);
    WRITE_16(@header[30], extsize);
    WRITE_16(@header[32], Word(comsize));
    WRITE_16(@header[34], 0);  // disk number
    WRITE_16(@header[36], 0);  // internal attributes
    WRITE_32(@header[38], 0);  // external attributes
    WRITE_32(@header[42], Cardinal(currentOffset));
    
    // Write central directory header
    BlockWrite(fpOutCD, header[0], 46, nWritten);
    if nWritten <> 46 then
    begin
      err := Z_ERRNO;
      Break;
    end;
    Inc(offsetCD, 46);
    
    // Write filename to central directory
    if fnsize > 0 then
    begin
      BlockWrite(fpOutCD, filename_buf[0], fnsize, nWritten);
      if nWritten <> Integer(fnsize) then
      begin
        err := Z_ERRNO;
        Break;
      end;
      Inc(offsetCD, fnsize);
    end
    else
    begin
      err := Z_STREAM_ERROR;
      Break;
    end;
    
    // Write extra field to central directory
    if extsize > 0 then
    begin
      BlockWrite(fpOutCD, extra[0], extsize, nWritten);
      if nWritten <> Integer(extsize) then
      begin
        err := Z_ERRNO;
        Break;
      end;
      Inc(offsetCD, extsize);
    end;
    
    // Write comment to central directory
    if comsize > 0 then
    begin
      BlockWrite(fpOutCD, comment^, comsize, nWritten);
      if nWritten <> comsize then
      begin
        err := Z_ERRNO;
        Break;
      end;
      Inc(offsetCD, comsize);
    end;
    
    // Success - increment entry count
    Inc(entries);
  end;
  
  // Write end of central directory record (22 bytes)
  comment := '';
  comsize := Length(comment);
  
  entriesZip := entries;
  if entriesZip > $FFFF then
    entriesZip := $FFFF;
  
  FillChar(header, 22, 0);
  WRITE_32(@header[0], $06054B50);
  WRITE_16(@header[4], 0);  // disk number
  WRITE_16(@header[6], 0);  // disk number with central directory
  WRITE_16(@header[8], entriesZip);
  WRITE_16(@header[10], entriesZip);
  WRITE_32(@header[12], Cardinal(offsetCD));
  WRITE_32(@header[16], Cardinal(offset));
  WRITE_16(@header[20], Word(comsize));
  
  BlockWrite(fpOutCD, header[0], 22, nWritten);
  if nWritten <> 22 then
    err := Z_ERRNO
  else if comsize > 0 then
  begin
    BlockWrite(fpOutCD, comment^, comsize, nWritten);
    if nWritten <> comsize then
      err := Z_ERRNO;
  end;
  
  // Close central directory temp file
  CloseFile(fpOutCD);
  
  // Merge central directory into output file
  if err = Z_OK then
  begin
    try
      AssignFile(fpOutCD, fileOutTmp);
      Reset(fpOutCD, 1);
      
      while not Eof(fpOutCD) do
      begin
        BlockRead(fpOutCD, buffer[0], SizeOf(buffer), nRead);
        if nRead > 0 then
        begin
          BlockWrite(fpOut, buffer[0], nRead, nWritten);
          if nWritten <> nRead then
          begin
            err := Z_ERRNO;
            Break;
          end;
        end;
      end;
      
      CloseFile(fpOutCD);
    except
      err := Z_ERRNO;
    end;
  end;
  
  // Close files
  CloseFile(fpZip);
  CloseFile(fpOut);
  
  // Remove temporary file
  try
    DeleteFile(fileOutTmp);
  except
    // Ignore errors
  end;
  
  // Return results
  if err = Z_OK then
  begin
    if nRecovered <> nil then
      nRecovered^ := Cardinal(entries);
    if bytesRecovered <> nil then
      bytesRecovered^ := totalBytes;
  end;
  
  Result := err;
end;

end.

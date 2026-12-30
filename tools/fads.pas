program fads;
{ Изброява NTFS alternate data streams (ADS). Където Zone.Identifier (mark-of-
  the-web от сваляния) и понякога скрит код се крият - Explorer не ги показва.
  Употреба: fads <път>
    път - файл или папка
    (папките се обхождат винаги рекурсивно)
  Прочети съдържание после с:  more < "файл:streamname" }
{$mode objfpc}{$H+}
{$codepage UTF8}

uses
  Windows, SysUtils, misc, win_primitive;

var
  adsCnt: Integer = 0;
  motwCnt: Integer = 0;

procedure ListStreams(const full: UnicodeString);
var
  h: HANDLE; fsd: WIN32_FIND_STREAM_DATA; sn, tag: UnicodeString;
begin
  h := FindFirstStreamW(PWideChar(LP(full)), FindStreamInfoStandard, @fsd, 0);
  if h = INVALID_HANDLE_VALUE then Exit;
  try
    repeat
      sn := PWideChar(@fsd.cStreamName[0]);
      if sn <> '::$DATA' then                       // прескочи основния поток
      begin
        if System.Pos('Zone.Identifier', sn) > 0 then
        begin
          tag := '[MOTW]';
          Inc(motwCnt);
        end
        else
        begin
          tag := '[ADS] ';
          Inc(adsCnt);
        end;
        ConLn(tag + ' ' + UnicodeString(Format('%8d', [fsd.StreamSize])) + ' B  ' + full + sn);
      end;
    until not FindNextStreamW(h, @fsd);
  finally
    Windows.FindClose(h);
  end;
end;

function AdsCB(const FullPath, Name: UnicodeString; Attr: DWORD;
  Size: Int64; Depth: Integer; Ctx: Pointer): TWalkAction;
begin
  if (Attr and FILE_ATTRIBUTE_REPARSE_POINT) <> 0 then Exit(waSkip);  // не влизай в junction
  ListStreams(FullPath);                              // и файлове, и папки може да имат ADS
  if (Attr and FILE_ATTRIBUTE_DIRECTORY) <> 0 then Result := waRecurse
  else Result := waSkip;
end;

var
  s, target: UnicodeString;
  i: Integer;
  attr: DWORD;
begin
  ConInit;
  target := '';
  for i := 1 to ParamCount do
  begin
    s := UnicodeString(ParamStr(i));
    if s[1] <> '/' then target := UnicodeString(ExpandFileName(ParamStr(i)));
  end;
  if target = '' then begin ConLn('Употреба: fads <път>'); Halt(1); end;
  StripTrailingSep(target);

  attr := GetFileAttributesW(PWideChar(LP(target)));
  if attr = INVALID_FILE_ATTRIBUTES then begin ConLn('Пътят не съществува.'); Halt(1); end;

  if (attr and FILE_ATTRIBUTE_DIRECTORY) <> 0 then
  begin
    ListStreams(target);                 // коренът - и папка може да има ADS
    WalkTree(target, @AdsCB, nil);
  end
  else ListStreams(target);

  ConLn('');
  ConLn(UnicodeString(IntToStr(adsCnt)) + ' ADS, ' + UnicodeString(IntToStr(motwCnt)) +
        ' Zone.Identifier (mark-of-the-web).');
end.

program fcopy;
{ Рекурсивно копиране на дърво в стил robocopy /MT.
  Бързо изброяване (FindFirstFileEx + LARGE_FETCH), CopyFileEx (ODX),
  опционален пул нишки и unbuffered режим за големи файлове.
  Употреба: fcopy <източник> <цел> [/MT[:N]] [/NB]
    /MT[:N]  - N нишки (по подразбиране 8); за HDD ползвай 1
    /NB      - COPY_FILE_NO_BUFFERING (за големи файлове, >неск. стотин MB)

  Папка се копира КАТО подпапка на целта. Един файл + несъществуваща цел без
  '\' накрая = ново име; иначе целта е папка и се създава, ако я няма.
  Връзките (junction, symlink) не се следват и се изброяват накрая.
  Код за изход: 0 всичко, 1 грешни аргументи, 2 нещо не се е копирало. }
{$mode objfpc}{$H+}
{$codepage UTF8}

uses
  Windows, SysUtils, classes, misc, win_primitive;


type
  TCopyJob = record
    Src, Dst: UnicodeString;
    Size: Int64;
  end;

  TCopyCtx = record
    SrcRoot, DstRoot: UnicodeString;
  end;
  PCopyCtx = ^TCopyCtx;

  TWorker = class(TThread)
    procedure Execute; override;
  end;

var
  Jobs: array of TCopyJob;
  JobCount: Integer = 0;
  NextJob: LongInt = 0;         // атомарен курсор за работниците
  NoBuffering: Boolean = False;
  ThreadCount: Integer = 1;
  TotalBytes: Int64 = 0;
  CopiedFiles: LongInt = 0;
  ErrCount: LongInt = 0;
  LinkCount: LongInt = 0;
  SrcRoot, DstRoot: UnicodeString;



procedure Failed(const P: UnicodeString; Err: DWORD);
begin
  InterlockedIncrement(ErrCount);
  ConLn('fcopy: ' + P + '  (' + UnicodeString(Trim(SysErrorMessage(Err))) + ', ' +
        UnicodeString(IntToStr(Err)) + ')');
end;

procedure AddJob(const ASrc, ADst: UnicodeString; ASize: Int64);
begin
  if JobCount >= Length(Jobs) then
    SetLength(Jobs, (JobCount + 16) * 2);
  Jobs[JobCount].Src  := ASrc;
  Jobs[JobCount].Dst  := ADst;
  Jobs[JobCount].Size := ASize;
  Inc(JobCount);
end;



function CopyCB(const FullPath, Name: UnicodeString; Attr: DWORD;
  Size: Int64; Depth: Integer; Ctx: Pointer): TWalkAction;
var c: PCopyCtx; dst: UnicodeString;
begin
  if (Attr and FILE_ATTRIBUTE_REPARSE_POINT) <> 0 then
  begin
    Inc(LinkCount);
    Exit(waSkip);                       // не влизай в junction
  end;
  c := PCopyCtx(Ctx);
  dst := c^.DstRoot + Copy(FullPath, System.Length(c^.SrcRoot) + 1, MaxInt);
  if (Attr and FILE_ATTRIBUTE_DIRECTORY) <> 0 then
  begin
    if not CreateDirectoryW(PWideChar(LP(dst)), nil) and not PathIsDir(dst) then
    begin
      Failed(dst, GetLastError);
      Exit(waSkip);
    end;
    Exit(waRecurse);
  end;
  AddJob(FullPath, dst, Size);
  Result := waSkip;
end;

procedure TWorker.Execute;
var
  i: LongInt;
  flags: DWORD;
begin
  flags := 0;
  if NoBuffering then flags := COPY_FILE_NO_BUFFERING;
  repeat
    i := InterlockedIncrement(NextJob) - 1;   // вземи следващия индекс
    if i >= JobCount then Break;
    if CopyFileExW(PWideChar(LP(Jobs[i].Src)), PWideChar(LP(Jobs[i].Dst)), nil, nil, nil, flags) <> 0 then
    begin
      InterLockedExchangeAdd64(TotalBytes, Jobs[i].Size);
      InterlockedIncrement(CopiedFiles);
    end
    else
      Failed(Jobs[i].Src, GetLastError);
  until False;
end;

function FileSizeOf(const P: UnicodeString): Int64;
var
  d: TWin32FileAttributeData;
begin
  Result := 0;
  if GetFileAttributesExW(PWideChar(LP(P)), GetFileExInfoStandard, @d) then
    Result := (Int64(d.nFileSizeHigh) shl 32) or d.nFileSizeLow;
end;

{ вътре в себе си ли се копира папката? тогава обхождането не би имало край }
function Inside(const Dst, Src: UnicodeString): Boolean;
begin
  Result := (Lo(Dst) = Lo(Src)) or
            (Lo(Copy(Dst, 1, Length(Src) + 1)) = Lo(Src) + '\');
end;

procedure Usage;
begin
  ConLn('Usage: fcopy <src> [<src2> ...] <dst> [/MT[:N]] [/NB]');
  Halt(1);
end;

var
  i, nSrc: Integer;
  s: UnicodeString;
  workers: array of TWorker;
  t0: QWord;
  positional: array of UnicodeString;
  np: Integer;
  src: UnicodeString;
  ctx: TCopyCtx;
  asFile: Boolean;
begin
  ConInit;
  OnWalkError := @Failed;
  if ArgCount < 2 then Usage;

  // раздели позиционни (пътища) от опции (/...)
  SetLength(positional, ArgCount);
  np := 0;
  for i := 1 to ArgCount do
  begin
    s := ArgW(i);
    if (Length(s) > 0) and (s[1] = '/') then
    begin
      if SameText(string(Copy(s, 1, 3)), '/MT') then
      begin
        ThreadCount := 8;
        if (Length(s) > 3) and (s[4] = ':') then
          ThreadCount := StrToIntDef(string(Copy(s, 5, MaxInt)), 8);
        if ThreadCount < 1 then ThreadCount := 1;
      end
      else if SameText(string(s), '/NB') then
        NoBuffering := True
      else
      begin
        ConLn('fcopy: unknown option: ' + s);
        Halt(1);
      end;
    end
    else
    begin
      positional[np] := s;
      Inc(np);
    end;
  end;

  if np < 2 then Usage;

  // последният позиционен = цел, останалите = източници
  DstRoot := ExpandFileName(positional[np - 1]);
  StripTrailingSep(DstRoot);
  nSrc := np - 1;

  t0 := GetTickCount64;

  // 0) целта: ново име за единствен файл или папка, която трябва да я има
  src := ExpandFileName(positional[0]);
  s := positional[np - 1];
  asFile := (nSrc = 1) and not PathIsDir(src) and not PathIsDir(DstRoot) and
            (s[Length(s)] <> '');
  if asFile then s := ExtractFileDir(DstRoot) else s := DstRoot;
  if not MakeDirs(s) then
  begin
    ConLn('fcopy: cannot create folder: ' + s + '  (' +
          UnicodeString(IntToStr(GetLastError)) + ')');
    Halt(2);
  end;

  // 1) изброяване + създаване на директориите за всеки източник
  for i := 0 to nSrc - 1 do
  begin
    src := ExpandFileName(positional[i]);
    StripTrailingSep(src);
    if PathIsDir(src) then
    begin
      // копирай папката КАТО поддиректория на целта: dst\ИмеНаПапката\...
      ctx.SrcRoot := src;
      ctx.DstRoot := DstRoot;
      if BaseName(src) <> '' then
        if DstRoot[Length(DstRoot)] = '\' then ctx.DstRoot := DstRoot + BaseName(src)
        else ctx.DstRoot := DstRoot + '\' + BaseName(src);
      if Inside(ctx.DstRoot, src) then
      begin
        InterlockedIncrement(ErrCount);
        ConLn('fcopy: cannot copy a folder into itself: ' + src);
        Continue;
      end;
      if not MakeDirs(ctx.DstRoot) then
      begin
        Failed(ctx.DstRoot, GetLastError);
        Continue;
      end;
      WalkTree(src, @CopyCB, @ctx);
    end
    else if GetFileAttributesW(PWideChar(LP(src))) = INVALID_FILE_ATTRIBUTES then
      Failed(src, GetLastError)
    else if asFile then
      AddJob(src, DstRoot, FileSizeOf(src))
    else if DstRoot[Length(DstRoot)] = '\' then
      AddJob(src, DstRoot + BaseName(src), FileSizeOf(src))
    else
      AddJob(src, DstRoot + '\' + BaseName(src), FileSizeOf(src));
  end;

  // 2) паралелно копиране (един пул за всички job-ове)
  NextJob := 0;
  SetLength(workers, ThreadCount);
  for i := 0 to ThreadCount - 1 do
    workers[i] := TWorker.Create(False);
  for i := 0 to ThreadCount - 1 do
  begin
    workers[i].WaitFor;
    workers[i].Free;
  end;

  if LinkCount > 0 then
    ConLn('Links not followed: ' + UnicodeString(IntToStr(LinkCount)));
  ConLn('Copied: ' + UnicodeString(IntToStr(CopiedFiles)) + ' files, ' +
        UnicodeString(Trim(string(HumanSize(TotalBytes)))) + ', errors: ' +
        UnicodeString(IntToStr(ErrCount)) + ', time: ' +
        UnicodeString(IntToStr(GetTickCount64 - t0)) + ' ms, threads: ' +
        UnicodeString(IntToStr(ThreadCount)));

  if ErrCount > 0 then Halt(2);
end.

# Общите unit-и

Сорсът им е в `common\`.

## misc

Конзола, пътища, обхождане. `ConInit` се вика **веднъж, най-отгоре** в програмата.

| Какво | За какво |
|---|---|
| `ConInit` | взема stdout и проверява дали е пренасочен |
| `ConOut(S)`, `ConLn(S)` | печат: `WriteConsoleW` на конзола, UTF-8 във файл или тръба |
| `Lo(S)` | малки букви, и на кирилица |
| `LP(P)` | слага `\\?\` за дълги пътища; очаква пълен път |
| `BaseName(P)` | последната част на пътя |
| `StripTrailingSep(S)` | маха крайната `\`, без да пипа `C:\` |
| `PathIsDir(P)` | папка ли е |
| `MakeDirs(P)` | прави папката и липсващите над нея |
| `ArgCount`, `ArgW(N)` | аргументите в Unicode; `ParamStr` губи букви извън ANSI страницата |
| `DriveArg(S, D)` | буква на дял от `C`, `C:` или `C:\` |
| `HumanSize(N)` | `1.25 GB`, подравнено |
| `FtToStr`, `FtStr` | FILETIME към текст, местно време; второто с дробната част на секундата |
| `IsRound(ft)` | времето закръглено ли е до секунда |
| `ReasonStr(R)` | флаговете на USN като думи |

**WalkTree** обхожда папка и вика твоя функция за всяко нещо:

```pascal
function CB(const FullPath, Name: UnicodeString; Attr: DWORD;
  Size: Int64; Depth: Integer; Ctx: Pointer): TWalkAction;
begin
  if (Attr and FILE_ATTRIBUTE_REPARSE_POINT) <> 0 then Exit(waSkip);
  if (Attr and FILE_ATTRIBUTE_DIRECTORY) <> 0 then Exit(waRecurse);
  ConLn(FullPath);
  Result := waSkip;
end;

WalkTree('C:\Temp', @CB, nil);
```

| Връщаш | Става |
|---|---|
| `waRecurse` | влез в папката |
| `waSkip` | не влизай |
| `waStop` | край на всичко |

- Папката идва **преди** съдържанието си.
- Самият корен не се подава.
- **Връзките решаваш ти.** Ако върнеш `waRecurse` за junction, може да влезеш в кръг.
- Папка, която не се отваря, се прескача. Ако зададеш `OnWalkError`, ще разбереш коя и защо.
- Коренът е без `\` накрая.

## win_primitive

Само декларации: структури, константи и външни функции, които RTL-ът няма. Нищо не изпълнява.
Ако ти трябва API, виж първо тук.

Имената `MyCreateHardLink` и `MyGetCompressedFileSize` са такива, за да не се бият с тези от
модула `Windows`.

## ntmft

| Какво | За какво |
|---|---|
| `ReadAt(h, offset, buf, size)` | чете от том; отместването и размерът трябва да са кратни на сектора |
| `ApplyFixup(rec, sectorSize)` | поправя края на всеки сектор; **задължително** преди четене на запис |
| `DecodeMftRuns(rec, recSize)` | къде по диска е неименуваният `$DATA` |
| `TMftVolume` | целият дял наведнъж: имена, родители, размери |
| `MftStatusText(St, V)` | грешката с думи |

```pascal
V := TMftVolume.Create;
St := V.Load('C');                       // msOk, msNoAccess, msNotNtfs, msReadError
if St <> msOk then begin ConLn(MftStatusText(St, V)); Halt(Ord(St)); end;
for i := 0 to V.Count - 1 do
  if V.InUse[i] and not V.IsDir[i] then
    ConLn(V.Path(i) + '  ' + HumanSize(V.Size[i]));
```

`Size` е дължината на файла, `OnDisk` е заетото. Записите от `$ATTRIBUTE_LIST` са вече приписани на
основния. Файл с няколко hardlink-а излиза веднъж, с един от истинските си пътища.

`DecodeMftRuns` не различава празнините в sparse файл и не знае за `$ATTRIBUTE_LIST`. За `$MFT` това
стига. За произволен файл виж `DecodeRunsInto` във `fraw.pas`.

## uTrust

| Какво | За какво |
|---|---|
| `VerifyFile(P)` | 0 = валиден подпис; иначе кодът на `WinVerifyTrust` |
| `GetSigner(P, кой, издател)` | от файла или от `.cat` |
| `FindCatalog(P)` | каталогът, в който е вписан файлът, или празно |

Каталогът сам по себе си нищо не доказва: провери и него с `VerifyFile`.

## uScreen

```pascal
if not ScrInit then Halt(1);
ScrClear(Attr(clLtGray, clBlack));
Box(0, 0, 40, 5, Attr(clWhite, clBlue), True);
PutStr(2, 1, 'Здравей', Attr(clYellow, clBlue));
Flush;
...
ScrDone;
```

| Какво | За какво |
|---|---|
| `ScrInit`, `ScrDone` | начало, край |
| `ScrW`, `ScrH` | размерът |
| `ScrClear`, `PutCh`, `PutStr`, `FillRect`, `HLine`, `VLine`, `Box` | рисуване в буфера |
| `Flush` | покажи |
| `ScrSync` | след преоразмеряване, и след като друга програма е рисувала върху екрана |
| `ScrSuspend`, `ScrResume` | отстъпи конзолата на друг процес |
| `ShowCursor`, `GotoXY` | курсорът |

Координатите са от нула. Извън екрана не се рисува и не е грешка. Последните координати на
`FillRect` и `Box` са включително.

## uInput

`ReadKey(E)` чака клавиш или преоразмеряване.

| `E.Kind` | Гледай |
|---|---|
| `kkChar` | `E.Ch` |
| `kkSpecial` | `E.Code`: `kUp`, `kEnter`, `kF1`... |
| `kkResize` | извикай `ScrSync` и прерисувай |

Мишка няма. `fedit` има собствено четене заради нея и самотния Alt.

## uViewer

`ShowText(Title, Lines)` показва текст с превъртане върху текущия екран и чака Esc.

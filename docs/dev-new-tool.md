# Нов тул

Пример: `flong`, който намира пътища над 260 знака.

## 1. tools\flong.pas

```pascal
program flong;
{ Намира пътища, по-дълги от MAX_PATH.
  Употреба: flong <папка> [/n N]
    /n N  - праг в знаци (по подразбиране 260) }
{$mode objfpc}{$H+}
{$codepage UTF8}

uses
  Windows, SysUtils, Misc;

var
  Limit: Integer = 260;
  Found: Integer = 0;

function CB(const FullPath, Name: UnicodeString; Attr: DWORD;
  Size: Int64; Depth: Integer; Ctx: Pointer): TWalkAction;
begin
  if Length(FullPath) >= Limit then
  begin
    ConLn(UnicodeString(Format('%5d  ', [Length(FullPath)])) + FullPath);
    Inc(Found);
  end;
  if (Attr and FILE_ATTRIBUTE_REPARSE_POINT) <> 0 then Exit(waSkip);
  if (Attr and FILE_ATTRIBUTE_DIRECTORY) <> 0 then Exit(waRecurse);
  Result := waSkip;
end;

var
  i: Integer;
  root: UnicodeString = '';
begin
  ConInit;
  i := 1;
  while i <= ParamCount do
  begin
    if SameText(ParamStr(i), '/n') and (i < ParamCount) then
    begin
      Limit := StrToIntDef(ParamStr(i + 1), 260);
      Inc(i);
    end
    else
      root := UnicodeString(ExpandFileName(ParamStr(i)));
    Inc(i);
  end;
  if root = '' then
  begin
    ConLn('Употреба: flong <папка> [/n N]');
    Halt(1);
  end;
  StripTrailingSep(root);
  WalkTree(root, @CB, nil);
  ConLn('');
  ConLn(UnicodeString(IntToStr(Found)) + ' пътя.');
end.
```

## 2. Компилирай

```
build flong
```

Нищо друго не се редактира: `build.cmd` взема всичко от `tools\`.

## 3. Сложи го в хъба

В `bin\shilo.menu`:

```
p   Дълги пътища
	flong %d
```

Провери, че буквата е свободна, и че редът с командата започва с **таб**.

## 4. Опиши го

Раздел в подходящия `docs\tools-*.md` и ред в [README.md](README.md).

## Навиците на останалите

- Първият коментар в сорса е пълното описание, с употреба и граници.
- Без параметри: кратка употреба и `Halt(1)`. Ако тулът има смислено поведение без
  параметри (`fport`, `fpf`), прави него.
- Ключове с `/`, без разлика главни и малки.
- Грешката казва какво, къде и кодът на Windows, и подсказва admin, ако това е причината.
- Каквото трие или мести, първо само показва. Действието иска изричен ключ.
- `ConLn` винаги е сам в реда си по изхода: така работят и `findstr`, и `>`.

## Капаните на Паскал

- **Имената не различават главни и малки.** Променлива `hAlt` скрива `Halt`.
- **`for k := 0 to n - 1`, когато `n` е `DWORD` и е 0**, се върти четири милиарда пъти. Пиши
  `if n > 0 then for ...`. Точно това сриваше `fport`.
- `string` е 8-битов. Път през `string` може да загуби букви; дръж го `UnicodeString`.
- Без `{$codepage UTF8}` кирилицата в сорса излиза счупена.
- Структури за NT: провери подравняването за 64 бита. `{$PACKRECORDS C}` помага.

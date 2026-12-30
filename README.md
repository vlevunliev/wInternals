# Шило (Shilo)

Комплект конзолни инструменти за Windows internals, форензика и файлова работа, писани на
Free Pascal. Директни Win32 и NT API-та, без външни DLL-и. Един тул е един `.pas` и един `.exe`.
Двупанелен хъб ги събира на едно място.

**📖 [Пълната документация](docs/README.md)** · [Първо пускане](docs/01-start.md) ·
[Рецепти](docs/02-recipes.md) · [Права и опасности](docs/03-safety.md)

## Набързо

```
shilo                           хъбът; F2 отваря туловете
fdu C                           кое яде място            (admin)
ffind договор                   търсене по име           (admin)
fhandle C:\път\файл.docx        кой държи файла          (admin)
fgate свалено.exe               какво е това, преди да го пусна
fport                           кой процес кой порт слуша
```

Сложи `bin\` в PATH и си готов.

## Всичко

| Тул | За какво | |
|---|---|---|
| **Файлове** | | [→](docs/tools-files.md) |
| `fcopy` `fdel` | паралелно копиране и триене | |
| `fcompact` | прозрачна компресия на папка | |
| `mz` | ZIP архиви | |
| `fcd` | Norton Change Directory | |
| **Място и търсене** | | [→](docs/tools-disk.md) |
| `fdu` | най-големите папки и файлове | admin |
| `fdupe` | еднакви файлове | admin |
| `ffind` | търсене по име | admin |
| `ftree` | дърво без скрито-покрито | |
| `forphan` | осиротели инсталатори | admin |
| **NTFS** | | [→](docs/tools-ntfs.md) |
| `fmft` | MFT запис и подправени дати | admin |
| `fusn` | журналът на промените | admin |
| `fads` | алтернативни потоци | |
| `fraw` | прочит на заключен файл | admin |
| `fwof` | WOF компресия на файл | |
| **Система** | | [→](docs/tools-system.md) |
| `fhandle` `fclose` | кой държи файла; затвори го насила | admin |
| `fport` | портове и процеси | |
| `fhollow` | вкаран код в процесите | admin |
| `freg` | скрити имена в регистъра | |
| `fobj` | обектите на ядрото | |
| **Следи** | | [→](docs/tools-traces.md) |
| `fshim` `fpf` | ShimCache и Prefetch | admin |
| `fgdid` | постоянният номер на устройството | |
| **Доверие** | | [→](docs/tools-trust.md) |
| `fcert` | кой е подписал файла | |
| `fgate` | преглед преди пускане | |
| `fguard` | вградените защити на Windows | admin |
| `fres` | вграденото в .NET програма | |
| **Програми** | | |
| `shilo` | двупанелният хъб | [→](docs/shilo.md) |
| `pult` | туловете на Windows в три колони | [→](pult/README.md) |
| `dismtui` | DISM, SFC и Windows features | [→](docs/dismtui.md) |
| `fedit` | редактор в конзолата | [→](docs/fedit.md) |
| `trpad` | редактор с прозорец | [→](docs/trpad.md) |
| `tinyPDFViewer` | преглед на PDF | [→](docs/tinypdfviewer.md) |

## Билд

```
build                 всичко, в bin\
build fdu shilo       само тези
```

Free Pascal 3.2.x за Win64, или `.lpi` файловете в Lazarus. Подробно: [docs/dev-build.md](docs/dev-build.md).
Как е подредено: [docs/dev-architecture.md](docs/dev-architecture.md).

## Внимание

`fdel`, `fclose`, `fdupe /link`, `forphan /del` и `fguard /apply` променят неща, които трудно или никак не се
връщат. Прочети [Права и опасности](docs/03-safety.md), преди да ги ползваш.

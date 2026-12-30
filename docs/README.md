# Документация на Шило

Това е съдържанието. Всяко нещо е описано на едно място; останалите страници сочат натам.

## Откъде да започна

| Искам | Страница |
|---|---|
| да го пусна за пръв път | [01-start.md](01-start.md) |
| да реша конкретна задача („дискът е пълен“, „файлът е заключен“...) | [02-recipes.md](02-recipes.md) |
| да знам кое е опасно и кое иска admin | [03-safety.md](03-safety.md) |

## Туловете

| Страница | Какво има вътре |
|---|---|
| [tools-files.md](tools-files.md) | `fcopy`, `fdel`, `fcompact`, `mz`, `fcd` |
| [tools-disk.md](tools-disk.md) | `fdu`, `fdupe`, `ffind`, `ftree`, `forphan` |
| [tools-ntfs.md](tools-ntfs.md) | `fmft`, `fusn`, `fads`, `fraw`, `fwof` |
| [tools-system.md](tools-system.md) | `fhandle`, `fclose`, `fport`, `fhollow`, `freg`, `fobj` |
| [tools-traces.md](tools-traces.md) | `fshim`, `fpf`, `fgdid` |
| [tools-trust.md](tools-trust.md) | `fcert`, `fgate`, `fguard`, `fres` |

Подробни страници за трите големи: [fgate.md](fgate.md) · [fguard.md](fguard.md) · [fhollow.md](fhollow.md)

## Програмите

| Програма | Страница |
|---|---|
| Хъбът `shilo` и форматът на `shilo.menu` | [shilo.md](shilo.md) |
| Пултът `pult` и форматът на неговите менюта | [../pult/README.md](../pult/README.md) |
| `dismtui` | [dismtui.md](dismtui.md) |
| `fedit`, конзолният редактор | [fedit.md](fedit.md) |
| `trpad`, редакторът с прозорец | [trpad.md](trpad.md) |
| `tinyPDFViewer` | [tinypdfviewer.md](tinypdfviewer.md) |

## За който пипа кода

| Страница | Какво има вътре |
|---|---|
| [dev-architecture.md](dev-architecture.md) | как е подредено и защо, кой от какво зависи |
| [dev-build.md](dev-build.md) | `build.cmd`, Lazarus, ръчно, особеностите на `mz` |
| [dev-units.md](dev-units.md) | справочник на общите unit-и в `common\` |
| [dev-new-tool.md](dev-new-tool.md) | нов тул от празен файл до менюто на хъба |
| [dev-ntfs.md](dev-ntfs.md) | NTFS отвътре: колкото трябва, за да се чете кодът |
| [dev-lab.md](dev-lab.md) | папките `lab\` и `old\` |
| [known-issues.md](known-issues.md) | известни граници и какво чака проба |

## Как да чета синтаксиса

```
fcopy <източник> [<източник2> ...] <цел> [/MT[:N]] [/NB]
```

`<...>` е задължително, `[...]` е по избор, `|` значи „или“. Ключовете не различават главни
и малки букви (изключение е `mz`, чиито ключове са като на Unix). Път с интервали се
слага в кавички.

# Plan: Mark2TeX-CLI auf texlua umstellen

Stand: 2026-11-28

## Ziel

Die Python-CLI (`cli/mark2tex_cli/`, rund 650 Zeilen) wird durch eine Teal-CLI ersetzt, die unter `texlua` läuft. Danach braucht Mark2TeX nur noch Teal/Lua und eine TeX-Installation.

- **Eine Sprache:** Konverter, CLI und Tests nutzen dieselbe Toolchain (`tl check`, `scripts/bundle.lua`).
- **Keine zusätzliche Abhängigkeit:** `texlua`, `lualatex` und `latexmk` braucht die CLI schon heute. Python ist nur für die CLI selbst nötig.
- **Verteilung über TeX Live:** Die CLI wird wie `l3build` als Skript im texmf-Baum installiert. pip, Wheel, `pyproject.toml`, `setup.py`, `setup.cfg` und `MANIFEST.in` entfallen.
- **Plattformen:** vorerst nur macOS und Linux. Windows ist kein Ziel. Die Architektur verbaut es nicht, `os.exec` und Signale müssten dort aber eigens geprüft werden.
- **Einfacher statt nur übersetzt:** Die Umstellung ist kein Eins-zu-eins-Port. Sie überlässt latexmk, was latexmk schon kann (inkrementelles Bauen, Watch).

## Stand der ersten Version

Die Prototypen aus Phase 1 und 2 sind als erste Teal-CLI umgesetzt: `src/cli/mark2tex-cli.tl`, generiert nach `mark2tex-cli.lua` (`make teal-gen`, geprüft von `make teal-check`). Aufruf: `texlua mark2tex-cli.lua SOURCE [optionen]`.

- **Optionen:** alle der Python-CLI außer den gestrichenen (`--cache`, `--cache-format`, `--keep-build`, `--watch-delay`, `--log`). Neu sind `--clean` und `--clean-all`. Argumente werden von Hand geparst, nicht mit `argparse.lua`.
- **Eigene Templates, Titelbild, Bibliographie:** werden unter festen Namen ins Build-Verzeichnis verlinkt (`document.tex`, `mark2tex-title-image.*`, `mark2tex-bibliography-N.bib`). TeX sieht keine Nutzerpfade, und Watch erkennt Änderungen an allen Eingaben, auch an Dateien, die das Template selbst einbindet.
- **Bibliographie:** biblatex wird geladen, sobald `.bib`-Dateien angegeben sind (Python: nur bei Zitaten). Die eingebauten Layouts drucken das Verzeichnis nur bei Zitaten. `\ifMarkTwoTeXHasBibliography` ist für eigene Templates jetzt wahr, sobald eine Bibliographie angegeben ist. Eigene Templates prüfen Zitate mit `\ifdefined\MarkTwoTeXHasCitations` (README und `examples/cli/` sind angepasst). Mit gesetztem `$MARK2TEX_BIBLIOGRAPHY` läuft Biber deshalb auch bei Dokumenten ohne Zitate.
- **Vergleich mit Python:** gleicher PDF-Text, gleiche Seitenzahl, gleiches Papierformat und gleiche Bildanzahl für 9 Layout- und Folienkombinationen, 5 Bibliographie-Fälle und 4 eigene Templates (davon 2 aus `examples/cli/`).
- **Build-Verzeichnis:** `${XDG_CACHE_HOME:-~/.cache}/mark2tex/builds/<hash>`, eines pro Ziel-PDF. Titel und andere Optionen ändern nur `document.tex`. Ein unveränderter zweiter Lauf dauert etwa 0,1 s statt etwa 5 s.
- **Aufräumen:** Bei jedem Aufruf werden Build-Verzeichnisse entfernt, deren Quelle fehlt oder die 30 Tage unbenutzt sind (Datei `mark2tex-build` mit Quelle, Ziel und Zeitpunkt der letzten Nutzung). Von Hand: `--clean SOURCE` und `--clean-all`.
- **Sperre:** `mark2tex-lock/pid` während eines Builds oder Watch. Im Watch-Modus geht die PID per `os.exec` an latexmk über. Ein zweiter Build desselben PDFs wird abgelehnt. Gesperrte Verzeichnisse werden nie entfernt, und die Sperre eines toten Prozesses wird übernommen.
- **Konvertierung:** im LuaLaTeX-Lauf über eine generierte Lua-Datei mit denselben Einstellungen wie `scripts/convert.lua`. Der PDF-Text ist für Text, Handout und Folien (Lehrerausgabe) identisch mit der Python-CLI.
- **Watch:** `latexmk -pvc` per `os.exec` mit Hooks. Erkennt Änderungen an der `.md`, läuft nach Fehlern weiter, und nach `kill` bleibt kein Prozess übrig.
- **Tests:** `make cli-texlua` (`tests/cli_texlua.lua`, 30 Tests) gegen den Checkout und `make cli-dist-check` mit derselben Suite gegen die aus dem Archiv installierte CLI, beide in der CI. Die Suite deckt alles ab, was `tests/cli_integration.py` prüft, außer den gestrichenen Funktionen (Format-Cache, „Reusing cached build“, „Skipped outdated PDF“, `--watch-delay`). Dazu kommen die Varianten-Matrix aus dem Python-Testdokument, das CommonMark-Dokument mit Links, ein Neubau nach Bildänderung, `--log-file` im Fehlerfall, Watch mit kaputter Startquelle und ein Neubau nach Änderungen an `mark2tex.lua` und den Templates (an einer Kopie des Checkouts). Eine persönliche `$MARK2TEX_BIBLIOGRAPHY` wird ausgeblendet. Manuell geprüft: SIGTERM nur an die CLI beendet die Kinder per SIGPIPE in etwa 1 s.
- **Sperre atomar:** Das Sperrverzeichnis entsteht per `rename` aus einem vorbereiteten Verzeichnis mit PID-Datei. Ein Signal zwischen Anlegen und PID-Schreiben ließ vorher eine Sperre ohne PID zurück, die 10 s lang neue Builds blockierte (vom Test gefunden).
- **Befehl und Installation:** `mark2tex-cli.lua` ist ein ausführbares texlua-Skript (Shebang wird von `make teal-gen` gesetzt) und folgt Symlinks.
    - `make install-cli` verlinkt den Checkout als `~/.local/bin/mark2tex` (`PREFIX`/`BINDIR` änderbar), `make uninstall-cli` entfernt nur diesen Link.
    - `make dist` legt `mark2tex-cli.lua` nach `scripts/mark2tex/` und die Templates nach `tex/latex/mark2tex/`. Dort findet die CLI sie per `kpse`.
    - `make cli-dist-check` (auch in der CI) entpackt das Archiv in ein leeres TEXMFHOME und baut damit ein PDF.
- **Templates:** liegen jetzt in `templates/` als `mark2tex-article.tex`, `mark2tex-slides.tex` und `mark2tex-common.tex`.
- **Noch nicht drin:** Format-Cache. Ein `mark2tex`-Befehl über tlmgr ohne eigenen Symlink setzt eine Aufnahme in TeX Live voraus.
- **Bekannte Unschönheit:** Im Watch-Modus schreibt latexmk trotz `-silent` Statuszeilen nach stdout.

## Ausgangslage

Für die meisten Aufgaben der heutigen CLI hat `texlua` die nötigen Bausteine eingebaut. Echte Lücken gibt es bei Signalen, beim Schreiben von Zip-Archiven und bei der Genauigkeit der Zeitstempel. Geprüft mit LuaTeX 1.24 unter macOS:

| Aufgabe heute (Python) | Baustein in texlua | Stand |
| --- | --- | --- |
| Hashes (`hashlib.sha256`) | `sha2.digest256` | vorhanden |
| Konverter als Subprozess | `require` im selben Prozess | vorhanden |
| latexmk starten, Ausgabe mitschreiben | `io.popen`, `os.spawn` | vorhanden |
| Prozess ersetzen | `os.exec` (gleiche PID, Umgebung wird geerbt, Argumente ohne Shell) | getestet |
| Umgebung setzen | `os.setenv` | vorhanden |
| Temp-Verzeichnis, Warten | `os.tmpdir`, `os.sleep` | vorhanden |
| Dateien und Attribute | `lfs` | vorhanden, Zeitstempel nur in ganzen Sekunden |
| Dateien im TeX-Baum finden | `kpse` | vorhanden |
| Zip-Cache schreiben (`zipfile`) | `zip` | vermutlich nur lesend |
| JSON | – | fehlt, Lua-Tabellen reichen |
| Prozessgruppe beenden (`os.killpg`), Signal-Handler | – | fehlt |

Die heutige CLI hat keinen SIGTERM-Handler, sondern fängt nur Ctrl-C ab. Ein `kill` von außen räumt also schon heute nicht auf.

## Zielarchitektur

Die CLI erzeugt das Dokument und ruft latexmk auf. Inkrementelles Bauen und Watch übernimmt latexmk. Gemeinsamer Hook-Code legt nach jedem Lauf das PDF ab und gibt die Diagnose aus.

```text
mark2tex (texlua)
  Optionen prüfen, Konverter im Prozess, Dokument erzeugen
  │
  ├── Einzelner Build ──▶ latexmk (normal gestartet, Ausgabe über Pipe)
  │                         │ danach in derselben CLI
  │                         ▼
  │                       Hook-Code: PDF atomar ablegen, Diagnose ausgeben,
  │                                  Font-Cache sichern
  │                         ▲
  │                         │ nach jedem Lauf per $success_cmd / $failure_cmd
  └── --watch ──────────▶ latexmk -pvc (ersetzt die CLI per os.exec,
                                        baut bei jeder Änderung neu)
```

Im Watch-Modus ersetzt sich die CLI durch latexmk. Danach läuft ihr Code nur noch als Hook nach jedem Lauf.

### Bausteine

1. **Konverter im Prozess.** `require` des Konverters statt Subprozess. Diagnose und die Frage „wird zitiert?“ kommen als Lua-Daten zurück, nicht per Regex über die TeX-Ausgabe.
2. **Festes Build-Verzeichnis statt Zip-Cache.** Ein Verzeichnis pro Quelle und Optionen, z. B. `<cache>/<sha256(Pfad + Optionen)>/`. latexmk erkennt mit `-recorder` selbst, was veraltet ist. Damit entfallen Zip, JSON und `recorded_inputs`.
3. **Format-Cache** als einzelne `.fmt` mit Hash im Namen, unter einem temporären Namen geschrieben und danach umbenannt.
4. **Templates** mit `string.gsub` und Ersetzungsfunktion. Das heutige Muster `@([A-Z]+)@` funktioniert als Lua-Pattern.
5. **Ressourcen über `kpse`.** `mark2tex.sty`, Templates und Konverter kommen aus dem TeX-Suchpfad. Die CLI bringt keine eigene Kopie in `tex/` mehr mit.
6. **Verteilung.** `scripts/bundle.lua` erzeugt `mark2tex-cli.lua` für `scripts/mark2tex/` im texmf-Baum. TeX Live legt den Befehl `mark2tex` als Symlink an.
7. **Argumente** mit `argparse.lua` (reines Lua, MIT), das mit ins Bundle kommt. `scripts/bootstrap-teal.sh` lädt es schon heute herunter.

### Zwei Modi, ein Hook-Code

| Modus | Aufruf von latexmk | Wer legt das PDF ab |
| --- | --- | --- |
| Einzelner Build | normal starten, Ausgabe über Pipe (Log und `--verbose`) | die CLI nach dem Lauf |
| `--watch` | `latexmk -pvc` per `os.exec`, das Dokument bindet die Quelle per `\mdinput` ein | `$success_cmd` / `$failure_cmd` rufen die CLI im Hook-Modus auf |

Im Watch-Modus sieht latexmk alle Abhängigkeiten über die Recorder-Datei. Der Konverter trägt die `.md`-Datei dort schon heute ein (`src/mark2tex/core.tl:174`). Falls `-pvc` nicht trägt, bleibt als Rückfall eine eigene Schleife mit `os.sleep`, `lfs.attributes` und `sha2`-Hash über Quelle, Template, Titelbild und `.bib`.

## Verhalten bei Abbruch

Kein Abbruch hinterlässt ein kaputtes Ziel-PDF oder einen dauerhaft laufenden Prozess. Im schlimmsten Fall laufen Kindprozesse noch kurz weiter, und im Build-Verzeichnis bleibt etwas liegen.

| Fall | Was passiert | Maßnahme |
| --- | --- | --- |
| Ctrl-C im Terminal | SIGINT geht an die ganze Vordergrund-Prozessgruppe, also auch an latexmk und lualatex | keine eigene Session starten (heute `start_new_session`) |
| `kill` von außen, einzelner Build | die CLI stirbt sofort, die Kinder bekommen beim nächsten Schreiben in die Pipe SIGPIPE | Ausgabe immer über eine Pipe lesen, nie das Terminal vererben |
| `kill` von außen, Watch | ein verwaistes `latexmk -pvc` würde still weiterlaufen | `os.exec`: `kill` trifft direkt latexmk |
| Werkzeug beendet die Prozessgruppe (Editor, CI) | alle Prozesse enden | ohne eigene Session automatisch erfüllt, heute nicht |
| Abbruch während `\dump` | halbe `.fmt` | temporärer Name, dann `os.rename` |
| Abbruch vor dem Ablegen | altes PDF bleibt | atomares `os.rename` ins Ziel |

## Phasen

Die Prototypen kommen zuerst, weil sie über die Architektur entscheiden. Die Python-CLI bleibt, bis Phase 4 abgeschlossen ist.

1. **Prototyp Watch mit latexmk.** Ein generiertes Dokument mit `\mdinput`, dazu `latexmk -pvc` per `os.exec` und ein `$success_cmd`, der das PDF ablegt.
    - Weiter, wenn eine Änderung an `.md`, Template, Bild oder `.bib` einen Neubau auslöst, `kill` keinen Prozess zurücklässt und der Format-Cache mit `-pvc` funktioniert.
    - Sonst: Watch als eigene Schleife mit Polling und Hash.
2. **Prototyp festes Build-Verzeichnis.** Standardfall ohne eigenes Template, gegen den heutigen Zip-Cache messen.
    - Weiter, wenn ein unveränderter Neubau nicht langsamer ist als ein Cache-Treffer heute und eine geänderte Eingabe zuverlässig neu baut.
    - Sonst: Cache als Verzeichnis pro Eintrag mit Lua-Tabelle statt Zip nachbauen.
3. **Teal-CLI vollständig.** Alle Optionen aus `cli.py`: eigene Templates, Titelbild, Bibliographien, Folien und Lehrerausgabe, `--keep-build`, `--verbose`, Font-Cache. Unter `tl check` typgeprüft und per `scripts/bundle.lua` gebündelt.
4. **Tests portiert und parallel geprüft.** `tests/cli_integration.py` wird ein Lua-Test. Eine Zeit lang laufen beide CLIs in der CI gegen dieselben Beispiele.
5. **Python entfernen.** `cli/mark2tex_cli/`, `pyproject.toml`, `setup.py`, `setup.cfg`, `MANIFEST.in` und der Wheel-Job verschwinden. README und `make dist` werden angepasst, Installation über TeX Live. **Erledigt:** Python-Code, Paketdateien, `make cli-integration` und der CI-Schritt sind entfernt; README, `PROJECT_STATUS.md` und `docs/` beschreiben nur noch die texlua-CLI.

## Tests

Alle neuen Tests laufen unter `texlua` im Stil von `tests/run.lua` und rufen die gebündelte CLI per `os.spawn` auf. Die CI läuft unter Ubuntu, macOS wird lokal geprüft.

| Bereich | Test | Erwartung |
| --- | --- | --- |
| Grundfunktion | jedes Beispiel in `examples/cli/` bauen | PDF entsteht, Exitcode 0 |
| Grundfunktion | gleiche Ausgabe wie die Python-CLI (Phase 4) | gleiche Seitenzahl und gleicher Text laut `pdftotext` |
| Fehler | Markdown mit Konverterfehler, TeX-Fehler | Exitcode ≠ 0, Diagnose mit Datei und Zeile, altes PDF unverändert |
| Bibliographie | Dokument mit und ohne Zitat | Biber läuft nur bei Zitaten |
| Cache | zweiter Lauf ohne Änderung | kein LuaLaTeX-Lauf, schneller als der erste |
| Cache | geänderte `.md`, `.bib`, Template oder Titelbild | Neubau |
| Cache | zwei Builds derselben Quelle gleichzeitig | beide erfolgreich, PDF vollständig |
| Format-Cache | Format beschädigen oder entfernen | Rückfall auf regulären Build |
| Watch | Quelle ändern, zweimal innerhalb einer Sekunde | jede Änderung löst einen Build aus, das letzte PDF entspricht dem letzten Stand |
| Watch | Fehler in der Quelle, dann behoben | Watch läuft weiter, baut nach der Korrektur |
| Abbruch | SIGINT an die Prozessgruppe während des Builds | nach 2 s läuft kein `latexmk`/`lualatex` mehr, altes PDF intakt |
| Abbruch | SIGTERM nur an die CLI-PID, einzelner Build | Kinder enden durch SIGPIPE innerhalb weniger Sekunden |
| Abbruch | SIGTERM an die PID im Watch-Modus | kein `latexmk -pvc` mehr vorhanden |
| Abbruch | `kill` während `\dump` | kein beschädigtes `.fmt` unter dem endgültigen Namen |
| Verteilung | Installation aus `make dist` in einen leeren `TEXMFHOME` | `mark2tex --version` läuft ohne Python |

**Messungen für die Entscheidungen in Phase 1 und 2:** Zeit für ersten Build, Neubau ohne Änderung und Neubau nach einer Zeile Änderung, jeweils mit `examples/cli/waermeleitung.md`, heute und neu.

## Offene Fragen und Risiken

- [ ] Verträgt sich der Format-Cache (`-fmt`) mit `latexmk -pvc` und `\mdinput`? Ungeprüft, Phase 1 klärt es.
- [ ] Erkennt latexmk geänderte Pakete außerhalb des Projekts so zuverlässig wie der heutige Zip-Cache mit `recorded_inputs`?
- [ ] Ist das `zip` in LuaTeX wirklich nur lesend? Wichtig nur, falls Phase 2 scheitert.
- [ ] Wie bleibt `--verbose` im Watch-Modus erhalten, wenn latexmk direkt ins Terminal schreibt (`-silent` und eigene Logdatei)?
- [x] Wo liegt das feste Build-Verzeichnis? Im Nutzer-Cache, eines pro Ziel-PDF, mit automatischem Aufräumen.
- [x] README: Hinweis, dass alte `.mark2tex-cache/`-Ordner der Python-CLI gelöscht werden können.

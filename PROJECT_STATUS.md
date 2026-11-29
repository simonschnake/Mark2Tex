# Mark2TeX Projektstatus

Stand: 29. November 2026. Die genaue Syntax und Installation stehen in README.md.

## Aktueller Stand

Mark2TeX ist ein LuaLaTeX-Paket für einen bewusst LaTeX-nahen Markdown-Subset,
ergänzt um eine texlua-CLI, die aus einer einzelnen Markdown-Datei ein PDF baut.
Die Implementierung ist in Module für Block- und Inline-Parsing, Mathematik,
Links, Fußnoten, Fenced Divs, Vorlesungslayout, Kommentare, Diagnosen,
AST-Knoten, Ausgabe und Konvertierung aufgeteilt.

Unterstützt werden Überschriften, Absätze, horizontale Linien, Formatierungen,
Inline-Code, fenced Code und rohe TeX-Blöcke, Listen mit Verschachtelung,
Blockquotes, Pipe-Tabellen, Zitationen, Mathematik, rohe LaTeX-Umgebungen,
Links und Fußnoten. HTML-Kommentare bleiben als Kommentare im generierten TeX
erhalten.

### Parser

- Der Blockparser liest Zeile für Zeile: An jedem Zeilenanfang werden die
  Blockregeln in fester Reihenfolge versucht, der Rest ist Absatztext, der in
  Setext-Überschriften, Absätze (`Paragraph`) und Leerzeilen (`Blank`)
  zerfällt. Inline-Konstrukte enden am Absatz. Zitate und Listenpunkte lesen
  ihre Zeilen mit demselben Parser und kennen über eine Zeilenzuordnung ihre
  Quellzeilen; Divs funktionieren auch dort.
- Getypter AST: getrennte Inline- und Block-Unions, der Writer verzweigt per
  `is` ohne Casts.
- `make parser-diff` vergleicht Rohblöcke, Warnungen und TeX mit einer
  git-Revision über Golden-Eingaben, CommonMark-Beispiele, ein Fuzz-Korpus
  und auf Wunsch weitere Texte (z. B. die Dissertation).

### Teal

- Alle Module in `src/mark2tex/` sind in Teal geschrieben; dort liegt kein
  generiertes Lua mehr. `make teal-gen` baut daraus ein einziges Bundle
  `mark2tex.lua`, das alle Module per `package.preload` registriert. Nur das
  Bundle ist committet (als `linguist-generated`, ohne Diff-Anzeige). Paket
  und Overleaf-ZIP bestehen zur Laufzeit aus `mark2tex.sty` und
  `mark2tex.lua` und brauchen kein Teal. Die CLI in `src/cli/mark2tex-cli.tl`
  wird ebenso nach `mark2tex-cli.lua` übersetzt und committet. Das ganze
  Projekt ist damit in einer Sprache geschrieben; Python wird nicht mehr
  gebraucht.
- Teal 0.24.1 ist gepinnt. Ohne `tl` im `PATH` wird es per texlua nach
  `.luarocks/` gebootstrappt. Compiler-Einstellungen liegen in `tlconfig.lua`.
- `make teal-check` schlägt fehl, wenn das committete Bundle von den Quellen
  abweicht. `make dist` prüft das per `teal-check` und führt vor dem Packen die
  Tests aus.
- Typisiert sind AST (ein Record je Knotentyp, getrennt in die Stufen
  `nodes.RawBlock` vor und `nodes.Block`/`nodes.Inline` nach dem Inline-Parsing,
  dazu `nodes.Document`), Konfiguration
  (`default_config` ist Typ und Default zugleich) und die gemeinsame
  Warnungsschnittstelle `diagnostics.Issue`. Externe Module (LPeg, LFS, MD5)
  sind über `.d.tl`-Dateien deklariert.

### CLI und Vorlesungen

- `--bibliography DATEI.bib` (wiederholbar) bzw. `MARK2TEX_BIBLIOGRAPHY` für
  eine Standarddatei: Das Literaturverzeichnis erscheint nur, wenn das
  Dokument zitiert; `--citation-style` wählt den biblatex-Stil,
  `--no-bibliography` ignoriert die Standarddatei. Eigene Templates nutzen
  `\ifMarkTwoTeXHasBibliography` (eine `.bib` ist angegeben),
  `\MarkTwoTeXBibliographySetup` und `\MarkTwoTeXHasCitations` (das Dokument
  zitiert).
- Ein Kopfblock am Anfang der Markdown-Datei (Pandoc-Stil, kleine
  YAML-Teilmenge in `src/mark2tex/front_matter.tl`) setzt Titel, Autor, Datum,
  Format, Layout und Literatur; die Kommandozeile hat Vorrang, Pfade gelten
  relativ zur Datei. `\mdinput` überspringt den Block. Im Watch-Modus wird er
  vor jedem LaTeX-Lauf neu gelesen.
- `mark2tex notes.md` baut ein PDF ohne eigenes LaTeX-Projekt. Die CLI ist
  ein texlua-Skript (macOS und Linux); Installation per `make install-cli`
  aus dem Checkout oder mit dem TeX-Live-Archiv, das Skript und Templates
  unter `scripts/mark2tex/` bzw. `tex/latex/mark2tex/` mitbringt.
- Standard-Templates: ein Ordner mit `template.yaml` in
  `~/.config/mark2tex/templates` (oder `$MARK2TEX_TEMPLATES`) nennt die
  LaTeX-Datei je Format, TeX- und Schriftpfade und Voreinstellungen;
  `template: NAME` im Kopfblock oder `--template NAME` wählt ihn,
  `--templates` listet sie.
- Mehrere Varianten mit einem Aufruf: `--format`/`--audience` bzw. `format`/
  `audience` im Kopfblock nehmen Listen; jede Kombination wird als eigenes
  PDF parallel gebaut (eigene Kindprozesse mit `--variant`), nicht passende
  Einstellungen entfallen dort. Watch beobachtet alle, Ctrl-C beendet alle.
- Formate `text`, `handout` und `slides` (Beamer) aus derselben Quelle,
  jeweils auch als Dozentenausgabe (`--instructor`/`--dozent`). Dazu
  Speaker-Notes, Schreibrand, `--slide-level`, `--h1 section|frame|hide`.
- Eigene vollständige LaTeX-Templates können CLI-Optionen auswerten;
  Beispiele liegen in `examples/cli/`.
- latexmk baut in einem dauerhaften Build-Verzeichnis je PDF unter
  `~/.cache/mark2tex/builds/` und nur, wenn sich eine aufgezeichnete Eingabe
  geändert hat. `--watch` nutzt `latexmk -pvc` und reagiert auch auf
  Template, eingebundene Dateien, `.bib` und Titelbild. Eine Sperre
  verhindert parallele Builds desselben PDFs; verwaiste oder 30 Tage alte
  Build-Verzeichnisse werden aufgeräumt, `--clean`/`--clean-all` löschen sie
  gezielt. Fehlgeschlagene Builds behalten das letzte PDF.
- Paketoptionen `profile=handout|slides`, `slide-level`, `audience` und `h1`
  bieten dasselbe Vorlesungslayout auch für `\mdinput` in eigenen Projekten.
- Folienstruktur nach Pandoc-Beamer-Konventionen: Überschriften, `---` (oder `***`, `___`) als
  Fortsetzungsfolie, `. . .` als Overlay.
- Fenced Divs im Pandoc-Stil steuern die Sichtbarkeit (`script`, `slides`,
  `instructor`, `student`, auch kombiniert) und Annotationen (`footer`,
  `notes`). Falsche Verschachtelung erzeugt Warnungen, fehlende oder
  überzählige Schlusszäune einen Abbruch mit Zeilennummer. Die früheren
  HTML-Kommentar-Direktiven sind ersetzt.
- Divs auch in Listenpunkten und Zitaten (eigene Zeilenzuordnung der
  Container); ein Listenpunkt, der nur aus einem ausgeblendeten Div besteht,
  entfällt samt Aufzählungszeichen. `notes`/`footer` bleiben auf oberster
  Ebene (in Vorlesungen sonst ein Fehler).
- `columns`/`column`-, `figure`- und `caption`-Divs für Spaltenlayout und
  Abbildungen (TikZ, `\input`, Bilder). Eigenständige Markdown-Bilder mit
  `{width=…em}` werden unterstützt; das Paket lädt dafür TikZ und adjustbox.

### Weitere Ergänzungen seit dem letzten Stand

- Alphabetische Aufzählungen und Startwerte für nummerierte Listen.
- Referenzierte und Inline-Fußnoten mit Formatierung, mehrzeiligen
  Definitionen und wiederholten Verweisen; Warnungen bei ungültigen Markern.
- CommonMark-Konstrukte, die nicht mit LaTeX kollidieren: Flanking-Regeln für
  Hervorhebungen (`snake_case` bleibt wörtlich und wird als `\_` ausgegeben),
  horizontale Linien aus `***`, `___` und `- - -`, schließende `#`-Folgen,
  lose Listen, harte Zeilenumbrüche mit `\` am Zeilenende, Referenzlinks,
  Inline-Bilder, Setext-Überschriften mit `===` und Markdown-Escapes für
  `* + < > | ? \``. Tests in `tests/commonmark_*.test` und
  `tests/unit_commonmark.lua`; der Fuzzer erzeugt die neuen Konstrukte mit.
- CommonMark-Konformitätstest: Alle 652 Beispiele der Spezifikation 0.31.2
  (`tests/commonmark/spec.lua`, CC-BY-SA 4.0) werden konvertiert und über eine
  gemeinsame Normalform mit dem HTML der Spezifikation verglichen. Aktuell
  bestehen 405; `tests/commonmark/report.md` zeigt den Stand je Abschnitt,
  `make test` schlägt fehl, wenn ein Beispiel aus `passing.txt` zurückfällt.
  Nach Verbesserungen: `lua tests/commonmark/conformance.lua --update`.
- Ein `#` in Prosa und Überschriften wird als `\#` ausgegeben. Ein
  einzelner Backslash am Ende einer Überschrift bleibt sichtbar. Interne
  Fußnoten-Platzhalter werden auch neben unvollständigen optionalen
  TeX-Argumenten aufgelöst. Die Cache-Versionskennung steht bei v27.
- Lazy Continuation in Zitaten und Listenpunkten wie in CommonMark: Eine
  Zeile ohne `>` bzw. Einrückung setzt den Absatz fort, in dem der Container
  endet (auch verschachtelt), außer sie beginnt selbst einen Block (Marker,
  Überschrift, Linie, Fence, LaTeX-Umgebung, Display-Mathematik, `:::`,
  HTML-Kommentar). Folgt ein Absatz ohne Leerzeile auf eine Liste, gehört er
  jetzt zum letzten Punkt. Konformität: 405 von 652 Beispielen.
- Listen als echte Container: Ein Listenpunkt enthält Blöcke (weitere
  Absätze, Code-Fences, Zitate, Tabellen, Display-Mathematik, verschachtelte
  Listen, Fußnoten- und Linkdefinitionen). Fortsetzungszeilen gehören zum
  Punkt, wenn sie tiefer als sein Marker eingerückt sind; die Einrückung bis
  zur Inhaltsspalte wird entfernt. `3.14 …` am Zeilenanfang ist keine
  Aufzählung mehr (Marker brauchen Leerraum dahinter). Über Div-Grenzen
  getrennte Punkte derselben Liste bleiben eine Liste.

### Älterer Stand, weiterhin gültig

- Inline-Links, URL- und E-Mail-Autolinks; Links setzen separat geladenes
  `hyperref` voraus.
- Inline-Code stellt LaTeX-Sonderzeichen wörtlich dar. Der Text außerhalb
  von LaTeX-Kommandos und Mathematik erhält Escape-Sequenzen für `&`,
  `%`, `#` und wörtliche Unterstriche. Kommentare verwenden `<!-- -->`.
- Der Ausgabe-Cache berücksichtigt Inhalt, Konfiguration und die
  Versionskennung.
- Markdown-Dateien werden im LuaTeX-Recorder registriert; `\mdincludeonly`
  unterstützt selektive Includes.
- `make dist` baut ein TeX-Live-Archiv; `make overleaf-zip` ein Upload-Bundle.

## Verifikation

- `make test` führt 192 Lua- und Fixture-Tests sowie einen kurzen Fuzzlauf
  aus. Es vergleicht die Beispiele und Fixtures in sechs Profilvarianten mit
  den Golden-Snapshots in `tests/golden/`.
- `make teal-check`: das Bundle stimmt mit den Teal-Quellen überein.
- `make coverage`: Zeilenabdeckung der Teal-Module aus Unit-, Golden- und
  kurzem Fuzzlauf (derzeit 99,8 %), ohne zusätzliche Abhängigkeit; die CI
  schlägt unter 99,5 % fehl. Annotierte Listings in `tests/tmp/coverage/`.
- `make coverage-cli`: dieselbe Messung für die CLI während ihrer
  Ende-zu-Ende-Suite (derzeit 98,8 %, Grenze 98 %); ein `texlua`-Shim im
  `PATH` leitet jeden Start des Skripts, auch die Watch-Hooks, durch den
  Zeilen-Hook.
- `make latex-smoke`: zwei LuaLaTeX-Läufe für aufgelöste Verweise,
  Recorder-/Ausgabeprüfungen und tatsächliche PDF-Linkziele.
- `make -j2 latex-lecture`: Handout, Folien und Annotationen als PDFs bauen
  und mit `pdfinfo`/`pdftotext` prüfen.
- `make cli-texlua` testet die CLI Ende-zu-Ende (54 Tests, parallel in
  Gruppen: Optionen, Varianten, Literatur, Templates, Watch, Sperren,
  Aufräumen, Abbruch).
  `make cli-dist-check` führt dieselben Tests mit der aus dem
  TeX-Live-Archiv installierten CLI aus. Der CommonMark-PDF-Test prüft
  Überschriften, Umbruch, Liste, Inline-Bild und die beiden Linkziele.
- GitHub Actions führt diese Prüfungen bei Pushes und Pull Requests aus.
  Der wöchentliche Lauf prüft auf dem Standardbranch zusätzlich 16.000
  Fuzz-Eingaben mit einem Seed aus dem UTC-Datum.

Die Tests decken unter anderem reale Dissertationstexte, Listen, Tabellen,
Mathematik, Kommentare, Fußnoten, Links, Vorlesungsprofile und fehlerhafte
Eingaben ab. Das Testverzeichnis `tests/tmp/` wird bei frischen Checkouts
automatisch angelegt.

## Offene Arbeiten

- Nur `nodes.content` (für den Mathe-Durchlauf) greift noch ungetypt auf
  Knoten zu; Zeilenpositionen tragen bisher nur Div-Zäune und Warnungen,
  noch nicht jeder Block.
- Die einzelnen Blockregeln sind weiterhin LPeg-Muster; die Steuerung liest
  Zeile für Zeile. Container werden rekursiv gelesen statt über einen
  expliziten Stapel nach CommonMark.
- Diagnosen existieren für Mathematik, LaTeX-Umgebungen und Fenced Divs;
  Positionsangaben und Warnungen für weitere Parserfälle können verbessert werden.
- Vollständige CommonMark-Kompatibilität ist kein Ziel; die README-Liste
  „Deliberately unsupported“ nennt die bewussten Abweichungen (u. a.
  eingerückte Codeblöcke, Setext mit `---`, TeX-Escapes, HTML, Task-Listen).
  Eine weitere Lücke laut Konformitätsbericht ist die CommonMark-Regel, dass
  erst die Inhaltsspalte verschachtelt.
- Normaler Text wird bewusst nicht vollständig für LaTeX escaped. Rohe
  LaTeX-Kommandos und Mathematik bleiben Teil des Schreibstils.
- Weitere Grenzfälle für verschachtelte Inlines, Include-Pfade und große
  Dateien sowie Performance sind noch nicht systematisch abgesichert.
- Die Archive sind eine Grundlage für Distribution; eine CTAN-Veröffentlichung
  und die dazugehörigen Prüfungen stehen noch aus.
- Die CLI hat keinen vorkompilierten Format-Cache mehr; der erste Build eines
  PDFs ist dadurch langsamer als mit dem früheren `--cache-format`.

## Designentscheidungen

LaTeX-Funktionalität hat Vorrang vor strikter Markdown-Konformität. Unklare
Eingaben sollen möglichst erhalten bleiben und gezielt Warnungen liefern.
Caching soll konservativ bleiben. Ziel ist ein normal installierbares
LaTeX-Paket; LuaRocks ist kein zentrales Distributionsziel. Teal ist ein
reines Entwicklungswerkzeug, ausgeliefert wird generiertes Lua. Die CLI ist
ein Zusatz für Einzeldokumente; die direkte Einbindung in LaTeX-Projekte
bleibt ein Kernanwendungsfall, die Dissertation der Kompatibilitätsmaßstab.

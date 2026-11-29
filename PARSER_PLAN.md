# Plan: zeilenorientierter Blockparser und strenger AST

## Ziel

1. **Ein Blockparser, der Zeile für Zeile arbeitet**, nach dem Verfahren der
   CommonMark-Spezifikation: ein Stapel offener Container (Dokument, Zitat,
   Listenpunkt, Fußnotendefinition, Div), pro Zeile zuerst die Fortsetzung
   der offenen Container prüfen, dann neue Blöcke öffnen, dann die Zeile dem
   offenen Blatt (Absatz, Code, Umgebung …) zuschlagen. Kein erneutes Parsen
   von Container-Inhalten als String.
2. **Ein strenger AST**: eigene Knotentypen je Stufe, ein echter Absatzknoten,
   Zeilenpositionen an jedem Block, kein Cast im Writer.

Nicht-Ziel: volles CommonMark. Eingerückte Codeblöcke, HTML-Blöcke, TeX-Escapes
und die übrigen Punkte aus „Deliberately unsupported“ bleiben, wie sie sind.

## Ausgangslage

- **Grammatik mit Auffangregel:** `parse_blocks.tl` ist eine LPeg-Grammatik.
  Absätze sind die Auffangregel `other`, also alles zwischen zwei
  Blockelementen. Ein `RawOther` umfasst deshalb **mehrere Absätze samt
  Leerzeilen**, und reine Leerraum-Knoten tragen die Leerzeilen zwischen
  Blöcken bis in den Writer.
- **Inline über Absatzgrenzen:** Inline-Konstrukte reichen dadurch über
  Absatzgrenzen: `*eins⏎⏎zwei*` wird zu `\emph{eins⏎⏎zwei}`, `$a⏎⏎b$` sieht der
  Parser als Mathematik über einen Absatzwechsel (in TeX ein Fehler).
- **Container als Strings:** Listen und Zitate werden zeilenweise gescannt,
  ihr Inhalt aber als String gespeichert und in `parse.tl` erneut geparst.
  Für die lazy Fortsetzung muss der bisherige Inhalt dafür eigens geparst
  werden (`ends_in_paragraph`), mit Cache, damit es linear bleibt.
- **Divs nur oben:** Divs sind flache Zaun-Knoten, nur auf oberster Ebene
  erkannt (die Grammatik für verschachtelte Inhalte kennt sie nicht).
  `divs.select` baut die Schachtelung nachträglich und rechnet Positionen
  über `locate` aus dem maskierten Quelltext zurück.
- **Vorlesungsvariante:** Folienumbruch und Pause entstehen über eine zweite
  Grammatik. Setext-Überschriften entstehen in einem Nachlauf
  (`postprocess`). Fußnotendefinitionen bleiben Strings bis zu ihrer
  Auflösung.
- **Typen:** `RawBlock` und `Block` teilen sich Records (`HorizontalRule`,
  `Latex` …). `Other` steht für „Absatz“ und für „Inline-Lauf“. Der Writer
  greift über `ContentView` und Casts generisch zu.

## Absicherung

Der Umbau ist nur so gut wie der Vergleich mit dem alten Parser:

- **Differenztest** `tests/parser_diff.lua`: alter und neuer Parser über alle
  Golden-Eingaben (86 × 6 Profile), die CommonMark-Beispiele, ein festes
  Fuzz-Korpus und, lokal, die Dissertation. Jede Abweichung ist entweder ein
  Fehler oder steht in der Liste beabsichtigter Änderungen unten.
- Golden-Snapshots, Konformität (keine Regression, 405/652), Fuzz-Eigenschaften,
  Coverage ≥ 99,5 %, LaTeX- und CLI-Tests wie bisher.
- **Laufzeit:** linear. Vorher und nachher wird die Umwandlung der
  Dissertation gemessen.

## Phasen

Container werden rekursiv gelesen: Ein Zitat oder Listenpunkt sammelt seine
Zeilen (ohne Marker bzw. Einrückung) und liest sie mit demselben Parser.
Das entspricht der heutigen Semantik samt Sonderregeln wie „ein Fence gehört
nur als Ganzes zum Listenpunkt“, die ein expliziter Stapel nach CommonMark
nur mit Vorausschau über erst noch zuzuschneidende Zeilen abbilden könnte.

`make parser-diff` (mit `PARSER_DIFF_EXTRA=~/phd_thesis/thesis`) vergleicht
Rohblöcke und TeX-Ausgabe mit dem Parser von `main`.

1. **Erledigt:** **Neuer Blockparser, alte Ausgabe.** `block_parser.tl` liest Zeilen mit
   Container-Stapel und erzeugt zunächst *dieselbe* `RawBlock`-Liste wie
   heute: dieselben Knoten, Container-Inhalte als String, Leerraum-Knoten.
   Der Differenztest vergleicht die Rohblöcke exakt. Umgeschaltet wird erst,
   wenn alles gleich ist. So bleibt der Parserwechsel getrennt von jeder
   AST-Änderung.
2. **Erledigt:** **Container mit Kindblöcken und Zeilenpositionen.** Zitate und Listenpunkte tragen ihre Blöcke
   direkt statt eines Strings. Das erneute Parsen in `parse.tl` und
   `ends_in_paragraph` entfallen, die lazy Fortsetzung wird eine Eigenschaft
   des Stapels.
   Dazu (aus Phase 4 vorgezogen): `comments.line_numbers` ordnet jeder Zeile
   des geschützten Texts ihre Quellzeile zu, Container geben Ausschnitte
   davon an ihre Kinder weiter, und Div-Zäune tragen Zeile und Spalte selbst.
   `divs.select` braucht kein `locate` mehr.
3. **Erledigt:** **Absatzknoten.** Ein `Paragraph` pro Absatz statt `Other`-Läufen. Der
   Writer erzeugt die Leerzeilen zwischen Blöcken selbst. Die Ausgabe bleibt
   byte-gleich, außer bei Inline-Konstrukten über Absatzgrenzen (siehe unten).
   Umgesetzt als Aufteilen des Absatztexts: erst Setext-Überschriften im
   ganzen Text (wie bisher), dann Absätze, jeder mit den Leerzeilen davor und
   dem Zeilenumbruch nach seiner letzten Zeile. So bleiben Leerzeilen in
   Folien, Setext-Fälle und ein Backslash am Absatzende (in der Thesis) wie
   zuvor. Gegenüber `main` weichen 3 von 3759 Eingaben ab: ein `~~` über eine
   Leerzeile (beabsichtigt) und zweimal nur die Reihenfolge von Warnungen.
4. **Erledigt:** **Divs in Containern.** Div-Zäune öffnen und schließen
   Container im Stapel. `divs.select` wird ein Baumdurchlauf. Jeder Block
   kennt seine Startzeile, das `locate`-Rückrechnen entfällt.
5. **Strenge Typen.** Getrennte Records je Stufe (`block`, `ast`), keine
   geteilten Records, kein `ContentView`-Cast im Writer, typisierte
   Traversierung.
6. **Aufräumen.** Alte Grammatik entfernen, Doku (README, PROJECT_STATUS,
   Kommentare), Konformitätsbericht aktualisieren.

Jede Phase ist für sich mergebar.

## Beabsichtigte Änderungen der Ausgabe

- Inline-Konstrukte enden am Absatz (Phase 3): Ein unpaariges `*`, `**`, `$`
  usw. vor einer Leerzeile bleibt wörtlich, wie in CommonMark.
- Eingerückte `:::`-Zeilen in Listenpunkten und hinter `>` sind Div-Zäune
  (Phase 4), bisher waren sie Text. Fehlerhafte Zäune dort stoppen die
  Umwandlung wie auf oberster Ebene (im Fuzz-Korpus 21 kaputte Eingaben).

## Entscheidungen

- [x] Inline-Konstrukte enden am Absatz (Phase 3), wie in CommonMark.
- [x] Divs funktionieren auch in Listen und Zitaten (Phase 4), etwa einzelne
      Listenpunkte, die nur in der Dozentenfassung erscheinen:

      ```md
      - Für alle
      - ::: instructor
        Nur für Dozenten
        :::
      ```

- [x] HTML-Kommentare bleiben vorerst Platzhalter vor dem Blockparser.

# Globale Inhaltsblöcke

Unter **Inhaltsblöcke** innerhalb eines Projekts lassen sich wiederverwendbare
Abschnitte anlegen und mit dem visuellen Editor bearbeiten. Namen sind änderbar;
das Kürzel ist dauerhaft, damit bestehende Verknüpfungen gültig bleiben.

Im visuellen Kampagneneditor stehen sie unter **Layout gestalten → Inhaltsblöcke**.
Anklicken oder an die gewünschte Stelle ziehen. Der eingesetzte Block zeigt den
aktuellen Inhalt; seine Texte werden ausschließlich über **Zentral bearbeiten**
geändert. **Blöcke aktualisieren** lädt zentrale Änderungen auch in einen bereits
geöffneten Editor. Speichern und Vorschau aktualisieren sie ebenfalls automatisch.

Der MJML-Codeeditor kann den Platzhalter `{{ blocks.footer }}` direkt innerhalb
von `<mj-body>` verwenden. Jeder Block enthält vollständige MJML-Abschnitte,
also keine einzeln in einen Textabsatz einsetzbaren Textvariablen. Unterstützt sind
der visuelle Baukasten und MJML-Kampagnen/-Templates. Blöcke können Bilder, Texte,
Buttons, Spalten und persönliche Liquid-Platzhalter enthalten. Verschachtelte
globale Blöcke sind nicht erlaubt.

## Speicherung und Versand

`templates_content_blocks` enthält Projekt, Name, Kürzel, MJML, visuelles Projekt
und eine Versionsnummer gegen gleichzeitiges Überschreiben. Keine neue Anmeldung
oder zusätzliche Berechtigung: dieselbe Projektberechtigung wie für Templates.
Die UI bietet bewusst keine Löschung an, die bestehende Verknüpfungen beschädigt.

Im visuellen Kampagnenprojekt wird nur die Referenz gespeichert, nicht die zentral
gepflegten Kinder. Der MJML-Export enthält den Platzhalter. Vor Liquid werden
Referenzen mit dem Inhalt aus demselben Projekt ersetzt; persönliche Anreden und
Abmeldelinks werden danach für den jeweiligen Empfänger aufgelöst. Der Liquid-Cache
berücksichtigt den Blockinhalt. Fehlende Referenzen verhindern gültige Ausgabe.

Zu Versandbeginn wird innerhalb derselben Datenbanktransaktion wie die
Empfängererzeugung der Stand der verwendeten Blöcke in
`mailings_campaigns.content_blocks_snapshot` festgehalten. Empfängerjobs und das
öffentliche Archiv verwenden diesen Stand. Geplante Kampagnen beziehen den aktuellen
Inhalt bis zum Versandstart. Klonen übernimmt keine Momentaufnahme; die neue Kampagne
verwendet wieder die zentrale Fassung. Über API/Formulardaten ist die Momentaufnahme
nicht editierbar. Fehlende oder ungültige Inhalte brechen den Versand vor der
Empfängererzeugung ab.

## Prüfung

`test/keila/templates/content_blocks_test.exs` prüft Projekttrennung, eindeutige und
stabile Kürzel, verschachtelte Referenzen, parallele Änderungen, aktualisierte
Entwürfe/geplante Mails, Liquid-Kontext, fehlende Referenzen und den Versandstand
einschließlich Klonen. `test/keila_web/live/content_block_test.exs` prüft Verwaltung,
visuelle Speicherung und die Projektgrenze in den Web-Routen.

Browserharness: `assets/test/visual-editor.html` verwendet den echten Editor mit
einem zentralen Testblock. Einfügen, Speichern und Wiederöffnen prüfen; der MJML-Export
muss `{{ blocks.footer }}` enthalten, das JSON keine zwischengespeicherten Kinder.
**Globalen Testblock ändern** simuliert die zentrale Änderung. Nach Aktualisieren
oder Wiederöffnen muss „Stand zwei“ erscheinen. Eine lokale Textbearbeitung des
verknüpften Blocks darf nicht möglich sein.

Die Migration ergänzt nur eine neue Tabelle und eine nullable Kampagnenspalte.
Bestehende Kampagnen werden nicht umgeschrieben. Ein Image-Rollback ist ohne
Datenbank-Restore möglich; neue Kampagnen mit Blockreferenzen benötigen allerdings
den neuen Renderer und dürfen mit dem alten Image nicht versendet werden.

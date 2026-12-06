# Manuelle Kontaktlisten

Unter **Listen** können Benutzer eines Projekts benannte Listen anlegen,
umbenennen und Kontakte suchen, auswählen, hinzufügen oder entfernen.
Die Auswahl „Alle Kontakte auf dieser Seite“ umfasst höchstens die 50 sichtbaren
Kontakte. Ein Kontakt kann Mitglied mehrerer Listen sein. Das Entfernen aus einer
Liste löscht keinen Kontakt und ändert weder andere Listen noch seine Daten.

In den Kampagneneinstellungen stehen manuelle Listen als „Liste: Name“ unter
**Segment oder Liste** zur Verfügung. Beim Versandstart werden die dann aktuellen
Mitglieder ermittelt. Änderungen an einer Liste verändern keine bereits erzeugten
Nachrichten. Leere Listen haben keine Empfänger; sie bedeuten niemals alle Kontakte.

Gesperrte und abgemeldete Kontakte dürfen zur Dokumentation Mitglieder sein.
Die Oberfläche zeigt ihren Versandstatus. Die Listenfilter schließen inaktive
Versandstatus sowie Ausgetreten/Blacklist aus. Die vorhandene dauerhafte
Adresssperre wird zusätzlich unverändert am letzten Versandweg geprüft.
Hinzufügen und Entfernen erteilen keine Versandfreigabe.

Die Listenverwaltung verwendet die vorhandenen Projektberechtigungen und den
CSRF-Schutz. Fremde Kontakt-IDs werden für den gesamten Änderungsvorgang abgewiesen.
Mitgliedschaftsänderungen werden gegen den gesperrten aktuellen Listenstand
zusammengeführt, damit parallele Änderungen nicht überschrieben werden.

## Speicherung und Kompatibilität

Eine Liste ist ein `contacts_segments`-Datensatz mit `kind = manual` und einem
geschützten Filter aus expliziten Kontakt-IDs, aktivem Versandstatus und den
Statusausschlüssen. Bestehende Segmente erhalten `kind = dynamic` und bleiben
inhaltlich unverändert. Es werden keine Kontaktfelder für neue Listen benötigt.
Das Löschen eines Kontakts entfernt ihn aus den Treffern; ein späterer Kontakt mit
derselben E-Mail-Adresse erbt keine Mitgliedschaft. Nicht mehr existierende IDs
können im Filter verbleiben, liefern aber keine Treffer.

Die generische Segment-API darf Listenfilter nicht überschreiben. Umbenennen ist
möglich. Listen, die von einer Kampagne referenziert werden, können weder in der
Oberfläche noch über die API gelöscht werden: Ein Löschen mit anschließender
Umstellung auf alle Kontakte wird dadurch verhindert. Andere ungenutzte Listen
können nach Bestätigung gelöscht werden, ohne ihre Kontakte zu löschen.

Eine Änderung verarbeitet höchstens 1.000 explizite Kontakt-IDs; die Oberfläche
verwendet 50 pro Seite. Die Implementierung ist für die Listen der Loge gedacht.
Für sehr große Verteiler wäre eine normalisierte Mitgliedschaftstabelle der
nächste technische Schritt.

## Betrieb

Migration: `20261206110000_add_manual_contact_lists.exs` (zusätzliches Feld, Check
und eindeutiger Listenname je Projekt). Vor Aktivierung Datenbank, Compose-Datei,
Umgebungsdatei und Uploads sichern. Nur den Keila-Container ersetzen.
Es werden keine bestehenden Segmente in manuelle Listen umgewandelt und keine
Kontakte automatisch neuen Listen zugeordnet.

Das vorherige Arbeitskalender-Image versteht die gespeicherten Listenfilter,
bietet aber keine Listenoberfläche oder den neuen Löschschutz. Bei einem Rollback
Listen nicht über den allgemeinen Segmenteditor verändern oder löschen.

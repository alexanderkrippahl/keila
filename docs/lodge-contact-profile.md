# Logenprofil und Kommunikationssperre

Dieser Patch erweitert Keila 0.40.2 einschließlich des PDF-Anhang-Patches.
Die vorhandene Projekt- und Benutzerverwaltung bleibt zuständig.

## Aktivierung

`LODGE_PROFILE_PROJECT_IDS` enthält die öffentlichen Projekt-IDs, durch Kommas
getrennt. Für Licht am Stein: `np_BzLMaLXv`. Ohne diese Einstellung werden die
zusätzlichen Formularfelder nicht angezeigt. Eine bereits gespeicherte
Kommunikationssperre bleibt auch nach Abschalten der Einstellung wirksam.

## Felder

Die Logenfelder liegen unter `contact.data`. Andere JSON-Daten bleiben beim
Bearbeiten über das Formular erhalten; sie stehen unter „Weitere Daten“.

| Schlüssel | Bedeutung |
| --- | --- |
| `anrede_normal` | Vollständige normale Anrede, unabhängig von der Ordensanrede |
| `anrede_orden` | Vollständige Ordensanrede |
| `logenstatus` | `suchender`, `bruder_licht_am_stein`, `bruder_extern`, `freund_der_loge`, `ausgetreten`, `blacklist` |
| `suchendenstatus` | Einer der zehn vorhandenen Nona-Phasennamen; keine Synchronisation |
| `grad` | Tatsächlicher Grad als JSON-Zahl 1 bis 11; leer bleibt unbekannt |
| `loge` | Logenname, insbesondere bei externen Brüdern |
| `arbeitskalender` | Checkbox „Arbeitskalender zusenden“: JSON-Boolean `true` (Ja) oder `false` (Nein); fehlend bedeutet Nein |

Die Arbeitskalender-Auswahl ist unabhängig vom Logenstatus. Neue Kontakte starten
ohne Häkchen. Die einmalige Aktivierung für bestehende interne und externe Brüder
wird bei späteren Änderungen nicht automatisch wiederholt; individuelle Abwahlen
bleiben damit erhalten. Die Auswahl erteilt keine Versandfreigabe und hebt keine
Kommunikationssperre auf. API und CSV akzeptieren auch `"true"` und `"false"` und
speichern sie als JSON-Booleans. Das Segment „Arbeitskalender“ verwendet:

```json
{"status":"active","data.arbeitskalender":{"$in":[true]}}
```

Die sechs deutschen Statusbezeichnungen werden bei API-/CSV-Eingaben ebenfalls
akzeptiert und normalisiert. Ungültige Grade/Statuswerte werden abgelehnt.
Die Oberfläche zeigt den berechneten Versandgrad: 1 bleibt 1, 2 bleibt 2,
3 bis 11 werden als 3 behandelt. Gespeichert bleibt der tatsächliche Grad.
Spätere Segmente filtern deshalb für Versandgrad 3 nach `data.grad >= 3`.
Eine leere Angabe ist keinem Grad zugeordnet. Es werden hier keine Segmente
angelegt und keine Kontakte aus dem Google Sheet importiert.

Platzhalter in Kampagnen: `{{ contact.data.anrede_normal }}` und
`{{ contact.data.anrede_orden }}`. Leere Anreden werden nicht automatisch ergänzt.

## Sperre und Freigabe

„Ausgetreten“ und „Blacklist“ setzen den Keila-Versandstatus auf abgemeldet und
speichern zusätzlich eine Sperre in `contact_communication_suppressions`.
E-Mail-Adressen werden dafür ohne äußere Leerzeichen und ohne Berücksichtigung
der Groß-/Kleinschreibung verglichen. Sperren bleiben nach Statuswechsel,
Löschung, Reimport und Änderung der Adresse bestehen; bei einer Adressänderung
bleiben alte und neue Adresse gesperrt.

Der letzte Versandweg prüft jede To-/CC-/BCC-Adresse. Das gilt auch für bereits
erzeugte Nachrichten, Vorschauen, Formularmails und Systemmails. Eine gesperrte
Adresse sperrt die gesamte betreffende Nachricht. In einer Vorschau verhindert
sie den Start der gesamten Vorschaugruppe. Die Prüfung umfasst die ganze
Installation, damit eine andere Projektzuordnung keine Umgehung ermöglicht.
Opt-in oder ein normaler Wechsel des Versandstatus auf aktiv hebt nichts auf.

Sperre und Übergabe an den Mailadapter werden pro Adresse über PostgreSQL
serialisiert. Bereits an SMTP übergebene Nachrichten können nicht zurückgerufen
werden. Direkte SQL-Schreibzugriffe gehören nicht zur unterstützten Pflege;
der Versand erkennt aber auch noch nicht normalisierte sperrende Statuswerte.

Zur ausdrücklichen Freigabe:

1. Zunächst einen nicht sperrenden Logenstatus speichern.
2. Kontakt erneut bearbeiten, „Kommunikation ausdrücklich wieder freigeben“
   ankreuzen und den Versandstatus auf aktiv setzen. Die E-Mail unverändert lassen.
3. Speichern. Die Freigabe wird in den Kontaktaktivitäten protokolliert.

Die Freigabe löscht nur die Sperre dieses Projekts. Sperren gleicher Adressen in
anderen Projekten sowie historische, inzwischen geänderte Adressen bleiben
erhalten. Dafür muss im jeweiligen Projekt die betreffende Adresse ausdrücklich
freigegeben werden. Ein zwischenzeitlich geänderter Kontakt wird durch einen
veralteten Formularstand nicht überschrieben; dann neu laden und erneut prüfen.

## Betrieb und Wiederherstellung

Vor Aktivierung PostgreSQL mit `pg_dump -Fc` sichern und das Archiv mit
`pg_restore` prüfen. Compose und `.env` root-exklusiv sichern. Nur das Keila-Image
und `LODGE_PROFILE_PROJECT_IDS` ändern, danach Compose validieren und ausschließlich
`docker compose up -d --no-deps keila` ausführen. Die additive Tabellenmigration
wird beim Release-Start ausgeführt. Apache und andere Dienste benötigen keine Änderung.

Vor einer Rückkehr zu einem älteren Image den Versand anhalten: Ältere Images
kennen die Sperrliste nicht und könnten bereits wartende Nachrichten versenden.
Sperrtabelle und Kontaktfelder nicht löschen. Eine Datenbankwiederherstellung ist
eine separate Entscheidung, weil dabei neuere Änderungen verloren gingen.

Die Tests verwenden ausschließlich den Swoosh-Testadapter und die isolierte
Entwicklungsdatenbank. Es werden keine echten Testmails versendet.

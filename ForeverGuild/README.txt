ForeverGuild 0.9.94 · WoW Forever 1.60.1

Installation
1. Den Ordner ForeverGuild aus der ZIP nach Interface/AddOns kopieren.
2. Einloggen oder /reload ausführen.
3. Jeden eigenen Herstellungsberuf einmal öffnen.
4. Mit /fguild die Übersicht öffnen. Über die Suche nach Charakter,
   Beruf oder Rezept filtern. Bei leerer Suche werden alle Daten gezeigt.

Gildenabgleich
Ein weiteres Gildenmitglied installiert diese Version und öffnet seine
Herstellungsberufe. Der Abgleich startet beim Einloggen. Über „Gilde
abgleichen“ lässt er sich erneut anstoßen. Antworten können durch die
zeitversetzte Übertragung größerer Rezeptlisten etwas dauern.

Jeder Client sendet nur die eigenen Berufsdaten. Bereits empfangene
Profile bleiben nach normalem Logout oder /reload sichtbar. Für den
ersten Empfang müssen Sender und Empfänger gleichzeitig online sein.
Datum und Uhrzeit zeigen den Zeitpunkt des letzten Empfangs.

Diese Alpha wurde lokal getestet. Der Test mit zwei echten Clients
auf Riverlands steht noch aus.

Übersicht
Links stehen die Berufe und Rezepte des
gewählten Charakters. Rechts steht die Gildenliste. Ein Klick auf eine
Berufskarte klappt die Rezepte auf. Die Suche filtert beide Seiten. Rezeptzeilen
zeigen beim Darüberfahren den Rezepttooltip sowie das Ergebnisitem,
wenn der Client dafür einen Link liefert. Der Log-Tab zeigt
Abgleichanfragen, gesendete und empfangene Berufsdaten.

Automatische Erfassung und Abgleich
Mit /fguild scan on aktivierst du den optionalen Hintergrundscan.
ForeverGuild versucht dann kurz nach der Anmeldung, die bekannten
Herstellungsberufe nacheinander im Hintergrund zu öffnen und zu
erfassen. Ein bereits geöffnetes Berufefenster hat Vorrang.
Wenn der Client das automatische Öffnen nicht zulässt, den Beruf
einmal normal öffnen. Der Abgleich läuft auch bei geschlossenem
ForeverGuild-Fenster in Abständen von rund fünf Minuten.

Diagnose und Navigation
Die letzten 400 Diagnoseereignisse bleiben lokal pro Charakter
gespeichert. /fguild debug, Rechtsklick auf das Minimap-Symbol oder
„Diagnose exportieren“ im Log öffnet die kopierbare Textansicht.
Linksklick auf das Minimap-Symbol öffnet die Übersicht. Am rechten
Fensterrand liegen Berufe, Log und Gildenroster.
Die Skill-Skalen reichen bei allen Berufen von 0 bis 300.

Gildenroster
Der Seitenreiter zeigt Name, Klasse, Stufe, Gildenrang, Rollen und
Onlinestatus. Über die Spaltenköpfe sortieren, per Suchfeld filtern.
Im Profil rechts stehen Zone oder letzte Aktivität, Berufe und Abgleich.
Die eigenen Rollen pro Charakter lassen sich frei kombinieren und
werden mit ForeverGuild ab Version 0.6.0 in der Gilde abgeglichen.

Rollen und Skillung
Mitglieder bearbeiten den gerade eingeloggten eigenen Charakter.
Gildenmeister (Rangindex 0) und die Ränge „Offizier“ oder „Officer“
können Rollen und Skillung fremder Mitglieder bearbeiten. Empfänger
prüfen den Absender anhand ihrer Gildenliste. Für diese Funktionen
benötigen die Beteiligten ForeverGuild 0.6.1 oder neuer.

Charakter einrichten
Der Dialog erscheint beim ersten Gildenlogin mit dieser Version,
wenn für den Charakter weder Rolle noch Skillung eingetragen ist.
Über das Zahnrad und „Charakter einrichten“ oder /fguild setup
lässt sich der Dialog manuell öffnen.
„Berufe erfassen“ zeigt Schaltflächen für bekannte Herstellungsberufe.
Klicke jeden Beruf einzeln an und starte danach den Gildenabgleich.
Die Roster-Tabelle zeigt auch die synchronisierte Skillung.

Einstellungen
Das Zahnrad oder /fguild settings öffnet Allgemein, Gildenabgleich
und Info und Diagnose. Der regelmäßige Abgleich ist standardmäßig an.
Der manuelle Abgleich steht im Einstellungsfenster.

Gildenverwaltung
Im neuen Seitenreiter lassen sich Gildennachricht und Mitgliedsnotizen
einsehen. Die Bearbeitung setzt das entsprechende WoW-Recht voraus.
Offiziersnotizen werden erst bei vorhandenem Leserecht angezeigt.
Für Rangverwaltung und eingeschränkte Aktionen öffnet der Reiter
das originale WoW-Gildenfenster.

Handwerksaufträge
Rechtsklick auf ein Rezept, „In Auftrag geben“, Anzahl der
Herstellungen auswählen und „Auftrag senden“ klicken. Der direkte
Empfang funktioniert ab ForeverGuild 0.9.1. Die Zutatenliste
dient zur Übersicht. Erledigte Aufträge lassen sich markieren.
„Meine Aufträge“ enthält empfangene Aufträge. „Gesendete Aufträge“
zeigt eigene Aufträge mit der Empfangsbestätigung des Handwerkers.
Beide Listen zeigen Zeitstempel, Beruf und Rezept. Die Rezeptfarbe
folgt der Seltenheit des Ergebnisitems. „Anflüstern“ öffnet den Chat
mit dem Auftraggeber oder Handwerker.
Seit 0.9.5 können aktualisierte Gildenclients Offline-Aufträge
zwischenlagern und weiterleiten. Mindestens ein solcher Client muss
den Auftrag mitbekommen und später gleichzeitig mit dem Handwerker
online sein. Ein bestätigter Auftrag wird aus dem Zwischenspeicher
entfernt. War ein Client beim Empfang offline, wird seine Kopie
bei einer späteren Bestätigung oder beim Ablauf der Aufbewahrung
von 14 Tagen bereinigt.
„Nur erledigte“ zeigt das Archiv. Wiedereröffnete Aufträge wechseln
in die offene Liste und tragen den Status „Wiedereröffnet“.

Ein Briefsymbol an der Minimap zeigt ungelesene Handwerksaufträge.
Ein Klick öffnet den neuesten ungelesenen Auftrag. Weitere bleiben
markiert, bis du sie auswählst. Die Markierung bleibt beim Reload
erhalten. Doppelt empfangene Nachrichten lösen keinen neuen Hinweis aus.

Sobald der Handwerker einen Auftrag als erledigt markiert, erhält
der Auftraggeber eine Chatmeldung und einen Hinweis an der Minimap.
Sind nicht beide online, bleibt die Statusmeldung bis zum nächsten
gemeinsamen Login vorgemerkt. Beide benötigen mindestens Version 0.9.14.

Gildenbank / Guild bank: Open the in-game guild bank to scan viewable tabs and automatically share their contents with the guild. Request shared snapshots from online guild members in the Guild Bank tab.

Schwarzes Brett (ab 0.9.34)
Beim Rezept „In Auftrag geben“ öffnen, Menge und Materialstellung
wählen, optional eine Notiz eintragen und „Ans Schwarze Brett hängen“
klicken. Der eigene Seitenreiter zeigt aktive Aufträge, „Meine
Aufträge“ und den Verlauf. Alle Beteiligten brauchen 0.9.34 oder neuer.

Der Client des Auftraggebers bestätigt die erste gültige Annahme
und synchronisiert den zugewiesenen Handwerker mit der Gilde.
Bis zur Bestätigung bleibt die Annahme ausstehend. Auftraggeber
und Handwerker müssen sich dafür online überschneiden. Das gilt
auch für „Fertig zur Übergabe“ und die Freigabe. Ein Auftrag am
Brett wird beim nächsten Abgleich sichtbar, wenn der Auftraggeber
online ist. Bereits empfangene Einträge werden lokal gespeichert.

Der Handwerker markiert den Auftrag als bereit oder gibt ihn wieder
frei. Der Besteller bestätigt nach dem Handel „Erhalten“. Abgeschlossene
und zurückgezogene Aufträge stehen im Verlauf. Persönliche Aufträge
werden wie bisher separat angezeigt.


Rezeptkatalog und Laufzeit (ab 0.9.35)
Schwarzes Brett → Neuen Auftrag aufgeben öffnet den Rezeptkatalog.
Links nach Beruf filtern, rechts nach Rezeptname, verfügbarem
Ergebnisnamen oder Rezept-ID suchen. Die eingebauten Rezeptdaten
werden um eigene und synchronisierte Gildenrezepte ergänzt. Ein
bekannter Handwerker ist zum Erstellen nicht erforderlich.

Die Laufzeit beträgt 1 bis 30 Tage (Vorgabe: 7). Offene Aufträge
wandern nach Ablauf in den Verlauf. Bereits zugewiesene Aufträge
können nach Fristablauf abgeschlossen werden. Gibt der Handwerker
einen solchen Auftrag nach Fristablauf frei, wird er nicht erneut
zur Annahme angeboten. Neue Aufträge mit Laufzeit erscheinen ab
0.9.35. Bereits vorhandene Brettaufträge behalten ihren Status und
ihre bisherige Laufzeit (unbefristet).

Rezept- und Itemdaten (ab 0.9.36)
Der Rezeptkatalog enthält die Herstellungsrezepte aus LibProfessionDB
1.10.1 für WoW Forever 1.60.1.70938 (MIT, siehe Lizenzdatei).
Nicht implementierte Einträge und Berufsrangbücher werden ausgefiltert.
Deutsch und Englisch sind als Namensreserve enthalten. Fehlende
Rezepte aus dem geöffneten Berufsfenster werden lokal ergänzt, ebenso
bleiben synchronisierte Gildenrezepte über den Katalog erreichbar.
Fehlende Zutaten werden nach Möglichkeit aus dem Katalog angezeigt,
wenn die Spiel-API für das Rezept keine Zutaten bereitstellt.

Beim Login und durch /reload beginnt im Hintergrund das Laden von
Ergebnisitems und Zutaten. Die Items bestehender Aufträge kommen zuerst.
Antworten des WoW-Clients werden asynchron übernommen.

Mitteilungen und Gruppenzettel (ab 0.9.37)
Am Schwarzen Brett gibt es neben Handwerksaufträgen die Bereiche
Mitteilungen und Gruppenzettel. Oben steht die aktuelle Gildennachricht
aus WoW. Gildenmeister und Offiziere können zusätzliche Mitteilungen
anheften. Diese bleiben bis zu 30 Tage sichtbar.

Ein Gruppenzettel besteht aus Titel, Details und einem Starttermin
in deiner Ortszeit. Empfänger sehen den Termin in ihrer Ortszeit.
Gildenmitglieder können zusagen oder ihre Zusage zurückziehen.
Der Organisator kann seinen Zettel jederzeit abnehmen. Zum
Starttermin verschwinden Gruppenzettel vom Brett. Für den Abgleich
brauchen die Beteiligten 0.9.37 oder neuer. Eigene Zettel und Zusagen
werden wiederholt gesendet, solange der jeweilige Absender online ist.

Im Rezeptkatalog sind eingebettete Rezeptnamen direkt sichtbar.
Erfolgreich geladene Itemdaten bleiben über /reload und Relog
erhalten. Der Ladebalken zeigt fehlende WoW-Itemdaten; die Rezeptliste
kann schon während des Nachladens bedient werden.

Rezeptwähler (ab 0.9.39)
Die Spalte „Kategorien“ filtert zusätzlich zum Beruf, etwa nach
Leder, Kette oder Platte. Die Zeile zeigt das Rezept. Beim
Darüberfahren öffnet sich der Rezepttooltip. Bei neuen Aufträgen
ist „Ich stelle die Materialien“ standardmäßig angehakt.

Gruppenzettel (ab 0.9.45)
Die Aktivitätsauswahl zeigt Zone und Stufenempfehlung bzw. PvP-Stufe.
Die Zusammensetzung ist frei einstellbar, standardmäßig 1 Tank,
1 Heiler und 3 DD. Der Organisator belegt einen Platz seiner Rolle.
Teilnehmer wählen ihre Rolle bei der Zusage. Ist diese Rolle voll,
rücken wartende Teilnehmer bei einer Absage nach ihrer Anmeldezeit
nach. Für rollenbasierte Zusagen brauchen die Beteiligten 0.9.45.

Dungeonbanner (ab 0.9.48)
Jeder der 28 Dungeons hat eigenes Banner-Artwork im
Aktivitätswähler und auf dem Gruppenzettel. Bilddateien enthalten
keine Schrift. Name, Zone und Stufe werden im Addon in Deutsch
oder Englisch angezeigt (Englisch als Fallback). Eigene Titel
und Notizen werden im Wortlaut angezeigt.

Gruppen & Events (ab 0.9.66)
Am Schwarzen Brett heißt „Gruppe suchen“ jetzt „Gruppen & Events“.
Registerkarten: Übersicht, Kalender, Meine Anmeldungen, Meine
Events, Verlauf. „Gruppe oder Event erstellen“ führt in vier
Schritten durch Aktivität, Details, Termin & Teilnehmer und
Zusammenfassung. Aktivitäten: Dungeon, Questgruppe, Ruf-Farming;
weitere folgen („Coming Soon“). Jede Aktivität ist ein geplanter
Termin (Datum mit Kalender, Stunde, Minuten im Viertelstundentakt).
Rechtsklick auf Events, Kalendertage und Teilnehmer zeigt alle
erlaubten Aktionen (bearbeiten, kopieren, absagen, archivieren,
löschen, anmelden, anflüstern, einladen …). Löschen geht erst
nach einer Absage, wenn sich Spieler angemeldet haben.
Bestätigt wird nur durch den Client des Organisators.
Einladungen in die WoW-Gruppe nur per Klick. Bisherige
Dungeon-Termine bleiben sichtbar und können ins neue Format
übernommen werden. Ältere ForeverGuild-Versionen sehen die
neuen Events nicht.
Die Schaltfläche mit den Pfeilen oben rechts („Events
synchronisieren“) ruft fehlende und neuere Termine von
erreichbaren Gildenmitgliedern ab; ihr Tooltip zeigt die letzte
erfolgreiche Synchronisation, die Zahl bekannter Events und den
Status. Das passiert auch beim Einloggen und beim Gildenabgleich.

Gildenbank (ab 0.9.66)
Kompakte Bestandsanzeige: Gegenstände in Kategorieblöcken
nebeneinander, Gold der Gildenbank oben rechts, Zeitpunkt der
letzten erfolgreichen Erfassung. Suche, Kategorie- und
Qualitätsfilter, „Identische Gegenstände zusammenfassen“ (nur
Anzeige). Tresor einlesen und Gildenstand abrufen wie bisher;
Einstellungen über das Zahnrad bzw. die zentralen Einstellungen.
Gewünschte Hintergrundgrafik (noch nicht vorhanden):
Art/GuildVault.tga, 1024 × 512 Pixel (2:1), TGA 32 Bit, ohne
Text, Rahmen oder Slots. Bis dahin bleibt der bisherige
Hintergrund.

Rollen & Rechte (ab 0.9.52)
Gildenverwaltung → Rollen & Rechte.
Der Gildenmeister konfiguriert das Grundprofil und drei zusätzliche
Rollen und weist sie einzelnen Charakteren zu. Die Rechte addieren
sich. Die geprüfte Moderationsaktion „Ausblenden“ speichert den
Moderator, ohne den ursprünglichen Auftrag oder Termin umzuschreiben.
Das betrifft das Schwarze Brett, nicht die persönlichen Direktaufträge.
Die Gilde sollte v0.9.52 gemeinsam verwenden, damit alle Clients
Rollen und ausgeblendete Beiträge berücksichtigen.

Transporttest für Partnergilden
Zwei eingeloggte Charaktere mit v0.9.52 geben jeweils innerhalb von
zwei Minuten /fguild partnertest <Charaktername> für die Gegenseite
ein. Der Chat zeigt, ob Testnachrichten empfangen wurden. Dieser
Test überträgt keine Beiträge und schaltet keine Partnerschaft frei.

Partnergilden (ab 0.9.57)
Unter Gildenverwaltung → Partnergilden kopiert der Gildenmeister
den eigenen Verbindungscode. Beide Seiten fügen den jeweiligen
fremden Code ein und bestätigen Gilde, Realm und Vermittler.
Der Status wechselt nach dem gegenseitigen Nachrichtenabgleich.
Dafür müssen die beiden eingetragenen Vermittler gleichzeitig
online sein. Eine Seite kann die Verbindung jederzeit trennen.
Die Partnerschaft überträgt derzeit keine Inhalte vom Schwarzen Brett.

Neu in 0.9.58
Ausgeblendete Beiträge: /fguild hidden listet sie, /fguild restore <Nummer>
blendet einen Beitrag wieder ein (Moderationsrecht nötig). Alte Einträge
werden nach Ablauf der Beiträge automatisch aufgeräumt.
Das Rechte-Fenster zeigt an, ob Offiziere noch Mitteilungen veröffentlichen
dürfen. Der Gildenmeister kann mit /fguild partnerrelay <Name> einen eigenen
Twink als Vermittler für Partnergilden festlegen; danach braucht die
Partnergilde den neuen Verbindungscode. Ohne Antwort fragt der Vermittler
seltener nach (bis alle 10 Minuten), und „Spieler nicht online“-Meldungen
dafür werden ausgeblendet. Lange stumme Partnerschaften gelten als inaktiv.
Alle Gildenmitglieder sehen die Partnergilden. Bei einem anderen Realm
weist das Fenster darauf hin, dass dies nur bei verbundenen Realms klappt.

Neu in 0.9.94
Eine Anmeldung pro Spieler (Mock-Tests, im Client noch nicht abgenommen).
1. Ursache der doppelten Anmeldung (Barrow Deeps): Anmeldungen und Entscheidungen des
   Veranstalters werden pro Charakter gespeichert und nirgends auf Spielerebene
   verglichen. Neptunia und Sonarok belegten daher je einen Platz; der Twink sah die
   Anmeldung des Mains nicht (die Eventansicht prüfte nur den angemeldeten Charakter
   und bot „Anmelden“ erneut an); aus dem Blizzard-Kalender gelesene Antworten (eine
   je Charakter) wurden getrennt gezählt; eingehende Sync-Nachrichten galten je Sender.
2. Neu: Players.lua – die Spieleridentität auf der vorhandenen Identität. Zwei
   Charaktere sind derselbe Spieler, wenn beide in der eigenen Charakterliste dieses
   Accounts stehen oder sich beide gegenseitig angekündigt haben (Nachricht „F:“, nur bei
   eingeschalteter Freigabe der Zuordnung, beim Ausschalten einmal zurückgezogen).
   Einseitige Behauptungen beweisen nichts; die geteilte Main/Twink-Zuordnung ist
   ebenfalls kein Nachweis. Welcher Charakter der Main ist, spielt keine Rolle.
3. „Anmeldung ändern“ / „Anmelden“ hat ein Dropdown „Teilnahmecharakter“ (Klassenicon,
   Krone für den Main, Stufe, Rollen; bereits angemeldete Charaktere sind markiert).
   Rolle, Ersatzrollen, Status (fest/vorläufig) und Notiz lassen sich dort ändern. Ein
   anderer Charakter aktualisiert die bestehende Anmeldung: die des alten Charakters
   wird zurückgezogen (bleibt gespeichert, wird nie gelöscht), es entsteht keine zweite
   Anmeldung, eine bestätigte Teilnahme muss der Veranstalter erneut bestätigen.
4. Teilnehmerliste: Mehrere aktive Einträge eines Spielers zählen einmal (zuerst ein
   bestätigter, sonst die jüngste Anmeldung); die übrigen stehen als „Zusätzlich
   angemeldet“ in der Liste, belegen keinen Platz und werden nie entfernt. Ein weiterer
   Charakter des Veranstalters zählt als der Veranstalter. Ein Hinweis erklärt das.
5. Sync: Eine mit einem anderen Charakter des Spielers eingetragene Anmeldung läuft als
   „EU“ (Mitglied benannt) und wird als eigener Eintrag des Spielers übernommen, wo sich
   beide Charaktere angekündigt haben; sonst bleibt sie eine ungeprüfte Kopie und kann
   keine direkte Anmeldung überschreiben. Fremde können eine Anmeldung weder behaupten
   noch ändern.
6. Blizzard-Kalender: Eine Anmeldung für einen anderen Charakter löst nie eine native
   Anmeldung des gerade gespielten Charakters aus; native Antworten bleiben beim
   jeweiligen Charakter, ein Hinweis zeigt, wenn mehrere Charaktere eines Spielers im
   Kalender geantwortet haben. Beta-Kennzeichnung und gildenweite Freigabe unverändert.
7. Nicht Teil dieser Version: Die Spezialisierung wird nur über die Rollen angezeigt
   (sie wird nicht je Anmeldung gespeichert); Aufträge und Marktplatz sind unverändert.

Neu in 0.9.93
Nur Optik: die beiden Auswahlbuttons der Charakterzuordnung (Logik, Chat-Kennung,
Synchronisierung und Speicherung unverändert).
- „Hauptcharakter“ und „Twink“ sind nur noch halb so hoch (38 px), gleich breit und
  nebeneinander. Das Icon (23 px) steht links neben der Beschriftung: die goldene
  Krone für den Hauptcharakter, das Mitglieder-Icon von ForeverGuild für den Twink.
- Dunkler Hintergrund mit bronzefarbenem Rahmen; die aktive Auswahl hat goldenen
  Rahmen, leicht helleren Hintergrund und grünen Haken rechts, die inaktive ist
  dunkler und entsättigt; dezenter Hover-Effekt.
- Dropdown und Hinweise darunter rücken nach oben, es bleibt kein Leerraum.

Neu in 0.9.92
Charakterzuordnung in der Mitgliederansicht (im Client noch nicht abgenommen).
1. In der Detailansicht deines eigenen Charakters (Mitglieder) steht unter „Meine
   Rollen und Skillung“ der neue Abschnitt „Charakterzuordnung“: zwei Karten
   „Hauptcharakter“ und „Twink“, die aktive mit goldenem Rahmen und grünem Haken.
   Bei einem Twink wählst du darunter per Dropdown den Hauptcharakter. Rollen-
   und Skillungsknöpfe bleiben unverändert.
2. „Hauptcharakter“ macht den aktuellen Charakter zum Main; der bisherige Main
   wird nach einer Bestätigung zum Twink, bestehende Zuordnungen ziehen mit.
   „Twink“ nutzt den vorhandenen Main; ohne Main (oder wenn dieser Charakter der
   Main ist) wählst du den Main zuerst im Dropdown. Ein anderer Main dort wird
   vor dem Ersetzen erfragt.
3. Gleiche Datenquelle: Einstellungsseite „Main & Twinks“ und Mitgliederansicht
   lesen und schreiben dieselbe Zuordnung, keine zusätzlichen SavedVariables.
   Änderungen erscheinen sofort an beiden Stellen; Chat-Kennung und Vorschau
   werden unmittelbar neu ausgewertet. Charaktere werden an ihrer eigenen GUID
   erkannt, nicht an einer Account-ID.
4. Andere Mitglieder: die von ihnen freigegebene Zuordnung wird nur lesend
   angezeigt („Hauptcharakter“ / „Twink von X“) und kann dort nicht geändert
   werden. Die Freigabe bleibt freiwillig und standardmäßig aus.

Neu in 0.9.91
Main & Twinks, Korrektur (im Client noch nicht abgenommen).
1. Behoben: Bei „Kennung nur bei Twinks anzeigen“ bekam ein Twink (z. B. Neptunia
   mit Main Sonarok) keine Kennung – weder in der Vorschau noch in gesendeten
   Nachrichten. Ursache: Ein Charakter galt erst als Twink, nachdem man ihn
   einzeln mit „Als Twink hinzufügen“ eingetragen hatte; nur den Main zu wählen
   reichte nicht. Jetzt ist jeder andere eigene Charakter ein Twink des Mains,
   sobald ein Main festgelegt ist. „Zuordnung entfernen“ nimmt einen Charakter
   wieder heraus, „Als Twink hinzufügen“ holt ihn zurück; ein später erstmals
   angemeldeter Charakter ist sofort Twink. Es wird nie anhand von Namen oder
   Gildennotizen zugeordnet.
2. Vorschau und gesendete Nachricht nutzen dieselbe Funktion; ein Test vergleicht
   beide für alle Kombinationen.
3. Eine geteilte Zuordnung (nur bei eingeschalteter Freigabe) umfasst diese
   automatischen Twinks ebenfalls.

Neu in 0.9.90
Main & Twinks (im Client noch nicht abgenommen; die Kalenderfunktionen bleiben unverändert).
1. Neue Einstellungsseite „Main & Twinks“: Chat-Kennung (Standard aus),
   Hauptcharakter, individuelle Kennung, „nur bei Twinks“ (Standard an),
   Kanäle (Gilde an; Offizier, Gruppe, Schlachtzug, Flüstern aus), Vorschau,
   deine Charaktere (zum Main machen, als Twink hinzufügen, Zuordnung entfernen)
   und die freiwillige, widerrufbare Freigabe an die Gilde (Standard aus).
2. Die Kennung wird Teil der gesendeten Nachricht („[Gilde] [Neptunia]:
   [Sonarok] Guten Morgen!“) und ist so auch ohne ForeverGuild sichtbar. Sie
   nutzt die Vorab-Benachrichtigung des Spiels für den Chat-Eingabekasten; keine
   Spielfunktion wird ersetzt. Geändert wird nur, was du im Chat in einem
   gewählten Kanal tippst – nie Makros, Slash-Befehle, Emotes, System- oder
   Addon-Nachrichten. Eine vorhandene Kennung wird nicht doppelt gesetzt;
   Nachrichten, die mit Kennung über 255 Byte kämen, bleiben unverändert.
3. Eigene Charaktere werden beim Login erfasst (kontoweit). Ein noch nicht
   aufgeführter Charakter erscheint nach seinem nächsten Login. Es wird nie
   anhand ähnlicher Namen oder Gildennotizen zugeordnet.
4. Mitgliederliste: dezentes Symbol, Tooltipzeilen „Hauptcharakter: X“ bzw.
   „Twinks: A, B“ und Filter Alle Charaktere / Hauptcharaktere / Twinks.
5. Eventplaner: Tooltip der Anmeldung eines Twinks zeigt „Main: X“ (abschaltbar).
6. Gildenberufe: Ist ein Hersteller offline, aber ein anderer Charakter
   desselben Spielers online, steht „Verknüpft“ in der Statusspalte; der Tooltip
   nennt den Charakter. Berufe und Rezepte bleiben beim jeweiligen Charakter.
7. Sync nur bei eingeschalteter Freigabe: eine kleine Nachricht auf dem
   vorhandenen Rollenkanal; Widerruf wird einmal gesendet.

Neu in 0.9.89
Kalender: Teilnehmer (Phase D, /fguild calwrite D; im Client noch nicht abgenommen).
1. Das Spiel listet bei Gilden-Anmeldeereignissen nur den Ersteller und die
   Mitglieder, die sich selbst angemeldet haben; Einladungen lehnt es ab.
   Wer nur manuell eingeplant wurde, kann deshalb nicht in den Kalender
   eingetragen werden. Die Einplanung bleibt in ForeverGuild; der Tooltip des
   Kalendersymbols zeigt „Noch nicht im Kalender“.
2. Bestätigen / auf die Warteliste setzen im Teilnehmermenü wird an den
   Kalendereintrag des Spielers weitergegeben, wenn er sich angemeldet hat.
   Als bestätigt gilt es erst, wenn der Kalender den Status zeigt.
3. Die eigene Abmeldung wird mit „Anmeldung entfernen“ des Spiels
   weitergegeben (nur bei fremden Anmelde-Ereignissen, nie für den Ersteller).
4. Eine im Blizzard-Kalender zurückgezogene Anmeldung wird übernommen; manuell
   gesetzte Entscheidungen des Veranstalters bleiben erhalten.
5. Änderungen am Kalender werden nach Hinweis des Spiels schon nach 60 statt
   300 Sekunden gelesen. Die Diagnose zeigt jetzt die Teilnehmer des geöffneten
   Ereignisses.

Neu in 0.9.88
Kalender in beide Richtungen (0.9.87 ist der im Client abgenommene
Referenzstand für das Veröffentlichen von Terminen; es wurde nicht verändert).
1. Im Blizzard-Gildenkalender erstellte Gildenereignisse (auch von Spielern
   ohne ForeverGuild) erscheinen unter Gruppen & Events, gekennzeichnet mit
   dem Kalendersymbol („Aus dem Blizzard-Gildenkalender übernommen“).
   Es wird nur gelesen: nichts wird in den Kalender geschrieben, nichts an die
   Gilde gesendet. Übernommen werden nur Gilden-Anmeldeereignisse der nächsten
   60 Tage; Ankündigungen, Feiertage, Community-, persönliche und vergangene
   Termine nicht. Jeder Spieler bildet dieselbe Termin-ID (Ersteller + native
   ID), es entstehen keine Doppelten. Von ForeverGuild veröffentlichte Termine
   (Marker) werden nie ein zweites Mal übernommen; Termine mit gleichem Titel
   und gleicher Zeit ohne Marker werden als mögliches Duplikat gemeldet.
2. Anmeldungen werden aus dem Kalender gelesen: angemeldet/bestätigt =
   zugesagt, vorläufig = vorläufig, abgesagt = abgesagt, Ersatzbank =
   Warteliste (bisher „bestätigt“). Eine unvollständige Liste entfernt
   niemanden; manuelle Einplanung, Rollen und Ersatzbank bleiben erhalten.
3. Automatisch nach dem Einloggen, bei Änderungen der Gildenereignisse und
   über „Aus Kalender übernehmen“ im Abgleich-Fenster; gedrosselt (5 Minuten).
4. Einladungen an Gildenereignisse werden nicht mehr gesendet: das Spiel lädt
   alle Mitglieder selbst zur Anmeldung ein („Members are automatically
   invited to sign up for this event“). Eine eigene Absage wird für
   Anmelde-Ereignisse nicht weitergegeben (das Spiel hat dort keinen
   Absage-Knopf; „Anmeldung entfernen“ ruft RemoveEvent, das ForeverGuild nie
   benutzt). Eine eigene Zusage gilt erst als bestätigt, wenn die Liste des
   Kalenders sie zeigt (Phase D, weiterhin gesperrt).
Alles Neue ist nur mit Mock-Tests geprüft; die Clientabnahme steht aus
(Plan: CALENDAR-TECHNICAL-AUDIT.md, Abschnitt 15).

Neu in 0.9.87
Kalender, zweite technische Untersuchung (Bericht: CALENDAR-TECHNICAL-AUDIT.md
im Projekt). Gefundene Ursachen:
1. Veröffentlichung „nicht gefunden“: Ein Termin, der früher einmal
   veröffentlicht oder verknüpft war, aber keine native ID mehr hat (z. B.
   Somnus), galt wegen alter Zeitstempel als „bekannt“ und wurde nie neu
   erstellt. Jetzt zählt nur noch eine native ID, ein bestätigter Link
   oder ein junger, unbestätigter Schreibversuch. Ein Link MIT gespeicherter
   ID, dessen Termin fehlt, wird weiterhin nicht automatisch neu erstellt.
2. Öffnen nach einem Import („nicht lesbar“): Vor jedem OpenEvent wartet
   ForeverGuild jetzt, bis der Kalender keine Aktion mehr bearbeitet
   (IsActionPending / CALENDAR_ACTION_PENDING). Das ist eine begründete
   Annahme, im Client noch nicht bewiesen; das Protokoll nennt je Versuch
   Rückgabewert und Zustand.
3. Neuveröffentlichung: Ein vom vorigen Auftrag offen gelassener Termin wird
   vor der Prüfung „CanAddEvent“ geschlossen, wie es die Blizzard-Oberfläche
   tut (Annahme, im Client zu prüfen).
4. CancelLogout-Blockade: ForeverGuild schrieb die globale Variable
   StaticPopupDialogs; das kann alle späteren Blizzard-Popups (Abmelden →
   Abbrechen) als „von ForeverGuild“ markieren. Entfernt: die Rückfrage
   „Neu veröffentlichen?“ ist ein eigenes Fenster; „Im Kalender öffnen“
   nutzt ToggleCalendar. Ursache nicht bewiesen; Prüfung mit taintLog im
   Client (siehe Bericht).
Architektur: gezielte Reparatur statt Neubau (Begründung im Bericht).
Nicht geklärt: warum früher veröffentlichte Termine verschwanden, und ob
native Einladungen bei Anmelde-Ereignissen je möglich sind (der Server
lehnt sie ab). Phase C und D bleiben gesperrt, Clientabnahme steht aus.

Neu in 0.9.86
Kalender, Phase B (kontrollierte Clientphase): Das ausdrücklich ausgelöste
Veröffentlichen neuer Gildenereignisse ist freigegeben (Standard Phase B,
mit /fguild calwrite A wieder auf „nur lesen“). Weiterhin gesperrt:
Bestehende Ereignisse aktualisieren, Teilnehmer übertragen (Einladungen,
Anmeldungen), Ereignisse löschen. Phase C und D sind nicht freigegeben.
Der Synchronisierungsdialog zeigt, was in der aktuellen Phase verfügbar
und was gesperrt ist; was ein Lauf wegen der Sperre NICHT getan hat,
wird namentlich ausgewiesen. Der Knopf nennt das Ereignis und die
nötige Aktion („Chronalis – Jetzt veröffentlichen“), je ein Klick pro
Ereignis. Nach bestätigter Speicherung werden die Teilnehmer des neuen
Ereignisses nur gelesen, danach erst wird das nächste vorbereitet.
Verschwindet nach einer Veröffentlichung ein vorhandener Termin, stoppt
alles. Vorhandene Termine (z. B. Scryer) werden nur gelesen.
Wiederholte Importe: Der automatische Lauf liest dasselbe Ereignis
höchstens alle 90 Sekunden (auch bei Fehlschlag), jeder Import nennt
seinen Auslöser im Protokoll („import ... queued by auto“).
Alle Korrekturen aus dem Code-Audit (0.9.85) bleiben unverändert.
Clientabnahme Phase B steht aus.

Neu in 0.9.85
Kalender, Korrekturen nach unabhängigem Code-Audit. Das Audit fand in
0.9.84 reproduzierbare Fehler; sie wurden mit eigenen Tests gegen die
unveränderte 0.9.84 nachgestellt (32 Fehlschläge) und behoben.
1. Schreibzugriffe auf den Blizzard-Kalender sind gesperrt, bis die
   jeweilige Phase im Client abgenommen ist: Phase A nur Lesen (Standard),
   B neue Termine veröffentlichen, C einen bestehenden Termin ändern,
   D Teilnehmer einladen / eigene Anmeldung. Anzeigen mit /fguild calwrite,
   ändern mit /fguild calwrite A|B|C|D. Lesen (Suchen, Verknüpfen,
   Teilnehmer lesen) geht in jeder Phase. ForeverGuild-Termine und
   Teilnehmer bleiben unberührt.
2. Das automatische Löschen des Kalendertermins bei einer Absage ist
   abgeschaltet. Termin und Verknüpfung bleiben bestehen.
3. Identitätsfehler: Ein einmal bestätigter Termin (idVerified) galt für
   jedes später geöffnete Ereignis; ForeverGuild konnte dadurch in ein
   fremdes Ereignis schreiben. Das ist entfernt. Unmittelbar vor jedem
   Schreibzugriff (und vor dem ersten EventSet*) wird das gerade geöffnete
   Ereignis geprüft: GetEventIndex + GetDayEvent liefern die native ID, sie
   muss die erwartete sein; ein Marker eines anderen Termins oder ein
   unklarer Kontext verhindert das Schreiben. Der Teilnehmerimport nach
   einem Update öffnet und prüft den Termin wieder selbst.
4. Zeitüberschreitung: Der Timeout wurde gelöscht, bevor die Phase ihn
   auswertete; das Öffnen desselben Eintrags wurde endlos wiederholt.
   Jetzt geht ein Timeout zum nächsten Eintrag, die Zahl der Versuche ist
   begrenzt, ein Auftrag endet genau einmal, alte Timer wirken nicht auf
   neue Aufträge.
5. Ausschalten der Integration beendet alle Aufträge: den wartenden, die
   Warteschlange und deren Timer. Die Verknüpfungen bleiben.
Nicht geändert: Eventplaner, Teilnehmer, Rollen, Gildensync, Design.
Die Clientabnahme der Phasen B bis D steht aus (siehe Versionsnotizen);
Tests mit dem Mock ersetzen sie nicht.

Neu in 0.9.84
Kalender, asynchrone Rückmeldungen: Der Client schickt nach einem
Öffnen mehrere CALENDAR_OPEN_EVENT (auch verspätete der vorherigen
Anfrage, nach einem Update ebenfalls). Bisher galt jede Rückmeldung als
Antwort auf die gerade gestellte Anfrage, obwohl GetEventInfo noch das
vorherige Ereignis lieferte (nach dem Update: Chronalis mit seiner
Markierung). Der nächste Auftrag (Scryer, Somnus) bewertete dann das
falsche Ereignis, verwarf alle Kandidaten und meldete „nicht gefunden“ –
alles in derselben Sekunde, weil die Aufträge direkt hintereinander im
selben Ereignis-Handler liefen. Jetzt wird das geöffnete Ereignis mit
dem erwarteten Eintrag (Titel, Startzeit) verglichen; eine
nicht passende Rückmeldung gilt als veraltet und wird ignoriert, bis die
echte kommt. Ein Ereignis wird nie allein wegen seiner ID akzeptiert,
solange das geöffnete Ereignis nicht passt.
Weitere Änderungen: Der Teilnehmerimport direkt nach einem Update nutzt
das bereits geprüfte, noch geöffnete Ereignis (kein erneutes Suchen).
Ein Schritt, der ein vorhandenes Ereignis nicht lesen konnte, meldet
„nicht lesbar“ (not-opened) und lässt Verknüpfung, Veröffentlichung und
Aktualisierungsstand unverändert (kein pending/not-found mehr).
Aktualisierung nur bei echter Abweichung: Die Unterschiede (Titel,
Beschreibung, Zeit) werden protokolliert; ist der Kalendereintrag schon
identisch, wird nichts geschrieben. Jeder Auftrag hat eine Nummer
(op #n) mit Start, Ende, verbrauchten Rückmeldungen und ignorierten
veralteten; doppelte Abschlüsse werden verworfen. Bei abgelehnten
Einladungen lautet der Status nicht mehr „ausstehend“, sondern „Direkte
Kalendereinladungen wurden vom Spiel abgelehnt …“.
Client-Test OFFEN; ob die geschilderte Reihenfolge im echten Client
genau so abläuft, bestätigt das Protokoll (op #-Zeilen).

Neu in 0.9.83
Kalender, Ursache gefunden und behoben (Identifikation): Die gespeicherte
native Kalender-ID war nicht der primäre Schlüssel. (1) Ein bereits
verknüpftes Ereignis wurde beim erneuten Öffnen nur akzeptiert, wenn es
die ForeverGuild-Markierung trug oder frisch verknüpft worden war und
noch denselben Titel hatte; der echte Client liefert die Markierung beim
erneuten Öffnen oft nicht (Scryer stand deshalb auf „nicht gefunden“).
Jetzt gilt für alle Vorgänge (Lesen, Importieren, Aktualisieren,
Reparieren, Verknüpfen) ein gemeinsamer Weg: Existiert die gespeicherte ID
im geladenen Kalender, ist das Ereignis identifiziert; nur die Markierung
eines ANDEREN ForeverGuild-Termins gilt als Identitätskonflikt.
(2) Die Kandidatensuche schloss die EIGENE gespeicherte ID aus. Dadurch
meldete die Diagnose „exact candidates=[]“ für richtig verknüpfte
Termine, und bei Somnus erschien ausgerechnet das Duplikat als einziger
Kandidat – wurde es bestätigt, wechselte die Verknüpfung (6583004 ->
6585001). Jetzt gilt: eigene ID vorhanden = verknüpft; gleichnamige
weitere Ereignisse sind nur „mögliche Duplikate“ (Hinweis in der Zeile,
nichts wird ersetzt, gelöscht oder neu veröffentlicht); eine ID, die
einem anderen ForeverGuild-Termin gehört, bleibt ein Konflikt. (3) Eine
Verknüpfung, die zu Unrecht auf „nicht gefunden“ stand, wird gelesen
wiederhergestellt, wenn ihre ID im Kalender existiert. Jeder verworfene
Kandidat wird mit Bedingung und Werten protokolliert. Das Testereignis
fehlt im Fenster, weil es in ForeverGuild abgesagt wurde (Protokoll
13:43 UTC; RemoveEvent änderte nichts am Kalender).

Neu in 0.9.82
Kalender, weitere Clientbefunde: Die erste Veröffentlichung (Test,
11.12. 20:00) funktioniert und bleibt unverändert. Befund aus dem
Protokoll: Der Server verweigert „Einladen“ für diese Gildenereignisse
(CALENDAR_ERROR_NO_COMMUNITY_INVITES, mehrfach belegt; die Ereignisse
sind Anmelde-Ereignisse, inviteType=1). Deshalb erscheint im Blizzard-
Kalender nur der Veranstalter; die übrigen Teilnehmer bleiben vollständig
in ForeverGuild, Mitglieder melden sich im Blizzard-Kalender selbst an
und werden eingelesen. Nach mehrfach belegter Ablehnung wird auch auf
ausdrücklichen Wunsch nicht erneut eingeladen (statt dessen Hinweis).
Neu: Das Ereignis zeigt getrennt „veröffentlicht“, „Verknüpfung
bestätigt“, „Teilnehmerimport erfolgreich“ und „Teilnehmerübertragung
nicht unterstützt / ausstehend / bestätigt“. Neu: Wird nach dem Speichern
die Markierung nicht gelesen (z. B. zweites Ereignis mit gleichem Titel
und gleicher Zeit), wird genau ein neues passendes Ereignis über seine ID
übernommen statt „unklar“. Die Diagnose listet die vorhandenen
Erstell-/Einlade-Funktionen des Kalenders und die gemerkte Einschränkung.
Doppeltes Somnus (09.12. 19:00): Es entstand am 08.12. gegen 14:40, weil
ein Veröffentlichen-Klick ein bereits vorhandenes, nur nicht
verknüpftes Ereignis (6583004) nicht erkannte; 0.9.81 verhindert das.
Beide Einträge bleiben, gelöscht wird nichts: im Fenster „Kalender
synchronisieren“ den richtigen auswählen und verknüpfen.

Neu in 0.9.81
Kalender, bestätigte Clientbefunde: Mehrere Gildenereignisse am selben
Tag sind möglich (Chronalis, Scryer, Somnus und Barrow Deeps lagen
gleichzeitig im Kalender). Bereits vorhandene Blizzard-Ereignisse
ohne ForeverGuild-Markierung oder mit veralteter ID werden jetzt als
Verknüpfungskandidaten erkannt (Titel, Datum, Uhrzeit, Gildenereignis,
Organisator) und nicht mehr als „zu veröffentlichen“ behandelt; ein
zweites Ereignis wird nie angelegt. „Verknüpfung reparieren“ sucht
zuerst die Markierung, zeigt sonst einen Dialog: ForeverGuild-Termin
und passendes Kalenderereignis nebeneinander, mit „Ereignis
verknüpfen“, „Anderes Kalenderereignis auswählen“, „Erneut suchen“
und „Abbrechen“. Bei mehreren Treffern wird nie automatisch
verknüpft. Erneutes Veröffentlichen wird nur angeboten, wenn nichts
passt. Beim Verknüpfen wird nur die native ID ersetzt (alte ID wird
gemerkt); Teilnehmer, Rollen, Bank, Beschreibung und Treffpunkt bleiben
unverändert, die vorhandene Beschreibung des Ereignisses bleibt beim
späteren Anfügen der Markierung erhalten. Persönliche Anmeldungen im
Blizzard-Kalender werden auch bei verknüpften Ereignissen ohne Markierung
eingelesen. Wartezeit: Antwortet der Kalender schon im OpenEvent-Aufruf
oder lehnt ihn ab, geht der Auftrag sofort weiter (kein 8-s-Warten).
Synchronisierungsfenster neu gegliedert (breiter, Zeilen in echter
Texthöhe, Übersicht / Fortschritt / Ergebnis / Liste / Schaltflächen).
Ursache des früheren Verschwindens ist weiterhin OFFEN; Ingame-Test
steht aus.

Neu in 0.9.80
Kalender, Befund aus den gespeicherten Protokollen: Somnus war
bereits aus der Gildenliste verschwunden, BEVOR Scryer gespeichert
wurde (Gildenliste 2 -> 1 zwischen zwei Lesezugriffen, davor und
danach schrieb ForeverGuild nichts). Die Veröffentlichung von Scryer
war also nicht die Ursache; die eigentliche Ursache ist weiter offen.
Neu zur Eingrenzung: Jede Schreibaktion protokolliert Funktion,
erwartete native ID, geöffneten Eintrag samt Ersteller, Kontext und
den Kalenderbestand davor und danach (neue und verschwundene IDs).
Verschwindet nach einer Schreibaktion ein Eintrag, pausiert die
Synchronisierung (bis /reload) und ändert nichts weiter. Jede
Schreibaktion auf einen geöffneten Eintrag prüft unmittelbar davor,
dass es der Termin dieses Auftrags ist (Markierung). Die gemerkte
Einschränkung „Einladungen nicht möglich“ wird aus dem gespeicherten
Protokoll übernommen (0.9.78 hatte den Fehler nur protokolliert).
Bekannte Termine, die bei geladener Kalenderliste nicht gefunden
werden, warten nicht mehr 8 Sekunden auf ein Kalender-Update, das
nicht kommt. Die Schaltfläche „Verknüpfung reparieren“ passt ihre
Breite an die Beschriftung an.

Neu in 0.9.79
Kalender nach den Clientbefunden vom 08.12.: Der Client lehnt
explizite Einladungen zu Gildenereignissen ab
(CALENDAR_ERROR_NO_COMMUNITY_INVITES). Das ist jetzt eine gemerkte
Einschränkung (pro Client-Build): ein Versuch statt eines Aufrufs pro
Spieler, danach keine automatischen Wiederholungen; nur eine
ausdrückliche Aktion im Teilnehmerdialog probiert es erneut. Das
Gildenereignis bleibt veröffentlicht und verknüpft, die
ForeverGuild-Teilnehmerliste bleibt vollständig. Persönliche
Anmeldungen im Blizzard-Kalender werden unabhängig von Einladungen
gelesen und übernommen; fehlende Anmeldungen entfernen niemanden. Vor
jedem Neuanlegen wird ein noch geöffneter Kalendereintrag geschlossen
und abgebrochen, falls der Bearbeitungspuffer nicht der neue Termin
ist. Nie veröffentlichte Termine öffnen nicht mehr jeden fremden
Eintrag des Tages. „Diagnose kopieren“ listet jetzt die Tagesliste
jedes Termintags (Titel, ID, Zeit, calendarType, eventType,
Einladungsstatus, Gildenliste ja/nein, ForeverGuild-Verknüpfung);
beim Veröffentlichen wird der Bestand davor und danach protokolliert.
Im Sync-Dialog stehen „veröffentlicht, Verknüpfung bestätigt“,
„Teilnehmer gelesen“ und „explizite Einladungen nicht unterstützt“
getrennt.

Neu in 0.9.78
Kalender, Fehlerbehebung nach dem echten Client-Fehler
(ADDON_ACTION_BLOCKED): Das Aktualisieren eines Kalendereintrags
(C_Calendar.UpdateEvent) ist an einen Mausklick gebunden und wurde aus
dem Kalender-Ereignis „Termin geöffnet“ aufgerufen. Jetzt wartet die
Aktualisierung auf deinen Klick („Jetzt aktualisieren“ im
Sync-Dialog) und die Warteschlange pausiert dahinter; es startet nichts
anderes. Einladungen und Teilnehmer-Abgleich laufen erst, wenn das
Veröffentlichen/Aktualisieren desselben Termins bestätigt ist. Eine
Aktualisierung zählt nur, wenn der aus dem Kalender zurückgelesene
Eintrag den neuen Inhalt hat; blockierte Aktionen werden als
„blockiert“ gemeldet, nie als Erfolg. Ein Termin wird nicht mehr
allein wegen wiederholter erfolgloser Suchen als gelöscht
eingestuft: er bleibt „nicht gefunden“, bis du ihn mit
„Kalenderverknüpfung reparieren“ prüfst und ein erneutes
Veröffentlichen bestätigst. Automatische Läufe starten keine
Aktualisierung mehr von selbst. „Diagnose kopieren“ zeigt je
Schreibaktion Termin, native ID, Phase, API, Kontext (Klick/Handler)
und blockierte Aktionen.

Neu in 0.9.77
Kalender, Reparatur und ehrlicher Status: Ein Termin gilt nur dann als
„im Kalender bestätigt“, wenn der Kalendereintrag mit der
ForeverGuild-Markierung wirklich gefunden wurde. Neue Stati pro Termin:
bestätigt, veröffentlicht/Bestätigung ausstehend, Kalenderdaten nicht
geladen, verknüpfter Termin nicht gefunden, gelöscht, mehrere Treffer,
fehlgeschlagen. Die Suche schaut jetzt am echten Termintag in der
Tagesliste nach (nicht mehr nur nach Titel und Uhrzeit in der
Gildenliste) und erkennt den Eintrag an der Markierung. Neu:
„Kalenderverknüpfung reparieren“ (Schaltfläche pro Termin im
Sync-Dialog und im Termin-Menü): sucht den Eintrag, verknüpft ihn bei
genau einem Treffer neu, meldet mehrere Treffer als uneindeutig und
bietet bei keinem Treffer das erneute Veröffentlichen nur nach deiner
Bestätigung an. Es wird nie ein Blizzard-Termin gelöscht; Teilnehmer,
Rollen und Gruppen bleiben in ForeverGuild. „Einladung: ok“ erscheint
nur noch, wenn der Spieler wirklich in der Einladungsliste des
richtigen Kalendereintrags steht. Der Sync-Dialog hat jetzt eine
scrollbare Liste mit einer Zeile pro Termin (Status, Ursache,
nötige Aktion). Die Kalenderbeschreibung beginnt mit dem vollständigen
Titel; die Markierung steht ganz am Ende.

Neu in 0.9.76
Kalender: C_Calendar.AddEvent ist laut Dokumentation an ein
Hardware-Event (Mausklick) gebunden. Bisher konnte der Aufruf nach
Wartezeiten aus einem Timer oder Kalender-Ereignis erfolgen. Jetzt wird
alles bis zum Speichern automatisch vorbereitet (nur lesen); das
Speichern selbst passiert nur innerhalb eines Klicks. Braucht ein Event
einen weiteren Klick, zeigt der Sync-Dialog „Event 2 von 3 – Titel“
und die Schaltfläche „Jetzt veröffentlichen“. Ein Klick speichert genau
ein Event, es wird nichts doppelt angelegt. Neu im Sync-Dialog:
„Diagnose kopieren“ liest den Kalenderzustand (schreibgeschützt) und
zeigt die echten API-Werte als kopierbaren Text.

Neu in 0.9.75
Kalendersynchronisierung nachgebessert: Die Meldung „Gildenereignisse
sind in diesem Client abgeschaltet“ blockiert nichts mehr (der Wert
von C_GuildInfo.AreGuildEventsEnabled wird nur protokolliert, die
Erstellung wird versucht, der Server entscheidet). Ein bereits
veröffentlichter Termin, der gerade nicht gefunden wird, gilt erst nach
mehreren Suchläufen als gelöscht – bis dahin wird nichts doppelt
angelegt. Der Sync-Dialog nennt pro fehlgeschlagenem Event Titel,
Ursache, betroffene API, Schritt und ob ein erneuter Versuch sinnvoll
ist, und zeigt, welcher Lauf das Ergebnis erzeugt hat.

Neu in 0.9.74
Kalenderintegration stabilisiert (Ursachen aus deinen gespeicherten
Daten): Zähler und Fortschritt zählen jetzt Events statt interner
Aufträge („4 von 4“, jedes Event ein Endergebnis: Veröffentlicht,
Aktualisiert, Bereits synchronisiert, Ausstehend, Keine Berechtigung,
Fehlgeschlagen, Übersprungen). „Keine Berechtigung“ erscheint nur noch,
wenn der Kalender das Bearbeiten eines vorhandenen Termins bestätigt
verweigert (zweimal geprüft; „von anderem Charakter erstellt“, wenn
Sonarok/Neptunia betroffen sind). Ein beschäftigter Kalender oder ein
nicht erlaubtes neues Ereignis (Limit/Recht) ist keine Berechtigungs-
meldung mehr. Titel: 31 Zeichen sind die Grenze des Kalenders; der volle
Titel steht in der ersten Beschreibungszeile, danach Aktivität,
Veranstalter, Treffpunkt, gesuchte Rollen, Beschreibung; die Kennung am
Ende ist kurz („FG:00600928/…“), alte Kennungen werden weiter erkannt.
Vorhandene Teilnehmer werden eingeladen und erst als eingeladen gezählt,
wenn sie in der Einladungsliste des Kalenders stehen. Neu: „Mit
geöffnetem Kalendertermin verknüpfen“ für unklare Zuordnungen.
Ingame noch nicht geprüft.

Neu in 0.9.73
Rechtsklick auf einen Teilnehmer: Menü in vier Bereichen (Teilnehmer
verwalten, Rolle, Organisation, Spieler). Veranstalter und
Mitorganisatoren bestätigen, setzen vorläufig, wechseln die Rolle,
übernehmen von der Ersatzbank in die Stammgruppe oder entfernen
(mit Rückfrage, rot). Alle sehen Anflüstern, Einladen, Freund und
Berufe. Die Ersatzbank zählt nicht zur Gruppenauslastung. Der
Kalender-Dialog zeigt eine kompakte Ergebnisübersicht statt vieler
Chatzeilen; die Kalender-Diagnose (letzte 40 Zeilen) steht in
ForeverGuildEvents. Die Ursache der Kalenderfehler ist ingame noch zu
bestätigen. Nicht gespeichert werden Spezialisierung sowie getrennte
Nah-/Fernkampf-Rollen (das Eventformat kennt nur Tank, Heiler, Schaden).

Neu in 0.9.72
Kalenderintegration: Events lassen sich im Blizzard-Gildenkalender
veröffentlichen (beim Erstellen oder über „Kalender synchronisieren“).
Anmeldungen, vorläufige Zusagen und Absagen aus dem Kalender – auch von
Mitgliedern ohne ForeverGuild – erscheinen in der Teilnehmerliste.
Veranstalter und Mitorganisatoren tragen Teilnehmer direkt ein (Dialog
„Teilnehmer hinzufügen“), setzen sie vorläufig oder auf die Ersatzbank.
Einstellungen: „Kalenderintegration“. Ingame noch nicht geprüft.

Neu in 0.9.71
Event-Benachrichtigungen nur noch als Zeile im eigenen Chat (Namen in
Klassenfarben, anklickbarer Eventname). Pop-ups gibt es im
Eventplaner nur noch 30 und 15 Minuten vor Beginn – und nur für
Organisator und bestätigte Teilnehmer.

Neu in 0.9.70
Gildenroster mit Gildennotiz und Aufenthaltsort, alle Spalten
sortierbar. Rechtsklick auf ein Mitglied öffnet ein Menü (Anflüstern,
Freund, Einladen, Inspizieren, Name kopieren, Profil, Berufe,
Handwerksauftrag, Event-Einladung, Notiz und Rollen bearbeiten).
Goldener Rahmen und roter Zähler an Handwerksaufträgen und Schwarzem
Brett; ein versiegelter Brief an der Minimap zeigt ungelesene
Benachrichtigungen und öffnet die Übersicht.

Neu in 0.9.69
Gilden und Charaktere werden über die Kennungen von Blizzard erkannt
(Gilden-Club-ID, Charakter-GUID). Namen dienen nur noch der Anzeige.
Neue Events tragen die GUID des Organisators; bestehende Events,
Anmeldungen und Rollen bleiben erhalten und werden automatisch
zugeordnet. Neue Events sind erst ab 0.9.69 sichtbar – bitte die
ganze Gilde aktualisieren. Der Diagnoseexport enthält einen Abschnitt
„Identity“.
Neue Events erscheinen nur noch als eine Zeile im eigenen Chat (mit
anklickbarem Eventnamen), nicht mehr als Pop-up. Die Erinnerung 15
Minuten vor Beginn bekommen nur der Organisator und bestätigte
Teilnehmer. Einstellungen unter Benachrichtigungen → Gruppen & Events.

Neu in 0.9.68
Events kommen auf WoW Forever jetzt bei allen Gildenmitgliedern an:
Charaktere mit Nachnamen werden eindeutig erkannt (Vorname, Nachname,
Realm), auch wenn der Client sie unterschiedlich schreibt. Zwei
Charaktere mit gleichem Vornamen werden nie verwechselt. Bestehende
Events werden beim Einloggen oder über „Events synchronisieren“
erneut übertragen.

Neu in 0.9.67
Events von Organisatoren mit Nachnamen (z. B. „Sonarok Nimrison“)
kommen wieder bei allen Gildenmitgliedern an. Eventnachrichten
laufen über eine begrenzte Warteschlange mit Wiederholungen;
fehlgeschlagene Übertragungen gelten nicht mehr als gesendet.
Fehlende Teile werden nachgefordert, lange Texte geteilt. Ist der
Organisator offline, geben andere Mitglieder seine Events
unverändert weiter; seine eigenen Daten haben immer Vorrang.
Neue Schaltfläche „Events synchronisieren“ und ein eigener
Abschnitt „Event sync“ im Diagnoseexport. Der Fraktionsname von
Ruf-Events erscheint in der Sprache des jeweiligen Clients.

Neu in 0.9.65
Beim Aufheben gebundene Gegenstände tauchen in der Auftragssuche nicht mehr
auf und können nicht bestellt werden; geprüft wird der hergestellte
Gegenstand. /fguild bindcheck <Rezept-ID> zeigt die Prüfung an. Die
Einführungstour zeigt jetzt nur das jeweils benötigte Fenster, fängt Klicks
vollständig ab, hat größere Infofenster, eine eigene Station „Gruppe
suchen“ und neue Texte. Neue Symbole für Schwarzes Brett und Gildenbank.

Neu in 0.9.64
Die Einführungstour wurde überarbeitet: blickdichte Infofenster im Stil der
Blizzard-Tutorials, die neben dem jeweils erklärten Bereich erscheinen,
hervorgehobene echte Bedienelemente mit leicht abgedunkeltem Rest,
Fortschrittsbalken und getrennte Schaltflächenreihen.

Neu in 0.9.63
Alte Handwerksaufträge lassen sich wieder verwalten: zurückziehen, erneut
erstellen, archivieren und lokal entfernen. Entfernte Aufträge kommen durch
spätere Synchronisation nicht zurück. Unter Einstellungen → Datenverwaltung
lassen sich abgeschlossene, stornierte und abgelaufene Aufträge gesammelt
bereinigen. Die Rezeptauswahl für Aufträge nutzt jetzt die Gildenberufe-Suche
mit Kategorien, Rüstungsklasse, Attributfiltern (z. B. „Kette Armschienen
Stärke“ oder „lvl>=55 stärke>=10“) und Vergleich mit der getragenen
Ausrüstung. Neu sind außerdem das Einstellungsfenster mit Suche, eine
Einführungstour und eigene Symbole für Gildenbank und Schwarzes Brett.

Neu in 0.9.62
Handwerksmarktplatz: Direkte Aufträge und Aufträge am Schwarzen Brett nutzen
jetzt dieselbe Auftragsverwaltung. Ein angenommener Brett-Auftrag erscheint
automatisch unter Handwerksaufträge. Der neue Auftragsdialog fragt Anzahl,
Materialien pro Gegenstand (was du stellst, was der Handwerker stellt),
Trinkgeld oder feste Vergütung in Gold/Silber/Kupfer (gesamt oder pro
Herstellung), Materialkostenerstattung, Übergabeart, Nachricht, Laufzeit und
Fertigstellungsfrist ab. Die Auftragsverwaltung hat die Registerkarten
Eingegangen, Angenommen, Meine Bestellungen, Bereit zur Übergabe und Verlauf
mit Fortschritt, Übergaben, Zahlungsstatus und Auftragsverlauf. Änderungen
nach der Annahme und Stornierungen brauchen die Zustimmung der anderen Seite.
Zahlungen werden nur dokumentiert; ForeverGuild verwahrt kein Gold.
Benachrichtigungen (Pop-up, Chat, Ton, Zähler, Verlauf) lassen sich unter
Einstellungen → Handwerksmarktplatz pro Art einstellen.

Neu in 0.9.61
Gildenberufe → „Nach Rezepten“ (Standard): gildenweite Rezeptsuche wie im
Auktionshaus. Links Kategorien (Waffen, Rüstung nach Typ und Platz, Schmuck,
Behälter, Verbrauchsgüter, Materialien, Verzauberungen), oben kombinierbare
Filter (Beruf, Platz, Qualität, Stufe, Gegenstandsstufe, Fertigkeit,
Hersteller, Onlinestatus, Bindung). Die Suche versteht mehrere Begriffe und
Synonyme, z. B. „schneider armschienen“ oder „alchi heiltrank“. Jeder
Gegenstand erscheint nur einmal; ein Klick zeigt Rezeptvarianten, Materialien
und alle Hersteller mit „Anflüstern“ und „Beauftragen“. „Nach Handwerkern“
zeigt die bisherige Ansicht. Es zählen nur synchronisierte Rezepte.

Neu in 0.9.60
Schwarzes Brett: Wer einen Auftrag angenommen hat, sieht jetzt wieder
„Bereit zur Übergabe“ und „Freigeben“ (Namen mit Nachnamen wurden nicht
als eigener Charakter erkannt).

Neu in 0.9.59
Schwarzes Brett → „Ausgeblendete Beiträge“: ausgeblendete Beiträge ansehen
und wiederherstellen. Im Rechte-Fenster legt der Gildenmeister fest, welche
Ränge als Offiziere gelten. Unter Partnergilden lässt sich der Vermittler
direkt eintragen. Dungeon-Termine können mit „Auch für Partnergilden“
geteilt werden; sie erscheinen bei der Partnergilde zum Ansehen, Anmeldung
per Flüstern beim Organisator. Die Mitgliederliste zeigt Mitglieder,
Online-Zahl, Gildenmeister, Offiziere und veraltete Addon-Versionen.

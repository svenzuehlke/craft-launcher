# HeyJobs KI-Bar (Version 0.1)

Eine schwebende KI-Leiste für PhotoCraft, ähnlich der Kontextleiste in Photoshop.
Sie erscheint, sobald PhotoCraft im Vordergrund ist, und verschwindet in anderen Apps.

Eine Leiste wie Photoshops Kontextleiste: ein Promptfeld und zwei Buttons.

| Button | Modell | Mit Auswahl | Ohne Auswahl | Prompt |
|---|---|---|---|---|
| **Erweitern** | Bria (kommerziell sicher) | Auswahl auf leerer Fläche: Bria Expand; Auswahl auf dem Bild: Bria Fibo Edit füllt sie | leere Flächen der Arbeitsfläche: Bria Expand | optional |
| **Bearbeiten** | Nano Banana Pro oder 3, Auflösung passend zur Arbeitsfläche (1K–4K, bei 3 bis 8K) | ändert nur die Auswahl (ohne Prompt: Inhalt entfernen) | ganzes Bild | ohne Auswahl nötig |

Jede Ebene heißt nach dem Prompt („KI: …“) und zeigt nur, was sich geändert hat: beim Erweitern
die neue Fläche, beim Bearbeiten die deutlich geänderten Stellen. Darunter bleibt das Original
unberührt. Zwischendateien liegen nur während einer Aktion im Austauschordner und werden danach
gelöscht. Zusätzlich leert die KI-Bar den Ordner, sobald in PhotoCraft ein Dokument gespeichert oder
geschlossen wird, räumt alle 10 Minuten Reste älter als eine Stunde weg und hält ihn unter 5 GB.

## Einmal einrichten

1. **Bauen** (einmalig, braucht die Xcode Command Line Tools: `xcode-select --install`):
   ```
   cd "Pfad/zu/HeyJobs KI-Bar"
   ./build.sh
   ```
   Danach `build/HeyJobs KI-Bar.app` in den Ordner **Programme** ziehen und einmal öffnen
   (beim ersten Mal Rechtsklick › Öffnen). Oben in der Menüleiste erscheint ✦.
2. **PhotoCraft für Agenten freigeben:** in PhotoCraft *Edit › Preferences › AI Integrations*
   einen Control Port setzen (z. B. 7878) – oder im ArtCraft Launcher unter
   *Settings › AI agents* den Schalter einschalten. Die KI-Bar findet PhotoCraft dann von selbst,
   ohne Terminal.
3. **fal.ai-Key eintragen:** ✦ › Einstellungen … › API-Key › Speichern.
   Der Key liegt nur im Schlüsselbund dieses Macs.

Die KI-Bar trägt sich beim ersten Start als Anmeldeobjekt ein und startet danach mit dem Mac.
Abschalten: ✦ › Einstellungen … › „Beim Anmelden starten“.

## Bild erweitern

1. In PhotoCraft die Arbeitsfläche dort vergrößern, wo Bild dazukommen soll
   (*Image › Canvas Size* oder Crop-Werkzeug über den Rand ziehen).
   Wichtig: Die neue Fläche muss **transparent** sein. Bei einer Hintergrundebene
   („Background“) die Ebene vorher in eine normale Ebene umwandeln.
2. In der KI-Bar optional einen Prompt eingeben (z. B. „mehr Flur mit Fenstern“) und
   **Bild erweitern** klicken. Ohne Prompt wird das Bild einfach natürlich weitergeführt.
3. Nach einigen Sekunden liegt eine neue Ebene **„KI: Bild erweitert“** über dem Original.
   Das Original bleibt unverändert darunter. Kosten: ca. 0,04 $ pro Klick.

## So funktioniert es

Die KI-Bar spricht über die offizielle, lokale Agent-Schnittstelle mit PhotoCraft
(Loopback, Challenge-Anmeldung, der Token verlässt den Mac nie). Sie exportiert eine flache
Kopie des Dokuments in den Agent-Ordner (`~/Documents/ArtCraft/Agents/PhotoCraft/HeyJobs KI-Bar`),
schickt den Bildteil mit seiner Position an Bria, öffnet das Ergebnis, kopiert es als Ebene ins
Dokument und räumt die Hilfsdateien wieder weg. Bild und Prompt gehen dabei an fal.ai.

## Für die Verteilung im Team

- Die App mit einer Developer ID signieren und notarisieren (sonst warnt macOS).
- Später den fal.ai-Aufruf über einen zentralen HeyJobs-Proxy führen statt über persönliche Keys.

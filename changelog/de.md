# Changelog

## 1.1.0

- **„Exportieren“** und **„Importieren“**: Vorlagen als Text zum Kopieren und Einfügen auf einen anderen PC oder Account bringen – allgemeine Vorlage, eigene Klassen-Vorlage oder alle Klassen-Vorlagen; nach dem Import prüft jeder Char die Änderungen wie gewohnt
- Chars des importierenden Accounts bekommen die importierte Vorlage angeboten, auch wenn sie älter ist als ihr letzter Stand

## 1.0.3

- Chars mit gleichem Vornamen werden jetzt unterschieden: Chars werden an ihrer eindeutigen Char-ID statt am Namen erkannt (das Spiel liefert nur den Vornamen). Bestehende Vorlagen werden automatisch umgestellt

## 1.0.2

- Minimap-Icons werden nur noch nach ihrem Winkel verglichen: Eine größere oder kleinere Minimap zeigt nicht mehr alle Icons als geändert, und Zurücksetzen bleibt nach dem Neuladen erhalten
- Ace3-Addon-Profile: Ein übernommenes Profil bleibt jetzt auch nach dem Neuladen, wenn das Spiel den Realm-Namen beim Laden noch nicht kennt

## 1.0.1

- Die Addon-Liste zeigt die Versionsnummer statt „@project-version@“

## 1.0.0 – erste Veröffentlichung

- Einstellungen eines Chars als Vorlage speichern; andere Chars prüfen und übernehmen sie beim Login
- Prüffenster mit vorher → nachher und Erklärung für jede Einstellung; abwählen, was man nicht will
- Bereiche: Interface-Optionen pro Char, Chatfenster und -farben, Edit-Mode-Layout, Tastenbelegung, aktivierte Addons, Profile von Ace3-Addons
- Klassen-Vorlagen für Charakter-Makros und Aktionsleisten, nur für Chars derselben Klasse
- Optional: Vorlage-Chars aktualisieren ihre Vorlage automatisch (einmal pro Minute und beim Ausloggen)
- Fensterpositionen und Positionen der Minimap-Icons aller Addons, sofort zurücksetzbar
- Bereich „Accountweite Einstellungen“ (optional): jede Änderung seit dem Einloggen mit vorherigem Wert – übernehmen oder zurücksetzen
- Einzelne Einträge oder alles auf einmal zurücksetzen; letzte Übernahme rückgängig machen
- Zuklappbare Abschnitte mit Haken je Abschnitt; abgewählte Einstellungen lassen sich wieder anhaken
- Minimap-Icon, Fenster in der Größe änderbar, `/charsync icon`

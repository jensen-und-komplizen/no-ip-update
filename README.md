# no-ip-update

Bash-Skript, das prüft, ob ein [No-IP](https://www.noip.com)-Hostname auf die aktuelle
öffentliche IPv4-Adresse zeigt, und ihn bei Bedarf aktualisiert. Gedacht für Cron oder
launchd, wenn der Router das DynDNS-Update nicht zuverlässig erledigt.

⚠️ **Das Passwort gehört weder ins Repo noch auf die Kommandozeile.** Wie du es sicher
hinterlegst, steht unter [Passwort hinterlegen](#passwort-hinterlegen).

## Inhalt

| Datei | Wozu |
|---|---|
| [`noip-update.sh`](noip-update.sh) | das Skript selbst |
| [`noip-update.plist.example`](noip-update.plist.example) | Vorlage für einen launchd-Job, der das Skript alle 5 Minuten startet |

## Voraussetzungen

- `bash` und `curl`
- `dig`, `host` oder `nslookup` zum Auflösen des Hostnamens
  (auf dem Mac vorhanden, unter Debian/Ubuntu: `apt install dnsutils`)
- für `-k` das macOS-Programm `security` (immer vorhanden)

## Aufruf
```shell script
./noip-update.sh -u <benutzername> -h <hostname> -k noip-update
```

| Option | Bedeutung |
|---|---|
| `-u <benutzername>` | No-IP-Benutzername oder E-Mail-Adresse, Pflicht |
| `-h <hostname>` | Hostname, z. B. `meinhost.ddns.net`, Pflicht |
| `-k <dienst>` | Passwort aus dem macOS-Schlüsselbund lesen |
| `-P <datei>` | Passwort aus der ersten Zeile einer Datei lesen |
| `-p <passwort>` | Passwort direkt angeben – nur zum schnellen Ausprobieren |
| `-f` | Update erzwingen, auch wenn die IP schon stimmt |

Ohne `-k`, `-P` oder `-p` liest das Skript die Umgebungsvariable `NOIP_PASSWORD`.

Das Skript
- ermittelt die öffentliche IPv4 über mehrere Dienste (der erste, der antwortet, gewinnt),
- fragt direkt bei den No-IP-Nameservern nach, worauf der Hostname gerade zeigt,
- schickt nur dann ein Update, wenn beides voneinander abweicht oder `-f` gesetzt ist.

Jede Zeile der Ausgabe beginnt mit Datum und Uhrzeit, damit sie direkt ins Log passt.

| Exit-Code | Bedeutung |
|---|---|
| `0` | IP stimmt bereits oder Update erfolgreich |
| `1` | Parameter falsch oder Passwort nicht gefunden |
| `2` | benötigtes Programm fehlt |
| `3` | öffentliche IP nicht ermittelbar |
| `4` | No-IP hat einen Fehler gemeldet, z. B. `badauth` |

## Passwort hinterlegen

Mit `-p` steht das Passwort in der Prozessliste (`ps` zeigt es allen Nutzern des
Rechners) und landet in plist, crontab oder Shell-History. Empfohlen ist deshalb
**a) Schlüsselbund** auf dem Mac und **b) Passwortdatei** anderswo.

**a) macOS-Schlüsselbund**
```shell script
security add-generic-password -a <benutzername> -s noip-update -T /usr/bin/security -w
```
`-w` ohne Wert fragt das Passwort ab, es taucht also nicht in der History auf.
`-T /usr/bin/security` erlaubt dem Skript, den Eintrag ohne Rückfrage zu lesen.
Aufgerufen wird dann mit `-k noip-update`.

Das funktioniert in einem LaunchAgent, weil der in deiner Benutzersitzung läuft. Ein
systemweiter LaunchDaemon oder Cron kommt an den Schlüsselbund nicht zuverlässig heran.

**b) Passwortdatei**
```shell script
mkdir -p ~/.config/noip-update
( umask 077; printf 'Passwort: '; read -rs pw; echo; printf '%s\n' "$pw" > ~/.config/noip-update/password )
```
Aufgerufen wird dann mit `-P ~/.config/noip-update/password`. Ist die Datei für andere
lesbar, warnt das Skript.

## Mit launchd regelmäßig ausführen

1. Vorlage kopieren:
   `cp noip-update.plist.example ~/Library/LaunchAgents/noip-update.plist`
2. Platzhalter in GROSSBUCHSTABEN ersetzen. Pfade müssen absolut sein, `~` versteht
   launchd nicht.
3. Laden: `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/noip-update.plist`
4. Prüfen: `tail ~/Library/Logs/noip-update.log`

Sofort einmal starten geht mit `launchctl kickstart gui/$(id -u)/noip-update`, entladen mit
`launchctl bootout gui/$(id -u)/noip-update`. Nach einer Änderung an der plist erst
entladen, dann neu laden.

## Mit Cron regelmäßig ausführen

Zum Beispiel alle 5 Minuten, mit Passwortdatei:
```shell script
*/5 * * * * /pfad/zu/noip-update.sh -u <benutzername> -h <hostname> -P /home/<du>/.config/noip-update/password >> /var/log/noip-update.log 2>&1
```

## Nicht in diesem Repo

- Deine eigene `noip-update.plist` – sie enthält deine Pfade und deinen Benutzernamen.
  Die [`.gitignore`](.gitignore) schließt sie aus.
- Logs (`*.log`) – sie enthalten Hostname und öffentliche IP.
- Das Passwort, in keiner Form.

#!/usr/bin/env bash
#
# noip-update.sh – Prüft, ob ein No-IP-Hostname auf die aktuelle öffentliche
# IPv4-Adresse zeigt, und aktualisiert den Eintrag bei Bedarf.
#
# Aufruf:
#   noip-update.sh -u <username> -h <hostname> [-k <dienst> | -P <datei>] [-f]
#
#   -u  No-IP-Benutzername (oder E-Mail-Adresse)        – Pflicht
#   -h  Hostname, z. B. meinhost.ddns.net               – Pflicht
#   -k  Passwort aus dem macOS-Schlüsselbund lesen (Dienstname)
#   -P  Passwort aus einer Datei lesen (erste Zeile, Rechte 600)
#   -p  Passwort direkt angeben – unsicher, sichtbar in ps und History
#   -f  Update erzwingen, auch wenn die IP stimmt       – optional
#   --help  Hilfe anzeigen
#
#   Genau eine Passwortquelle angeben. Ohne -k/-P/-p wird die
#   Umgebungsvariable NOIP_PASSWORD verwendet.
#
# Exit-Codes:
#   0  IP stimmt bereits oder Update erfolgreich
#   1  Falsche/fehlende Parameter
#   2  Benötigtes Programm fehlt
#   3  Öffentliche IP konnte nicht ermittelt werden
#   4  No-IP hat einen Fehler gemeldet
#
# Beispiel-Cronjob (alle 5 Minuten):
#   */5 * * * * /pfad/zu/noip-update.sh -u meinname -P ~/.config/noip-update/password -h meinhost.ddns.net >> /var/log/noip-update.log 2>&1

set -u

USER_AGENT="noip-update.sh/1.0"

log() {
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

err() {
    log "FEHLER: $*" >&2
}

usage() {
    cat <<EOF
Aufruf: $(basename "$0") -u <username> -h <hostname> [-k <dienst> | -P <datei>] [-f]

  -u <username>   No-IP-Benutzername (oder E-Mail-Adresse)  [Pflicht]
  -h <hostname>   Zu aktualisierender Hostname              [Pflicht]
                  (z. B. meinhost.ddns.net)
  -k <dienst>     Passwort aus dem macOS-Schlüsselbund lesen
                  (Eintrag mit Konto = <username>, Dienst = <dienst>)
  -P <datei>      Passwort aus der ersten Zeile von <datei> lesen
  -p <password>   Passwort direkt angeben (unsicher: sichtbar in ps)
  -f              Update erzwingen, auch wenn die IP bereits stimmt
  --help          Diese Hilfe anzeigen

Ohne -k, -P oder -p wird die Umgebungsvariable NOIP_PASSWORD verwendet.
EOF
}

# ---------------------------------------------------------------------------
# Parameter einlesen und prüfen
# ---------------------------------------------------------------------------
NOIP_USER=""
NOIP_PASS=""
NOIP_HOST=""
PASS_FILE=""
KEYCHAIN_SERVICE=""
PASS_SOURCES=0
FORCE=0

if [ "${1:-}" = "--help" ]; then
    usage
    exit 0
fi

while getopts ":u:p:P:k:h:f" opt; do
    case "$opt" in
        u) NOIP_USER="$OPTARG" ;;
        p) NOIP_PASS="$OPTARG"; PASS_SOURCES=$((PASS_SOURCES + 1)) ;;
        P) PASS_FILE="$OPTARG"; PASS_SOURCES=$((PASS_SOURCES + 1)) ;;
        k) KEYCHAIN_SERVICE="$OPTARG"; PASS_SOURCES=$((PASS_SOURCES + 1)) ;;
        h) NOIP_HOST="$OPTARG" ;;
        f) FORCE=1 ;;
        :) err "Option -$OPTARG benötigt einen Wert."; usage >&2; exit 1 ;;
        \?) err "Unbekannte Option: -$OPTARG"; usage >&2; exit 1 ;;
    esac
done
shift $((OPTIND - 1))

if [ $# -gt 0 ]; then
    err "Unerwartete Argumente: $*"
    usage >&2
    exit 1
fi

missing=0
if [ -z "$NOIP_USER" ]; then
    err "Kein Benutzername angegeben (Option -u <username>)."
    missing=1
fi
if [ -z "$NOIP_HOST" ]; then
    err "Kein Hostname angegeben (Option -h <hostname>)."
    missing=1
fi
if [ "$PASS_SOURCES" -gt 1 ]; then
    err "Bitte nur eine Passwortquelle angeben (-k, -P oder -p)."
    missing=1
fi
if [ "$missing" -ne 0 ]; then
    usage >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# Passwort aus der gewählten Quelle lesen
# ---------------------------------------------------------------------------
if [ -n "$KEYCHAIN_SERVICE" ]; then
    if ! command -v security >/dev/null 2>&1; then
        err "Option -k benötigt das macOS-Programm 'security'."
        exit 2
    fi
    NOIP_PASS=$(security find-generic-password -a "$NOIP_USER" -s "$KEYCHAIN_SERVICE" -w 2>/dev/null) || {
        err "Kein Schlüsselbund-Eintrag für Konto '$NOIP_USER' und Dienst '$KEYCHAIN_SERVICE' gefunden."
        exit 1
    }
elif [ -n "$PASS_FILE" ]; then
    if [ ! -r "$PASS_FILE" ]; then
        err "Passwortdatei nicht lesbar: $PASS_FILE"
        exit 1
    fi
    perms=$(stat -f '%Lp' "$PASS_FILE" 2>/dev/null || stat -c '%a' "$PASS_FILE" 2>/dev/null || true)
    if [ -n "$perms" ] && [ "${perms: -2}" != "00" ]; then
        log "WARNUNG: $PASS_FILE ist für andere lesbar (Rechte $perms) – empfohlen: chmod 600" >&2
    fi
    IFS= read -r NOIP_PASS < "$PASS_FILE" || true
    NOIP_PASS=${NOIP_PASS%$'\r'}
elif [ "$PASS_SOURCES" -eq 0 ]; then
    NOIP_PASS="${NOIP_PASSWORD:-}"
fi

if [ -z "$NOIP_PASS" ]; then
    err "Kein Passwort gefunden (Optionen -k, -P, -p oder Variable NOIP_PASSWORD)."
    usage >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# Benötigte Programme prüfen
# ---------------------------------------------------------------------------
if ! command -v curl >/dev/null 2>&1; then
    err "curl ist nicht installiert."
    exit 2
fi

if command -v dig >/dev/null 2>&1; then
    DNS_TOOL="dig"
elif command -v host >/dev/null 2>&1; then
    DNS_TOOL="host"
elif command -v nslookup >/dev/null 2>&1; then
    DNS_TOOL="nslookup"
else
    err "Weder dig, host noch nslookup gefunden (Debian/Ubuntu: apt install dnsutils)."
    exit 2
fi

is_ipv4() {
    [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]
}

# ---------------------------------------------------------------------------
# Aktuelle öffentliche IPv4 ermitteln (mehrere Dienste als Fallback)
# ---------------------------------------------------------------------------
get_public_ip() {
    local url ip
    for url in "http://ip1.dynupdate.no-ip.com/" \
               "https://api.ipify.org" \
               "https://ipv4.icanhazip.com"; do
        ip=$(curl -4 -fsS --max-time 10 "$url" 2>/dev/null | tr -d '[:space:]')
        if is_ipv4 "$ip"; then
            printf '%s' "$ip"
            return 0
        fi
    done
    return 1
}

# ---------------------------------------------------------------------------
# IP ermitteln, die No-IP aktuell für den Hostnamen ausliefert.
# Abfrage direkt beim No-IP-Nameserver, damit kein veralteter Cache stört.
# ---------------------------------------------------------------------------
get_dns_ip() {
    local ns ip=""
    for ns in dns1.no-ip.com dns2.no-ip.com 8.8.8.8; do
        case "$DNS_TOOL" in
            dig)
                ip=$(dig +short +time=5 +tries=1 A "$NOIP_HOST" @"$ns" 2>/dev/null \
                     | grep -E '^[0-9.]+$' | head -n1)
                ;;
            host)
                ip=$(host -t A -W 5 "$NOIP_HOST" "$ns" 2>/dev/null \
                     | awk '/has address/ {print $NF; exit}')
                ;;
            nslookup)
                ip=$(nslookup -type=A "$NOIP_HOST" "$ns" 2>/dev/null \
                     | awk '/^Name:/ {found=1} found && /^Address/ {print $NF; exit}')
                ;;
        esac
        if is_ipv4 "$ip"; then
            printf '%s' "$ip"
            return 0
        fi
    done
    return 1
}

CURRENT_IP=$(get_public_ip) || {
    err "Öffentliche IP-Adresse konnte nicht ermittelt werden."
    exit 3
}

DNS_IP=$(get_dns_ip) || DNS_IP=""

if [ "$FORCE" -eq 0 ] && [ "$DNS_IP" = "$CURRENT_IP" ]; then
    log "OK: $NOIP_HOST zeigt bereits auf $CURRENT_IP – kein Update nötig."
    exit 0
fi

if [ -z "$DNS_IP" ]; then
    log "Hostname $NOIP_HOST konnte nicht aufgelöst werden – versuche Update auf $CURRENT_IP."
elif [ "$FORCE" -eq 1 ]; then
    log "Update erzwungen: $NOIP_HOST ($DNS_IP) -> $CURRENT_IP"
else
    log "IP hat sich geändert: $NOIP_HOST zeigt auf $DNS_IP, aktuell ist $CURRENT_IP – aktualisiere."
fi

# ---------------------------------------------------------------------------
# Update an No-IP senden
# Die Zugangsdaten gehen per Konfiguration über stdin an curl, damit das
# Passwort nicht zusätzlich in der Prozessliste von curl auftaucht.
# ---------------------------------------------------------------------------
curl_escape() {
    # Backslash und Anführungszeichen für curls Konfigurationsformat maskieren
    local s=${1//\\/\\\\}
    printf '%s' "${s//\"/\\\"}"
}

RESPONSE=$(printf 'user = "%s:%s"\n' "$(curl_escape "$NOIP_USER")" "$(curl_escape "$NOIP_PASS")" \
    | curl -fsS --max-time 20 -K - \
           -A "$USER_AGENT" \
           --get \
           --data-urlencode "hostname=$NOIP_HOST" \
           --data-urlencode "myip=$CURRENT_IP" \
           "https://dynupdate.no-ip.com/nic/update" 2>&1)
CURL_RC=$?
RESPONSE=$(printf '%s' "$RESPONSE" | tr -d '\r' | head -n1)

if [ "$CURL_RC" -ne 0 ]; then
    err "Anfrage an No-IP fehlgeschlagen (curl Exit-Code $CURL_RC): $RESPONSE"
    exit 4
fi

case "$RESPONSE" in
    good*)
        log "Erfolg: $NOIP_HOST wurde auf $CURRENT_IP gesetzt. ($RESPONSE)"
        exit 0 ;;
    nochg*)
        log "Keine Änderung nötig laut No-IP: $NOIP_HOST zeigt bereits auf $CURRENT_IP. ($RESPONSE)"
        exit 0 ;;
    badauth*)
        err "Benutzername oder Passwort falsch (badauth)." ;;
    nohost*)
        err "Hostname $NOIP_HOST existiert nicht oder gehört nicht zu diesem Konto (nohost)." ;;
    badagent*)
        err "No-IP hat den Client abgelehnt (badagent)." ;;
    '!donator'*)
        err "Funktion nur für zahlende Konten verfügbar (!donator)." ;;
    abuse*)
        err "Hostname wegen Missbrauchs gesperrt (abuse) – im No-IP-Konto entsperren." ;;
    911*)
        err "Fehler auf Seiten von No-IP (911) – später erneut versuchen." ;;
    *)
        err "Unerwartete Antwort von No-IP: $RESPONSE" ;;
esac
exit 4

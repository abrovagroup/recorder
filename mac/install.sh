#!/bin/sh
# Nainstaluje (nebo aktualizuje) Recorder Server na tento Mac:
#   1. při prvním spuštění vytvoří tajný klíč a certifikát (~/Library/Application Support/Recorder),
#   2. sestaví server a uloží ho jako /Applications/Recorder Server.app,
#   3. zapne spouštění po přihlášení (LaunchAgent) a server spustí.
#   mac/install.sh            instalace / aktualizace
#   mac/install.sh --remove   vypnout a odebrat (klíče i nahrávky zůstanou)
set -eu
cd "$(dirname "$0")"
LABEL=com.abrovagroup.recorder.server
SUPPORT="$HOME/Library/Application Support/Recorder"
LOGS="$HOME/Library/Logs/Recorder"
APP="/Applications/Recorder Server.app"
AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"

if [ "${1:-}" = "--remove" ]; then
  launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
  rm -f "$AGENT"
  rm -rf "$APP"
  echo "Server odebrán. Klíče zůstaly v $SUPPORT, nahrávky ve složce Dokumenty/Recorder."
  exit 0
fi

mkdir -p "$SUPPORT" "$LOGS"
chmod 700 "$SUPPORT" "$LOGS"   # záznam obsahuje názvy nahrávek

# 1) Klíč a certifikát. Vytvoří se jen jednou, aplikace v telefonu má jejich otisk.
if [ ! -f "$SUPPORT/config.json" ]; then
  (
    umask 077
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
      -keyout "$SUPPORT/key.pem" -out "$SUPPORT/cert.pem" -days 3650 -subj "/CN=Recorder" \
      -addext "extendedKeyUsage=serverAuth" -addext "keyUsage=digitalSignature" 2>/dev/null
    PASS=$(openssl rand -hex 24)
    TOKEN=$(openssl rand -hex 32)
    # Heslo přes proměnnou prostředí, ne v příkazové řádce (tu vidí v `ps` i jiní uživatelé Macu).
    REC_P12_PASS=$PASS openssl pkcs12 -export -inkey "$SUPPORT/key.pem" -in "$SUPPORT/cert.pem" -name "Recorder" \
      -out "$SUPPORT/identity.p12" -passout env:REC_P12_PASS
    rm -f "$SUPPORT/key.pem"
    printf '{"port":7723,"token":"%s","p12Password":"%s","folder":"~/Documents/Recorder"}\n' "$TOKEN" "$PASS" > "$SUPPORT/config.json"
  )
  echo "Vytvořen nový klíč a certifikát."
fi
FOLDER=$(plutil -extract folder raw -o - "$SUPPORT/config.json" 2>/dev/null || echo "~/Documents/Recorder")
case $FOLDER in "~/"*) FOLDER="$HOME/${FOLDER#\~/}" ;; esac
mkdir -p "$FOLDER"

# 2) Sestavení a podpis. Stálý podpis (Developer ID) drží v Soukromí oprávnění i po aktualizaci.
rm -rf build
mkdir -p "build/Recorder Server.app/Contents/MacOS"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos15.0" main.swift -o "build/Recorder Server.app/Contents/MacOS/recorder-server"
cp Info.plist "build/Recorder Server.app/Contents/Info.plist"
IDENT=$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $2; exit}')
# Podpis čeká na klíčenku; když je zamčená nebo se ptá a u Macu nikdo není, po minutě to vzdá.
if [ -n "$IDENT" ] && perl -e 'alarm shift; exec @ARGV' 60 codesign --force --timestamp=none --identifier "$LABEL" --sign "$IDENT" "build/Recorder Server.app"; then
  :
else
  echo "Upozornění: podpis certifikátem Developer ID se nepovedl (chybí, nebo klíčenka čeká na potvrzení u Macu)."
  echo "Server je podepsaný dočasně. U Macu spusť mac/install.sh znovu."
  codesign --force --identifier "$LABEL" --sign - "build/Recorder Server.app"
fi

# 3) Výměna aplikace a spuštění.
launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
rm -rf "$APP"
ditto "build/Recorder Server.app" "$APP"

cat > "$AGENT" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$APP/Contents/MacOS/recorder-server</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>5</integer>
  <key>ProcessType</key><string>Background</string>
  <key>StandardOutPath</key><string>$LOGS/server.log</string>
  <key>StandardErrorPath</key><string>$LOGS/server.log</string>
</dict>
</plist>
EOF
launchctl bootstrap "$DOMAIN" "$AGENT"

PORT=$(plutil -extract port raw -o - "$SUPPORT/config.json")
for _ in 1 2 3 4 5 6 7 8 9 10; do
  if lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then
    echo "Server běží na portu $PORT, nahrávky ukládá do $FOLDER. Záznam: $LOGS/server.log"
    exit 0
  fi
  sleep 0.5
done
echo "Server se nespustil, poslední řádky záznamu:"
tail -20 "$LOGS/server.log"
exit 1

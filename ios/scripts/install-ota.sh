#!/bin/sh
# Instalace do iPhonu bez kabelu, přes Tailscale: podepíše aplikaci a nabídne ji ke stažení na adrese
# https://<tento Mac>.ts.net:<port>/<náhodná cesta>/ (jen v Tailscale, platný certifikát od Tailscale).
# Odkaz se otevře v Safari v telefonu → Nainstalovat → Instalovat. Jakmile si telefon aplikaci stáhne,
# sdílení se samo vypne. Telefon musí být v profilu (stejně jako u instalace kabelem).
#   ios/scripts/install-ota.sh                      poslední úspěšné sestavení z GitHub Actions
#   ios/scripts/install-ota.sh cesta/k/Recorder-unsigned.zip
#   OTA_PORT=8461 ios/scripts/install-ota.sh        jiný port (výchozí 8460)
set -eu
cd "$(dirname "$0")/../.."
ROOT=$(pwd)
PORT=${OTA_PORT:-8460}
LPORT=$((PORT + 330))

DNS=$(tailscale status --self --json 2>/dev/null | plutil -extract Self.DNSName raw -o - - 2>/dev/null || true)
DNS=${DNS%.}
[ -n "$DNS" ] || { echo "Tailscale na tomto Macu neběží."; exit 1; }
if pgrep -f "tailscale serve .*--https=$PORT " >/dev/null || lsof -nP -iTCP:"$LPORT" -sTCP:LISTEN >/dev/null 2>&1; then
  echo "Port $PORT (nebo $LPORT) je obsazený, zkus OTA_PORT=…"
  exit 1
fi

ios/scripts/sign-install.sh --sign-only ${1:+"$1"}

WORK=$(mktemp -d "${TMPDIR:-/tmp}/recorder-ota.XXXXXX")
TOKEN=$(openssl rand -hex 12)
# Ven se nabízí jen složka www s náhodnou cestou; záznam přístupů a skripty leží mimo ni.
DIR="$WORK/www/$TOKEN"
mkdir -p "$DIR"
PY=""
cleanup() {
  [ -n "$PY" ] && kill "$PY" 2>/dev/null || true
  pkill -f "tailscale serve --yes --https=$PORT http://127.0.0.1:$LPORT" 2>/dev/null || true
  rm -rf "$WORK"   # kopie aplikace obsahuje klíč k Macu
}
trap cleanup EXIT INT TERM

BASE="https://$DNS:$PORT/$TOKEN"
cp .dev/Recorder.ipa "$DIR/Recorder.ipa"
ICON=ios/Resources/Assets.xcassets/AppIcon.appiconset/icon-1024.png
sips -z 57 57 "$ICON" --out "$DIR/icon57.png" >/dev/null
sips -z 512 512 "$ICON" --out "$DIR/icon512.png" >/dev/null
unzip -p .dev/Recorder.ipa Payload/Recorder.app/Info.plist > "$WORK/Info.plist"
VERSION=$(plutil -extract CFBundleShortVersionString raw -o - "$WORK/Info.plist")
BUNDLE=$(plutil -extract CFBundleIdentifier raw -o - "$WORK/Info.plist")

cat > "$DIR/manifest.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>items</key><array><dict>
  <key>assets</key><array>
    <dict><key>kind</key><string>software-package</string><key>url</key><string>$BASE/Recorder.ipa</string></dict>
    <dict><key>kind</key><string>display-image</string><key>url</key><string>$BASE/icon57.png</string></dict>
    <dict><key>kind</key><string>full-size-image</string><key>url</key><string>$BASE/icon512.png</string></dict>
  </array>
  <key>metadata</key><dict>
    <key>bundle-identifier</key><string>$BUNDLE</string>
    <key>bundle-version</key><string>$VERSION</string>
    <key>kind</key><string>software</string>
    <key>title</key><string>Recorder</string>
  </dict>
</dict></array></dict></plist>
EOF
plutil -lint -s "$DIR/manifest.plist"
MANIFEST=$(printf '%s' "$BASE/manifest.plist" | sed 's/:/%3A/g; s#/#%2F#g')

cat > "$DIR/index.html" <<EOF
<!doctype html>
<html lang="cs"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Recorder</title>
<style>
:root{color-scheme:dark}
body{margin:0;min-height:100vh;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:20px;padding:24px;box-sizing:border-box;background:#111113;color:#f2f2f3;font:17px/1.45 -apple-system,system-ui,sans-serif;text-align:center}
img{width:96px;height:96px;border-radius:22px}
h1{margin:0;font-size:26px}
p{margin:0;color:rgba(255,255,255,.6);max-width:320px}
a.install{display:block;width:100%;max-width:320px;padding:16px 0;border-radius:999px;background:#f2f2f3;color:#111113;font-weight:600;text-decoration:none}
</style></head><body>
<img src="icon512.png" alt="">
<h1>Recorder</h1>
<p>Záznamník nápadů. Po klepnutí potvrď Instalovat, aplikace se objeví na ploše.</p>
<a class="install" href="itms-services://?action=download-manifest&amp;url=$MANIFEST">Nainstalovat</a>
</body></html>
EOF

cat > "$WORK/server.py" <<'EOF'
import functools, http.server, sys
class Handler(http.server.SimpleHTTPRequestHandler):
    extensions_map = {**http.server.SimpleHTTPRequestHandler.extensions_map,
                      ".plist": "text/xml", ".ipa": "application/octet-stream", ".html": "text/html; charset=utf-8"}
    def list_directory(self, path):
        self.send_error(404)
    def log_message(self, fmt, *args):
        sys.stdout.write((fmt % args) + "\n")
        sys.stdout.flush()
root, port = sys.argv[1], int(sys.argv[2])
http.server.ThreadingHTTPServer(("127.0.0.1", port), functools.partial(Handler, directory=root)).serve_forever()
EOF
python3 -I "$WORK/server.py" "$WORK/www" "$LPORT" > "$WORK/access.log" 2>&1 &
PY=$!
tailscale serve --yes --https="$PORT" "http://127.0.0.1:$LPORT" > "$WORK/serve.log" 2>&1 &
sleep 2
grep -qi "error" "$WORK/serve.log" && { cat "$WORK/serve.log"; exit 1; }

echo
echo "V iPhonu otevři v Safari (jen v Tailscale):"
echo "  $BASE/"
echo "Čekám, až si telefon aplikaci stáhne (nejdéle hodinu)…"
END=$(( $(date +%s) + 3600 ))
until grep -q "GET /$TOKEN/Recorder.ipa HTTP/1.1\" 200" "$WORK/access.log"; do
  [ "$(date +%s)" -gt "$END" ] && { echo "Za hodinu si ji nikdo nestáhl, sdílení vypínám."; exit 1; }
  sleep 2
done
sleep 15   # ať se dokončí přenos
echo "Telefon si aplikaci stáhl, instaluje se. Sdílení vypínám."

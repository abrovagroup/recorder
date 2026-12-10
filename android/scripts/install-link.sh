#!/bin/sh
# Instalace do telefonu s Androidem přes Tailscale: stáhne poslední APK z GitHub Actions a nabídne stránku
# https://<tento Mac>.ts.net:<port>/<náhodná cesta>/ (jen v Tailscale) se dvěma tlačítky:
#   1. Stáhnout aplikaci   → APK (Android se zeptá na povolení instalace z prohlížeče)
#   2. Propojit s Macem    → recorder://setup?c=… s klíčem, otiskem certifikátu a adresami tohoto Macu
# Klíč je jen v odkazu na stránce, ne v APK ani v repozitáři. Sdílení se vypne po stažení APK,
# nebo nejdéle za hodinu; stránka zůstane v prohlížeči otevřená, takže tlačítko Propojit funguje i potom.
#   android/scripts/install-link.sh                      poslední úspěšné sestavení z GitHub Actions
#   android/scripts/install-link.sh cesta/k/Recorder.apk
#   OTA_PORT=8463 android/scripts/install-link.sh       jiný port (výchozí 8462)
set -eu
cd "$(dirname "$0")/../.."
SUPPORT="$HOME/Library/Application Support/Recorder"
PORT=${OTA_PORT:-8462}
LPORT=$((PORT + 330))

[ -f "$SUPPORT/config.json" ] && [ -f "$SUPPORT/cert.pem" ] || { echo "Nejdřív nainstalujte server: mac/install.sh"; exit 1; }
DNS=$(tailscale status --self --json 2>/dev/null | plutil -extract Self.DNSName raw -o - - 2>/dev/null || true)
DNS=${DNS%.}
[ -n "$DNS" ] || { echo "Tailscale na tomto Macu neběží."; exit 1; }
if pgrep -f "tailscale serve .*--https=$PORT " >/dev/null || lsof -nP -iTCP:"$LPORT" -sTCP:LISTEN >/dev/null 2>&1; then
  echo "Port $PORT (nebo $LPORT) je obsazený, zkus OTA_PORT=…"
  exit 1
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/recorder-android.XXXXXX")
TOKEN=$(openssl rand -hex 12)
DIR="$WORK/$TOKEN"
mkdir -p "$DIR"
PY=""
cleanup() {
  [ -n "$PY" ] && kill "$PY" 2>/dev/null || true
  pkill -f "tailscale serve --yes --https=$PORT http://127.0.0.1:$LPORT" 2>/dev/null || true
  rm -rf "$WORK"   # stránka obsahuje klíč k Macu
}
trap cleanup EXIT INT TERM

# 1) APK
APK=${1:-}
if [ -z "$APK" ]; then
  for RUN in $(gh run list --workflow Android --limit 10 --json databaseId,conclusion --jq '.[] | select(.conclusion == "success") | .databaseId'); do
    if gh run download "$RUN" -n recorder-android -D "$WORK/download" >/dev/null 2>&1; then
      APK="$WORK/download/Recorder.apk"
      echo "Sestavení z běhu $RUN"
      break
    fi
  done
  [ -n "$APK" ] && [ -f "$APK" ] || { echo "Na GitHubu zatím není hotové sestavení pro Android."; exit 1; }
fi
cp "$APK" "$DIR/Recorder.apk"

# 2) Spojení: klíč, otisk certifikátu serveru a adresy, na kterých je tento Mac vidět (jako u iPhonu).
TOKEN_MAC=$(plutil -extract token raw -o - "$SUPPORT/config.json")
PORT_MAC=$(plutil -extract port raw -o - "$SUPPORT/config.json")
PIN=$(openssl x509 -in "$SUPPORT/cert.pem" -outform der | shasum -a 256 | cut -d' ' -f1)
NAME=${REC_NAME:-$(scutil --get ComputerName 2>/dev/null || echo Mac)}
HOSTS=""
add_host() {
  [ -n "$1" ] || return 0
  case " $HOSTS " in *" $1 "*) ;; *) HOSTS="$HOSTS $1" ;; esac
}
for IF in $(ifconfig -l); do
  case $IF in en*) add_host "$(ipconfig getifaddr "$IF" 2>/dev/null || true)" ;; esac
done
LOCAL=$(scutil --get LocalHostName 2>/dev/null || true)
[ -n "$LOCAL" ] && add_host "$LOCAL.local"
add_host "$(tailscale ip -4 2>/dev/null | head -1 || true)"
add_host "$DNS"
SETUP=$(python3 -I - "$NAME" "$PORT_MAC" "$TOKEN_MAC" "$PIN" $HOSTS <<'EOF'
import base64, json, sys
name, port, token, pin, *hosts = sys.argv[1:]
data = json.dumps({"name": name, "port": int(port), "token": token, "pin": pin, "hosts": hosts}, ensure_ascii=False)
print("recorder://setup?c=" + base64.urlsafe_b64encode(data.encode()).decode().rstrip("="))
EOF
)
echo "Mac: $NAME, port $PORT_MAC, adresy:$HOSTS"

sips -z 192 192 ios/Resources/Assets.xcassets/AppIcon.appiconset/icon-1024.png --out "$DIR/icon.png" >/dev/null

cat > "$DIR/index.html" <<EOF
<!doctype html>
<html lang="cs"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Recorder</title>
<style>
:root{color-scheme:dark}
body{margin:0;min-height:100vh;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:16px;padding:24px;box-sizing:border-box;background:#111113;color:#f2f2f3;font:17px/1.45 system-ui,-apple-system,Roboto,sans-serif;text-align:center}
img{width:96px;height:96px;border-radius:22px}
h1{margin:0 0 8px;font-size:26px}
p{margin:0;color:rgba(255,255,255,.6);max-width:320px}
a{display:block;width:100%;max-width:320px;padding:16px 0;border-radius:999px;font-weight:600;text-decoration:none;box-sizing:border-box}
a.primary{background:#f2f2f3;color:#111113}
a.secondary{background:#27272b;color:#f2f2f3}
</style></head><body>
<img src="icon.png" alt="">
<h1>Recorder</h1>
<a class="primary" href="Recorder.apk" download="Recorder.apk">1. Stáhnout aplikaci</a>
<p>Otevři stažený soubor a potvrď instalaci. Pak se vrať sem.</p>
<a class="secondary" href="$SETUP">2. Propojit s Macem</a>
</body></html>
EOF

cat > "$WORK/server.py" <<'EOF'
import functools, http.server, sys
class Handler(http.server.SimpleHTTPRequestHandler):
    extensions_map = {**http.server.SimpleHTTPRequestHandler.extensions_map,
                      ".apk": "application/vnd.android.package-archive", ".html": "text/html; charset=utf-8"}
    def list_directory(self, path):
        self.send_error(404)
    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        super().end_headers()
    def log_message(self, fmt, *args):
        sys.stdout.write((fmt % args) + "\n")
        sys.stdout.flush()
root, port = sys.argv[1], int(sys.argv[2])
http.server.ThreadingHTTPServer(("127.0.0.1", port), functools.partial(Handler, directory=root)).serve_forever()
EOF
python3 -I "$WORK/server.py" "$WORK" "$LPORT" > "$WORK/access.log" 2>&1 &
PY=$!
tailscale serve --yes --https="$PORT" "http://127.0.0.1:$LPORT" > "$WORK/serve.log" 2>&1 &
sleep 2
grep -qi "error" "$WORK/serve.log" && { cat "$WORK/serve.log"; exit 1; }

echo
echo "V telefonu s Androidem otevři v prohlížeči (jen v Tailscale):"
echo "  https://$DNS:$PORT/$TOKEN/"
echo "Čekám, až si telefon aplikaci stáhne (nejdéle hodinu)…"
END=$(( $(date +%s) + 3600 ))
until grep -q "GET /$TOKEN/Recorder.apk HTTP/1.1\" 200" "$WORK/access.log"; do
  [ "$(date +%s)" -gt "$END" ] && { echo "Za hodinu si ji nikdo nestáhl, sdílení vypínám."; exit 1; }
  sleep 2
done
sleep 15
echo "Telefon si aplikaci stáhl. Po instalaci klepni na stránce na Propojit s Macem. Sdílení vypínám."

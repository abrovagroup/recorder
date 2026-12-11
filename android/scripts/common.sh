# Společné kroky instalace do Androidu (načítá install-usb.sh a install-link.sh).
SUPPORT="$HOME/Library/Application Support/Recorder"
SDK="${ANDROID_HOME:-$HOME/Library/Android/sdk}"

# Poslední úspěšné APK z GitHub Actions do $1/Recorder.apk.
download_apk() {
  for RUN in $(gh run list --workflow Android --limit 10 --json databaseId,conclusion --jq '.[] | select(.conclusion == "success") | .databaseId'); do
    if gh run download "$RUN" -n recorder-android -D "$1" >/dev/null 2>&1; then
      echo "Sestavení z běhu $RUN" >&2
      return 0
    fi
  done
  echo "Na GitHubu zatím není hotové sestavení pro Android." >&2
  return 1
}

# Přepodepíše APK ($1 → $2) trvalým klíčem z $SUPPORT/android-release.p12. Bez něj by se APK z GitHubu
# podepsalo pokaždé jiným dočasným klíčem a aktualizace by nešla nainstalovat přes starou verzi.
resign_apk() {
  KS="$SUPPORT/android-release.p12"
  if [ ! -f "$KS" ]; then
    echo "Trvalý klíč $KS chybí, APK zůstane podepsané klíčem z GitHubu." >&2
    cp "$1" "$2"
    return 0
  fi
  APKSIGNER=$(ls -d "$SDK"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)
  [ -n "$APKSIGNER" ] || { echo "Chybí apksigner (Android SDK build-tools v $SDK)." >&2; return 1; }
  if [ -z "${JAVA_HOME:-}" ]; then
    JAVA_HOME=$(/usr/libexec/java_home 2>/dev/null || true)
    for J in /opt/homebrew/opt/openjdk@17 /opt/homebrew/opt/openjdk; do
      [ -n "$JAVA_HOME" ] || { [ -x "$J/bin/java" ] && JAVA_HOME=$J; }
    done
    export JAVA_HOME
  fi
  [ -n "$JAVA_HOME" ] || { echo "Chybí Java (brew install openjdk@17)." >&2; return 1; }
  PATH="$JAVA_HOME/bin:$PATH" "$APKSIGNER" sign --ks "$KS" --ks-type PKCS12 --ks-key-alias recorder \
    --ks-pass "file:$SUPPORT/android-release.pass" \
    --out "$2" "$1" >&2
  PATH="$JAVA_HOME/bin:$PATH" "$APKSIGNER" verify "$2" >&2
}

# Odkaz recorder://setup?c=… s klíčem, otiskem certifikátu a adresami, na kterých je tento Mac vidět.
setup_link() {
  [ -f "$SUPPORT/config.json" ] && [ -f "$SUPPORT/cert.pem" ] || { echo "Nejdřív nainstalujte server: mac/install.sh" >&2; return 1; }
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
  TSDNS=$(tailscale status --self --json 2>/dev/null | plutil -extract Self.DNSName raw -o - - 2>/dev/null || true)
  add_host "${TSDNS%.}"
  echo "Mac: $NAME, port $PORT_MAC, adresy:$HOSTS" >&2
  # Klíč přes proměnnou prostředí, ne v příkazové řádce (tu vidí v `ps` i jiní uživatelé Macu).
  REC_SETUP_TOKEN=$TOKEN_MAC python3 -I - "$NAME" "$PORT_MAC" "$PIN" $HOSTS <<'PY'
import base64, json, os, sys
name, port, pin, *hosts = sys.argv[1:]
token = os.environ["REC_SETUP_TOKEN"]
data = json.dumps({"name": name, "port": int(port), "token": token, "pin": pin, "hosts": hosts}, ensure_ascii=False)
print("recorder://setup?c=" + base64.urlsafe_b64encode(data.encode()).decode().rstrip("="))
PY
}

#!/bin/sh
# Vloží do aplikace klíč a adresy tohoto Macu, podepíše ji vývojářským certifikátem z klíčenky
# a nahraje ji kabelem do všech připojených iPhonů. Nepotřebuje Xcode.
#   ios/scripts/sign-install.sh                          poslední úspěšné sestavení z GitHub Actions
#   ios/scripts/sign-install.sh cesta/k/Recorder-unsigned.zip
#   ios/scripts/sign-install.sh --sign-only [zip]        jen podepsat do .dev/Recorder.ipa (telefon bez kabelu)
# Potřebuje: nainstalovaný server (mac/install.sh), profil „iOS Team Provisioning Profile: *“ s telefony,
# k němu certifikát v klíčence, ideviceinstaller (brew install ideviceinstaller) a gh.
set -eu
cd "$(dirname "$0")/../.."
SUPPORT="$HOME/Library/Application Support/Recorder"
PROFILES="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
PB=/usr/libexec/PlistBuddy
WORK=$(mktemp -d "${TMPDIR:-/tmp}/recorder-ios.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

SIGN_ONLY=0
if [ "${1:-}" = "--sign-only" ]; then SIGN_ONLY=1; shift; fi

# 0) Sestavení z GitHubu, pokud nebylo zadané.
ZIP=${1:-}
if [ -z "$ZIP" ]; then
  # Nejnovější běh, ve kterém aspoň jedno sestavení (arm64 nebo Intel) doběhlo.
  for RUN in $(gh run list --workflow iPhone --limit 10 --json databaseId,status --jq '.[] | select(.status == "completed") | .databaseId'); do
    rm -rf .dev/ios-build
    mkdir -p .dev/ios-build
    if gh run download "$RUN" -p "recorder-ios-unsigned*" -D .dev/ios-build >/dev/null 2>&1; then
      ZIP=$(find .dev/ios-build -name Recorder-unsigned.zip | head -1)
      [ -n "$ZIP" ] && { echo "Sestavení z běhu $RUN"; break; }
    fi
  done
  [ -n "$ZIP" ] || { echo "Na GitHubu zatím není hotové sestavení."; exit 1; }
fi

# 1) Nastavení spojení: klíč, otisk certifikátu serveru a adresy, na kterých je tento Mac vidět.
[ -f "$SUPPORT/config.json" ] && [ -f "$SUPPORT/cert.pem" ] || { echo "Nejdřív nainstalujte server: mac/install.sh"; exit 1; }
TOKEN=$(plutil -extract token raw -o - "$SUPPORT/config.json")
PORT=$(plutil -extract port raw -o - "$SUPPORT/config.json")
PIN=$(openssl x509 -in "$SUPPORT/cert.pem" -outform der | shasum -a 256 | cut -d' ' -f1)
NAME=${REC_NAME:-$(scutil --get ComputerName 2>/dev/null || true)}
NAME=${NAME:-Mac}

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
if command -v tailscale >/dev/null 2>&1; then
  add_host "$(tailscale ip -4 2>/dev/null | head -1 || true)"
  tailscale status --self --json > "$WORK/ts.json" 2>/dev/null || true
  TSNAME=$(plutil -extract Self.DNSName raw -o - "$WORK/ts.json" 2>/dev/null || true)
  add_host "${TSNAME%.}"
fi
[ -n "$HOSTS" ] || { echo "Nenašel jsem žádnou adresu tohoto Macu."; exit 1; }

CFG="$WORK/RecorderConfig.plist"
{
  echo '<?xml version="1.0" encoding="UTF-8"?>'
  echo '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
  echo '<plist version="1.0"><dict>'
  echo "  <key>name</key><string>$(printf '%s' "$NAME" | sed 's/&/\&amp;/g; s/</\&lt;/g')</string>"
  echo "  <key>port</key><integer>$PORT</integer>"
  echo "  <key>token</key><string>$TOKEN</string>"
  echo "  <key>pin</key><string>$PIN</string>"
  echo '  <key>hosts</key><array>'
  for H in $HOSTS; do echo "    <string>$H</string>"; done
  echo '  </array>'
  echo '</dict></plist>'
} > "$CFG"
plutil -lint -s "$CFG"
echo "Mac: $NAME, port $PORT, adresy:$HOSTS"

# 2) Profil: vývojářský, pro libovolnou aplikaci týmu.
PROFILE=""
for f in "$PROFILES"/*.mobileprovision; do
  security cms -D -i "$f" > "$WORK/p.plist" 2>/dev/null || continue
  if [ "$($PB -c "Print :Name" "$WORK/p.plist" 2>/dev/null || true)" = "iOS Team Provisioning Profile: *" ]; then
    PROFILE=$f
    cp "$WORK/p.plist" "$WORK/profile.plist"
  fi
done
[ -n "$PROFILE" ] || { echo "Nenašel jsem vývojářský profil pro libovolnou aplikaci."; exit 1; }
TEAM=$($PB -c "Print :TeamIdentifier:0" "$WORK/profile.plist")
echo "Profil platí do: $($PB -c "Print :ExpirationDate" "$WORK/profile.plist")"

# 3) Připojené telefony, které jsou v profilu.
DEVICES=""
for UDID in $(idevice_id -l); do
  if grep -qi "$UDID" "$WORK/profile.plist"; then
    DEVICES="$DEVICES $UDID"
  else
    echo "iPhone $UDID v profilu není (je potřeba ho zaregistrovat), přeskakuji."
  fi
done
if [ -z "$DEVICES" ] && [ "$SIGN_ONLY" = 0 ]; then
  echo "Žádný iPhone z profilu není připojený (nebo není odemčený a spárovaný)."
  echo "Telefon bez kabelu: ios/scripts/sign-install.sh --sign-only (jen podepíše do .dev/Recorder.ipa)"
  exit 1
fi

# 4) Certifikát z profilu, který je v klíčence a platí nejdéle.
IDENT=""
BEST=0
i=0
while $PB -c "Print :DeveloperCertificates:$i" "$WORK/profile.plist" > "$WORK/c.der" 2>/dev/null; do
  HASH=$(openssl x509 -inform der -in "$WORK/c.der" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')
  END=$(openssl x509 -inform der -in "$WORK/c.der" -noout -enddate | sed 's/notAfter=//')
  ENDS=$(LC_ALL=C date -j -f "%b %e %T %Y %Z" "$END" +%s 2>/dev/null || echo 0)   # anglické měsíce i v češtině
  if [ "$ENDS" -gt "$(date +%s)" ] && [ "$ENDS" -gt "$BEST" ] && security find-identity -v -p codesigning | grep -q "$HASH"; then
    IDENT=$HASH
    BEST=$ENDS
    CERT_END=$END
  fi
  i=$((i + 1))
done
[ -n "$IDENT" ] || { echo "V klíčence není platný certifikát, který by k profilu patřil."; exit 1; }
echo "Certifikát platí do: $CERT_END"

# 5) Vložit nastavení a podepsat: nejdřív vnořené knihovny, pak aplikace s oprávněními.
ditto -x -k "$ZIP" "$WORK/in"
APP=$(find "$WORK/in" -maxdepth 2 -name "*.app" | head -1)
[ -d "$APP" ] || { echo "V balíčku není aplikace."; exit 1; }
BUNDLE=$($PB -c "Print :CFBundleIdentifier" "$APP/Info.plist")
cp "$CFG" "$APP/RecorderConfig.plist"
cp "$PROFILE" "$APP/embedded.mobileprovision"
cat > "$WORK/ent.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>application-identifier</key><string>$TEAM.$BUNDLE</string>
  <key>com.apple.developer.team-identifier</key><string>$TEAM</string>
  <key>get-task-allow</key><true/>
  <key>keychain-access-groups</key><array><string>$TEAM.$BUNDLE</string></array>
</dict></plist>
EOF
find "$APP" -depth \( -name "*.framework" -o -name "*.dylib" -o -name "*.appex" -o -name "*.bundle" \) -print | while read -r item; do
  codesign --force --sign "$IDENT" --timestamp=none "$item"
done
codesign --force --sign "$IDENT" --timestamp=none --entitlements "$WORK/ent.plist" --generate-entitlement-der "$APP"
codesign --verify --deep --strict "$APP"
echo "Podepsáno: $BUNDLE"

# 6) Balíček a instalace do každého telefonu.
mkdir -p "$WORK/Payload" .dev
mv "$APP" "$WORK/Payload/Recorder.app"
(cd "$WORK" && zip -qry Recorder.ipa Payload)
cp "$WORK/Recorder.ipa" .dev/Recorder.ipa
chmod 600 .dev/Recorder.ipa   # obsahuje klíč k Macu
if [ "$SIGN_ONLY" = 1 ]; then
  echo "Podepsaná aplikace: .dev/Recorder.ipa"
  exit 0
fi
for UDID in $DEVICES; do
  echo "Nahrávám do telefonu ${UDID}…"
  ideviceinstaller -u "$UDID" install .dev/Recorder.ipa
done
echo "Hotovo. Recorder je v telefonu."

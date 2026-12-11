#!/bin/sh
# Instalace do Androidu kabelem: stáhne poslední APK z GitHub Actions, přepodepíše ho trvalým klíčem,
# nainstaluje přes adb (aktualizace zachová nahrávky) a rovnou aplikaci propojí s tímto Macem.
# V telefonu musí být zapnuté Ladění přes USB (u Xiaomi i „Instalace přes USB“).
#   android/scripts/install-usb.sh                       poslední úspěšné sestavení
#   android/scripts/install-usb.sh cesta/k/Recorder.apk
set -eu
cd "$(dirname "$0")/../.."
. android/scripts/common.sh
ADB=$(command -v adb || echo "$SDK/platform-tools/adb")
[ -x "$ADB" ] || { echo "Chybí adb (Android SDK platform-tools)."; exit 1; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/recorder-usb.XXXXXX")
trap 'rm -rf "$WORK"' EXIT INT TERM
if [ -n "${1:-}" ]; then
  cp "$1" "$WORK/unsigned.apk"
else
  download_apk "$WORK/download"
  mv "$WORK/download/Recorder.apk" "$WORK/unsigned.apk"
fi
resign_apk "$WORK/unsigned.apk" "$WORK/Recorder.apk"

if [ -z "$("$ADB" devices | awk 'NR > 1 && $2 == "device"')" ]; then
  echo "Čekám na telefon (Ladění přes USB, v telefonu potvrdit „Povolit ladění“)…"
  "$ADB" wait-for-usb-device
fi
SERIAL=$("$ADB" devices | awk 'NR > 1 && $2 == "device" { print $1; exit }')
echo "Telefon: $("$ADB" -s "$SERIAL" shell getprop ro.product.model | tr -d '\r') (Android $("$ADB" -s "$SERIAL" shell getprop ro.build.version.release | tr -d '\r'))"

if ! "$ADB" -s "$SERIAL" install -r "$WORK/Recorder.apk" > "$WORK/install.log" 2>&1; then
  cat "$WORK/install.log"
  if grep -q INSTALL_FAILED_UPDATE_INCOMPATIBLE "$WORK/install.log"; then
    echo "V telefonu je Recorder podepsaný jiným klíčem. Odinstaluj ho (nahrávky v telefonu zmizí, ty na Macu zůstanou) a spusť znovu."
  elif grep -q INSTALL_FAILED_USER_RESTRICTED "$WORK/install.log"; then
    echo "Telefon instalaci zamítl: u Xiaomi zapni v Možnostech pro vývojáře „Instalace přes USB“ (nebo potvrď dotaz v telefonu)."
  fi
  exit 1
fi
echo "Nainstalováno."

LINK=$(setup_link)
"$ADB" -s "$SERIAL" shell "am start -a android.intent.action.VIEW -d '$LINK' com.abrovagroup.recorder" >/dev/null
echo "Recorder je otevřený a propojený s Macem."

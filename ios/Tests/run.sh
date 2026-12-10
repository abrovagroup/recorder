#!/bin/sh
# Zkouška bez iPhonu: spustí server se zkušebním certifikátem na portu 7798 a proti němu
# síťovou část aplikace (spojení, nahrávání, synchronizace) a skládání úseků nahrávky.
# Nakonec zkontroluje, že se celá aplikace přeloží (jako Mac Catalyst, tedy i s kódem jen pro iPhone).
set -eu
cd "$(dirname "$0")/../.."
WORK=$(mktemp -d "${TMPDIR:-/tmp}/recorder-test.XXXXXX")
SERVER=""
trap '[ -n "$SERVER" ] && kill $SERVER 2>/dev/null; rm -rf "$WORK"' EXIT
PORT=7798

openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout "$WORK/key.pem" \
  -out "$WORK/cert.pem" -days 30 -subj "/CN=Recorder test" 2>/dev/null
PASS=$(openssl rand -hex 16)
TOKEN=$(openssl rand -hex 32)
openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -out "$WORK/identity.p12" -passout "pass:$PASS"
printf '{"port":%s,"token":"%s","p12Password":"%s"}\n' "$PORT" "$TOKEN" "$PASS" > "$WORK/config.json"
PIN=$(openssl x509 -in "$WORK/cert.pem" -outform der | shasum -a 256 | cut -d' ' -f1)
mkdir -p "$WORK/out" "$WORK/client"

ARCH=$(uname -m)
swiftc -O -swift-version 5 -target "$ARCH-apple-macos15.0" mac/main.swift -o "$WORK/server"
swiftc -swift-version 5 -target "$ARCH-apple-macos15.0" \
  ios/Sources/AppConfig.swift ios/Sources/Library.swift ios/Sources/MacClient.swift \
  ios/Sources/AudioMerge.swift ios/Sources/Sync.swift ios/Tests/main.swift -o "$WORK/test"

RECORDER_HOME="$WORK" RECORDER_FOLDER="$WORK/out" "$WORK/server" > "$WORK/server.log" 2>&1 &
SERVER=$!
sleep 0.5
status=0
REC_PORT=$PORT REC_TOKEN="$TOKEN" REC_PIN="$PIN" REC_FOLDER="$WORK/out" REC_WORK="$WORK/client" "$WORK/test" || status=$?
echo "--- záznam serveru"
cat "$WORK/server.log"

echo "--- překlad celé aplikace"
SDK=$(xcrun --show-sdk-path)
if swiftc -typecheck -swift-version 5 -target "$ARCH-apple-ios18.0-macabi" -sdk "$SDK" \
    -Fsystem "$SDK/System/iOSSupport/System/Library/Frameworks" -I "$SDK/System/iOSSupport/usr/lib/swift" \
    ios/Sources/*.swift; then
  echo "ok    aplikace se přeloží"
else
  status=1
fi
exit $status

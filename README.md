# Recorder

Záznamník nápadů a myšlenek pro iPhone a Android. Velké kulaté tlačítko spustí nahrávání, další klepnutí ho pozastaví a další zase rozjede. **Uložit** nahrávku dokončí: hned je v telefonu (funguje i bez signálu) a jakmile je Mac k zastižení, nahraje se i na něj do složky **Dokumenty → Recorder**.

## Co aplikace umí

- **Nahrávání s pauzami**, i se zamčeným telefonem. Hovor nebo jiná aplikace, která si vezme mikrofon, nahrávku pozastaví (iPhone).
- **Donahrání**: k uložené nahrávce jde kdykoli přidat další kus (v detailu nahrávky nebo v nabídce po podržení). Na Macu se nahradí obsah téhož souboru, žádná kopie.
- **Přejmenování**: v detailu nahrávky, tažením doleva nebo v nabídce. Název se promítne i do jména souboru na Macu (`2026-12-10 21.30 Schůzka s Petrem.m4a`).
- **Poznámky**: v detailu nahrávky je pod tlačítky volné místo na text jako v Poznámkách. Ukládá se průběžně, první řádek je vidět v seznamu. Na Macu jsou poznámky v souboru se stejným jménem jako nahrávka, jen s příponou `.txt`.
- **Značky**: hvězdička, peníze, žárovka, počítač, robot a pět barevných kroužků (červená, žlutá, zelená, modrá, fialová). Jedna nahrávka jich může mít víc. Přidávají se tlačítkem **Označit** v detailu nebo v nabídce po podržení, hvězdička i tažením doprava. Seznam jde podle značky vyfiltrovat (nabídka vpravo nahoře). Na Macu jsou značky štítky Finderu, barevné kroužky jako vestavěné barevné štítky.
- **Hledání** v názvech, poznámkách a datech.
- **Přehrávání**: rychlost 1×, 1,25×, 1,5×, 2× (pamatuje si ji), skok o 15 s, posuvník.
- **Sdílení** nahrávky (AirDrop, Zprávy, Mail…), mazání (nahrávku, která ještě není na Macu, smaže až po potvrzení).
- **iPhone: zkratka „Nahrát nápad“** pro Akční tlačítko, Zkratky a Siri („Nahraj nápad v Recorderu“). Otevře aplikaci a rovnou nahrává.
- **Android: notifikace** s Pozastavit / Pokračovat / Uložit, dokud je nahrávka rozpracovaná.
- **iPhone a Android jsou synchronizované** (přes Mac): co se nahraje, donahraje, přejmenuje, popíše nebo označí v jednom telefonu, objeví se i ve druhém. Smazání v jednom telefonu smaže nahrávku i ve druhém, na Macu se přesune do složky **Smazané**.

Odesílání na Mac je tiché: nahrávka, která už je na Macu, nemá žádnou značku. Malá šipka nahoru znamená, že čeká, kroužek, že se právě posílá. Nad tlačítkem se objeví jeden řádek jen tehdy, když něco čeká nebo Mac něco odmítl. Klepnutím se to zkusí hned.

## Jak to funguje

- **`ios/`**: aplikace pro iPhone (SwiftUI, bez knihoven třetích stran).
- **`android/`**: aplikace pro Android (Kotlin, Jetpack Compose, WorkManager).
- **`mac/`**: Recorder Server, malý program ve Swiftu. Na portu 7723 přijímá nahrávky přes HTTPS a ukládá je jako `2026-12-10 21.30 Název.m4a` (bez názvu jen datum, dvě ve stejné minutě `… (2).m4a`) s datem nahrávky. Běží jako `/Applications/Recorder Server.app`, spouští se po přihlášení (LaunchAgent `com.abrovagroup.recorder.server`) a po pádu se sám znovu spustí.

Nahrávání:

- Každý úsek mezi pauzami je samostatný soubor, pauza ho uzavře. Po **Uložit** se úseky složí do jedné nahrávky (AAC, mono, asi 0,7 MB za minutu). Při donahrání se složí původní nahrávka s novými úseky vedle a teprve pak ji nahradí, takže když se cokoli pokazí, původní zůstane.
- Když systém aplikaci zavře (nebo spadne), rozpracovaná nahrávka se po dalším otevření vrátí jako pozastavená. Přijde se nanejvýš o úsek, který se zrovna nahrával.

Odesílání na Mac:

- Aplikace zkusí všechny adresy Macu najednou (místní síť, `*.local`, Tailscale) a použije první, která odpoví. Doma a v kanceláři jde přímo po Wi-Fi, odjinud přes Tailscale (v telefonu musí být zapnutý).
- Nová nebo donahraná verze se pošle celá, u změny názvu, poznámek nebo značek jen ty. Telefon si pamatuje kontrolní součet verze, kterou má Mac, a název, poznámky a značky, které Mac má.
- Poznámky a značky jdou z telefonu na Mac, opačně ne: úprava `.txt` nebo štítků na Macu se při další změně v telefonu přepíše.
- Posílá se po uložení, po přejmenování, při otevření aplikace a při změně sítě. Když Mac neodpovídá, znovu po 5 s, 10 s, 20 s… nejvýš po 5 minutách. iPhone si na pozadí občas řekne systému o probuzení, Android posílá přes WorkManager, kdykoli je síť, i když aplikace neběží.
- Mac ověří kontrolní součet (SHA-256), poškozenou nahrávku odmítne a telefon ji pošle znovu. Opakované poslání stejné verze nevytvoří kopii.
- Smazání v telefonu: když ji Mac má, přesune ji i s poznámkami do `Recorder/Smazané` a druhý telefon ji smaže taky. Kdyby ji druhý telefon mezitím změnil (donahrál, upravil), zůstane a vrátí se.

Synchronizace mezi telefony:

- Mac je společné úložiště obou telefonů. Každá změna na něm dostane pořadové číslo a telefon si stahuje jen změny od posledního čísla, které zná: nové nahrávky, donahrané verze, název, poznámky, značky a smazání. Zvuk se stahuje s kontrolou SHA-256.
- Úpravy z obou telefonů se slučují po polích: co se v tomhle telefonu od poslední synchronizace změnilo, zůstane a pošle se na Mac, zbytek se převezme. Když se v obou telefonech změní totéž pole (třeba poznámky u téže nahrávky), vyhraje telefon, který je pošle později.
- Kontroluje se při otevření aplikace, každou minutu, dokud je aplikace v popředí, po každé změně a na pozadí (Android přes WorkManager zhruba po čtvrthodině, iPhone, když ho systém probudí).

## Zabezpečení

- Klíč (256 bitů) a certifikát vznikají při prvním `mac/install.sh` v `~/Library/Application Support/Recorder` (jen pro vlastníka). V repozitáři ani v sestaveních z GitHubu nejsou: do iPhonu se vkládají při podpisu na tomto Macu, do Androidu odkazem `recorder://setup?c=…` ze stránky, kterou nabízí jen tento Mac v Tailscale.
- Aplikace přijme jen server s přesně tímto certifikátem (otisk SHA-256), server přijme jen požadavky s klíčem. Klíč je jiný než u MM CLI a k shellu Macu nepustí, umí jen ukládat a přejmenovávat nahrávky.
- `.dev/Recorder.ipa` obsahuje klíč, nikam ho neposílat.
- Android přijme odkaz `recorder://setup` (může ho otevřít kterákoli aplikace nebo web) až po potvrzení v aplikaci; přepojení na jiný Mac ukáže varování. Spojení s Macem ani nahrávky nejdou do zálohy Google ani na nový telefon.
- Instalační stránky (`install-ota.sh`, `install-link.sh`) běží jen v Tailscale, nabízejí jen složku s náhodnou cestou a po stažení se vypnou.
- Server přijme nejvýš 8 spojení z jedné adresy (64 celkem), na hlavičku čeká 10 s, špatný klíč zapíše nejvýš jednou za minutu.
- Oba telefony mají stejný klíč. Při ztrátě telefonu: smazat `~/Library/Application Support/Recorder/config.json` (a `cert.pem`, `identity.p12`), spustit `mac/install.sh` (vytvoří nový klíč a certifikát) a znovu nainstalovat aplikaci do zbývajícího telefonu.

## Instalace na Mac

```sh
mac/install.sh            # klíče (jen poprvé), sestavení, /Applications/Recorder Server.app, spuštění
mac/install.sh --remove   # vypnout a odebrat (klíče i nahrávky zůstanou)
```

Server se podepisuje certifikátem Developer ID z klíčenky. Když klíčenka čeká na potvrzení a u Macu nikdo není, `install.sh` to po minutě vzdá a podepíše server dočasně (funguje stejně). U Macu pak stačí spustit `mac/install.sh` znovu.

Jiná složka pro nahrávky: `folder` v `~/Library/Application Support/Recorder/config.json`, pak `mac/install.sh`. Záznam: `~/Library/Logs/Recorder/server.log`. Mac nesmí usínat, jinak se k němu telefon nedostane.

## Aplikace do iPhonu (bez Xcode)

Sestavuje se bez podpisu v GitHub Actions ve veřejném repozitáři `abrovagroup/recorder` (veřejné mají Macy na GitHubu zdarma, žádná tajemství v něm nejsou; workflow `iPhone`, spouští se při změně v `ios/`). Podepisuje se tady:

```sh
git push                          # změny v ios/ → sestavení na GitHubu (~2–8 min)
gh run watch                      # počkat na sestavení
ios/scripts/sign-install.sh       # kabelem: stáhne poslední sestavení, vloží klíč a adresy Macu, podepíše, nahraje
ios/scripts/install-ota.sh        # bez kabelu: podepíše a vypíše odkaz https://…ts.net:8460/…/ (jen v Tailscale)
```

Odkaz z `install-ota.sh` se otevře v Safari v iPhonu → **Nainstalovat** → **Instalovat**. Jakmile si telefon aplikaci stáhne, sdílení se samo vypne a dočasná kopie aplikace (s klíčem) se smaže. Přímé nahrání po síti jako kabelem přes Tailscale nejde, telefon takové spojení ukončí.

**Certifikát platí do 30. 12. 2026, profil do 10. 1. 2027** (stejné jako u MM CLI a Mailu). Potom aplikace v telefonu přestane jít spustit a je potřeba nový certifikát a znovu podepsat. Nahrávky v telefonu nové nahrání aplikace nesmaže.

## Aplikace pro Android

Sestavuje se v GitHub Actions (workflow `Android`, ubuntu, při změně v `android/`), výsledek je artefakt `recorder-android` s `Recorder.apk`. Oba instalační skripty ho stáhnou a přepodepíšou trvalým klíčem z tohoto Macu (Android SDK v `~/Library/Android/sdk` a Java z Homebrew), takže každá další verze jde nainstalovat přes předchozí a nahrávky v telefonu zůstanou.

```sh
android/scripts/install-usb.sh    # kabelem: nainstaluje přes adb a rovnou propojí s Macem
android/scripts/install-link.sh   # bez kabelu: vypíše odkaz https://…ts.net:8462/…/ (jen v Tailscale)
```

**Kabelem**: v telefonu zapnout Možnosti pro vývojáře (7× klepnout na verzi systému v O telefonu), v nich **Ladění USB** a u Xiaomi i **Instalace přes USB** (chce Mi účet). Při prvním připojení potvrdit „Povolit ladění USB?“ a při instalaci dotaz Xiaomi, jinak instalace skončí `INSTALL_FAILED_USER_RESTRICTED`. Když dotaz uteče, jde APK poslat do telefonu (`adb push … /sdcard/Download/`) a nainstalovat ze Správce souborů.

**Odkazem**: na stránce v telefonu **1. Stáhnout aplikaci** (Android se zeptá na povolení instalace z prohlížeče), po instalaci **2. Propojit s Macem**. Bez propojení aplikace nahrává normálně, jen nic neposílá. Propojení jde kdykoli zopakovat (nový klíč, nové adresy Macu).

Mimo síť, ve které je Mac, posílá telefon nahrávky jen přes Tailscale; bez něj počkají v telefonu.

Trvalý podpisový klíč je v `~/Library/Application Support/Recorder/android-release.p12` (heslo vedle v `android-release.pass`). **Zálohuj ho**: bez něj nová verze nepůjde nainstalovat přes starou a aplikaci by bylo potřeba odinstalovat i s nahrávkami. GitHub sám podepisuje dočasným ladicím klíčem (dokud klíč není v secrets `ANDROID_KEYSTORE_B64` a `ANDROID_KEYSTORE_PASSWORD`), proto se instaluje jen přes skripty výše.

## Zkouška bez telefonu

```sh
ios/Tests/run.sh
```

Spustí server se zkušebním certifikátem na portu 7798 a proti němu síťovou část aplikace pro iPhone: skládání úseků (i s poškozeným úsekem po pádu), závod adres, nahrání a jméno souboru, název v jménu souboru (s diakritikou, bez `/` a `:`), přejmenování a smazání názvu, nahrazení donahrané nahrávky, poznámky v `.txt` a značky jako štítky Finderu (i po přejmenování a donahrání), opakované nahrání, dvě nahrávky v jedné minutě, poškozený přenos, 20 MB, špatný klíč, cizí certifikát, vypnutý Mac, synchronizaci knihovny včetně přejmenování, poznámek, značek a donahrání, dva telefony proti jednomu Macu (stažení nahrávek z druhého telefonu, souběžné úpravy, donahrání, smazání), načtení nahrávek z dřívějších verzí aplikace. Nakonec přeloží celou aplikaci jako Mac Catalyst, takže chyby v kódu pro iPhone se ukážou ještě před GitHubem.

## Protokol

HTTPS, každý požadavek s hlavičkou `Authorization: Bearer <klíč>`.

| požadavek | odpověď |
| --- | --- |
| `GET /v1/ping` | `{"ok":true,"name":"…","count":n}` |
| `PUT /v1/recordings/<uuid>`, tělo m4a, hlavičky `X-Recorder-SHA256`, `X-Recorder-Created` (ISO 8601), `X-Recorder-Duration`, volitelně `X-Recorder-Title` (UTF-8, procentově kódovaný) | `201` nová, `200 "replaced":true` donahraná (Mac nahradí obsah), `200 "duplicate":true` tuhle verzi už má; vždy `"file":"…"` |
| `GET /v1/recordings?since=<n>` (bez `since` všechny) | `{"ok":true,"rev":m,"recordings":[{"id","created","duration","size","sha256","title","notes","marks","deleted","available","file","rev"}]}`, změny s pořadovým číslem větším než `n` |
| `GET /v1/recordings/<uuid>` | zvuk (`audio/mp4`, hlavička `X-Recorder-SHA256`), `404` smazaná nebo chybí |
| `DELETE /v1/recordings/<uuid>` | `200` přesunuto do Smazané, `404` Mac ji nezná |
| `PATCH` (nebo `POST`) `/v1/recordings/<uuid>`, tělo `{"title":"…","notes":"…","marks":["star","red"]}` (bez `notes` nebo `marks` = beze změny), nejvýš 1 MB | `200 {"ok":true,"file":"…"}` uloženo (soubor přejmenovaný podle názvu, poznámky v `.txt`, značky jako štítky Finderu), `404` Mac ji nezná (telefon ji pak pošle celou) |

Značky: `star`, `dollar`, `idea`, `computer`, `robot`, `red`, `yellow`, `green`, `blue`, `purple`.

Chyby: `401` špatný klíč, `422` nesouhlasí kontrolní součet, `413` příliš velké, `507` nejde zapsat; tělo `{"ok":false,"error":"…"}`.

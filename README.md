# Recorder

Záznamník nápadů a myšlenek pro iPhone. Velké kulaté tlačítko spustí nahrávání, další klepnutí ho pozastaví a další zase rozjede. **Uložit** nahrávku dokončí: hned je v telefonu (funguje i bez signálu) a jakmile je Mac k zastižení, nahraje se i na něj do složky **Dokumenty → Recorder**.

## Jak to funguje

- **`ios/`**: aplikace Recorder (SwiftUI, bez knihoven třetích stran).
- **`mac/`**: Recorder Server, malý program ve Swiftu. Na portu 7723 přijímá nahrávky přes HTTPS a ukládá je jako `2026-12-10 21.30.m4a` (dvě ve stejné minutě: `… (2).m4a`) s datem nahrávky. Běží jako `/Applications/Recorder Server.app`, spouští se po přihlášení (LaunchAgent `com.abrovagroup.recorder.server`) a po pádu se sám znovu spustí.

Nahrávání:

- Každý úsek mezi pauzami je samostatný soubor, pauza ho uzavře. Po **Uložit** se úseky složí do jedné nahrávky (AAC, mono, asi 0,7 MB za minutu).
- Nahrává se i se zamčeným telefonem. Hovor nebo jiná aplikace, která si vezme mikrofon, nahrávku pozastaví; pokračuje se klepnutím.
- Když systém aplikaci zavře (nebo spadne), rozpracovaná nahrávka se po dalším otevření vrátí jako pozastavená. Přijde se nanejvýš o úsek, který se zrovna nahrával.

Odesílání na Mac:

- Aplikace zkusí všechny adresy Macu najednou (místní síť, `*.local`, Tailscale) a použije první, která odpoví. Doma a v kanceláři jde přímo po Wi-Fi, odjinud přes Tailscale (v telefonu musí být zapnutý).
- Posílá se po uložení nahrávky, při otevření aplikace, při změně sítě a když Mac neodpovídá, tak znovu po 5 s, 10 s, 20 s… nejvýš po 5 minutách. Na pozadí si aplikace občas řekne systému o probuzení, aby čekající nahrávky poslala, i když ji nikdo neotevře.
- Mac ověří kontrolní součet (SHA-256), poškozenou nahrávku odmítne a telefon ji pošle znovu. Opakované poslání stejné nahrávky nevytvoří kopii.
- Stav je vpravo nahoře (zelená: všechno je na Macu, oranžová: něco čeká) a u každé nahrávky (✓ na Macu, ↑ čeká, kroužek: právě se posílá). Klepnutím na stav se ukážou podrobnosti a jde to zkusit hned.
- Smazání v telefonu na Macu nic nemaže. Nahrávku, která ještě není na Macu, aplikace smaže až po potvrzení.

## Zabezpečení

- Klíč (256 bitů) a certifikát vznikají při prvním `mac/install.sh` v `~/Library/Application Support/Recorder` (jen pro vlastníka). Do aplikace se vkládají až při podpisu na tomto Macu, takže v repozitáři ani v sestavení z GitHubu nejsou.
- Aplikace přijme jen server s přesně tímto certifikátem (otisk SHA-256), server přijme jen požadavky s klíčem. Klíč je jiný než u MM CLI a k shellu Macu nepustí, umí jen ukládat nahrávky.
- `.dev/Recorder.ipa` obsahuje klíč, nikam ho neposílat.

## Instalace na Mac

```sh
mac/install.sh            # klíče (jen poprvé), sestavení, /Applications/Recorder Server.app, spuštění
mac/install.sh --remove   # vypnout a odebrat (klíče i nahrávky zůstanou)
```

Jiná složka pro nahrávky: `folder` v `~/Library/Application Support/Recorder/config.json`, pak `mac/install.sh`. Záznam: `~/Library/Logs/Recorder/server.log`. Mac nesmí usínat, jinak se k němu telefon nedostane.

## Aplikace do iPhonu (bez Xcode)

Sestavuje se bez podpisu v GitHub Actions ve veřejném repozitáři `abrovagroup/recorder` (veřejné mají Macy na GitHubu zdarma; žádná tajemství v něm nejsou) (workflow `iPhone`, spouští se při změně v `ios/`). Podepisuje se a kabelem nahrává tady, do všech připojených telefonů, které jsou v profilu:

```sh
git push                          # změny v ios/ → sestavení na GitHubu (~5 min)
gh run watch                      # počkat na sestavení
ios/scripts/sign-install.sh       # stáhne poslední úspěšné, vloží klíč a adresy Macu, podepíše, nahraje
```

Telefon bez kabelu (třeba mimo kancelář, přes Tailscale):

```sh
ios/scripts/install-ota.sh        # podepíše a vypíše odkaz https://…ts.net:8460/…/, platí jen v Tailscale
```

Odkaz se otevře v Safari v iPhonu → **Nainstalovat** → **Instalovat**. Jakmile si telefon aplikaci stáhne, sdílení se samo vypne a dočasná kopie aplikace (s klíčem) se smaže. Přímé nahrání po síti jako kabelem přes Tailscale nejde, telefon takové spojení ukončí.

**Certifikát platí do 30. 12. 2026, profil do 10. 1. 2027** (stejné jako u MM CLI a Mailu). Potom aplikace v telefonu přestane jít spustit a je potřeba nový certifikát a znovu `sign-install.sh`. Nahrávky v telefonu nové nahrání aplikace nesmaže.

Když se změní adresa Macu v místní síti, stačí aplikaci znovu podepsat a nahrát (adresy se zjišťují při podpisu). Přes Tailscale se mezitím připojí dál.

## Zkouška bez telefonu

```sh
ios/Tests/run.sh
```

Spustí server se zkušebním certifikátem na portu 7798 a proti němu síťovou část aplikace: skládání úseků (i s poškozeným úsekem po pádu), závod adres, nahrání a jméno souboru, datum souboru, opakované nahrání, dvě nahrávky v jedné minutě, poškozený přenos, 20 MB, špatný klíč, cizí certifikát, vypnutý Mac, synchronizaci knihovny a její stav po restartu. Nakonec přeloží celou aplikaci jako Mac Catalyst, takže chyby v kódu pro iPhone se ukážou ještě před GitHubem.

## Protokol

HTTPS, každý požadavek s hlavičkou `Authorization: Bearer <klíč>`.

| požadavek | odpověď |
| --- | --- |
| `GET /v1/ping` | `{"ok":true,"name":"…","count":n}` |
| `PUT /v1/recordings/<uuid>`, tělo m4a, hlavičky `X-Recorder-SHA256`, `X-Recorder-Created` (ISO 8601), `X-Recorder-Duration` | `201 {"ok":true,"file":"2026-12-10 21.30.m4a"}`, `200` pokud ji Mac už má |

Chyby: `401` špatný klíč, `422` nesouhlasí kontrolní součet, `413` příliš velké, `507` nejde zapsat; tělo `{"ok":false,"error":"…"}`.

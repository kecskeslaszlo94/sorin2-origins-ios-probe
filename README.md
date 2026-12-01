# Origins – önálló iOS-platformpróbák

Ez egy önálló UIKit próbaalkalmazás, **nem a játék**. Magyar státuszképernyőt, érintésszámlálót, előtér/háttér életciklust és Metal-eszközjelzést tartalmaz. Játékforrás, asset, szerverkapcsolat, fiók, analitika vagy távoli agent nincs benne.

Ez a nyilvános repó kizárólag saját, játékforrás nélküli iOS-platformpróbákat és kézzel indítható diagnosztikát tartalmaz. A forrás, az Actions-naplók és a megőrzött artifactok nyilvánosak. A fordítás eredménye aláíratlan; Apple-fiók, profil, privát kulcs és signing anyag nem szükséges a CI-futtatáshoz. A grafikai és Python-kísérlet a hivatalos upstream forrást közvetlenül, rögzített commitból tölti le; a játék privát kódját nem használja.

A workflow-k standard GitHub-hosted macOS-futtatókon működnek, kézi `workflow_dispatch` indítással és véges joblimittel. A minimális app és a Python-próba ARM64 `macos-26`, az ANGLE-próba Intel `macos-26-intel` hoston fordít ARM64 iOS-célra. A minimális app limitje 15 perc. A standard futtatók nyilvános repóban a GitHub dokumentációja szerinti ingyenes körbe tartoznak. Forrás: [GitHub Actions díjazás és használat](https://docs.github.com/en/actions/concepts/billing-and-usage), [standard GitHub-hosted runnerek](https://docs.github.com/en/actions/reference/runners/github-hosted-runners).

## A repó teljes forrástartalma

```text
README.md
.github/workflows/ios-probe.yml
.github/workflows/ios-graphics-probe.yml
.github/workflows/ios-python-probe.yml
ios_port/source/ios/probe/main.mm
ios_port/source/ios/probe/Info.plist.in
ios_port/source/ios/probe/CMakeLists.txt
ios_port/source/ios/probe/README.md
ios_port/tools/ios/build_probe.sh
ios_port/tools/ios/build_graphics_probe.sh
ios_port/tools/ios/build_python_probe.sh
ios_port/source/ios/python_probe/abi_probe.c
ios_port/source/ios/python_probe/UPSTREAM.json
ios_port/source/ios/python_probe/host-arm64.patch
ios_port/source/ios/python_probe/README.md
ios_port/source/ios/python_probe/NOTICE
```

A minimális app workflow-ja kizárólag az önálló UIKit-próbát építi. A játék kliens-, szerver- és assetforrása külön projektben marad.

## Kézi futtatás és eredmények

A meglévő Xcode/CMake/iOS SDK-k ellenőrzése után külön ARM64 simulator és device build futna, aláírás nélkül. Nincs csomagtelepítés, Apple-belépés, alkalmazástelepítés vagy appindítás. A device lépés simulatorhiba után is megpróbálható, ha a checkout és a toolchain-előellenőrzés sikerült.

Az eredmények külön app/csomag és bizonyíték artifactokban, **egy napig** maradnának meg. Az `.app` könyvtárakat `tar.gz` őrzi meg a fájljogosultságokkal együtt; a simulatorhoz nincs IPA. A device IPA **aláíratlan, közvetlenül nem telepíthető**. A hash-ek, toolchain, parancsok, nyugták és naplók külön letölthetők; hiba esetén csak a rendelkezésre álló diagnosztika kerülne feltöltésre.

Az [első CI-futás](https://github.com/kecskeslaszlo94/sorin2-origins-ios-probe/actions/runs/42512584859) sikeresen elkészítette az ARM64 simulator és iPhone kimenetet. Az AltServer névhibája után kizárólag az alkalmazás display neve lett ASCII: `Origins iOS Probe`. A [javított build](https://github.com/kecskeslaszlo94/sorin2-origins-ios-probe/actions/runs/42513792832) forrása `03042d4b12333df15309ca6ba567f8cd883b36ef`, Xcode 26.6 és iOS SDK 26.5; mindkét platform sikeres, a CI-kimenet aláíratlan.

A helyi AltServer-újraaláírás és iPhone-os telepítés sikeres; az app jelenlétét az eszköz alkalmazáslistája igazolta. A fejlesztői bizalom helyi jóváhagyása után a felhasználó megerősítette az app megnyitását, a gomb és a háttérből visszatérés működését. Ez a minimális platformpróba eredménye. Metal-renderelés, szimulátoros indulás, aláírásmegújítás és teljes játékos E2E még nincs igazolva; az app csak a Metal-eszköz elérhetőségét kérdezi le.

## Kompatibilitási kísérletek

- **ANGLE:** a pontos upstream commitból külön ARM64 iOS Simulator és iPhone `libEGL`/`libGLESv2` framework fordításának kísérlete. Apple-fejlesztői aláírás nélkül; GN-argumentumok, dependency-revíziók, teljes napló, tárhely és artifacthash rögzítve. A kézi job legfeljebb 60 percig fut, 10 GiB alatti induló szabad helynél megáll. Nincs teljes Chromium-fallback, fizetős runner vagy rendszereszköz-telepítés. A szimulátoros kandidátus december 1-jén lefordult; framework-buildből nem következik renderelő app.
- **Python 2.7.18:** saját SDK-típusméret/LLVM-IR diagnosztika, a rögzített upstreamen ellenőrzött host ARM64 configure-patch, majd natív host-bootstrap és iOS target-configure kísérlet. A stock Darwin cross-build akadály külön kapu, a nyugta megőrzi az alkalmazott patch és a ténylegesen végrehajtott lépések eredményét. A pontos scope és forráspin a Python-próba README-jében található.

Mindkét kísérlet kézzel indul, standard public macOS-futtatóval és read-only repository-jogosultsággal. Az upstream hookok a rögzített fordítási függőségeket töltik le.

### Első diagnosztikai eredmények, 2026-11-08

- [ANGLE42516327982](https://github.com/kecskeslaszlo94/sorin2-origins-ios-probe/actions/runs/42516327982): az upstream/dependency sync és hookok sikeresek. Mindkét platform a toolchain-ellenőrzés `gn --version` hívásánál, hiányzó `python3_bin_reldir.txt` depot_tools bootstrap fájl miatt állt meg. GN-generálás és framework-fordítás még nem történt. A diagnosztikai artifact feltöltése sikeres.
- [Python42516330395](https://github.com/kecskeslaszlo94/sorin2-origins-ios-probe/actions/runs/42516330395): mindkét iOS SDK ABI-IR/makrófordítása sikeres; célon futtatás nincs. A pristine upstream commit/tree és forrásváltozatlanság igazolt. A macOS host configure `cannot compute sizeof (uintptr_t)` hibával állt meg; a preprocesszor SDK-flag útja vizsgálandó. Host build és iOS target-configure még nem történt. A teljes diagnosztika és hash-listája megőrzött; ez nem interpreter-PASS.

Mindkét job befejeződött. A jelenlegi eredmény nem igazol renderelő appot vagy működő iOS-interpretert. A javítások és új futások külön folytatási lépésben készülnek.

### Célzott javítások, 2026-12-01

Az ANGLE workflow explicit inicializálja a rögzített depot_tools Python-környezetét. Az ARM64 futtatóhoz indított első javítási job parancsfuttatás nélkül megszakadt, a GitHub kapacitáshiányt jelzett. A következő próba standard Intel macOS-hoston használja a rögzített x64 host és ARM64 iOS toolchaineket, és a tényleges hostarchitektúrát is naplózza.

A Python host konfigurálója az SDK-t az előfeldolgozáskor is megkapja. Az első javítási futás helyes, 8 bájtos uintptr_t méretet mért, majd a régi Darwin architektúrafelismerés megállt ARM64-en. A következő jelölt a `configure` és `configure.ac` 64 bites hostágát három-három ARM64-felismerési sorral egészíti ki. A patch hash-e, pontos bemeneti és kimeneti fájlhash-e az `UPSTREAM.json` része, alkalmazását külön nyugta rögzíti. A későbbi iOS target-configure eredményét és az interpreter működését a következő próbák mérik.

### Ellenőrzött javítási eredmények, 2026-12-01

- [ANGLE 46714814657](https://github.com/kecskeslaszlo94/sorin2-origins-ios-probe/actions/runs/46714814657), forrás `ec384e6c965161721c83ec89f9a2ae3f4f262674`: Intel macOS-hoston a pinned bootstrap, GN 2616 és mindkét ARM64 iOS GN-gráf generálása sikeres. A szimulátoros build 1556/1556 lépésben elkészült, a forráselőtte/utána hash-lista egyezik. Mindkét framework Mach-O ARM64, platform iOS Simulator, minimum iOS 18.0, SDK 26.5. Az iPhone-cél fordítása közben a job elérte a 60 perces időkorlátot; nincs kész device artifact. Renderelés, appba ágyazás és futtatás nem történt.
- A letöltött szimulátoros `ANGLE-simulator-arm64-unsigned.tar.gz` SHA-256 értéke `34dae40d015abebe78e17b41285451d421e577d731dc2a7eef2b3238a241317f`, egyezik a CI-nyugtával. Az „unsigned” név ellenére mindkét bináris linker által készített ad-hoc aláírást tartalmaz, CMS és Team ID nélkül; Apple-fejlesztői aláírás nincs.
- [Python R1 46710648274](https://github.com/kecskeslaszlo94/sorin2-origins-ios-probe/actions/runs/46710648274): az SDK/sizeof hiba javult, a host configure később az ARM64-felismerésnél állt meg. [Python R2 46714822275](https://github.com/kecskeslaszlo94/sorin2-origins-ios-probe/actions/runs/46714822275): a GitHub ARM64-futtatókapacitása miatt parancs nélkül cancelled. Ez a megszakadt futás nem igazolta az ARM64 host-patchet; az ezt követő tényleges Mac-eredmény alább szerepel.

### A host-bootstrap javítások végleges eredménye, 2026-12-01

A standard `macos-15` ARM64 image-en a [46728155975 futás](https://github.com/kecskeslaszlo94/sorin2-origins-ios-probe/actions/runs/46728155975) igazolta a host configure-patchet, majd a saját buildsegéd hibás `python` fájlneve miatt állt meg. A javított segéd a generált Makefile `BUILDPYTHON` értékét használja; ezen a köteten ez `python.exe`.

A [46729570938 futásban](https://github.com/kecskeslaszlo94/sorin2-origins-ios-probe/actions/runs/46729570938), `953492cb50a566b025c970f768c67454330dacba` forrásból, a natív ARM64 host configure, tényleges interpreterfordítás és Python 2.7.18/Unicode-codec futtatási próba **sikeres**. A macOS SDK 15.5, iOS SDK 18.5, Xcode 16.4; a két iOS ABI-fordítás is sikerült. A következő, iOS target-configure a stock CPython `cross build not supported for aarch64-apple-darwin` korlátján állt meg. Emiatt az egész workflow eredménye failure/expected-blocked, nem iOS-interpreter-PASS. A host-próba telepítetlen core interpretert ellenőriz; a platformkönyvtár-prefix figyelmeztetés megmaradt, teljes stdlib/modulkészlet nincs igazolva.

A letöltött diagnosztikai ZIP SHA-256 értéke `b3ec16fc81a6c82c1674dbbf66b20609e45c323a44976694c59c0c5378f29b05`; a GitHub digest és a 76 belső fájl hash-e ellenőrzött. Az upstream patch, a végleges forráshash-ek és az egyetlen szándékos upstream diff igazoltak. A következő külön portolási feladat a Darwin cross-configure két kapuja és az ARM64 iPhone ANGLE-framework befejezése; új app, renderelés vagy iPhone E2E még nincs.

# CPython 2.7.18 iOS static-library probe

## Aktuális állapot – 2026-12-02

Az ARM64 iPhone- és szimulátorkönyvtár core, base7 és game_boot módja lefordult és külön artifactellenőrzést kapott. A korábbi game_boot artifact 34 beépített modult tartalmaz; ez változatlan referencia. Az új forrás 36 modult kér: kizárólag operator/initoperator és datetime/initdatetime került hozzá. Az új36-os ARM64 Apple build és teljes artifactaudit is PASS: run46768958807, forrás91db5e39295f7201f4e35ce9a61a831226b8acec, célonként136 valódi Mach-O objektummal és36 regiszterbejegyzéssel. A külön Linux operator/datetime runtime is PASS; iOS-runtime továbbra nincs igazolva. Ez fordítási és ABI-bizonyíték; iOS-interpreterfutást nem igazol.

A helper natív ARM64 vagy Intel macOS hoston használható. Alapértelmezés: `--target both --simulator-arch arm64`. Az új, külön mért x86_64 szimulátorág: `--target simulator --simulator-arch x86_64`, kizárólag Intel hoston. A készülékes cél mindig ARM64. Az x86_64 szimulátorkönyvtár fordítása és külön artifactellenőrzése is sikeres; a runtime ettől külön kapu.

Mindkét architektúra saját SDK-mérést, generált pyconfigot, célplatformot és statikus könyvtárat igényel. ARM-könyvtár átnevezése nem támogatott. A `--module-set core|base7|game_boot` választás és a 20 perces public CI-határ megmarad. Helyi kimenetet a script nem ír felül; nincs signing vagy telepítés.

Az alábbi rész az eredeti ARM64 alapút és korábbi hibajavítások történeti leírása. Aktuális futásazonosító, hash és nyitott kapu: `docs/STATE.md` és az adott run nyugtája.

## game_boot: operator és datetime

A kiválasztott game_boot készlet 20 alapmodul + 7 base7 + 9 game_boot modult kér. A Modules/operator.c és Modules/datetimemodule.c a változatlan CPython 8d21aa21f2cbc6d50aab3f420bb23be1d081dac4 pinből származik; pontos hashük és a már meglévő timefuncs.h/datetime.h függőség az UPSTREAM.json game_boot_native_delta mezőjében található. A regiszter 36 nevet, 16 valóban definiált addon init szimbólumot, 16 game_boot archive objektumot és a datetime által használt _PyTime_DoubleToTimet definíciót követeli meg. A meglévő SDK-próba gettimeofday/localtime/gmtime/time deklaráció- és linkkapuja megmarad. Nincs új _locale, _strptime, calendar vagy wrapper; core/base7 és az architektúra/ABI/patch kapuk változatlanok.

## Eredeti alapút és hibajavítások (történeti)
Önálló, upstream-only kompatibilitási próba. Nincs játékforrás, Android
adapter, előre gyártott pyconfig, signing vagy telepítés. A commit/tree és
a sorrendben alkalmazott patchek hash-e az `UPSTREAM.json` fájlban van.

```bash
bash tools/ios/build_python_probe.sh --run-id manual-001
```

Kell: natív ARM64 macOS, teljes Xcode, mindkét iOS SDK, Apple Clang,
Git, Make, plutil, shasum és Xcode ar/ranlib/lipo/otool. Nincs telepítőlépés.
Megmarad a standard ingyenes `macos-15` workflow és annak 20 perces limitje.
A futásazonosító új legyen; a script meglévő kimenetet nem ír felül.

## Sorrend és bizonyíték

1. Az iPhoneOS és iPhoneSimulator SDK-val külön ARM64 makró-/ABI-IR próba.
   A `TargetConditionals.h` compile-kapu ellenőrzi a device/simulator
   különbséget és az LP64 típusrendszert. A deployment mindkettőn 15.0;
   a tényleges SDK-verziót és a clang útját a futás méri.
2. Pristine upstream HEAD/tree ellenőrzés, majd `host-arm64.patch`.
   A host configure/make/codec próba változatlan elven fut: a generált
   Makefile `BUILDPYTHON` értéke mondja meg, hogy `python` vagy `python.exe`
   a tényleges fordítandó és futtatandó interpreter.
3. Csak sikeres host után alkalmazódik az `ios-cross.patch`, pontos
   preimage/postimage, patchhash és `git apply --check` ellenőrzéssel.
4. Külön target configure és `libpython2.7.a` build mindkét SDK-val.
   CPPFLAGS, CFLAGS és LDFLAGS ugyanazt a target triple-t/sysrootot kapja;
   a macOS deployment környezeti változó nincs átadva.
5. A target Makefile-on át külön host-interpreter próba igazolja a 2.7.18
   verziót és a cél platformcímkéjét. A `PYTHON_FOR_BUILD` megőrzi az upstream
   késleltetett Make-változóit: `_PYTHON_PROJECT_BASE`, `_PYTHON_HOST_PLATFORM`
   és a célhoz tartozó stdlib-útvonal. A `PGEN` külön a host programra mutat.
   A target interpretert, extensiont és regeneráló make-célt nem futtatjuk.
6. Archívumonként ARM64-only lipo-kapu, ar-tagleltár és minden objektum
   `LC_BUILD_VERSION` platform/minimum-OS ellenőrzése: iOS=2, simulator=7,
   minos=15.0. Ezek fordítási bizonyítékok, nem iOS runtime-próbák.

## A target patch indoka

A pinned `configure.ac` 332–394. soraiban két külön cross whitelist van.
Csak az `aarch64-apple-darwin*` cél bővül, explicit `PYTHON_IOS_PLATFORM`
(`iphoneos` vagy `iphonesimulator`) mellett. A rendszerazonosító Darwin,
az elkülönített diagnosztikai platformcímke `darwin-arm64-iphoneos`, illetve
`darwin-arm64-iphonesimulator`; ez nem általános wheel/platform támogatás.

A pinned 2037–2077. sorok cross ága 32 bitet feltételez és a host `arch`
eredményét használja. Az új ág a korábban fordítóval megmért
`ac_cv_sizeof_long` értékét és a canonical target `host_cpu`-t használja.
Az 1239–1277. sorok host `sw_vers` deployment-számítását cross buildnél
kihagyja; a kapcsolódó régi macOS linkerfeltétel sem olvas üres verziót.
A 3319–3330. sorok `/usr/local/lib` host könyvtára nem kerül target probe-ba.
A `configure.ac` és a generált `configure` együtt változik; nincs autoconf
regenerálás. A host bootstrap még e második patch előtt készül el.

A két meglévő `ac_cv_file__dev_ptmx=no` / `ac_cv_file__dev_ptc=no` beállítás
a próbában tudatosan tiltott eszközfájl-funkció. Nem állítja, hogy a fizikai
iPhone-on megmértük e fájlok hiányát. Más ABI-/API-cache értéket nem találunk
ki; új fordítási hiba esetén a teljes nyers első hibát kell elemezni.
A target explicit  `--enable-ipv6` opciója a pinned 3551–3567. sorok
cross-szerződését követi. A getaddrinfo SDK-linkje továbbra ellenőrzött;
az eredeti runtime viselkedést ez nem teszteli és nem igazolja.

## R2: iOS entropy API

Az R1 mindkét célon configure és buildinterpreter PASS után a `random.c`
124/133. sorában állt meg. A valódi SDK-logban `getentropy` linkelhető,
viszont `sys/random.h` hiányzik; a target pyconfig ezért `HAVE_GETENTROPY=1`
és hiányzó `HAVE_SYS_RANDOM_H` értéket ad. A stock forrás ennek ellenére
deklaráció nélkül hívja a függvényt. Ez nem javítható egy nem létező header
include-jával vagy kézi externnel.

Az `ios-cross.patch` harmadik fájlja ezért a `Python/random.c`: kizárólag
`TARGET_OS_IOS && !TARGET_OS_MACCATALYST` alatt a nyilvános, `stdlib.h`-ban
deklarált `arc4random_buf` tölti az urandom- és hash-seed buffert. Az iOS18.5
SDK deklarációja iOS4.3-tól jelöli elérhetőnek. Az Apple Libc dokumentációja
kriptográfiai minőségű teljes bufferkitöltést ír elő, hibát jelző visszatérés
nélkül. Megmarad a negatív/üres méret kezelése, a hash-seed szabálya és a GIL
elengedése a nem fatal úton. A host/macOS és minden más platform RNG-je
változatlan; nincs kitalált cache vagy `/dev/urandom` hozzáférési feltételezés.

Az R2 ugyanazon SDK-val és generált pyconfiggal külön deklaráció-/típus- és
linkpróbát végez a static build előtt; a célprogramot nem futtatja.
A `make -k -j2` az egyetlen R2-ben összegyűjti a független fordítási hibákat,
de sikernek továbbra kizárólag exit0 számít. A közös sikerkritérium továbbra
mindkét cél teljes, igazolt statikus könyvtára; új compilerhiba nem nullázza
a legfeljebb két sikertelen funkcionális kísérlet számlálóját.

Primer hivatkozások és pontos blobok: `UPSTREAM.json` / `ios_entropy`.
Az SDK snapshot deklarációja és az Apple manpage önmagában nem runtime
bizonyíték; valódi iOS urandom/hash-seed próba később külön szükséges.

A dispatch előtti célzott API-ellenőrzés még egy bizonyított eltérést talált:
az SDK `_stdlib.h` 200–203. sora `system()`-et `__IOS_PROHIBITED` jelöléssel
deklarálja, miközben a pinned `posixmodule.c` 161. sora feltétel nélkül
bekapcsolja a `HAVE_SYSTEM` ágat. A patch negyedik fájlja ezért a
`Modules/posixmodule.c`: ugyanazon szűk iOS guard alatt a platform-defaultok
után törli a `HAVE_SYSTEM` definíciót. Így sem a tiltott hívófüggvény, sem az
`os.system` metódusbejegyzés nem fordul le. A macOS/Catalyst és a többi
platform változatlan. Az execv/fork/pty/atfork API-khoz a vizsgált SDK nem
adott iOS-unavailable bizonyítékot, ezért azok nem változnak.

## Kimenet, korlát és rollback

Kimenet: `build/python_probe/<run-id>/`. A `publish/` statikus allowlist:
nyugták, teljes parancslogok, ABI-mérések, licence, patch/pre/postimage/diff,
generált target pyconfig, és csak sikeres ellenőrzés után a két saját
upstream statikus archívum. A host interpreter és a checkout nem artifact.
Az `ARTIFACTS.sha256` minden publikált payloadot hashel önmaga kivételével.
A nyugta mindig `ios_interpreter_pass: false` értéket tartalmaz.

Exit 0 csak a két ellenőrzött statikus könyvtár; bármely hiányzó kapu exit 1.
A korábbi stock cross-whitelist hiba már nem várt exit 2. Apple SDK-s build,
iOS app-link, teljes stdlib/extensionkészlet, készülékes interpreter és játékos
E2E külön elfogadási kapu. A script nem javít új API-hibát automatikusan.

Rollback: a kijelölt helyi backupból a buildscript, README, NOTICE és
UPSTREAM.json visszaállítása, az új `ios-cross.patch` eltávolítása; más
session későbbi változtatását meg kell őrizni. A munkagyökér nem Git-repo;
a nyilvános checkoutba tükrözés és CI-indítás a koordinátor feladata.

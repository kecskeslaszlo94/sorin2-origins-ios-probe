# Saját iOS Python 2.7 beágyazási próba

## Aktuális állapot – 2026-12-02

Az ARM64 iPhone- és szimulátorapp új game_boot36/40 változata is lefordult és külön teljes artifactauditot kapott: device run46770002434, simulator run46770007990, forrás91db5e39295f7201f4e35ce9a61a831226b8acec. A könyvtár mindkettőhöz run46768958807. A40 Lib-fájl az operator/datetime és locale/functools minimap-import/óra útját fedi le. A valódi Linux C++ embedding core/base7/game_boot módja PASS, iOS-runtime viszont még nincs igazolva. A core/base7 csomag továbbra7 Lib-fájl; a régi34/38 artifactok változatlan referenciák.

A saját smoke valódi operator API-t és datetime.now mezőket vizsgál. A locale importja az upstream C-locale fallbackkal fut: _locale sem beépítve, sem betölthetően nem lehet jelen. A próba nem követel magyar OS-locale támogatást. A C++ bridge továbbra két hívás; a finalize és a core/base7 út változatlan.

Az app egyszer indítja az interpretert, saját C++ modullal és Unicode-ellenőrzéssel dolgozik, majd `Py_Finalize`-t hív. Bundle ID: `eu.sorin2.origins.pythonprobe`; minimum iOS15. A core/base7/game_boot mód ugyanazt a próbaappot frissíti, nem három külön alkalmazást telepít. Játékforrást és játékadatot nem tartalmaz.

Az új opcionális `--simulator-arch x86_64` út saját x86_64 libraryt, pyconfigot és hiteles mért ABI-evidenciát követel; az alap ARM64 és a készülékes ARM64 út megmarad. A korábbi34/38 x86_64 Apple-build és artifactellenőrzés sikeres; a két Intel coldboot-próba apptelepítés előtt elakadt, a második takarítása sem igazolt. Új36/40 x86_64 build és tényleges iOS-szimulátoros futás nincs. A script nem telepít vagy futtat appot.

A szimulátoros futtató külön ellenőrzi a forrás-runhoz és tar-hashhez kötött app-evidenciát, az architektúrát és a pontos Lib-allowlistet. Egy indítás és tulajdonoshoz kötött takarítás után is külön kell értékelni a tényleges appképet/eredményt. Egy build vagy screenshot-létrehozás nem interpreter-PASS.

Az alábbi rész az eredeti minimális próba történeti terve. Aktuális futásazonosító, hash és készülékes állapot: `docs/STATE.md` és az adott run nyugtája.

## Eredeti minimális próba (történeti)
Bundle ID: `eu.sorin2.origins.pythonprobe`; minimum iOS 15.0; ARM64.
Egyszer, a főszálon inicializálja a CPython 2.7.18 interpretert, importálja a
`sys`, `codecs`, `encodings` és saját `origins_probe` modulokat, majd Unicode
körutat és két valódi C++ modulhívást ellenőriz. Végül `Py_Finalize` fut.
Nincs játékadat, hálózat, jelszó, bytecode-írás vagy `site` import.

A PythonHome és programnév C API-nak átadott char bufferei a folyamat végéig
élnek. A Python 2.7 API-t használjuk; nincs Python 3 PyConfig/Py_SetPath.
Init előtt a Py_GetPath minden eleme a bundle Python könyvtárába kell essen.
Init után a keresési út pontosan a csomagolt Lib és a saját probe könyvtára.
Py_FrozenFlag csak a getpath figyelmeztetéseit tiltja; az izolációt nem erre
alapozzuk. Py_NoSiteFlag, Py_IgnoreEnvironmentFlag és Py_DontWriteBytecodeFlag
még init előtt beállítva.

A minimális Lib hat eredeti upstream fájl. A codecs és encodings ezekből a
beépített sys, __builtin__ és _codecs modulokra támaszkodik. Az eredeti
Modules/Setup.dist a _codecs modult engedélyezi, a math/zlib modulokat nem.
Nincs helyettesítő stub: hiányzó _codecs vagy más valódi függőség hibát jelent.
A builder ellenőrzi a szükséges archívumszimbólumokat, a futás pedig a tényleges
importot. Ez nem igazolja az összes stdlibet vagy natív modult.

A visszafogott hibakiírás az eredeti Python exceptiont és traceback-lánc
fájljait, függvényeit és sorszámait mutatja, a traceback/linecache/os modulok
hozzáadása nélkül. A CPython belső Py_FatalError útja azonban megszüntetheti a
folyamatot; azt egy C API wrapper nem tudja biztonságosan UI-hibává alakítani.
Az ilyen eset külön valódi runtime-hiba, nem PASS.

Fordításhoz a build_python_app_probe.sh kapja a pinned upstream forrásútját,
a matching libpython2.7.a és pyconfig.h fájlokat, a hozzájuk tartozó eredeti
evidence könyvtárat és két függetlenül ellenőrzött SHA256-ot. Semmit nem tölt le.
A forrásmanifest a 91 Include fájl és hat Lib fájl hashét rögzíti. Csak az
ellenőrzött fejlécek, generált pyconfig és minimális Lib kerülnek a buildbe.

Még nincs Apple-fordítás, iOS-futtatás vagy teljes 1b-PASS. Az upstream R2
könyvtár és pyconfig tényleges eredménye későbbi bemenet.

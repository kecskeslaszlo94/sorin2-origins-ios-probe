# Saját iOS Python 2.7 beágyazási próba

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

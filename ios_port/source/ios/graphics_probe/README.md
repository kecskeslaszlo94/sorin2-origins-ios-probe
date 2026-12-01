# Saját ES3 / Metal próba

Önálló UIKit-próba, játékkód és hálózat nélkül. Bundle ID:
`eu.sorin2.origins.graphicsprobe`. Minimum iOS 18.0, ARM64.

Az ANGLE Metal backend egy CAMetalLayerre rajzol. A GLSL ES 3.00 program
egy saját, négyszínű 2×2 RGBA textúrát jelenít meg. A kép közepe körüli négy
pixel ellenőrzése induláskor, átméretezéskor és új context létrehozásakor
történik. A GPU-visszaolvasás és a beküldött képek száma nem bizonyítja, hogy
a felhasználó ténylegesen látja a helyes képet.

A scene inaktívvá válása előtt a display link leáll, a GL-parancsok befejeződnek,
és a teljes EGL/GL állapot felszabadul. Előtérbe visszatéréskor új állapot épül.
A rajzfelület pixelméretének változásakor szintén új állapot készül, így az
első új képkocka viewportja és pixelmintái már az új mérethez tartoznak.
A UI külön mutatja a háttérből visszatérések és az ezutáni pixel-PASS-ok számát.
A rendererhiba láthatóan megállítja a rajzolást; nincs automatikus javítási ciklus.

## D24S8 ellenőrzés

Az EGL-config pontosan 24 depth és 8 stencil bitet, mintavételezés nélküli
felületet igényel. A próba az aktív alap-framebuffer attachment típusát és
bitméretét is lekérdezi. Az eredmény a státuszsorban külön látszik.

Induláskor, átméretezéskor és új context után a négyszínű pixelteszt mellé
öt RGBA-visszaolvasás társul: közelebbi depth-fragment átengedése, távolabbi
elutasítása, új közelebbi átengedése, majd rasterizált stencil-referencia
egyezésének átengedése és eltérésének elutasítása. A hibás fragment nem
változtathatja meg az előző színt. Ez a hiányzó buffer téves PASS-át is kizárja:
az ES 3.0 4.1.4–4.1.5 szerint hiányzó bufferrel a teszt mindig átengedne.
Nincs depth/stencil ReadPixels; csak ES3 RGBA/UNSIGNED_BYTE visszaolvasás.

A saját renderállapot minden tesztkimenet után visszaáll. Siker után még
swap előtt újrarajzolódik a szokásos négyszínű textúra, így diagnosztikai
színkép nem jelenik meg. A teszt nem fut minden frame-en; a resume-PASS csak
a textúra és D24S8 közös sikerével növekszik. Ez továbbra sem iOS runtime-
vagy teljes játékkompatibilitási bizonyíték.

Elsődleges szemantika: [OpenGL ES 3.0.6, 4.1.4–4.1.5 és 4.4.5](https://registry.khronos.org/OpenGL/specs/es/3.0/es_spec_3.0.pdf).

## Fordítás

A meglévő `tools/ios/build_graphics_app_probe.sh` segédnek kötelező megadni:
`device|simulator`, a vele egyező `--sdk`, a külön ellenőrzött framework-archívum
`--archive` és `--sha256` értékét, valamint a hozzá tartozó `--evidence-dir`
mappát. Az utóbbi a framework-build eredeti BUILD_RECEIPT, ARTIFACTS és
SOURCES.before/after fájljait tartalmazza. A fejlécek és a framework azonos,
rögzített ANGLE-verzióhoz tartoznak; a segéd ezt ellenőrzi.

Nincs letöltés, framework-fordítás, aláírás, feltöltés, telepítés vagy indítás.
Az unsigned device IPA későbbi, külön engedélyezett aláírást igényel. A linker
ad-hoc aláírása nem személyes fejlesztői aláírás; a segéd a meglévő állapotot
naplózza, a frameworköket byte szerint változatlanul ágyazza be.

## Kézi elfogadási próba

1. A státusz ES3-verziót és ANGLE/Metal renderert mutasson; legyen pixel-PASS
   és D24S8-PASS, az EGL/GL bitméret egyaránt 24/8.
2. Szemmel: felül kék és sárga, alul piros és zöld négyzet, sötét kerettel.
3. Forgatás után a kép maradjon helyes, a felületméret és mindkét PASS frissüljön.
4. Kezdőképernyő, visszatérés: a kép jelenjen meg újra, mindkét visszatérési
   számláló növekedjen. Ne legyen hiba vagy háttérben végzett GPU-munka.

Ezek a forrás létrehozásakor még nincsenek igazolva. Az aktuális forrás,
elsődleges API-bizonyíték és helyi ellenőrzés a
`work/20261201_port_progress/graphics_app` alatt található.

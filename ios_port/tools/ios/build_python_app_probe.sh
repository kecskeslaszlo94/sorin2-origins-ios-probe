#!/bin/bash
# Own narrow Python 2.7 embedding probe. No download/sign/install/launch.
set -euo pipefail
export LC_ALL=C
usage() {
    cat <<'HELP'
Usage: bash tools/ios/build_python_app_probe.sh device|simulator \
  --sdk iphoneos|iphonesimulator --python-source PATH --evidence-dir PATH \
  --library PATH --library-sha256 HEX --pyconfig PATH --pyconfig-sha256 HEX \
  [--date YYYYMMDD]

Supply the pinned CPython 2.7.18 upstream source and the matching target static
library/generated pyconfig from the same verified R2 evidence artifact.
Requires existing full Xcode and Python 3; never downloads dependencies.
Builds ARM64/iOS15 app+archive, with an unsigned IPA only for device.
No interpreter execution, signing, upload, install or phone interaction.
HELP
}
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
if [ "$#" -eq 1 ] && { [ "$1" = --help ] || [ "$1" = -h ]; }; then usage; exit 0; fi
[ "$#" -ge 1 ] || { usage >&2; exit 2; }
platform=$1; shift
case "$platform" in
    device) expected_sdk=iphoneos; triple=arm64-apple-ios15.0; macho_platform=2; macho_name=IOS ;;
    simulator) expected_sdk=iphonesimulator; triple=arm64-apple-ios15.0-simulator; macho_platform=7; macho_name=IOSSIMULATOR ;;
    *) die 'Target must be device or simulator.' ;;
esac
sdk= upstream= evidence= library= library_sha= pyconfig= pyconfig_sha=
build_date=$(date -u '+%Y%m%d')
while [ "$#" -gt 0 ]; do
    [ "$#" -ge 2 ] || die 'Missing option value.'
    case "$1" in
        --sdk) sdk=$2 ;;
        --python-source) upstream=$2 ;;
        --evidence-dir) evidence=$2 ;;
        --library) library=$2 ;;
        --library-sha256) library_sha=$2 ;;
        --pyconfig) pyconfig=$2 ;;
        --pyconfig-sha256) pyconfig_sha=$2 ;;
        --date) build_date=$2 ;;
        *) die "Unknown option: $1" ;;
    esac
    shift 2
done
[ "$sdk" = "$expected_sdk" ] || die 'Explicit SDK must match platform.'
[ -d "$upstream" ] && [ -d "$evidence" ] && [ -f "$library" ] && [ -f "$pyconfig" ] || die 'Missing explicit upstream/evidence/library/pyconfig input.'
for digest in "$library_sha" "$pyconfig_sha"; do
    case "$digest" in *[!0-9a-fA-F]*|'') die 'SHA256 must contain exactly 64 hex digits.' ;; esac
    [ "${#digest}" -eq 64 ] || die 'SHA256 must contain exactly 64 hex digits.'
done
case "$build_date" in ????????) case "$build_date" in *[!0-9]*) die 'Date must be eight digits.' ;; esac ;; *) die 'Date must be eight digits.' ;; esac
[ "$(uname -s)" = Darwin ] || die 'An actual app build requires macOS and Xcode; no build started.'
for tool in python3 xcrun xcodebuild xcode-select shasum ditto plutil codesign cmp find sort tee grep awk tar; do
    command -v "$tool" >/dev/null 2>&1 || die "Missing existing prerequisite: $tool"
done
script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$script_dir/../.." && pwd -P)
source_dir="$root/source/ios/python_app_probe"
developer_dir=${DEVELOPER_DIR:-$(xcode-select -p)}
[ -d "$developer_dir/Platforms/iPhoneOS.platform" ] || die 'Full Xcode is required.'
export DEVELOPER_DIR="$developer_dir"
sdk_path=$(xcrun --sdk "$sdk" --show-sdk-path)
clang=$(xcrun --sdk "$sdk" --find clang++)
case "$("$clang" --version)" in *'Apple clang'*) ;; *) die 'Apple clang is required.' ;; esac
for ancestor in "$root/build" "$root/build/${build_date}_python_app_probe"; do [ ! -L "$ancestor" ] || die 'Symlinked output ancestor.'; done
out="$root/build/${build_date}_python_app_probe/$platform"
[ ! -e "$out" ] && [ ! -L "$out" ] || die 'Output exists; preserve/review before a separately dated run.'
mkdir -p "$root/build/${build_date}_python_app_probe"
mkdir "$out"
completed=no
on_exit() { code=$?; if [ "$completed" != yes ]; then printf 'status=failed_or_incomplete\nexit_code=%s\nNo runtime PASS.\n' "$code" > "$out/BUILD_RECEIPT.txt"; fi; }
trap on_exit EXIT
inputs=(source/ios/python_app_probe/main.mm source/ios/python_app_probe/Embedding.cpp
        source/ios/python_app_probe/Embedding.hpp source/ios/python_app_probe/probe_smoke.py
        source/ios/python_app_probe/Info.plist source/ios/python_app_probe/UPSTREAM.json
        source/ios/python_app_probe/CPYTHON-LICENSE.txt source/ios/python_app_probe/README.md
        tools/ios/build_python_app_probe.sh)
hash_inputs() { (cd "$root" && shasum -a 256 "${inputs[@]}"); }
for input in "${inputs[@]}"; do [ -f "$root/$input" ] && [ ! -L "$root/$input" ] || die "Missing or symlinked own source: $input"; done
hash_inputs > "$out/SOURCES.before.sha256"
printf '# Recorded commands; review before replay.\n' > "$out/COMMANDS.sh"
run() { printf '%q ' "$@" >> "$out/COMMANDS.sh"; printf '\n' >> "$out/COMMANDS.sh"; "$@" 2>&1 | tee -a "$out/build.log"; }
{
    sw_vers; xcodebuild -version; "$clang" --version
    printf 'platform=%s\nsdk=%s\nsdk_path=%s\nsdk_version=%s\ntarget=%s\n' "$platform" "$sdk" "$sdk_path" "$(xcrun --sdk "$sdk" --show-sdk-version)" "$triple"
} > "$out/TOOLCHAIN.txt"

run python3 - "$source_dir" "$upstream" "$evidence" "$library" "$library_sha" "$pyconfig" "$pyconfig_sha" "$sdk" "$out" <<'PY'
import hashlib, json, pathlib, re, shutil, sys
source, upstream, evidence, library, library_sha, pyconfig, pyconfig_sha, sdk, out = sys.argv[1:]
source, upstream, evidence, library, pyconfig, out = map(pathlib.Path, (source, upstream, evidence, library, pyconfig, out))
def sha(path):
    h=hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda: f.read(1024*1024), b''): h.update(chunk)
    return h.hexdigest()
def checked(path, base):
    resolved=path.resolve(strict=True)
    try: resolved.relative_to(base.resolve(strict=True))
    except ValueError: raise SystemExit('Input escaped its source/evidence root')
    current=path
    while current != base and current != current.parent:
        if current.is_symlink(): raise SystemExit('Symlinked input')
        current=current.parent
    return resolved
metadata=json.loads((source/'UPSTREAM.json').read_text())
receipt=json.loads((evidence/'RECEIPT.json').read_text())
for key, wanted in {'cpython_commit':metadata['commit'], 'cpython_tree':metadata['tree'], 'upstream':'verified', 'inputs':'unchanged', sdk+'_configure_and_static_library':'static-library-verified-not-executed'}.items():
    if receipt.get(key) != wanted: raise SystemExit('Python library receipt mismatch: '+key)
if checked(library,evidence) != (evidence/'libraries'/ (sdk+'-libpython2.7.a')).resolve(strict=True):
    raise SystemExit('Library is not the selected SDK artifact member')
if checked(pyconfig,evidence) != (evidence/(sdk+'-pyconfig.h')).resolve(strict=True):
    raise SystemExit('pyconfig is not the selected SDK artifact member')
manifest={}
for line in (evidence/'ARTIFACTS.sha256').read_text().splitlines():
    digest, name=line.split(None,1)
    if name.startswith('./'): name=name[2:]
    manifest[name]=digest.lower()
for path, relative, wanted in ((library,'libraries/'+sdk+'-libpython2.7.a',library_sha),(pyconfig,sdk+'-pyconfig.h',pyconfig_sha)):
    if sha(path) != wanted.lower() or manifest.get(relative) != wanted.lower():
        raise SystemExit('Artifact SHA256/manifest mismatch: '+relative)
config_text=pyconfig.read_text()
if not re.search(r'^#define SIZEOF_VOID_P 8$',config_text,re.M): raise SystemExit('pyconfig does not describe ARM64 pointer size')
include=out/'include'; include.mkdir()
app=out/'OriginsPythonProbe.app'; app.mkdir()
home=app/'Python'; lib=home/'lib/python2.7'; (lib/'lib-dynload').mkdir(parents=True)
source_hashes=[]
for entry in metadata['headers']+metadata['stdlib']+[metadata['license']]:
    path=upstream/entry['path']; checked(path,upstream)
    if sha(path) != entry['sha256']: raise SystemExit('Pinned source hash mismatch: '+entry['path'])
    source_hashes.append(entry['sha256']+'  '+entry['path'])
    if entry['path'].startswith('Include/'):
        dest=include/pathlib.PurePosixPath(entry['path']).relative_to('Include')
    elif entry['path'].startswith('Lib/'):
        dest=lib/pathlib.PurePosixPath(entry['path']).relative_to('Lib')
    else: dest=app/'CPYTHON-LICENSE.txt'
    dest.parent.mkdir(parents=True,exist_ok=True); shutil.copyfile(path,dest)
shutil.copyfile(pyconfig,include/'pyconfig.h')
shutil.copyfile(library,out/'libpython2.7.a')
(home/'probe').mkdir()
shutil.copyfile(source/'probe_smoke.py',home/'probe/probe_smoke.py')
(out/'PYTHON_SOURCE.before.sha256').write_text('\n'.join(source_hashes)+'\n')
for name in ('RECEIPT.json','ARTIFACTS.sha256','INPUTS.before.sha256','INPUTS.after.sha256'):
    shutil.copyfile(evidence/name,out/('PYTHON_'+name))
if (evidence/'INPUTS.before.sha256').read_bytes() != (evidence/'INPUTS.after.sha256').read_bytes(): raise SystemExit('Python build inputs changed')
(out/'PYTHON_INPUT.json').write_text(json.dumps({'commit':metadata['commit'],'sdk':sdk,'library':str(library),'library_sha256':library_sha.lower(),'pyconfig':str(pyconfig),'pyconfig_sha256':pyconfig_sha.lower()},indent=2)+'\n')
print('Pinned headers/minimal Lib and matching library/pyconfig provenance: PASS')
PY

run xcrun lipo -archs "$out/libpython2.7.a"
[ "$(xcrun lipo -archs "$out/libpython2.7.a")" = arm64 ] || die 'Python archive is not ARM64-only.'
xcrun ar -t "$out/libpython2.7.a" > "$out/ARCHIVE_MEMBERS.txt"
xcrun otool -l "$out/libpython2.7.a" > "$out/ARCHIVE_LOAD_COMMANDS.txt"
run python3 - "$out" "$macho_platform" <<'PY'
import pathlib,re,sys
out=pathlib.Path(sys.argv[1]); expected=sys.argv[2]
members=[x for x in (out/'ARCHIVE_MEMBERS.txt').read_text().splitlines() if x and not x.startswith('__.SYMDEF')]
text=(out/'ARCHIVE_LOAD_COMMANDS.txt').read_text()
blocks=re.findall(r'cmd LC_BUILD_VERSION\s+(.*?)(?=Load command|\Z)',text,re.S)
if not members or len(blocks)!=len(members) or 'cmd LC_VERSION_MIN_' in text: raise SystemExit('Archive member/build-version count mismatch')
for block in blocks:
    if not re.search(r'platform\s+'+expected+r'\s',block) or not re.search(r'minos\s+15\.0(?:\.0)?\s',block):
        raise SystemExit('Wrong Python archive member platform/minimum')
print('All archive members have expected iOS platform and minimum: PASS')
PY
xcrun nm -gU "$out/libpython2.7.a" > "$out/ARCHIVE_SYMBOLS.txt"
for symbol in _Py_InitializeEx _Py_Finalize _PyImport_AppendInittab _init_codecs; do
    grep -Eq "[[:space:]]${symbol}$" "$out/ARCHIVE_SYMBOLS.txt" || die "Required real built-in/API symbol missing: $symbol"
done
app="$out/OriginsPythonProbe.app"
run "$clang" -target "$triple" -isysroot "$sdk_path" -std=c++17 -O2 -Wall -Wextra \
    -I "$out/include" -c "$source_dir/Embedding.cpp" -o "$out/Embedding.o"
run "$clang" -target "$triple" -isysroot "$sdk_path" -std=c++17 -fobjc-arc -O2 -Wall -Wextra \
    -I "$out/include" -c "$source_dir/main.mm" -o "$out/main.o"
# Both measured iOS target configs request -ldl and CoreFoundation. Keep these
# explicit; do not rely on UIKit/Foundation transitive linkage or host LIBS.
run "$clang" -target "$triple" -isysroot "$sdk_path" "$out/main.o" "$out/Embedding.o" \
    "$out/libpython2.7.a" -framework UIKit -framework Foundation \
    -framework CoreFoundation -ldl -o "$app/OriginsPythonProbe"
run ditto "$source_dir/Info.plist" "$app/Info.plist"
run python3 -c 'import pathlib,plistlib,sys; p=pathlib.Path(sys.argv[1]); d=plistlib.loads(p.read_bytes()); sdk=sys.argv[2]; d.update(CFBundleSupportedPlatforms=["iPhoneOS" if sdk=="iphoneos" else "iPhoneSimulator"],DTPlatformName=sdk,DTSDKName=sdk+sys.argv[3]); p.write_bytes(plistlib.dumps(d,sort_keys=False))' "$app/Info.plist" "$sdk" "$(xcrun --sdk "$sdk" --show-sdk-version)"
run plutil -lint "$app/Info.plist"
[ "$(plutil -extract CFBundleIdentifier raw -o - "$app/Info.plist")" = eu.sorin2.origins.pythonprobe ] || die 'Bundle ID mismatch.'
[ "$(xcrun lipo -archs "$app/OriginsPythonProbe")" = arm64 ] || die 'App is not ARM64-only.'
run xcrun vtool -show-build "$app/OriginsPythonProbe"
[ "$(xcrun vtool -show-build "$app/OriginsPythonProbe" | awk '$1 == "platform" {print $2}')" = "$macho_name" ] || die 'Wrong app Mach-O platform.'
xcrun otool -L "$app/OriginsPythonProbe" > "$out/APP_DEPENDENCIES.txt"
if codesign -d --verbose=4 "$app/OriginsPythonProbe" > "$out/APP_CODESIGN.txt" 2>&1; then
    grep -q 'Signature=adhoc' "$out/APP_CODESIGN.txt" || die 'Unexpected signing identity.'
else
    grep -q 'code object is not signed at all' "$out/APP_CODESIGN.txt" || die 'Unrecognized signature state.'
fi
[ ! -e "$app/_CodeSignature" ] && [ ! -e "$app/embedded.mobileprovision" ] || die 'Unexpected signing material.'
mkdir "$out/artifacts"
run ditto "$app" "$out/artifacts/OriginsPythonProbe.app"
run tar -czf "$out/artifacts/OriginsPythonProbe-${platform}-arm64-unsigned.app.tar.gz" -C "$out/artifacts" OriginsPythonProbe.app
if [ "$platform" = device ]; then
    mkdir -p "$out/package/Payload"
    run ditto "$app" "$out/package/Payload/OriginsPythonProbe.app"
    run ditto -c -k --sequesterRsrc --keepParent "$out/package/Payload" "$out/artifacts/OriginsPythonProbe-unsigned.ipa"
fi
hash_inputs > "$out/SOURCES.after.sha256"
cmp "$out/SOURCES.before.sha256" "$out/SOURCES.after.sha256" || die 'Own source changed during build.'
run python3 - "$source_dir" "$upstream" "$library" "$library_sha" "$pyconfig" "$pyconfig_sha" "$out" <<'PY'
import hashlib,json,pathlib,sys
source,upstream,library,library_sha,config,config_sha,out=sys.argv[1:]
source,upstream,out=map(pathlib.Path,(source,upstream,out)); m=json.loads((source/'UPSTREAM.json').read_text())
def sha(path):
    h=hashlib.sha256()
    with pathlib.Path(path).open('rb') as f:
        for b in iter(lambda:f.read(1024*1024),b''): h.update(b)
    return h.hexdigest()
lines=[]
for e in m['headers']+m['stdlib']+[m['license']]:
    digest=sha(upstream/e['path'])
    if digest!=e['sha256']: raise SystemExit('Pinned source changed during app build')
    lines.append(digest+'  '+e['path'])
(out/'PYTHON_SOURCE.after.sha256').write_text('\n'.join(lines)+'\n')
if sha(library)!=library_sha.lower() or sha(config)!=config_sha.lower(): raise SystemExit('Library/config changed during app build')
PY
cmp "$out/PYTHON_SOURCE.before.sha256" "$out/PYTHON_SOURCE.after.sha256"
(cd "$out/artifacts" && find . -type f -print | sort | while IFS= read -r f; do shasum -a 256 "$f"; done) > "$out/ARTIFACTS.sha256"
printf 'status=python_app_candidate_built\nplatform=%s\narchitecture=arm64\nminimum_ios=15.0\nNOT VERIFIED: interpreter execution, imports, Unicode, C++ bridge, finalization, full stdlib/native modules or phone E2E.\n' "$platform" > "$out/BUILD_RECEIPT.txt"
completed=yes
printf 'Python app build candidate only: %s\n' "$out/artifacts"

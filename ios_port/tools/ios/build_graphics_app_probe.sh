#!/bin/bash
# Own UIKit / ANGLE probe. macOS Bash 3.2 compatible. Never signs or launches.
set -euo pipefail
export LC_ALL=C
usage() {
    cat <<'HELP'
Usage: bash tools/ios/build_graphics_app_probe.sh device|simulator \
  --sdk iphoneos|iphonesimulator --archive PATH --sha256 HEX \
  --evidence-dir PATH [--date YYYYMMDD]

Requires existing full Xcode, Python 3 and a separately verified pinned ANGLE
framework archive. The evidence directory is that platform's original build
output: BUILD_RECEIPT.txt, ARTIFACTS.sha256, SOURCES.before/after.sha256.
The caller supplies the independently verified archive SHA256.

Builds arm64 / iOS 18.0. No fetch, signing, upload, install or launch.
Output: build/<date>_graphics_app_probe/<platform>/ (must not exist).
The device IPA requires a separate authorized signing/installation step.
HELP
}
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
if [ "$#" -eq 1 ] && { [ "$1" = --help ] || [ "$1" = -h ]; }; then usage; exit 0; fi
[ "$#" -ge 1 ] || { usage >&2; exit 2; }
platform=$1; shift
case "$platform" in
    device) expected_sdk=iphoneos; expected_macho=IOS; triple=arm64-apple-ios18.0 ;;
    simulator) expected_sdk=iphonesimulator; expected_macho=IOSSIMULATOR; triple=arm64-apple-ios18.0-simulator ;;
    *) die 'Target must be device or simulator.' ;;
esac
sdk= archive= expected_sha= evidence=
build_date=$(date -u '+%Y%m%d')
while [ "$#" -gt 0 ]; do
    [ "$#" -ge 2 ] || die 'Missing option value.'
    case "$1" in
        --sdk) sdk=$2 ;;
        --archive) archive=$2 ;;
        --sha256) expected_sha=$2 ;;
        --evidence-dir) evidence=$2 ;;
        --date) build_date=$2 ;;
        *) die "Unknown option: $1" ;;
    esac
    shift 2
done
[ "$sdk" = "$expected_sdk" ] || die 'Explicit SDK must match the target platform.'
[ -f "$archive" ] && [ -d "$evidence" ] || die 'Supply archive and original evidence directory.'
case "$expected_sha" in *[!0-9a-fA-F]*|'') die 'SHA256 must be 64 hex digits.' ;; esac
[ "${#expected_sha}" -eq 64 ] || die 'SHA256 must be 64 hex digits.'
case "$build_date" in ????????) case "$build_date" in *[!0-9]*) die 'Date must be eight digits.' ;; esac ;; *) die 'Date must be eight digits.' ;; esac
[ "$(uname -s)" = Darwin ] || die 'An actual build requires macOS and full Xcode; no build started.'
for tool in python3 xcrun xcodebuild xcode-select shasum ditto plutil codesign cmp find sort tee awk grep tr; do
    command -v "$tool" >/dev/null 2>&1 || die "Missing existing prerequisite: $tool"
done
script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$script_dir/../.." && pwd -P)
source_dir="$root/source/ios/graphics_probe"
archive=$(cd "$(dirname "$archive")" && printf '%s/%s' "$PWD" "$(basename "$archive")")
evidence=$(cd "$evidence" && pwd -P)
developer_dir=${DEVELOPER_DIR:-$(xcode-select -p)}
[ -d "$developer_dir/Platforms/iPhoneOS.platform" ] || die 'Full Xcode is required.'
export DEVELOPER_DIR="$developer_dir"
sdk_path=$(xcrun --sdk "$sdk" --show-sdk-path)
clang=$(xcrun --sdk "$sdk" --find clang++)
[ -d "$sdk_path" ] || die 'Selected SDK is absent.'
case "$("$clang" --version)" in *'Apple clang'*) ;; *) die 'The selected compiler is not Apple clang.' ;; esac
for ancestor in "$root/build" "$root/build/${build_date}_graphics_app_probe"; do
    [ ! -L "$ancestor" ] || die 'Output ancestor must not be a symlink.'
done
out="$root/build/${build_date}_graphics_app_probe/$platform"
[ ! -e "$out" ] && [ ! -L "$out" ] || die 'Output exists; preserve/review before a separately dated run.'
mkdir -p "$root/build/${build_date}_graphics_app_probe"
mkdir "$out"
completed=no
on_exit() {
    code=$?
    if [ "$completed" != yes ]; then
        printf 'status=failed_or_incomplete\nexit_code=%s\nNo app/runtime PASS is certified.\n' "$code" > "$out/BUILD_RECEIPT.txt"
    fi
}
trap on_exit EXIT
inputs=(source/ios/graphics_probe/main.mm source/ios/graphics_probe/Renderer.hpp
        source/ios/graphics_probe/Info.plist source/ios/graphics_probe/README.md
        source/ios/graphics_probe/ANGLE-LICENSE.txt source/ios/graphics_probe/UPSTREAM_FILES.json
        source/ios/graphics_probe/THIRD_PARTY_NOTICES.txt source/ios/graphics_probe/APACHE-2.0.txt
        tools/ios/build_graphics_app_probe.sh)
for header in include/EGL/egl.h include/EGL/eglplatform.h include/EGL/eglext.h include/EGL/eglext_angle.h include/GLES3/gl3.h include/GLES3/gl3platform.h include/KHR/khrplatform.h; do
    inputs+=("source/ios/graphics_probe/$header")
done
hash_inputs() { (cd "$root" && shasum -a 256 "${inputs[@]}"); }
for input in "${inputs[@]}"; do [ -f "$root/$input" ] && [ ! -L "$root/$input" ] || die "Missing/symlinked source: $input"; done
hash_inputs > "$out/SOURCES.before.sha256"
printf '# Recorded commands; review paths before manual replay.\n' > "$out/COMMANDS.sh"
run() { printf '%q ' "$@" >> "$out/COMMANDS.sh"; printf '\n' >> "$out/COMMANDS.sh"; "$@" 2>&1 | tee -a "$out/build.log"; }
{
    sw_vers; xcodebuild -version; "$clang" --version
    printf 'platform=%s\nsdk=%s\nsdk_path=%s\nsdk_version=%s\ntarget=%s\n' "$platform" "$sdk" "$sdk_path" "$(xcrun --sdk "$sdk" --show-sdk-version)" "$triple"
} > "$out/TOOLCHAIN.txt"

# Verify provenance and archive before extracting; never trust tar path names.
run python3 - "$source_dir" "$archive" "$expected_sha" "$evidence" "$platform" "$out" <<'PY'
import hashlib, json, pathlib, shutil, sys, tarfile
source, archive, expected, evidence, platform, out = map(pathlib.Path, sys.argv[1:])
expected = str(expected).lower()
platform = str(platform)
pin = '686adbb2a39854ab687da009e534f6842a85f453'
def sha(path):
    digest = hashlib.sha256()
    with path.open('rb') as handle:
        for block in iter(lambda: handle.read(1024 * 1024), b''): digest.update(block)
    return digest.hexdigest()
if sha(archive) != expected: raise SystemExit('Archive SHA256 mismatch')
receipt = dict(line.split('=', 1) for line in (evidence / 'BUILD_RECEIPT.txt').read_text().splitlines() if '=' in line)
for key, value in {'status': 'framework_candidate_built', 'angle_pin': pin, 'platform': platform, 'architecture': 'arm64', 'minimum_ios': '18.0'}.items():
    if receipt.get(key) != value: raise SystemExit('Framework receipt mismatch: ' + key)
before = (evidence / 'SOURCES.before.sha256').read_bytes()
if not before or before != (evidence / 'SOURCES.after.sha256').read_bytes():
    raise SystemExit('Framework input hashes changed or missing')
hash_lines = (evidence / 'ARTIFACTS.sha256').read_text().splitlines()
name = 'ANGLE-' + platform + '-arm64-unsigned.tar.gz'
if not any(line.split(maxsplit=1)[0].lower() == expected and line.rsplit('/', 1)[-1] == name for line in hash_lines if line.strip()):
    raise SystemExit('Framework hash manifest does not match archive')
manifest = json.loads((source / 'UPSTREAM_FILES.json').read_text(encoding='utf-8-sig'))
for entry in manifest:
    if entry['path'].startswith('include/'):
        if sha(source / entry['path']) != entry['sha256']: raise SystemExit('Pinned header mismatch')
    elif entry['path'] == 'LICENSE':
        if sha(source / 'ANGLE-LICENSE.txt') != entry['sha256']: raise SystemExit('ANGLE license mismatch')
allowed_files = {f'{lib}.framework/{leaf}' for lib in ('libEGL', 'libGLESv2') for leaf in (lib, 'Info.plist')}
allowed_dirs = {'libEGL.framework', 'libGLESv2.framework'}
dest = out / 'verified-frameworks'
dest.mkdir()
with tarfile.open(archive, 'r:gz') as package:
    members = package.getmembers()
    seen = set()
    for member in members:
        path = pathlib.PurePosixPath(member.name)
        key = str(path)
        if path.is_absolute() or '..' in path.parts or key in seen:
            raise SystemExit('Unsafe or duplicate archive path')
        seen.add(key)
        if member.isdir() and key in allowed_dirs: continue
        if not member.isfile() or key not in allowed_files or member.size > 200 * 1024 * 1024:
            raise SystemExit('Unexpected framework archive member: ' + member.name)
    if not allowed_files.issubset(seen): raise SystemExit('Framework archive is incomplete')
    for member in members:
        if not member.isfile(): continue
        target = dest / member.name
        target.parent.mkdir(parents=True, exist_ok=True)
        with package.extractfile(member) as src, target.open('wb') as dst: shutil.copyfileobj(src, dst)
        target.chmod(0o755 if target.name in ('libEGL', 'libGLESv2') else 0o644)
for name in ('BUILD_RECEIPT.txt', 'ARTIFACTS.sha256', 'SOURCES.before.sha256', 'SOURCES.after.sha256'):
    shutil.copyfile(evidence / name, out / ('FRAMEWORK_' + name))
(out / 'FRAMEWORK_INPUT.json').write_text(json.dumps({'angle_pin': pin, 'platform': platform, 'archive': str(archive), 'sha256': expected}, indent=2) + '\n')
print('Pinned framework archive, provenance and header hashes: PASS')
PY

inspect_binary() {
    binary=$1; label=$2
    [ "$(xcrun lipo -archs "$binary")" = arm64 ] || die "Non-arm64 binary: $label"
    run xcrun vtool -show-build "$binary"
    found_platform=$(xcrun vtool -show-build "$binary" | awk '$1 == "platform" {print $2}')
    [ "$found_platform" = "$expected_macho" ] || die "Wrong Mach-O platform: $label"
    xcrun otool -L "$binary" > "$out/${label}-dependencies.txt"
    if grep -q 'OpenGLES.framework' "$out/${label}-dependencies.txt"; then die 'Apple OpenGLES dependency is forbidden.'; fi
    if codesign -d --verbose=4 "$binary" > "$out/${label}-codesign.txt" 2>&1; then
        grep -q 'Signature=adhoc' "$out/${label}-codesign.txt" || die 'Unexpected non-ad-hoc signing identity.'
    else
        grep -q 'code object is not signed at all' "$out/${label}-codesign.txt" || die 'Unrecognized code-signature state.'
    fi
}
for library in libEGL libGLESv2; do
    inspect_binary "$out/verified-frameworks/$library.framework/$library" "$library"
    install_name=$(xcrun otool -D "$out/verified-frameworks/$library.framework/$library" | awk 'NR == 2 {print $0}')
    [ "$install_name" = "@rpath/$library.framework/$library" ] || die "Unexpected framework install name: $library"
    [ "$(plutil -extract CFBundleExecutable raw -o - "$out/verified-frameworks/$library.framework/Info.plist")" = "$library" ] || die "Framework executable metadata mismatch: $library"
done
app="$out/OriginsGraphicsProbe.app"
mkdir "$app"
mkdir "$app/Frameworks"
run "$clang" -target "$triple" -isysroot "$sdk_path" -std=c++17 -fobjc-arc \
    -O2 -Wall -Wextra -I "$source_dir/include" -F "$out/verified-frameworks" \
    "$source_dir/main.mm" -o "$app/OriginsGraphicsProbe" \
    -framework UIKit -framework QuartzCore -framework Metal -framework libEGL -framework libGLESv2 \
    -Wl,-rpath,@executable_path/Frameworks
run ditto "$source_dir/Info.plist" "$app/Info.plist"
run python3 -c 'import pathlib, plistlib, sys; p=pathlib.Path(sys.argv[1]); d=plistlib.loads(p.read_bytes()); sdk=sys.argv[2]; version=sys.argv[3]; d.update(CFBundleSupportedPlatforms=["iPhoneOS" if sdk == "iphoneos" else "iPhoneSimulator"], DTPlatformName=sdk, DTPlatformVersion=version, DTSDKName=sdk+version); p.write_bytes(plistlib.dumps(d, sort_keys=False))' \
    "$app/Info.plist" "$sdk" "$(xcrun --sdk "$sdk" --show-sdk-version)"
run plutil -lint "$app/Info.plist"
[ "$(plutil -extract CFBundleIdentifier raw -o - "$app/Info.plist")" = eu.sorin2.origins.graphicsprobe ] || die 'Bundle ID mismatch.'
for library in libEGL libGLESv2; do
    run ditto "$out/verified-frameworks/$library.framework" "$app/Frameworks/$library.framework"
    cmp "$out/verified-frameworks/$library.framework/$library" "$app/Frameworks/$library.framework/$library"
done
run ditto "$source_dir/ANGLE-LICENSE.txt" "$app/ANGLE-LICENSE.txt"
run ditto "$source_dir/THIRD_PARTY_NOTICES.txt" "$app/THIRD_PARTY_NOTICES.txt"
run ditto "$source_dir/APACHE-2.0.txt" "$app/APACHE-2.0.txt"
inspect_binary "$app/OriginsGraphicsProbe" app
[ ! -e "$app/_CodeSignature" ] && [ ! -e "$app/embedded.mobileprovision" ] || die 'Unexpected signing material.'
mkdir "$out/artifacts"
run ditto "$app" "$out/artifacts/OriginsGraphicsProbe.app"
if [ "$platform" = device ]; then
    mkdir -p "$out/package/Payload"
    run ditto "$app" "$out/package/Payload/OriginsGraphicsProbe.app"
    run ditto -c -k --sequesterRsrc --keepParent "$out/package/Payload" "$out/artifacts/OriginsGraphicsProbe-unsigned.ipa"
fi
hash_inputs > "$out/SOURCES.after.sha256"
cmp "$out/SOURCES.before.sha256" "$out/SOURCES.after.sha256" || die 'Source changed during build.'
[ "$(shasum -a 256 "$archive" | awk '{print tolower($1)}')" = "$(printf '%s' "$expected_sha" | tr '[:upper:]' '[:lower:]')" ] || die 'Framework archive changed during build.'
(cd "$out/artifacts" && find . -type f -print | sort | while IFS= read -r file; do shasum -a 256 "$file"; done) > "$out/ARTIFACTS.sha256"
printf 'status=app_candidate_built\nplatform=%s\narchitecture=arm64\nminimum_ios=18.0\nangle_pin=686adbb2a39854ab687da009e534f6842a85f453\nsigning=no signing step; original linker ad-hoc signatures may be present\nNOT VERIFIED: launch, texture display, pixel readback, resize, lifecycle, iPhone E2E or installation.\n' "$platform" > "$out/BUILD_RECEIPT.txt"
completed=yes
printf 'App build candidate only: %s\n' "$out/artifacts"

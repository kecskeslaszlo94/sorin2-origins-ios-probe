#!/bin/bash
# macOS Bash 3.2 compatible. Static iOS library probe; never an iOS runtime PASS.
set -euo pipefail
export LC_ALL=C
export GIT_TERMINAL_PROMPT=0

usage() {
    cat <<'HELP'
Usage: bash tools/ios/build_python_probe.sh --run-id NEW_IDENTIFIER [--module-set core|base7|game_boot]
       [--target both|device|simulator] [--simulator-arch arm64|x86_64]
       bash tools/ios/build_python_probe.sh --help

Requires macOS, full Xcode, Apple Clang, selected iOS SDKs, Git, Make and Python 3.
Default target=both and simulator-arch=arm64 preserve both ARM64 outputs.
x86_64 requires target=simulator on an Intel x86_64 host; device is always ARM64.
Measures only selected target ABIs before the reviewed CPython host/target probe.
Exit 1: a measured ABI, bootstrap, configure, library or verification failure.
Exit 0: all selected static libraries verified; still NOT an iOS interpreter runtime validation.
Applies hash-checked host and iOS configure patches. No install, signing or publishing.
core (default): unchanged minimal target module set.
base7: add math, _struct, binascii, _collections, itertools, _functools and zlib
as target-only static modules after an explicit SDK zlib probe. No fallback.
game_boot: base7 plus time, _random, four builtin hashes, complete _io,
operator and datetime (36 library names). No Python wrapper, boot or runtime validation.
HELP
}
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

run_id=
module_set=core
module_set_seen=no
target=both
target_seen=no
simulator_arch=arm64
simulator_arch_seen=no
while [ "$#" -gt 0 ]; do
    case "$1" in
        --help) usage; exit 0 ;;
        --run-id)
            [ "$#" -ge 2 ] || die '--run-id requires a value.'
            [ -z "$run_id" ] || die '--run-id may be supplied only once.'
            run_id=$2; shift 2 ;;
        --module-set)
            [ "$#" -ge 2 ] || die '--module-set requires a value.'
            [ "$module_set_seen" = no ] || die '--module-set may be supplied only once.'
            module_set=$2; module_set_seen=yes; shift 2 ;;
        --target)
            [ "$#" -ge 2 ] || die '--target requires a value.'
            [ "$target_seen" = no ] || die '--target may be supplied only once.'
            target=$2; target_seen=yes; shift 2 ;;
        --simulator-arch)
            [ "$#" -ge 2 ] || die '--simulator-arch requires a value.'
            [ "$simulator_arch_seen" = no ] || die '--simulator-arch may be supplied only once.'
            simulator_arch=$2; simulator_arch_seen=yes; shift 2 ;;
        *) die "Unknown argument: $1" ;;
    esac
done
case "$module_set" in core|base7|game_boot) ;; *) die 'Module set must be core, base7 or game_boot.' ;; esac
case "$target" in both|device|simulator) ;; *) die 'Target must be both, device or simulator.' ;; esac
case "$simulator_arch" in arm64|x86_64) ;; *) die 'Simulator architecture must be arm64 or x86_64.' ;; esac
if [ "$simulator_arch" = x86_64 ] && [ "$target" != simulator ]; then
    die 'x86_64 requires --target simulator; device remains ARM64.'
fi
selected_sdks=(iphoneos iphonesimulator)
selected_targets=(device simulator)
case "$target" in
    device) selected_sdks=(iphoneos); selected_targets=(device) ;;
    simulator) selected_sdks=(iphonesimulator); selected_targets=(simulator) ;;
esac
target_arch=arm64
if [ "$target" = simulator ]; then target_arch=$simulator_arch; fi
simulator_triple="$simulator_arch-apple-ios15.0-simulator"
simulator_python_platform="darwin-$simulator_arch-iphonesimulator"
case "$run_id" in ''|*[!A-Za-z0-9._-]*|.|..) die 'Supply a safe, new run identifier.' ;; esac
[ "${#run_id}" -le 80 ] || die 'Run identifier is too long.'
[ "$(uname -s)" = Darwin ] || die 'This diagnostic requires macOS; no build was attempted.'
if [ "$simulator_arch" = x86_64 ]; then
    [ "$(uname -m)" = x86_64 ] || die 'x86_64 simulator requires an Intel x86_64 host; no build was attempted.'
fi

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$script_dir/../.." && pwd -P)
inputs=(
    source/ios/python_probe/abi_probe.c
    source/ios/python_probe/UPSTREAM.json
    source/ios/python_probe/host-arm64.patch
    source/ios/python_probe/ios-cross.patch
    source/ios/python_probe/README.md
    source/ios/python_probe/NOTICE
    tools/ios/build_python_probe.sh
)
# The local template is mirrored to the public repository's one canonical
# workflow path. Hash the actual fixed-path workflow without duplicating it.
if [ -f "$root/tools/ios/github-actions-python-probe.yml" ]; then
    inputs+=(tools/ios/github-actions-python-probe.yml)
elif [ -f "$root/../.github/workflows/ios-python-probe.yml" ]; then
    inputs+=(../.github/workflows/ios-python-probe.yml)
else
    die 'Neither the local template nor the canonical public workflow exists.'
fi
for input in "${inputs[@]}"; do
    [ -f "$root/$input" ] && [ ! -L "$root/$input" ] || die "Missing or symlinked input: $input"
done
for ancestor in "$root/build" "$root/build/python_probe"; do
    [ ! -L "$ancestor" ] || die "Output ancestor is a symlink: $ancestor"
done
out="$root/build/python_probe/$run_id"
[ ! -e "$out" ] && [ ! -L "$out" ] || die "Output already exists; preserve it and choose a new --run-id: $out"
mkdir -p "$root/build/python_probe"
mkdir "$out" || die 'Cannot exclusively create the output directory.'
mkdir -p "$out/evidence/logs" "$out/evidence/abi" "$out/host"
for selected_sdk in "${selected_sdks[@]}"; do mkdir "$out/$selected_sdk"; done
evidence="$out/evidence"
printf '# Recorded diagnostic commands; not an automatic retry script.\n' > "$evidence/COMMANDS.sh"
printf 'step\tstarted_utc\tfinished_utc\texit_code\n' > "$evidence/COMMAND_STATUS.tsv"

pin=8d21aa21f2cbc6d50aab3f420bb23be1d081dac4
expected_tree=8133f47ade097d9fa33954a0211ea16b9088bfd3
upstream_repo=https://github.com/python/cpython.git
started_utc=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
abi_device=not-run
abi_simulator=not-run
upstream_status=not-run
host_patch_status=not-applied
patches_applied=false
patch_sha256=
host_status=not-run
target_status=not-run
device_status=not-run
simulator_status=not-run
target_patch_status=not-applied
target_patch_sha256=
final_patch_prefix=HOST_PATCH
source_status=not-checked
overall=incomplete
last_rc=0
device_sdk=
device_clang=
device_ready=no
simulator_sdk=
simulator_clang=
simulator_ready=no
host_python=
host_machine=unknown
host_arch_name=unknown
host_binary_status=not-run
curated_logs=()
# Shared machinery; default names preserve the original base7 evidence layout.
module_dir=base7
module_prefix=BASE7
module_checker=check-base7.py
if [ "$module_set" = game_boot ]; then
    module_dir=game_boot
    module_prefix=GAME_BOOT
    module_checker=check-game_boot.py
fi
module_definitions=("$module_dir/Setup.local" "$module_dir/zlib-probe.c" "$module_dir/$module_checker")
if [ "$module_set" = game_boot ]; then module_definitions+=("$module_dir/sdk-api-probe.c"); fi
base7_source_status=not-requested
base7_setup_sha256=
base7_device_status=not-requested
base7_simulator_status=not-requested
base7_sources=(Modules/mathmodule.c Modules/_math.c Modules/_math.h Modules/_struct.c
               Modules/binascii.c Modules/_collectionsmodule.c Modules/itertoolsmodule.c
               Modules/_functoolsmodule.c Modules/zlibmodule.c)
if [ "$module_set" = game_boot ]; then
    base7_sources+=(Modules/timemodule.c Modules/_randommodule.c Modules/md5module.c
        Modules/md5.c Modules/md5.h Modules/shamodule.c Modules/sha256module.c Modules/sha512module.c
        Modules/_io/_iomodule.c Modules/_io/bufferedio.c Modules/_io/bytesio.c Modules/_io/fileio.c
        Modules/_io/iobase.c Modules/_io/stringio.c Modules/_io/textio.c Modules/_io/_iomodule.h
        Modules/operator.c Modules/datetimemodule.c)
fi
if [ "$module_set" != core ]; then
    base7_source_status=not-run
    base7_device_status=not-run
    base7_simulator_status=not-run
fi

if [ "$target" = simulator ]; then
    abi_device=not-requested; device_status=not-requested; base7_device_status=not-requested
elif [ "$target" = device ]; then
    abi_simulator=not-requested; simulator_status=not-requested; base7_simulator_status=not-requested
fi

select_target() {
    case "$1" in
        iphoneos) target_arch=arm64; triple=arm64-apple-ios15.0; target_host=aarch64-apple-darwin; expected_platform_number=2 ;;
        iphonesimulator)
            target_arch=$simulator_arch; triple=$simulator_triple; expected_platform_number=7
            if [ "$target_arch" = arm64 ]; then target_host=aarch64-apple-darwin; else target_host=x86_64-apple-darwin; fi ;;
        *) die 'Unexpected target SDK.' ;;
    esac
    python_platform="darwin-$target_arch-$1"
}

verify_target_abi() {
    local abi_name
    if [ "$platform" = iphoneos ]; then abi_name=device; else abi_name=simulator; fi
    run_capture "$platform-abi-config-check" "$root" python3 "$evidence/abi/verify-target.py" \
        "$target_arch" "$triple" "$python_platform" \
        "$evidence/abi/$abi_name.ll" "$evidence/abi/$abi_name-predefined.txt" \
        "$out/$platform/pyconfig.h" "$out/$platform/Makefile" \
        "$evidence/logs/$platform-configure.log" "$root/source/ios/python_probe/abi_probe.c" \
        "$evidence/abi/$abi_name-VERIFIED.json"
    [ "$last_rc" -eq 0 ]
}

# This wrapper always returns 0 so independent diagnostics can continue.
# The actual command status is retained explicitly and examined by each caller.
run_capture() {
    local step=$1 cwd=$2 begin end command_rc
    shift 2
    begin=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
    {
        printf '(cd %q && ' "$cwd"
        printf '%q ' "$@"
        printf ')\n'
    } >> "$evidence/COMMANDS.sh"
    if (cd "$cwd" && "$@") > "$evidence/logs/$step.log" 2>&1; then
        command_rc=0
    else
        command_rc=$?
    fi
    end=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
    printf '%s\t%s\t%s\t%s\n' "$step" "$begin" "$end" "$command_rc" >> "$evidence/COMMAND_STATUS.tsv"
    curated_logs+=("logs/$step.log")
    last_rc=$command_rc
    printf '%s: exit=%s\n' "$step" "$command_rc"
    return 0
}

set_base7_status() {
    if [ "$platform" = iphoneos ]; then base7_device_status=$1; else base7_simulator_status=$1; fi
}

verify_host_binaries() {
    local kind binary
    host_binary_status=checking
    for kind in python pgen; do
        if [ "$kind" = python ]; then binary=$host_python; else binary="$out/host/Parser/pgen"; fi
        [ -f "$binary" ] && [ -x "$binary" ] && [ ! -L "$binary" ] || return 1
        run_capture "host-$kind-architecture" "$root" xcrun lipo -archs "$binary"
        [ "$last_rc" -eq 0 ] && [ "$(cat "$evidence/logs/host-$kind-architecture.log")" = "$host_machine" ] || return 1
    done
    host_binary_status=verified-native-host
    return 0
}

check_base7_setup() {
    local phase=$1
    run_capture "$platform-base7-setup-$phase" "$out/$platform" shasum -a 256 Modules/Setup.local
    [ "$last_rc" -eq 0 ] || return 1
    cp "$evidence/logs/$platform-base7-setup-$phase.log" "$evidence/${module_dir}/$platform-Setup.$phase.sha256"
    run_capture "$platform-base7-setup-content-$phase" "$root" cmp "$evidence/${module_dir}/Setup.local" "$out/$platform/Modules/Setup.local"
    [ "$last_rc" -eq 0 ] || return 1
    if [ "$phase" != before ]; then
        cmp -s "$evidence/${module_dir}/$platform-Setup.before.sha256" "$evidence/${module_dir}/$platform-Setup.$phase.sha256" || return 1
    fi
}

prepare_base7_target() {
    set_base7_status preparing
    mkdir -p "$out/$platform/Modules"
    [ ! -e "$out/$platform/Modules/Setup.local" ] || return 1
    cp "$evidence/${module_dir}/Setup.local" "$out/$platform/Modules/Setup.local"
    if ! check_base7_setup before; then set_base7_status setup-hash-failed; return 1; fi
    set_base7_status zlib-header-failed
    run_capture "$platform-base7-zlib-dependencies" "$out/$platform" "$clang_path" \
        -target "$triple" -isysroot "$sdk_path" -M "$evidence/${module_dir}/zlib-probe.c"
    [ "$last_rc" -eq 0 ] || return 1
    run_capture "$platform-base7-zlib-macros" "$out/$platform" "$clang_path" \
        -target "$triple" -isysroot "$sdk_path" -dM -E "$evidence/${module_dir}/zlib-probe.c"
    [ "$last_rc" -eq 0 ] || return 1
    run_capture "$platform-base7-zlib-header-check" "$out/host" env -u PYTHONHOME PYTHONPATH="$src/Lib" \
        "$host_python" -B -S "$evidence/${module_dir}/${module_checker}" zlib \
        "$evidence/logs/$platform-base7-zlib-dependencies.log" "$evidence/logs/$platform-base7-zlib-macros.log" "$sdk_path" "$target_arch"
    [ "$last_rc" -eq 0 ] || return 1
    run_capture "$platform-base7-zlib-header-hash" "$root" shasum -a 256 "$sdk_path/usr/include/zlib.h"
    [ "$last_rc" -eq 0 ] || return 1
    set_base7_status zlib-link-failed
    run_capture "$platform-base7-zlib-link" "$out/$platform" "$clang_path" \
        -target "$triple" -isysroot "$sdk_path" -std=c99 \
        -Werror=implicit-function-declaration -Werror=incompatible-function-pointer-types \
        "$evidence/${module_dir}/zlib-probe.c" -lz -o "$out/$platform/base7-zlib-link-probe"
    [ "$last_rc" -eq 0 ] || return 1
    run_capture "$platform-base7-zlib-load-commands" "$root" xcrun otool -L "$out/$platform/base7-zlib-link-probe"
    [ "$last_rc" -eq 0 ] || return 1
    grep -Eq '/usr/lib/libz(\.[0-9]+)*\.dylib' "$evidence/logs/$platform-base7-zlib-load-commands.log" || return 1
    set_base7_status sdk-zlib-verified-not-executed
    return 0
}


check_game_boot_sdk() {
    set_base7_status game-boot-sdk-header-failed
    run_capture "$platform-game-boot-sdk-dependencies" "$out/$platform" "$clang_path" \
        -target "$triple" -isysroot "$sdk_path" -I. -M "$evidence/$module_dir/sdk-api-probe.c"
    [ "$last_rc" -eq 0 ] || return 1
    run_capture "$platform-game-boot-sdk-headers" "$out/host" env -u PYTHONHOME PYTHONPATH="$src/Lib" \
        "$host_python" -B -S "$evidence/$module_dir/$module_checker" sdk \
        "$evidence/logs/$platform-game-boot-sdk-dependencies.log" "$sdk_path" "$out/$platform" \
        "$evidence/$module_dir/sdk-api-probe.c"
    [ "$last_rc" -eq 0 ] || return 1
    set_base7_status game-boot-sdk-link-failed
    run_capture "$platform-game-boot-sdk-link" "$out/$platform" "$clang_path" \
        -target "$triple" -isysroot "$sdk_path" -I. -std=c99 \
        -Werror=implicit-function-declaration -Werror=incompatible-function-pointer-types \
        "$evidence/$module_dir/sdk-api-probe.c" -Wl,-undefined,error -Wl,-no_adhoc_codesign \
        -o "$out/$platform/game-boot-sdk-link-probe"
    [ "$last_rc" -eq 0 ] || return 1
    run_capture "$platform-game-boot-sdk-load-commands" "$root" xcrun otool -L "$out/$platform/game-boot-sdk-link-probe"
    [ "$last_rc" -eq 0 ] || return 1
    set_base7_status game-boot-sdk-verified-not-executed
    return 0
}

verify_base7_archive() {
    check_base7_setup after || { set_base7_status setup-drift; return 1; }
    run_capture "$platform-base7-config-after" "$out/$platform" shasum -a 256 Modules/config.c
    [ "$last_rc" -eq 0 ] || { set_base7_status config-hash-failed; return 1; }
    cp "$evidence/logs/$platform-base7-config-after.log" "$evidence/${module_dir}/$platform-config.after.sha256"
    cmp -s "$evidence/${module_dir}/$platform-config.before.sha256" "$evidence/${module_dir}/$platform-config.after.sha256" || { set_base7_status config-drift; return 1; }
    cp "$out/$platform/Modules/config.c" "$evidence/${module_dir}/$platform-config.c"
    run_capture "$platform-base7-symbols" "$root" xcrun nm -gU "$archive"
    [ "$last_rc" -eq 0 ] || { set_base7_status symbols-unavailable; return 1; }
    if [ "$module_set" = game_boot ]; then
        run_capture "$platform-base7-module-table" "$out/host" env -u PYTHONHOME PYTHONPATH="$src/Lib" \
            "$host_python" -B -S "$evidence/${module_dir}/${module_checker}" registry \
            "$evidence/${module_dir}/$platform-config.c" "$evidence/logs/$platform-base7-symbols.log" \
            "$evidence/${module_dir}/$platform-MODULES.json" "$evidence/logs/$platform-archive-members.log"
    else
        run_capture "$platform-base7-module-table" "$out/host" env -u PYTHONHOME PYTHONPATH="$src/Lib" \
            "$host_python" -B -S "$evidence/${module_dir}/${module_checker}" registry \
            "$evidence/${module_dir}/$platform-config.c" "$evidence/logs/$platform-base7-symbols.log" \
            "$evidence/${module_dir}/$platform-MODULES.json"
    fi
    [ "$last_rc" -eq 0 ] || { set_base7_status module-table-or-symbol-failed; return 1; }
    if [ "$module_set" = game_boot ]; then
        set_base7_status game_boot-static-verified-not-executed
    else
        set_base7_status base7-static-verified-not-executed
    fi
    return 0
}

finalize() {
    local incoming_rc=$1 final_rc=$1 file destination
    trap - EXIT HUP INT TERM
    set +e
    if [ "$overall" = incomplete ]; then
        overall=interrupted-or-unexpected-script-failure
        [ "$final_rc" -ne 0 ] || final_rc=1
    fi

    run_capture inputs-after "$root" shasum -a 256 "${inputs[@]}"
    if [ "$last_rc" -eq 0 ]; then
        cp "$evidence/logs/inputs-after.log" "$evidence/INPUTS.after.sha256"
        run_capture inputs-unchanged "$root" cmp "$evidence/INPUTS.before.sha256" "$evidence/INPUTS.after.sha256"
        if [ "$last_rc" -eq 0 ]; then source_status=unchanged; else source_status=changed; fi
    else
        source_status=hash-check-failed
    fi
    if [ "$source_status" != unchanged ]; then
        overall=input-drift-or-hash-failure
        final_rc=1
    fi

    if [ "$upstream_status" = verified ]; then
        run_capture upstream-final-head "$root" git -C "$out/upstream" rev-parse HEAD
        if [ "$last_rc" -ne 0 ] || [ "$(cat "$evidence/logs/upstream-final-head.log")" != "$pin" ]; then
            upstream_status=changed; overall=upstream-drift; final_rc=1
        fi
        run_capture upstream-final-tree "$root" git -C "$out/upstream" rev-parse 'HEAD^{tree}'
        if [ "$last_rc" -ne 0 ] || [ "$(cat "$evidence/logs/upstream-final-tree.log")" != "$expected_tree" ]; then
            upstream_status=changed; overall=upstream-drift; final_rc=1
        fi
        run_capture upstream-final-staged "$out/upstream" git diff --cached --exit-code
        if [ "$last_rc" -ne 0 ]; then upstream_status=changed; overall=upstream-drift; final_rc=1; fi
        run_capture upstream-final-status "$root" git -C "$out/upstream" status --porcelain --untracked-files=all
        if [ "$patches_applied" = true ]; then
            expected_status="$evidence/$final_patch_prefix.status"
        else
            expected_status=/dev/null
        fi
        if [ "$last_rc" -ne 0 ] || ! cmp -s "$expected_status" "$evidence/logs/upstream-final-status.log"; then
            upstream_status=changed; overall=upstream-drift; final_rc=1
        fi
    fi

    if [ "$patches_applied" = true ] && [ "$upstream_status" = verified ]; then
        run_capture upstream-final-patch-hashes "$out/upstream" shasum -a 256 -c "$evidence/$final_patch_prefix.after.sha256"
        if [ "$last_rc" -ne 0 ]; then host_patch_status=drift; fi
        run_capture upstream-final-diff "$out/upstream" git diff --no-ext-diff --binary --full-index
        if [ "$last_rc" -ne 0 ] || ! cmp -s "$evidence/$final_patch_prefix.diff" "$evidence/logs/upstream-final-diff.log"; then host_patch_status=drift; fi
        if [ "$host_patch_status" != applied-verified ]; then overall=upstream-drift; final_rc=1; fi
    fi

    if [ "$module_set" != core ] && [ -f "$evidence/${module_prefix}_SOURCES.before.sha256" ]; then
        run_capture base7-source-after "$out/upstream" shasum -a 256 "${base7_sources[@]}"
        if [ "$last_rc" -eq 0 ]; then
            cp "$evidence/logs/base7-source-after.log" "$evidence/${module_prefix}_SOURCES.after.sha256"
            if ! cmp -s "$evidence/${module_prefix}_SOURCES.before.sha256" "$evidence/${module_prefix}_SOURCES.after.sha256"; then
                base7_source_status=drift; overall=base7-source-drift; final_rc=1
            fi
        else
            base7_source_status=hash-failed; overall=base7-source-drift; final_rc=1
        fi
        (cd "$evidence" && shasum -a 256 "${module_definitions[@]}") > "$evidence/${module_prefix}_DEFINITIONS.after.sha256"
        if ! cmp -s "$evidence/${module_prefix}_DEFINITIONS.before.sha256" "$evidence/${module_prefix}_DEFINITIONS.after.sha256"; then
            base7_source_status=definition-drift; overall=base7-definition-drift; final_rc=1
        fi
        for platform in "${selected_sdks[@]}"; do
            if [ -f "$out/$platform/Modules/Setup.local" ]; then
                cp "$out/$platform/Modules/Setup.local" "$evidence/${module_dir}/$platform-Setup.local"
                if ! check_base7_setup final; then
                    set_base7_status setup-drift; overall=base7-setup-drift; final_rc=1
                fi
            fi
            if [ -f "$out/$platform/Modules/config.c" ]; then
                cp "$out/$platform/Modules/config.c" "$evidence/${module_dir}/$platform-config.c"
            fi
        done
    fi

    # Only these configure diagnostics may cross into the curated payload.
    for file in host/config.log host/pyconfig.h iphoneos/config.log iphoneos/pyconfig.h iphonesimulator/config.log iphonesimulator/pyconfig.h; do
        if [ -f "$out/$file" ] && [ ! -L "$out/$file" ]; then
            destination=${file//\//-}
            cp "$out/$file" "$evidence/$destination" || final_rc=1
        fi
    done
    if [ -f "$out/upstream/LICENSE" ] && [ ! -L "$out/upstream/LICENSE" ] && [ "$upstream_status" = verified ]; then
        cp "$out/upstream/LICENSE" "$evidence/CPYTHON_LICENSE.txt" || final_rc=1
    fi

    printf 'status=%s\nexit_code=%s\nabi_device=%s\nabi_simulator=%s\nupstream=%s\nhost=%s\ntarget_configure=%s\nhost_arm64_patch=%s\npatches_applied=%s\nios_interpreter_pass=false\n' \
        "$overall" "$final_rc" "$abi_device" "$abi_simulator" "$upstream_status" "$host_status" "$target_status" "$host_patch_status" "$patches_applied" > "$evidence/STATUS.txt"
    printf 'target=%s\nsimulator_arch=%s\ntarget_arch=%s\n' "$target" "$simulator_arch" "$target_arch" >> "$evidence/STATUS.txt"
    printf 'iphoneos=%s\niphonesimulator=%s\nios_cross_patch=%s\n' "$device_status" "$simulator_status" "$target_patch_status" >> "$evidence/STATUS.txt"
    printf 'module_set=%s\nbase7_sources=%s\nbase7_iphoneos=%s\nbase7_iphonesimulator=%s\n' \
        "$module_set" "$base7_source_status" "$base7_device_status" "$base7_simulator_status" >> "$evidence/STATUS.txt"
    local game_boot_source=not-requested game_boot_device=not-requested game_boot_simulator=not-requested game_boot_scope=not-requested game_boot_setup_sha256=
    if [ "$module_set" = game_boot ]; then
        game_boot_source=$base7_source_status; game_boot_device=$base7_device_status; game_boot_simulator=$base7_simulator_status
        game_boot_scope='36 library modules; no wrappers, boot or runtime verification'
        game_boot_setup_sha256=$base7_setup_sha256
        printf 'game_boot_sources=%s\ngame_boot_iphoneos=%s\ngame_boot_iphonesimulator=%s\n' \
            "$game_boot_source" "$game_boot_device" "$game_boot_simulator" >> "$evidence/STATUS.txt"
    fi
    cat > "$evidence/RECEIPT.json" <<JSON
{
  "schema_version": 4,
  "started_utc": "$started_utc",
  "finished_utc": "$(date -u '+%Y-%m-%dT%H:%M:%SZ')",
  "run_id": "$run_id",
  "module_set": "$module_set",
  "target": "$target",
  "simulator_arch": "$simulator_arch",
  "target_arch": "$target_arch",
  "iphoneos_triple": "arm64-apple-ios15.0",
  "iphonesimulator_triple": "$simulator_triple",
  "iphonesimulator_python_platform": "$simulator_python_platform",
  "game_boot_sources": "$game_boot_source",
  "game_boot_iphoneos": "$game_boot_device",
  "game_boot_iphonesimulator": "$game_boot_simulator",
  "game_boot_scope": "$game_boot_scope",
  "game_boot_setup_sha256": "$game_boot_setup_sha256",
  "base7_setup_sha256": "$base7_setup_sha256",
  "base7_sources": "$base7_source_status",
  "base7_iphoneos": "$base7_device_status",
  "base7_iphonesimulator": "$base7_simulator_status",
  "base7_link_requirement": "base7 requires selected SDK libz (-lz); no host library paths",
  "status": "$overall",
  "exit_code": $final_rc,
  "entry_exit_code": $incoming_rc,
  "cpython_commit": "$pin",
  "cpython_tree": "$expected_tree",
  "upstream": "$upstream_status",
  "inputs": "$source_status",
  "abi_device": "$abi_device",
  "abi_simulator": "$abi_simulator",
  "host_bootstrap": "$host_status",
  "host_architecture": "$host_machine",
  "host_arch_command": "$host_arch_name",
  "host_binary_architecture": "$host_binary_status",
  "iphoneos_configure_and_static_library": "$device_status",
  "iphonesimulator_configure_and_static_library": "$simulator_status",
  "target_summary": "$target_status",
  "ios_cross_patch": "$target_patch_status",
  "ios_cross_patch_sha256": "$target_patch_sha256",
  "ipv6_configuration": "explicit upstream --enable-ipv6 cross option; SDK compile/link probes retained",
  "ios_entropy_api": "public stdlib.h arc4random_buf; target-only; declaration and link probe required",
  "unverified_runtime": ["iOS interpreter execution", "arc4random_buf runtime and hash randomization", "getaddrinfo and IPv6 socket behavior", "full stdlib and extension modules"],
  "ios_interpreter_pass": false,
  "game_or_android_sources": false,
  "patches_applied": $patches_applied,
  "host_arm64_patch": "$host_patch_status",
  "host_arm64_patch_sha256": "$patch_sha256",
  "signing_or_device_run": false
}
JSON

    # A newly created publish directory is an allowlisted copy, never a wildcard
    # upload of the checkout, host interpreter, library or working directory.
    mkdir "$out/publish" || exit 1
    local payload=(
        RECEIPT.json STATUS.txt COMMANDS.sh COMMAND_STATUS.tsv
        INPUTS.before.sha256 INPUTS.after.sha256 CPYTHON_LICENSE.txt
        HOST_ARM64.patch HOST_PATCH_MANIFEST.json HOST_PATCH.input.sha256
        HOST_PATCH.before.sha256 HOST_PATCH.after.sha256 HOST_PATCH.diff HOST_PATCH.status
        IOS_CROSS.patch TARGET_PATCH_MANIFEST.json TARGET_PATCH.input.sha256
        TARGET_PATCH.before.sha256 TARGET_PATCH.after.sha256 TARGET_PATCH.diff TARGET_PATCH.status
        host-config.log host-pyconfig.h iphoneos-config.log iphoneos-pyconfig.h
        iphonesimulator-config.log iphonesimulator-pyconfig.h
        libraries/iphoneos-libpython2.7.a libraries/iphonesimulator-libpython2.7.a
        abi/target-platform.c abi/verify-target.py
        abi/device-VERIFIED.json abi/simulator-VERIFIED.json
        abi/ios-entropy-api.c
        build-interpreter.mk
        abi/device-predefined.txt abi/device.ll
        abi/simulator-predefined.txt abi/simulator.ll
    )
    if [ "$module_set" != core ]; then
        payload+=(${module_prefix}_SOURCES.expected.sha256 ${module_prefix}_SOURCES.before.sha256 ${module_prefix}_SOURCES.after.sha256
            ${module_prefix}_DEFINITIONS.before.sha256 ${module_prefix}_DEFINITIONS.after.sha256
            ${module_dir}/Setup.local ${module_dir}/zlib-probe.c ${module_dir}/${module_checker})
        if [ "$module_set" = game_boot ]; then payload+=("$module_dir/sdk-api-probe.c"); fi
        for platform in "${selected_sdks[@]}"; do
            payload+=("${module_dir}/$platform-Setup.local" "${module_dir}/$platform-config.c" "${module_dir}/$platform-MODULES.json"
                "${module_dir}/$platform-Setup.before.sha256" "${module_dir}/$platform-Setup.configured.sha256"
                "${module_dir}/$platform-Setup.after.sha256" "${module_dir}/$platform-Setup.final.sha256"
                "${module_dir}/$platform-config.before.sha256" "${module_dir}/$platform-config.after.sha256")
        done
    fi
    payload+=("${curated_logs[@]}")
    local published=()
    for file in "${payload[@]}"; do
        if [ -f "$evidence/$file" ] && [ ! -L "$evidence/$file" ]; then
            mkdir -p "$out/publish/$(dirname "$file")" || exit 1
            cp "$evidence/$file" "$out/publish/$file" || exit 1
            published+=("$file")
        fi
    done
    [ "${#published[@]}" -gt 0 ] || exit 1
    (cd "$out/publish" && shasum -a 256 "${published[@]}" > ARTIFACTS.sha256) || exit 1
    printf 'Diagnostic status: %s; exit=%s; iOS interpreter PASS=false\n' "$overall" "$final_rc"
    printf 'Curated evidence: %s/publish\n' "$out"
    exit "$final_rc"
}
trap 'finalize $?' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

run_capture inputs-before "$root" shasum -a 256 "${inputs[@]}"
[ "$last_rc" -eq 0 ] || die 'Cannot hash the standalone inputs.'
cp "$evidence/logs/inputs-before.log" "$evidence/INPUTS.before.sha256"
run_capture pin-json-commit "$root" plutil -extract commit raw -o - "$root/source/ios/python_probe/UPSTREAM.json"
[ "$last_rc" -eq 0 ] && [ "$(cat "$evidence/logs/pin-json-commit.log")" = "$pin" ] || die 'UPSTREAM.json commit differs from the reviewed pin.'
run_capture pin-json-tree "$root" plutil -extract tree raw -o - "$root/source/ios/python_probe/UPSTREAM.json"
[ "$last_rc" -eq 0 ] && [ "$(cat "$evidence/logs/pin-json-tree.log")" = "$expected_tree" ] || die 'UPSTREAM.json tree differs from the reviewed pin.'

run_capture macos "$root" sw_vers
run_capture machine "$root" uname -m
[ "$last_rc" -eq 0 ] || die 'Cannot measure host architecture.'
host_machine=$(cat "$evidence/logs/machine.log")
case "$host_machine" in arm64|x86_64) ;; *) die 'Native ARM64 or Intel x86_64 macOS host required.' ;; esac
if [ "$simulator_arch" = x86_64 ]; then [ "$host_machine" = x86_64 ] || die 'x86_64 simulator requires Intel host.'; fi
run_capture host-arch "$root" /usr/bin/arch
[ "$last_rc" -eq 0 ] || die 'Cannot measure /usr/bin/arch.'
host_arch_name=$(cat "$evidence/logs/host-arch.log")
# The pinned native Darwin configure maps arch=i386 plus 64-bit long to x86_64.
# Its existing Intel branch is retained by the additive host-arm64 patch.
case "$host_machine:$host_arch_name" in
    arm64:arm64|x86_64:i386) ;;
    *) die 'Host arch names do not match a reviewed native configure branch.' ;;
esac
case "${EXPECTED_HOST_ARCH:-}" in
    '') ;;
    arm64|x86_64) [ "$host_machine" = "$EXPECTED_HOST_ARCH" ] || die 'Runner architecture differs from selected host.' ;;
    *) die 'Invalid expected host architecture.' ;;
esac
run_capture host-long-bit "$root" getconf LONG_BIT
[ "$last_rc" -eq 0 ] && [ "$(cat "$evidence/logs/host-long-bit.log")" = 64 ] || die 'Host requires a 64-bit process.'
run_capture xcode-select "$root" xcode-select -p
run_capture xcode "$root" xcodebuild -version
run_capture git-version "$root" git --version
run_capture make-version "$root" make --version

cat > "$evidence/abi/verify-target.py" <<'ABI_CHECK'
import hashlib, json, pathlib, re, sys
arch, triple, python_platform = sys.argv[1:4]
ir_path, macros_path, config_path, make_path, configure_path, source_path, output_path = map(pathlib.Path, sys.argv[4:])
assert arch in ('arm64', 'x86_64'), 'Unexpected target architecture'
ir = ir_path.read_text(); macros = macros_path.read_text(); config = config_path.read_text()
makefile = make_path.read_text(); configure = configure_path.read_text()
actual_triple = re.search(r'^target triple = "([^"]+)"$', ir, re.M).group(1)
normalize = lambda value: value.replace('ios15.0.0', 'ios15.0')
assert normalize(actual_triple) == triple, 'LLVM IR target triple mismatch'
cpu = r'(__arm64__|__aarch64__)' if arch == 'arm64' else r'__x86_64__'
opposite = r'__x86_64__' if arch == 'arm64' else r'(__arm64__|__aarch64__)'
assert re.search(r'^#define\s+' + cpu + r'\s+', macros, re.M), 'Expected CPU macro missing'
assert not re.search(r'^#define\s+' + opposite + r'\s+', macros, re.M), 'Conflicting CPU macro'
assert re.search(r'^#define\s+__LP64__\s+1\s*$', macros, re.M), 'LP64 macro missing'
fields = ('pointer', 'long', 'long_double', 'size_t', 'fpos_t', 'off_t', 'wchar_t', 'pthread_t', 'va_list')
measured = {}
for kind in ('sizeof', 'alignof'):
    rows = re.findall(r'^@abi_' + kind + r'_(\w+)\s*=\s*[^\n]*?\bconstant i64 ([0-9]+)\b', ir, re.M)
    assert len(rows) == len(fields) and set(k for k,v in rows) == set(fields), 'Incomplete or duplicate ABI measurements'
    measured[kind] = {k:int(v) for k,v in rows}
    assert all(v > 0 for v in measured[kind].values()), 'Invalid ABI value'
assert re.search(r'^@abi_char_bit\s*=\s*[^\n]*?\bconstant i64 8\b', ir, re.M), 'Non-octet target'
mapping = {'pointer':'SIZEOF_VOID_P', 'long':'SIZEOF_LONG', 'long_double':'SIZEOF_LONG_DOUBLE',
           'size_t':'SIZEOF_SIZE_T', 'fpos_t':'SIZEOF_FPOS_T', 'off_t':'SIZEOF_OFF_T',
           'wchar_t':'SIZEOF_WCHAR_T', 'pthread_t':'SIZEOF_PTHREAD_T'}
configured = {}
for field, macro in mapping.items():
    rows = re.findall(r'^#define\s+' + macro + r'\s+([0-9]+)\s*$', config, re.M)
    assert len(rows) == 1, 'Missing or duplicate pyconfig field: ' + macro
    configured[macro] = int(rows[0])
    assert configured[macro] == measured['sizeof'][field], 'ABI/pyconfig mismatch: ' + macro
assert measured['sizeof']['pointer'] == 8 and measured['sizeof']['long'] == 8, 'Expected measured LP64'
assert re.search(r'^checking whether we are cross compiling\.\.\. yes\s*$', configure, re.M), 'Configure was not cross compiling'
assert re.search(r'^_PYTHON_HOST_PLATFORM\s*=\s*' + re.escape(python_platform) + r'\s*$', makefile, re.M), 'Makefile target platform mismatch'
sha = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
proof = {'schema_version':1, 'status':'verified', 'target_arch':arch, 'target_triple':triple,
         'llvm_target_triple':actual_triple, 'python_platform':python_platform, 'cross_compiling':True,
         'measured_sizes':measured['sizeof'], 'measured_alignments':measured['alignof'],
         'pyconfig_sizes':configured, 'measured_only_without_pyconfig_field':['va_list'],
         'input_sha256':{k:sha(p) for k,p in [('abi_ir',ir_path),('predefined',macros_path),
             ('pyconfig',config_path),('makefile',make_path),('configure_stdout',configure_path),('abi_source',source_path)]},
         'runtime_verified':False}
output_path.write_text(json.dumps(proof,indent=2)+'\n')
print('Selected target ABI, pyconfig sizes and cross-Makefile platform verified; no target execution')
ABI_CHECK

# Selected target measurements precede any network/host build action.
for platform in "${selected_targets[@]}"; do
    if [ "$platform" = device ]; then
        sdk=iphoneos
    else
        sdk=iphonesimulator
    fi
    select_target "$sdk"
    if [ "$sdk" = iphoneos ]; then metadata_triple=targets.device; metadata_platform=target_platforms.device
    else metadata_triple="simulator_targets.$simulator_arch.triple"; metadata_platform="simulator_targets.$simulator_arch.python_platform"; fi
    run_capture "$platform-metadata-triple" "$root" plutil -extract "$metadata_triple" raw -o - "$root/source/ios/python_probe/UPSTREAM.json"
    [ "$last_rc" -eq 0 ] && [ "$(cat "$evidence/logs/$platform-metadata-triple.log")" = "$triple" ] || die 'Selected target triple differs from pinned metadata.'
    run_capture "$platform-metadata-platform" "$root" plutil -extract "$metadata_platform" raw -o - "$root/source/ios/python_probe/UPSTREAM.json"
    [ "$last_rc" -eq 0 ] && [ "$(cat "$evidence/logs/$platform-metadata-platform.log")" = "$python_platform" ] || die 'Selected Python platform differs from pinned metadata.'
    if [ "$sdk" = iphonesimulator ]; then
        run_capture "$platform-metadata-host" "$root" plutil -extract "simulator_targets.$simulator_arch.configure_host" raw -o - "$root/source/ios/python_probe/UPSTREAM.json"
        [ "$last_rc" -eq 0 ] && [ "$(cat "$evidence/logs/$platform-metadata-host.log")" = "$target_host" ] || die 'Selected configure host differs from pinned metadata.'
    fi
    ready=yes
    run_capture "$platform-sdk-version" "$root" xcrun --sdk "$sdk" --show-sdk-version
    [ "$last_rc" -eq 0 ] || ready=no
    run_capture "$platform-sdk-path" "$root" xcrun --sdk "$sdk" --show-sdk-path
    sdk_path=$(cat "$evidence/logs/$platform-sdk-path.log")
    [ "$last_rc" -eq 0 ] && [ -d "$sdk_path" ] || ready=no
    run_capture "$platform-clang-path" "$root" xcrun --sdk "$sdk" --find clang
    clang_path=$(cat "$evidence/logs/$platform-clang-path.log")
    [ "$last_rc" -eq 0 ] && [ -x "$clang_path" ] || ready=no
    if [ "$ready" = yes ]; then
        run_capture "$platform-clang-version" "$root" "$clang_path" --version
        [ "$last_rc" -eq 0 ] || ready=no
        grep -q 'Apple clang' "$evidence/logs/$platform-clang-version.log" || ready=no
    fi
    if [ "$ready" = yes ]; then
        if [ "$platform" = device ]; then
            device_sdk=$sdk_path; device_clang=$clang_path; device_ready=yes
        else
            simulator_sdk=$sdk_path; simulator_clang=$clang_path; simulator_ready=yes
        fi
        if [ "$platform" = device ]; then expect_simulator=0; else expect_simulator=1; fi
        cat > "$evidence/abi/target-platform.c" <<'C'
#include <TargetConditionals.h>
#if !defined(__LP64__) || !TARGET_OS_IPHONE || TARGET_OS_MACCATALYST
#error Unexpected Apple target
#endif
#if EXPECT_X86_64
#if !defined(__x86_64__) || !TARGET_OS_SIMULATOR
#error Expected x86_64 iOS Simulator
#endif
#elif !defined(__arm64__)
#error Expected ARM64 Apple target
#endif
#if TARGET_OS_SIMULATOR != EXPECT_SIMULATOR
#error Device/simulator SDK mismatch
#endif
_Static_assert(sizeof(void *) == 8 && sizeof(long) == 8, "Expected LP64 ABI");
int ios_probe_target_platform;
C
        expect_x86_64=0; if [ "$target_arch" = x86_64 ]; then expect_x86_64=1; fi
        run_capture "$platform-sdk-platform" "$root" "$clang_path" -target "$triple" -isysroot "$sdk_path" \
            -std=c11 -DEXPECT_SIMULATOR="$expect_simulator" -DEXPECT_X86_64="$expect_x86_64" -c "$evidence/abi/target-platform.c" -o "$out/$platform-platform.o"
        [ "$last_rc" -eq 0 ] || die 'Selected SDK/triple failed the target platform check.'
        run_capture "$platform-predefined" "$root" "$clang_path" -target "$triple" -isysroot "$sdk_path" -dM -E -x c /dev/null
        macros_rc=$last_rc
        if [ "$macros_rc" -eq 0 ]; then
            cp "$evidence/logs/$platform-predefined.log" "$evidence/abi/$platform-predefined.txt"
        fi
        run_capture "$platform-abi-ir" "$root" "$clang_path" -target "$triple" -isysroot "$sdk_path" -std=c11 -S -emit-llvm \
            "$root/source/ios/python_probe/abi_probe.c" -o "$evidence/abi/$platform.ll"
        if [ "$macros_rc" -eq 0 ] && [ "$last_rc" -eq 0 ] && [ -s "$evidence/abi/$platform.ll" ]; then
            abi_status=measured-not-executed
        else
            abi_status=failed
        fi
    else
        abi_status=toolchain-unavailable
    fi
    if [ "$platform" = device ]; then abi_device=$abi_status; else abi_simulator=$abi_status; fi
done

run_capture upstream-init "$root" git init "$out/upstream"
if [ "$last_rc" -eq 0 ]; then
    run_capture upstream-remote "$root" git -C "$out/upstream" remote add origin "$upstream_repo"
fi
if [ "$last_rc" -eq 0 ]; then
    run_capture upstream-fetch "$root" git -c credential.helper= -C "$out/upstream" fetch --depth=1 origin "$pin"
fi
if [ "$last_rc" -eq 0 ]; then
    run_capture upstream-checkout "$root" git -C "$out/upstream" checkout --detach FETCH_HEAD
fi
if [ "$last_rc" -eq 0 ]; then
    run_capture upstream-head "$root" git -C "$out/upstream" rev-parse HEAD
    if [ "$last_rc" -eq 0 ] && [ "$(cat "$evidence/logs/upstream-head.log")" = "$pin" ]; then
        run_capture upstream-tree "$root" git -C "$out/upstream" rev-parse 'HEAD^{tree}'
        if [ "$last_rc" -eq 0 ] && [ "$(cat "$evidence/logs/upstream-tree.log")" = "$expected_tree" ]; then
            upstream_status=verified
        fi
    fi
fi

if [ "$upstream_status" = verified ]; then
    run_capture upstream-source-objects "$root" git -C "$out/upstream" ls-tree -r --full-tree HEAD
    [ "$last_rc" -eq 0 ] || upstream_status=inventory-failed
else
    upstream_status=fetch-or-pin-failed
fi

if [ "$upstream_status" = verified ]; then
    src="$out/upstream"
    run_capture upstream-pristine-status "$src" git status --porcelain --untracked-files=all
    [ "$last_rc" -eq 0 ] && [ ! -s "$evidence/logs/upstream-pristine-status.log" ] || die 'Upstream must be pristine before the reviewed patch.'
    patch_path="$root/source/ios/python_probe/host-arm64.patch"
    metadata="$root/source/ios/python_probe/UPSTREAM.json"
    [ "$(plutil -extract upstream_patches.0.path raw -o - "$metadata")" = source/ios/python_probe/host-arm64.patch ] || die 'Unexpected patch path.'
    patch_sha256=$(plutil -extract upstream_patches.0.sha256 raw -o - "$metadata")
    [[ "$patch_sha256" =~ ^[0-9a-f]{64}$ ]] || die 'Invalid patch hash.'
    cp "$patch_path" "$evidence/HOST_ARM64.patch"
    cp "$metadata" "$evidence/HOST_PATCH_MANIFEST.json"
    printf '%s  %s\n' "$patch_sha256" "$patch_path" > "$evidence/HOST_PATCH.input.sha256"
    run_capture host-patch-input "$root" shasum -a 256 -c "$evidence/HOST_PATCH.input.sha256"
    [ "$last_rc" -eq 0 ] || die 'Reviewed patch hash mismatch.'
    for phase in before after; do
        : > "$evidence/HOST_PATCH.$phase.sha256"
        for index in 0 1; do
            path=$(plutil -extract "upstream_patches.0.files.$index.path" raw -o - "$metadata")
            case "$index:$path" in 0:configure|1:configure.ac) ;; *) die 'Unexpected patch file allowlist.' ;; esac
            digest=$(plutil -extract "upstream_patches.0.files.$index.${phase}_sha256" raw -o - "$metadata")
            [[ "$digest" =~ ^[0-9a-f]{64}$ ]] || die 'Invalid patched-file hash.'
            printf '%s  %s\n' "$digest" "$path" >> "$evidence/HOST_PATCH.$phase.sha256"
        done
    done
    run_capture host-patch-preimages "$src" shasum -a 256 -c "$evidence/HOST_PATCH.before.sha256"
    [ "$last_rc" -eq 0 ] || die 'Upstream preimage mismatch.'
    run_capture host-patch-check "$src" git apply --check "$patch_path"
    [ "$last_rc" -eq 0 ] || die 'Reviewed patch does not apply.'
    run_capture host-patch-apply "$src" git apply "$patch_path"
    [ "$last_rc" -eq 0 ] || die 'Reviewed patch application failed.'
    patches_applied=true
    host_patch_status=applied-unverified
    run_capture host-patch-postimages "$src" shasum -a 256 -c "$evidence/HOST_PATCH.after.sha256"
    [ "$last_rc" -eq 0 ] || die 'Patched source hash mismatch.'
    run_capture host-patch-diff "$src" git diff --no-ext-diff --binary --full-index
    [ "$last_rc" -eq 0 ] || die 'Cannot record reviewed source diff.'
    cp "$evidence/logs/host-patch-diff.log" "$evidence/HOST_PATCH.diff"
    printf ' M configure\n M configure.ac\n' > "$evidence/HOST_PATCH.status"
    run_capture host-patch-status "$src" git status --porcelain --untracked-files=all
    [ "$last_rc" -eq 0 ] && cmp -s "$evidence/HOST_PATCH.status" "$evidence/logs/host-patch-status.log" || die 'Unexpected patched worktree changes.'
    host_patch_status=applied-verified
    run_capture host-sdk-path "$root" xcrun --sdk macosx --show-sdk-path
    host_sdk=$(cat "$evidence/logs/host-sdk-path.log")
    host_ready=yes
    [ "$last_rc" -eq 0 ] && [ -d "$host_sdk" ] || host_ready=no
    run_capture host-clang-path "$root" xcrun --sdk macosx --find clang
    host_clang=$(cat "$evidence/logs/host-clang-path.log")
    [ "$last_rc" -eq 0 ] && [ -x "$host_clang" ] || host_ready=no
    if [ "$host_ready" = yes ]; then
        run_capture host-clang-version "$root" "$host_clang" --version
        [ "$last_rc" -eq 0 ] || host_ready=no
        grep -q 'Apple clang' "$evidence/logs/host-clang-version.log" || host_ready=no
    fi
    if [ "$host_ready" = yes ]; then
        # Autoconf's header/type probes use CPPFLAGS, not CFLAGS, for clang -E.
        # Keep the same SDK visible during preprocessing and compilation.
        run_capture host-configure "$out/host" env CC="$host_clang" CPPFLAGS="-isysroot $host_sdk" CFLAGS="-isysroot $host_sdk" LDFLAGS="-isysroot $host_sdk" \
            "$src/configure" --without-ensurepip --disable-shared
        if [ "$last_rc" -eq 0 ]; then
            # Configure selects python.exe on case-insensitive macOS volumes.
            # Ask the generated Makefile for its actual interpreter target.
            cat > "$out/host/host-executable.mk" <<'MAKE'
.PHONY: ios-probe-host-executable
ios-probe-host-executable:
	@printf '%s\n' '$(BUILDPYTHON)'
MAKE
            run_capture host-executable-name "$out/host" make -s --no-print-directory -f Makefile -f host-executable.mk ios-probe-host-executable
            [ "$last_rc" -eq 0 ] || die 'Cannot read the configured host executable target.'
            host_executable=$(cat "$evidence/logs/host-executable-name.log")
            case "$host_executable" in python|python.exe) ;; *) die 'Unexpected configured host executable target.' ;; esac
            run_capture host-make "$out/host" make -j2 "$host_executable" Parser/pgen
            if [ "$last_rc" -eq 0 ]; then
                host_python="$out/host/$host_executable"
                [ -f "$host_python" ] && [ -x "$host_python" ] && [ ! -L "$host_python" ] || die 'Configured host executable is not a regular executable file.'
                if verify_host_binaries; then
                    run_capture host-smoke "$out/host" env -u PYTHONHOME -u PYTHONSTARTUP PYTHONPATH="$src/Lib" \
                        "$host_python" -B -S -c 'import sys, codecs, encodings; assert sys.version_info[:3] == (2,7,18); assert codecs.decode("\xc5\x91", "utf-8") == u"\u0151"; print(sys.version); print("host-codecs-ok")'
                    if [ "$last_rc" -eq 0 ]; then host_status=bootstrapped-host-only; else host_status=smoke-failed; fi
                else
                    host_binary_status=architecture-mismatch
                    host_status=architecture-failed
                fi
            else
                host_status=make-failed
            fi
        else
            host_status=configure-failed
        fi
    else
        host_status=toolchain-unavailable
    fi
fi

if [ "$host_status" = bootstrapped-host-only ]; then
    # Apply the target-only patch after the already validated native bootstrap.
    patch_path="$root/source/ios/python_probe/ios-cross.patch"
    [ "$(plutil -extract upstream_patches.1.path raw -o - "$metadata")" = source/ios/python_probe/ios-cross.patch ] || die 'Unexpected target patch path.'
    target_patch_sha256=$(plutil -extract upstream_patches.1.sha256 raw -o - "$metadata")
    [[ "$target_patch_sha256" =~ ^[0-9a-f]{64}$ ]] || die 'Invalid target patch hash.'
    cp "$patch_path" "$evidence/IOS_CROSS.patch"
    cp "$metadata" "$evidence/TARGET_PATCH_MANIFEST.json"
    printf '%s  %s\n' "$target_patch_sha256" "$patch_path" > "$evidence/TARGET_PATCH.input.sha256"
    run_capture target-patch-input "$root" shasum -a 256 -c "$evidence/TARGET_PATCH.input.sha256"
    [ "$last_rc" -eq 0 ] || die 'Target patch hash mismatch.'
    for phase in before after; do
        : > "$evidence/TARGET_PATCH.$phase.sha256"
        for index in 0 1 2 3; do
            path=$(plutil -extract "upstream_patches.1.files.$index.path" raw -o - "$metadata")
            case "$index:$path" in 0:configure|1:configure.ac|2:Python/random.c|3:Modules/posixmodule.c) ;; *) die 'Unexpected target patch file allowlist.' ;; esac
            digest=$(plutil -extract "upstream_patches.1.files.$index.${phase}_sha256" raw -o - "$metadata")
            [[ "$digest" =~ ^[0-9a-f]{64}$ ]] || die 'Invalid target patched-file hash.'
            printf '%s  %s\n' "$digest" "$path" >> "$evidence/TARGET_PATCH.$phase.sha256"
        done
    done
    run_capture target-patch-preimages "$src" shasum -a 256 -c "$evidence/TARGET_PATCH.before.sha256"
    [ "$last_rc" -eq 0 ] || die 'Target preimage mismatch.'
    run_capture target-patch-check "$src" git apply --check "$patch_path"
    [ "$last_rc" -eq 0 ] || die 'Target patch does not apply.'
    run_capture target-patch-apply "$src" git apply "$patch_path"
    [ "$last_rc" -eq 0 ] || die 'Target patch application failed.'
    printf ' M Modules/posixmodule.c\n M Python/random.c\n M configure\n M configure.ac\n' > "$evidence/TARGET_PATCH.status"
    # From here finalize must compare the combined postimage, even on failure.
    final_patch_prefix=TARGET_PATCH
    target_patch_status=applied-unverified
    run_capture target-patch-diff "$src" git diff --no-ext-diff --binary --full-index
    [ "$last_rc" -eq 0 ] || die 'Cannot record combined patch diff.'
    cp "$evidence/logs/target-patch-diff.log" "$evidence/TARGET_PATCH.diff"
    run_capture target-patch-postimages "$src" shasum -a 256 -c "$evidence/TARGET_PATCH.after.sha256"
    [ "$last_rc" -eq 0 ] || die 'Target postimage mismatch.'
    target_patch_status=applied-verified
    run_capture build-triplet "$root" sh "$src/config.guess"
    [ "$last_rc" -eq 0 ] || die 'Cannot identify build machine.'
    build_triplet=$(cat "$evidence/logs/build-triplet.log")
    # Preserve upstream's deferred Make variable expansion and target context.
    # The executable is the measured host BUILDPYTHON (including .exe if needed).
    host_command=$(printf '%q' "$host_python")
    build_python='env -u PYTHONHOME -u PYTHONSTARTUP _PYTHON_PROJECT_BASE="$(abs_builddir)" _PYTHON_HOST_PLATFORM="$(_PYTHON_HOST_PLATFORM)" PYTHONPATH="$(srcdir)/Lib:$(srcdir)/Lib/$(PLATDIR)" '"$host_command"' -B -S'
    cat > "$evidence/build-interpreter.mk" <<'MAKE'
.PHONY: ios-probe-build-interpreter
ios-probe-build-interpreter:
	@$(PYTHON_FOR_BUILD) -c 'import os,sys,sysconfig; assert sys.version_info[:3] == (2,7,18); assert sysconfig.get_platform() == os.environ["EXPECT_PYTHON_PLATFORM"]; print(sys.executable); print(sysconfig.get_platform())'
MAKE
    mkdir "$evidence/libraries"
    cat > "$evidence/abi/ios-entropy-api.c" <<'C'
#include "pyconfig.h"
#include <TargetConditionals.h>
#include <stdlib.h>
#if !TARGET_OS_IOS || TARGET_OS_MACCATALYST
#error This entropy adapter is only for iOS device and simulator
#endif
int main(void)
{
    unsigned char bytes[32];
    void (*fill)(void *, size_t) = arc4random_buf;
    fill(bytes, sizeof(bytes));
    return 0;
}
C
    if [ "$module_set" != core ]; then
        mkdir "$evidence/$module_dir"
        base7_source_status=checking
        cat > "$evidence/${module_prefix}_SOURCES.expected.sha256" <<'HASHES'
463a61e3fce13ed866d90b4ce4717bd89efa5006f2f4d593f30a3aea82f5736d  Modules/mathmodule.c
c346fb7eb01890041b3888e5b53f7bedf534c8c44fe107486cdcbf7f0c582cf0  Modules/_math.c
9d1a830f976c7d0dd064909ebaefd68ae3057a18cf42cf126cc340d19e8244ab  Modules/_math.h
f3904cc1e5cb481518718216e28eebd082c16e870f1468472cd6af0853c027ba  Modules/_struct.c
1e7bcc1fdb7315051443d5a57cfca44a851a9009191844043db32ce663af6380  Modules/binascii.c
e8f0984cf260fb240dfac3766da465921ae0b895f5133375e17b16e41fe82a0c  Modules/_collectionsmodule.c
a4c350104c8680adc5c8ce53a7dfe03a02adf145a6ccb0ed450976533231abfc  Modules/itertoolsmodule.c
dcca38fb95c25941f3b0c85d3b66aba80ad6dc5c7d4b4cf62d9335bda790b2f3  Modules/_functoolsmodule.c
71d4ea1d5a71e2480efe5c932a8f55b6edd06fb60c72ed8fad87f815140ce8b0  Modules/zlibmodule.c
HASHES
        if [ "$module_set" = game_boot ]; then
            cat >> "$evidence/${module_prefix}_SOURCES.expected.sha256" <<'GAME_HASHES'
3e8340b36f73b9cda5177fadcdcf0f19fc4501a095d159ccfbe0674ffe202c66  Modules/timemodule.c
8da7a6885357d350abaf799d47fe83b18f7cb088707fadd0d5828b34d996e471  Modules/_randommodule.c
e1bc9c2166557df0a806964578e600505355063f7cfff0dfe01c6ef3bdfc13a7  Modules/md5module.c
1c0c70d60e25ddfea87eb39bde153c21dba364e6c0946031d9d3bea670c45c8f  Modules/md5.c
4b49f97a888e8abd6b501551646a1b02462a1243c30a0150f90ec1afaa4cff3e  Modules/md5.h
6dc232fef06af6efb9404d9c67daa0b0ab717381dcd47cb56a0385b00c5a82c9  Modules/shamodule.c
5f97a8a8f164b7a960e78bdf076763537c660077fd7859a425d6404dcba9c5df  Modules/sha256module.c
c20058e8bcdeef51f2c3723c7bc207b551417d44ac9c0da9b292494dbb7bfe33  Modules/sha512module.c
e872e9a31451812ef95e971333aa81cc7627c6e30fd76163539c101df1f61b50  Modules/_io/_iomodule.c
6499cbfb9fcfdbf053e2bf54bb5d3ec21e394f35f9afb15d8ae545355bcb796b  Modules/_io/bufferedio.c
7e0e98321aeb3c7b1c64fe8ba639056ff1891c1398738a80365cdf7706c95a1b  Modules/_io/bytesio.c
1177494e6378e9753f097c4ddda9f68108e17c6b9159f7596d5dcc552de92658  Modules/_io/fileio.c
a7a5f8422ddb2582d6113fb198fb088d18c8e74bb8d45cf14350260f22b85e3c  Modules/_io/iobase.c
6ea5042dfc362a040d6d15a2d8e37c3ef53fbe614006380d3ba6715bdf089502  Modules/_io/stringio.c
1fc0cc4ef29d9e53b3771c2967000871ae634ca06fed79d686fbf191683b3d20  Modules/_io/textio.c
f113eda6d17174e5273c7f2a687ae7e47d7cb3cb7d69b5ced71eedd7906969cf  Modules/_io/_iomodule.h
16feb8bf9a8b7bcc5150a0567a88f778eecf448bd69127325d45f6fd55e4df00  Modules/operator.c
1e134c60794934c2ec15859fbc0d4c3d2d166a45f5f8fe655b0ae386e5cf1292  Modules/datetimemodule.c
GAME_HASHES
        fi
        run_capture base7-source-pin "$src" shasum -a 256 -c "$evidence/${module_prefix}_SOURCES.expected.sha256"
        [ "$last_rc" -eq 0 ] || die 'Pinned base7 source hash mismatch.'
        run_capture base7-source-before "$src" shasum -a 256 "${base7_sources[@]}"
        [ "$last_rc" -eq 0 ] || die 'Cannot hash base7 inputs.'
        cp "$evidence/logs/base7-source-before.log" "$evidence/${module_prefix}_SOURCES.before.sha256"
        base7_source_status=verified
        cat > "$evidence/${module_dir}/Setup.local" <<'SETUP'
# Target-only base7; no host Setup modification and no dynamic modules.
*static*
math mathmodule.c _math.c
_struct _struct.c
binascii binascii.c
_collections _collectionsmodule.c
itertools itertoolsmodule.c
_functools _functoolsmodule.c
zlib zlibmodule.c -lz
SETUP
        if [ "$module_set" = game_boot ]; then
            cat >> "$evidence/$module_dir/Setup.local" <<'GAME_SETUP'
# Complete game_boot extension; no shared modules or external crypto library.
time timemodule.c
_random _randommodule.c
_md5 md5module.c md5.c
_sha shamodule.c
_sha256 sha256module.c
_sha512 sha512module.c
_io _io/_iomodule.c _io/bufferedio.c _io/bytesio.c _io/fileio.c _io/iobase.c _io/stringio.c _io/textio.c
operator operator.c
datetime datetimemodule.c
GAME_SETUP
        fi
        base7_setup_sha256=$(shasum -a 256 "$evidence/${module_dir}/Setup.local" | awk '{print $1}')
        cat > "$evidence/${module_dir}/zlib-probe.c" <<'ZLIB'
/* Compiled and linked only; never executed on the host or target. */
#include <TargetConditionals.h>
#include <zlib.h>
#if !TARGET_OS_IOS || TARGET_OS_MACCATALYST
#error This is an iOS device/simulator SDK probe
#endif
#if !defined(ZLIB_VERSION) || !defined(ZLIB_VERNUM)
#error The selected SDK must provide the real zlib public header
#endif
int (*base7_deflate_copy)(z_streamp, z_streamp) = deflateCopy;
int (*base7_inflate_copy)(z_streamp, z_streamp) = inflateCopy;
int main(void)
{
    const Bytef input[4] = {0, 1, 2, 255};
    Bytef compressed[64], restored[4];
    uLongf compressed_size = sizeof(compressed), restored_size = sizeof(restored);
    int result = compress2(compressed, &compressed_size, input, sizeof(input), Z_DEFAULT_COMPRESSION);
    if (result != Z_OK) return result;
    result = uncompress(restored, &restored_size, compressed, compressed_size);
    return result || zlibVersion() == 0 || base7_deflate_copy == 0 || base7_inflate_copy == 0 ||
        crc32(0, input, sizeof(input)) == adler32(0, input, sizeof(input));
}
ZLIB
        cat > "$evidence/${module_dir}/${module_checker}" <<'CHECK'
from __future__ import print_function
# The unchanged minimal host has no _struct; json.decoder imports struct.
import os, re, sys
mode = sys.argv[1]
if mode == 'zlib':
    dependencies = open(sys.argv[2]).read().replace('\\\n', '')
    macros = open(sys.argv[3]).read()
    header = os.path.join(sys.argv[4], 'usr', 'include', 'zlib.h')
    assert header in dependencies and os.path.isfile(header), 'zlib.h is not from the selected SDK'
    for macro in ('ZLIB_VERSION', 'ZLIB_VERNUM', '__APPLE__'):
        assert re.search(r'^#define\s+' + macro + r'\s+', macros, re.M), macro
    expected_arch = sys.argv[5]
    assert expected_arch in ('arm64', 'x86_64'), 'unknown target architecture'
    pattern = r'(__arm64__|__aarch64__)' if expected_arch == 'arm64' else r'__x86_64__'
    assert re.search(r'^#define\s+' + pattern + r'\s+', macros, re.M), 'wrong target architecture'
    print('SDK zlib header/macros verified: ' + header)
elif mode == 'registry':
    text = open(sys.argv[2]).read()
    symbols = open(sys.argv[3]).read()
    rows = re.findall(r'\{\s*"([^"]+)"\s*,\s*([A-Za-z_][A-Za-z0-9_]*|0)\s*\}', text)
    baseline = set('thread signal posix errno pwd _sre _codecs _weakref zipimport _symtable xxsubtype marshal imp _ast __main__ __builtin__ sys exceptions gc _warnings'.split())
    additions = {'math':'initmath', '_struct':'init_struct', 'binascii':'initbinascii',
                 '_collections':'init_collections', 'itertools':'inititertools',
                 '_functools':'init_functools', 'zlib':'initzlib'}
    names = [name for name, function in rows]
    assert len(names) == 27 and set(names) == baseline.union(additions), 'expected exactly baseline20 + base7'
    mapping = dict(rows)
    for name, function in additions.items():
        assert mapping[name] == function, 'wrong init function: ' + name
        assert re.search(r'^\s*[0-9a-fA-F]+\s+T\s+_' + function + r'\s*$', symbols, re.M), 'missing defined init: ' + function
    with open(sys.argv[4], 'w') as output:
        # Every emitted name is already constrained to the fixed allowlist.
        modules = ', '.join('"' + name + '"' for name in sorted(names))
        inits = ', '.join('"_' + name + '"' for name in sorted(additions.values()))
        output.write('{\n  "module_set": "base7", "module_count": 27,\n')
        output.write('  "modules": [' + modules + '],\n')
        output.write('  "required_defined_init_symbols": [' + inits + '],\n')
        output.write('  "runtime_verified": false\n}\n')
    print('Exactly baseline20 + base7 names and seven defined archive init symbols: PASS')
else:
    raise SystemExit('Unknown base7 check mode')
CHECK
        if [ "$module_set" = game_boot ]; then
            cat > "$evidence/$module_dir/sdk-api-probe.c" <<'GAME_SDK'
/* SDK declaration/link check only; never executed. */
#include "pyconfig.h"
#include <TargetConditionals.h>
#include <time.h>
#include <sys/time.h>
#include <sys/select.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <unistd.h>
#include <fcntl.h>
#if !TARGET_OS_IOS || TARGET_OS_MACCATALYST
#error Expected iOS device or simulator
#endif
time_t (*volatile api_time)(time_t *) = time;
struct tm *(*volatile api_localtime)(const time_t *) = localtime;
struct tm *(*volatile api_gmtime)(const time_t *) = gmtime;
time_t (*volatile api_mktime)(struct tm *) = mktime;
size_t (*volatile api_strftime)(char *, size_t, const char *, const struct tm *) = strftime;
int (*volatile api_gettimeofday)(struct timeval *, void *) = gettimeofday;
int (*volatile api_open)(const char *, int, ...) = open;
int (*volatile api_close)(int) = close;
ssize_t (*volatile api_read)(int, void *, size_t) = read;
ssize_t (*volatile api_write)(int, const void *, size_t) = write;
int (*volatile api_fstat)(int, struct stat *) = fstat;
off_t (*volatile api_lseek)(int, off_t, int) = lseek;
int (*volatile api_isatty)(int) = isatty;
#ifdef HAVE_CLOCK
clock_t (*volatile api_clock)(void) = clock;
#endif
#ifdef HAVE_SELECT
int (*volatile api_select)(int, fd_set *, fd_set *, fd_set *, struct timeval *) = select;
#endif
#ifdef HAVE_FTRUNCATE
int (*volatile api_ftruncate)(int, off_t) = ftruncate;
#endif
#ifdef HAVE_TZSET
void (*volatile api_tzset)(void) = tzset;
#endif
int main(void)
{
    return api_time == 0 || api_localtime == 0 || api_gmtime == 0 ||
        api_mktime == 0 || api_strftime == 0 || api_gettimeofday == 0 ||
        api_open == 0 || api_close == 0 || api_read == 0 || api_write == 0 ||
        api_fstat == 0 || api_lseek == 0 || api_isatty == 0;
}
GAME_SDK
            cat > "$evidence/$module_dir/$module_checker" <<'GAME_CHECK'
from __future__ import print_function
# The unchanged minimal host has no _struct; json.decoder imports struct.
import os, re, sys
mode = sys.argv[1]
if mode == 'sdk':
    # Make dependency escaping, using only the already-working minimal host
    # modules. shlex would pull in the unavailable collections wrapper.
    text = open(sys.argv[2]).read().replace('\\\n', ' ')
    deps = [re.sub(r'\\(.)', r'\1', token) for token in re.findall(r'(?:\\.|[^\s])+', text)]
    sdk = os.path.realpath(sys.argv[3])
    root = os.path.realpath(sys.argv[4])
    source = os.path.realpath(sys.argv[5])
    paths = [os.path.realpath(p if os.path.isabs(p) else os.path.join(root, p)) for p in deps[1:]]
    required = ('time.h', 'unistd.h', 'fcntl.h', 'sys/stat.h', 'sys/time.h', 'sys/select.h')
    for header in required:
        assert os.path.join(sdk, 'usr', 'include', header) in paths, 'wrong SDK header: ' + header
    assert os.path.join(root, 'pyconfig.h') in paths, 'missing target pyconfig.h'
    assert source in paths, 'missing own API probe'
    print('Selected SDK time/file declarations verified; target executable not run')
elif mode == 'zlib':
    dependencies = open(sys.argv[2]).read().replace('\\\n', '')
    macros = open(sys.argv[3]).read()
    header = os.path.join(sys.argv[4], 'usr', 'include', 'zlib.h')
    assert header in dependencies and os.path.isfile(header), 'zlib.h is not from the selected SDK'
    for macro in ('ZLIB_VERSION', 'ZLIB_VERNUM', '__APPLE__'):
        assert re.search(r'^#define\s+' + macro + r'\s+', macros, re.M), macro
    expected_arch = sys.argv[5]
    assert expected_arch in ('arm64', 'x86_64'), 'unknown target architecture'
    pattern = r'(__arm64__|__aarch64__)' if expected_arch == 'arm64' else r'__x86_64__'
    assert re.search(r'^#define\s+' + pattern + r'\s+', macros, re.M), 'wrong target architecture'
    print('SDK zlib header/macros verified: ' + header)
elif mode == 'registry':
    text = open(sys.argv[2]).read()
    symbols = open(sys.argv[3]).read()
    rows = re.findall(r'\{\s*"([^"]+)"\s*,\s*([A-Za-z_][A-Za-z0-9_]*|0)\s*\}', text)
    baseline = set('thread signal posix errno pwd _sre _codecs _weakref zipimport _symtable xxsubtype marshal imp _ast __main__ __builtin__ sys exceptions gc _warnings'.split())
    additions = {'math':'initmath', '_struct':'init_struct', 'binascii':'initbinascii',
                 '_collections':'init_collections', 'itertools':'inititertools',
                 '_functools':'init_functools', 'zlib':'initzlib'}
    additions.update({'time':'inittime', '_random':'init_random', '_md5':'init_md5',
                      '_sha':'init_sha', '_sha256':'init_sha256', '_sha512':'init_sha512',
                      '_io':'init_io', 'operator':'initoperator', 'datetime':'initdatetime'})
    names = [name for name, function in rows]
    assert len(names) == 36 and set(names) == baseline.union(additions), 'expected exactly core20 + base7 + game_boot36'
    mapping = dict(rows)
    for name, function in additions.items():
        assert mapping[name] == function, 'wrong init function: ' + name
        assert re.search(r'^\s*[0-9a-fA-F]+\s+T\s+_' + function + r'\s*$', symbols, re.M), 'missing defined init: ' + function
    assert re.search(r'^\s*[0-9a-fA-F]+\s+T\s+__PyTime_DoubleToTimet\s*$', symbols, re.M), 'missing datetime time helper'
    members = open(sys.argv[5]).read().splitlines()
    required_objects = ('timemodule.o', '_randommodule.o', 'md5module.o', 'md5.o',
                        'shamodule.o', 'sha256module.o', 'sha512module.o', '_iomodule.o',
                        'bufferedio.o', 'bytesio.o', 'fileio.o', 'iobase.o', 'stringio.o', 'textio.o', 'operator.o', 'datetimemodule.o')
    for member in required_objects:
        assert members.count(member) == 1, 'missing/duplicate object: ' + member
    with open(sys.argv[4], 'w') as output:
        # Every emitted name is already constrained to the fixed allowlist.
        modules = ', '.join('"' + name + '"' for name in sorted(names))
        inits = ', '.join('"_' + name + '"' for name in sorted(additions.values()))
        output.write('{\n  "module_set": "game_boot", "module_count": 36,\n')
        output.write('  "modules": [' + modules + '],\n')
        output.write('  "required_defined_init_symbols": [' + inits + '],\n')
        output.write('  "runtime_verified": false\n}\n')
    print('Exactly 36 names, 16 addon init definitions and all 16 game_boot objects: PASS')
else:
    raise SystemExit('Unknown game_boot check mode')
GAME_CHECK
        fi
        (cd "$evidence" && shasum -a 256 "${module_definitions[@]}") > "$evidence/${module_prefix}_DEFINITIONS.before.sha256"
    fi
    for platform in "${selected_sdks[@]}"; do
        if [ "$platform" = iphoneos ]; then
            sdk_path=$device_sdk; clang_path=$device_clang; ready=$device_ready
        else
            sdk_path=$simulator_sdk; clang_path=$simulator_clang; ready=$simulator_ready
        fi
        select_target "$platform"
        this_status=toolchain-unavailable
        if [ "$ready" = yes ]; then
            if [ "$module_set" != core ] && ! prepare_base7_target; then
                this_status=base7-prerequisite-failed
                if [ "$platform" = iphoneos ]; then device_status=$this_status; else simulator_status=$this_status; fi
                continue
            fi
            run_capture "$platform-ar-path" "$root" xcrun --sdk "$platform" --find ar
            target_ar=$(cat "$evidence/logs/$platform-ar-path.log")
            [ "$last_rc" -eq 0 ] && [ -x "$target_ar" ] || die 'Target ar unavailable.'
            run_capture "$platform-ranlib-path" "$root" xcrun --sdk "$platform" --find ranlib
            target_ranlib=$(cat "$evidence/logs/$platform-ranlib-path.log")
            [ "$last_rc" -eq 0 ] && [ -x "$target_ranlib" ] || die 'Target ranlib unavailable.'
            # /dev/ptmx and /dev/ptc are deliberately disabled features of this
            # standalone probe, not guessed target filesystem measurements.
            [ "$build_triplet" != "$target_host" ] || die 'Build and target aliases must differ to force cross compilation before any conftest execution.'
            run_capture "$platform-configure" "$out/$platform" env -u MACOSX_DEPLOYMENT_TARGET -u PYTHONHOME \
                PYTHON_FOR_BUILD="$build_python" PYTHON_FOR_REGEN="$host_command -B -S" PYTHON_IOS_PLATFORM="$platform" \
                CC="$clang_path" CPPFLAGS="-target $triple -isysroot $sdk_path" \
                CFLAGS="-target $triple -isysroot $sdk_path" LDFLAGS="-target $triple -isysroot $sdk_path" \
                AR="$target_ar" RANLIB="$target_ranlib" \
                "$src/configure" --build="$build_triplet" --host="$target_host" \
                --without-ensurepip --disable-shared --disable-toolbox-glue --enable-ipv6 \
                ac_cv_file__dev_ptmx=no ac_cv_file__dev_ptc=no
            this_status=configure-failed
            if [ "$last_rc" -eq 0 ]; then
                if [ "$module_set" != core ] && ! check_base7_setup configured; then
                    set_base7_status configure-overwrote-setup
                    this_status=base7-setup-drift
                    if [ "$platform" = iphoneos ]; then device_status=$this_status; else simulator_status=$this_status; fi
                    continue
                fi
                if [ "$module_set" != core ]; then
                    run_capture "$platform-base7-config-before" "$out/$platform" shasum -a 256 Modules/config.c
                    if [ "$last_rc" -ne 0 ]; then
                        set_base7_status config-hash-failed
                        this_status=base7-config-hash-failed
                        if [ "$platform" = iphoneos ]; then device_status=$this_status; else simulator_status=$this_status; fi
                        continue
                    fi
                    cp "$evidence/logs/$platform-base7-config-before.log" "$evidence/${module_dir}/$platform-config.before.sha256"
                fi
                run_capture "$platform-build-interpreter" "$out/$platform" env EXPECT_PYTHON_PLATFORM="$python_platform" \
                    make -s --no-print-directory -f Makefile -f "$evidence/build-interpreter.mk" ios-probe-build-interpreter
                this_status=build-interpreter-failed
                if [ "$last_rc" -eq 0 ]; then
                    if ! verify_target_abi; then
                        this_status=abi-config-or-cross-mode-mismatch
                        if [ "$platform" = iphoneos ]; then device_status=$this_status; else simulator_status=$this_status; fi
                        continue
                    fi
                    # Check the public declaration/type and linked SDK symbol.
                    # This target executable is inspected by the linker only.
                    run_capture "$platform-entropy-api-link" "$out/$platform" "$clang_path" \
                        -target "$triple" -isysroot "$sdk_path" -I. -std=c99 \
                        -Werror=implicit-function-declaration -Werror=incompatible-function-pointer-types \
                        "$evidence/abi/ios-entropy-api.c" -o "$out/$platform/entropy-api-probe"
                    this_status=entropy-api-link-failed
                    if [ "$last_rc" -eq 0 ]; then
                        if [ "$module_set" = game_boot ] && ! check_game_boot_sdk; then
                            this_status=game-boot-sdk-api-failed
                            if [ "$platform" = iphoneos ]; then device_status=$this_status; else simulator_status=$this_status; fi
                            continue
                        fi
                        # Build only the core archive: no target interpreter or
                        # shared extensions are run and no source is regenerated.
                        # Keep independent compiler errors from this one R2 attempt.
                        run_capture "$platform-static-library" "$out/$platform" make -k -j2 libpython2.7.a \
                            "PGEN=$out/host/Parser/pgen" "PYTHON_FOR_REGEN=$host_command -B -S"
                        this_status=static-library-failed
                        if [ "$last_rc" -eq 0 ]; then
                            archive="$out/$platform/libpython2.7.a"
                            [ -f "$archive" ] && [ ! -L "$archive" ] || die 'Missing target archive.'
                            run_capture "$platform-archive-members" "$root" "$target_ar" -t "$archive"
                            [ "$last_rc" -eq 0 ] || die 'Cannot inspect archive members.'
                            run_capture "$platform-archive-architecture" "$root" xcrun lipo -archs "$archive"
                            [ "$last_rc" -eq 0 ] && [ "$(cat "$evidence/logs/$platform-archive-architecture.log")" = "$target_arch" ] || die 'Archive does not match the selected architecture.'
                            run_capture "$platform-archive-load-commands" "$root" xcrun otool -l "$archive"
                            [ "$last_rc" -eq 0 ] || die 'Cannot inspect archive load commands.'
                            run_capture "$platform-archive-platform-check" "$out/host" env -u PYTHONHOME PYTHONPATH="$src/Lib" \
                                "$host_python" -B -S -c 'import re,sys; text=open(sys.argv[1]).read(); members=[x for x in open(sys.argv[2]).read().splitlines() if x and not x.startswith("__.SYMDEF")]; blocks=re.findall(r"cmd LC_BUILD_VERSION\s+(.*?)(?=Load command|\Z)",text,re.S); assert len(blocks)==len(members)>0,(len(blocks),len(members)); assert not re.search(r"cmd LC_VERSION_MIN_",text); expected=int(sys.argv[3]); assert all(re.search(r"platform\s+%s\s"%expected,b) and re.search(r"minos\s+15\.0(?:\.0)?\s",b) for b in blocks); print("selected-static-platform-ok: %d members"%len(members))' \
                                "$evidence/logs/$platform-archive-load-commands.log" "$evidence/logs/$platform-archive-members.log" "$expected_platform_number"
                            [ "$last_rc" -eq 0 ] || die 'Archive platform/minimum-OS mismatch.'
                            if [ "$module_set" = core ] || verify_base7_archive; then
                                cp "$archive" "$evidence/libraries/$platform-libpython2.7.a"
                                this_status=static-library-verified-not-executed
                            else
                                this_status=base7-module-verification-failed
                            fi
                        fi
                    fi
                fi
            fi
        fi
        if [ "$platform" = iphoneos ]; then device_status=$this_status; else simulator_status=$this_status; fi
    done
fi

requested_abi_ok=yes
requested_libraries_ok=yes
for selected_sdk in "${selected_sdks[@]}"; do
    if [ "$selected_sdk" = iphoneos ]; then selected_abi=$abi_device; selected_library=$device_status
    else selected_abi=$abi_simulator; selected_library=$simulator_status; fi
    [ "$selected_abi" = measured-not-executed ] || requested_abi_ok=no
    [ "$selected_library" = static-library-verified-not-executed ] || requested_libraries_ok=no
done
if [ "$requested_abi_ok" != yes ]; then
    overall=abi-measurement-failed
elif [ "$upstream_status" != verified ]; then
    overall=upstream-fetch-or-pin-failed
elif [ "$host_status" != bootstrapped-host-only ]; then
    overall=host-bootstrap-failed
elif [ "$requested_libraries_ok" = yes ]; then
    if [ "$target" = both ]; then target_status=both-static-libraries-verified-not-executed
    else target_status="$target-static-library-verified-not-executed"; fi
    overall=static-libraries-verified-not-executed
    exit 0
else
    target_status=one-or-both-targets-failed
    overall=target-configure-or-static-library-failed
fi
exit 1

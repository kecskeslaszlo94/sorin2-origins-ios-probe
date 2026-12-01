#!/bin/bash
# Public miniaudio 0.11.22 mobile CoreAudio probe only. No signing, installation or execution.
set -euo pipefail
export LC_ALL=C
if [ "$#" -eq 1 ] && { [ "$1" = --help ] || [ "$1" = -h ]; }; then
    printf '%s\n' 'Usage: bash tools/ios/build_miniaudio_probe.sh --run-id ID' \
      'macOS/full Xcode required. Downloads two hash-pinned public miniaudio files.' \
      'Builds and links ARM64 iOS + iOS Simulator; never runs either executable.'
    exit 0
fi
[ "$#" -eq 2 ] && [ "$1" = --run-id ] || { echo 'Expected --run-id ID' >&2; exit 2; }
case "$2" in ''|*[!A-Za-z0-9._-]*|.|..) echo 'Unsafe run ID' >&2; exit 2 ;; esac
[ "$(uname -s)" = Darwin ] || { echo 'Full macOS/Xcode required' >&2; exit 2; }
[ "$(uname -m)" = x86_64 ] || { echo 'Intel macOS host required' >&2; exit 2; }
command -v python3 >/dev/null
root=$(cd "$(dirname "$0")/../.." && pwd -P)
python3 - "$root" "$2" <<'PY'
import hashlib, json, os, pathlib, shlex, shutil, signal, struct, subprocess, sys, time

ROOT = pathlib.Path(sys.argv[1]).resolve()
RUN_ID = sys.argv[2]
URL_BASE = "https://raw.githubusercontent.com/mackron/miniaudio/350784a9467a79d0fa65802132668e5afbcf3777/"
UPSTREAM_COMMIT = "350784a9467a79d0fa65802132668e5afbcf3777"
PINS = {
    "miniaudio.h": "9019743287e443c55e5737a7297f38e5e358561701d6db2d905afb114390c410",
    "LICENSE": "457f1b500e0adf6bc059edddfa78a2f62012e7c3bb43476c20e0bd23b25ba0eb",
}
GIT_BLOBS = {"miniaudio.h": "c74bebeb3c725c898e4e3502e917a017799b0dca",
             "LICENSE": "2f9423addfe68aa01449ba885d56d832f04b5e8e"}
APIS = ("ma_context_init", "ma_context_uninit", "ma_device_config_init", "ma_device_init",
        "ma_device_is_started", "ma_device_start", "ma_device_stop", "ma_device_uninit",
        "ma_decoder_config_init", "ma_decoder_init", "ma_decoder_init_memory",
        "ma_decoder_read_pcm_frames", "ma_decoder_seek_to_pcm_frame", "ma_decoder_uninit",
        "ma_pcm_rb_init", "ma_pcm_rb_acquire_read", "ma_pcm_rb_acquire_write",
        "ma_pcm_rb_commit_read", "ma_pcm_rb_commit_write", "ma_pcm_rb_available_read",
        "ma_pcm_rb_available_write", "ma_pcm_rb_reset", "ma_pcm_rb_uninit")
INPUTS = ("source/ios/native_deps_probe/miniaudio_api_probe.mm",
          "tools/ios/build_miniaudio_probe.sh", "workflow/ios-miniaudio-probe.yml")
STOP = ROOT / "work/20261201_port_progress/OVERNIGHT_STOP_20261201.json"
deadline = time.monotonic() + 900
out = ROOT / "build/miniaudio_probe" / RUN_ID
for path in (ROOT / "build", out.parent, out):
    if path.is_symlink():
        raise SystemExit("Symlink output path rejected")
if out.exists():
    raise SystemExit("Output exists; preserve the earlier evidence")
if STOP.exists():
    raise SystemExit("Stop marker present")
out.mkdir(parents=True)
publish = out / "publish"
publish.mkdir()
logs = publish / "logs"
logs.mkdir()
vendor = out / "vendor"
receipt = {
    "schema": 1, "status": "incomplete", "runtime_executed": False,
    "explicit_signing_performed": False, "game_compatibility": "not established",
    "source_commit": os.environ.get("GITHUB_SHA"), "upstream_commit": UPSTREAM_COMMIT,
    "upstream_url": URL_BASE, "vendor_pins": PINS, "vendor_git_blobs": GIT_BLOBS,
    "version": "0.11.22", "required_apis": APIS, "targets": {},
    "backend": "mobile CoreAudio only; no null/Android fallback",
    "limits": "Compile/link only. No sound, microphone, audio session or target execution."
}
commands = []
before = {}
vendor_before = {}

def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def write_json(path, value):
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n", encoding="utf-8")

def input_paths():
    # Local work area keeps templates in tools/ios. Publication installs the
    # workflow one level above ios_port, at this exact known repository path.
    # Artifact/manifest labels never contain '..' or hidden path components.
    result = {rel: ROOT / rel for rel in INPUTS[:2]}
    candidates = (ROOT.parent / ".github/workflows/ios-miniaudio-probe.yml",
                  ROOT / "tools/ios/github-actions-miniaudio-probe.yml")
    existing = []
    for path in candidates:
        for parent in path.parents:
            if parent == ROOT.parent:
                break
            if parent.is_symlink():
                raise RuntimeError("Symlinked workflow parent")
        if path.is_symlink():
            raise RuntimeError("Symlinked workflow input")
        if path.is_file():
            existing.append(path)
    if not existing:
        raise RuntimeError("Workflow missing from both known local/CI paths")
    if len({sha(path) for path in existing}) != 1:
        raise RuntimeError("Conflicting local/CI workflow inputs")
    result[INPUTS[2]] = existing[0]
    return result

def source_hashes():
    result = {}
    for rel, path in input_paths().items():
        if not path.is_file() or path.is_symlink():
            raise RuntimeError("Missing or symlinked own source: " + rel)
        result[rel] = sha(path)
    return result

def manifest(path, values):
    path.write_text("".join(h + "  " + p + "\n" for p, h in sorted(values.items())),
                    encoding="utf-8")

def guard():
    if STOP.exists():
        raise RuntimeError("Stop marker present")
    if time.monotonic() >= deadline:
        raise RuntimeError("900 second probe budget exhausted")

def run(args, label, timeout=120):
    guard()
    args = [str(x) for x in args]
    commands.append({"label": label, "argv": args})
    write_json(publish / "COMMANDS.json", commands)
    remaining = max(1, min(timeout, deadline - time.monotonic()))
    process = subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                               stderr=subprocess.PIPE, start_new_session=True)
    try:
        stdout, stderr = process.communicate(timeout=remaining)
    except subprocess.TimeoutExpired as exc:
        os.killpg(process.pid, signal.SIGKILL)
        stdout, stderr = process.communicate()
        (logs / (label + ".stdout")).write_bytes(stdout)
        (logs / (label + ".stderr")).write_bytes(stderr)
        raise RuntimeError(label + " timed out") from exc
    (logs / (label + ".stdout")).write_bytes(stdout)
    (logs / (label + ".stderr")).write_bytes(stderr)
    commands[-1]["exit_code"] = process.returncode
    write_json(publish / "COMMANDS.json", commands)
    if process.returncode:
        raise RuntimeError(label + " exited " + str(process.returncode))
    return stdout.decode("utf-8", errors="strict").strip()

def check_dependencies(depfile, sdk, resource):
    text = depfile.read_text().replace("\\\n", " ")
    tokens = shlex.split(text)
    if not tokens or tokens[0] != "dependency-target:":
        raise RuntimeError("Unexpected dependency-file format")
    allowed_vendor = {str((vendor / rel).resolve()) for rel in PINS}
    own = str((ROOT / INPUTS[0]).resolve())
    roots = (sdk.resolve(), resource.resolve())
    verified = []
    for token in tokens[1:]:
        path = pathlib.Path(token).resolve()
        name = str(path)
        if name != own and name not in allowed_vendor and not any(
                path == base or base in path.parents for base in roots):
            raise RuntimeError("Unapproved compiler dependency: " + name)
        verified.append(name)
    return verified

def macho(data, platform, filetype):
    if len(data) < 32 or struct.unpack_from("<I", data)[0] != 0xfeedfacf:
        raise RuntimeError("Expected thin little-endian Mach-O64")
    magic, cpu, subtype, kind, ncmds, sizeofcmds, flags, reserved = struct.unpack_from("<8I", data)
    if cpu != 0x0100000c or kind != filetype:
        raise RuntimeError("Unexpected Mach-O CPU/file type")
    pos, builds, dylibs = 32, [], []
    for _ in range(ncmds):
        if pos + 8 > 32 + sizeofcmds or pos + 8 > len(data):
            raise RuntimeError("Truncated load command")
        cmd, size = struct.unpack_from("<II", data, pos)
        if size < 8 or pos + size > len(data) or pos + size > 32 + sizeofcmds:
            raise RuntimeError("Invalid load command")
        if cmd == 0x32:
            plat, minimum, sdk, ntools = struct.unpack_from("<4I", data, pos + 8)
            builds.append({"platform": plat, "minos": minimum, "sdk": sdk})
        if cmd == 0x1d:
            raise RuntimeError("Unexpected code signature")
        if cmd in (0xc, 0x80000018, 0x8000001f, 0x80000023):
            offset = struct.unpack_from("<I", data, pos + 8)[0]
            if offset < 8 or offset >= size:
                raise RuntimeError("Invalid dylib name offset")
            dylibs.append(data[pos + offset:pos + size].split(b"\0", 1)[0].decode())
        pos += size
    if pos != 32 + sizeofcmds:
        raise RuntimeError("Load command size/count mismatch")
    if len(builds) != 1 or builds[0]["platform"] != platform or builds[0]["minos"] != 0x00120000:
        raise RuntimeError("Wrong/missing target platform or minOS 18.0")
    allowed = {"/usr/lib/libSystem.B.dylib", "/usr/lib/libc++.1.dylib", "/usr/lib/libobjc.A.dylib"}
    allowed.update("/System/Library/Frameworks/" + name + ".framework/" + name
                   for name in ("AVFoundation", "AVFAudio", "AudioToolbox", "CoreFoundation", "Foundation"))
    if not set(dylibs).issubset(allowed):
        raise RuntimeError("Unexpected dynamic library dependency")
    return {"cpu": "arm64", "filetype": kind, "build": builds[0], "dylibs": dylibs}

def audit_archive(path, platform):
    data = path.read_bytes()
    if not data.startswith(b"!<arch>\n"):
        raise RuntimeError("Expected static ar archive")
    pos, members = 8, {}
    while pos < len(data):
        header = data[pos:pos + 60]
        if len(header) != 60 or header[58:60] != b"\x60\n":
            raise RuntimeError("Invalid ar header")
        size = int(header[48:58].decode().strip())
        rawname = header[:16].decode().strip()
        payload = data[pos + 60:pos + 60 + size]
        if len(payload) != size:
            raise RuntimeError("Truncated ar member")
        if rawname.startswith("#1/"):
            length = int(rawname[3:])
            name = payload[:length].rstrip(b"\0").decode()
            payload = payload[length:]
        else:
            name = rawname.rstrip("/")
        if not name.startswith("__.SYMDEF") and name not in ("", "/"):
            if name in members:
                raise RuntimeError("Duplicate object")
            members[name] = macho(payload, platform, 1)
        pos += 60 + size + size % 2
    if set(members) != {"miniaudio_impl.o"}:
        raise RuntimeError("Archive object allowlist mismatch")
    return members

try:
    before = source_hashes()
    manifest(publish / "SOURCES.before.sha256", before)
    locations = input_paths()
    write_json(publish / "SOURCE_LOCATIONS.json", {rel: str(path) for rel, path in locations.items()})
    for rel, path in locations.items():
        dest = publish / "own_source" / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(path, dest)
    receipt["host"] = run(["uname", "-m"], "host")
    if receipt["host"] != "x86_64":
        raise RuntimeError("Intel host required; both iOS targets remain ARM64")
    receipt["xcode"] = run(["xcodebuild", "-version"], "xcode")
    receipt["xcode_select_dir"] = run(["xcode-select", "-p"], "developer-dir")
    vendor.mkdir()
    for name in PINS:
        run(["curl", "--fail", "--location", "--proto", "=https", "--proto-redir", "=https",
             "--max-redirs", "3", "--connect-timeout", "20", "--max-time", "120",
             "--output", vendor / name, URL_BASE + name], "download-" + name, 125)
        data = (vendor / name).read_bytes()
        blob = hashlib.sha1(b"blob " + str(len(data)).encode() + b"\0" + data).hexdigest()
        if sha(vendor / name) != PINS[name] or blob != GIT_BLOBS[name]:
            raise RuntimeError("Pinned upstream bytes mismatch: " + name)
    vendor_before = {name: sha(vendor / name) for name in PINS}
    manifest(publish / "VENDOR.before.sha256", vendor_before)
    (publish / "include").mkdir()
    shutil.copyfile(vendor / "miniaudio.h", publish / "include/miniaudio.h")
    shutil.copyfile(vendor / "LICENSE", publish / "LICENSE")
    source = ROOT / INPUTS[0]
    for target, sdkname, triple, platform in (
            ("device", "iphoneos", "arm64-apple-ios18.0", 2),
            ("simulator", "iphonesimulator", "arm64-apple-ios18.0-simulator", 7)):
        guard()
        dest, objdir = publish / target, out / target
        dest.mkdir()
        objdir.mkdir()
        sdk = pathlib.Path(run(["xcrun", "--sdk", sdkname, "--show-sdk-path"], target + "-sdk"))
        sdk_version = run(["xcrun", "--sdk", sdkname, "--show-sdk-version"], target + "-sdk-version")
        clang = run(["xcrun", "--sdk", sdkname, "--find", "clang++"], target + "-clang")
        ar = run(["xcrun", "--sdk", sdkname, "--find", "ar"], target + "-ar")
        nm = run(["xcrun", "--sdk", sdkname, "--find", "nm"], target + "-nm")
        resource = pathlib.Path(run([clang, "-print-resource-dir"], target + "-resource"))
        version = run([clang, "--version"], target + "-clang-version")
        if "Apple clang" not in version or not sdk.is_dir():
            raise RuntimeError("Expected Apple clang and installed SDK")
        common = [clang, "-target", triple, "-isysroot", str(sdk), "-x", "objective-c++",
                  "-std=c++14", "-O2", "-fno-lto", "-fobjc-arc", "-I", str(vendor)]
        impl, dep = dest / "miniaudio_impl.o", objdir / "implementation.d"
        run(common + ["-DORIGINS_MINIAUDIO_LIBRARY=1", "-MD", "-MF", dep, "-MT", "dependency-target",
                      "-c", source, "-o", impl], target + "-implementation", 240)
        dependencies = {"implementation": check_dependencies(dep, sdk, resource)}
        headers = dependencies["implementation"]
        if (not any(p.endswith("/AVAudioSession.h") for p in headers) or
            not any("/AudioToolbox.framework/" in p for p in headers) or
            not any("/CoreFoundation.framework/" in p for p in headers)):
            raise RuntimeError("Actual mobile CoreAudio/AVAudioSession SDK headers missing")
        macros = run(common + ["-DORIGINS_MINIAUDIO_LIBRARY=1", "-E", "-dM", source], target + "-macros", 120)
        names = {line.split()[1] for line in macros.splitlines() if line.startswith("#define ")}
        required_macros = {"MA_HAS_COREAUDIO", "MA_APPLE_MOBILE", "MA_NO_RUNTIME_LINKING",
                           "MA_NO_ENCODING", "MA_NO_FLAC", "MA_NO_GENERATION",
                           "MA_NO_RESOURCE_MANAGER", "MA_NO_NODE_GRAPH", "MA_NO_ENGINE"}
        if not required_macros.issubset(names) or names.intersection(
                {"MA_HAS_NULL", "MA_HAS_AAUDIO", "MA_HAS_OPENSL", "MA_APPLE_DESKTOP", "MA_NO_DEVICE_IO"}):
            raise RuntimeError("Unexpected backend or feature configuration")
        library = dest / "libminiaudio.a"
        run([ar, "rcs", library, impl], target + "-archive")
        members = audit_archive(library, platform)
        defined = run([nm, "-g", "-U", library], target + "-defined-symbols")
        defined_names = {line.split()[-1] for line in defined.splitlines() if line.split()}
        if not {"_" + name for name in APIS}.issubset(defined_names) or "_main" in defined_names:
            raise RuntimeError("Library API coverage or main exclusion failed")
        undefined = run([nm, "-u", impl], target + "-undefined-symbols")
        undefined_names = {line.split()[-1] for line in undefined.splitlines() if line.split()}
        if not {"_OBJC_CLASS_$_AVAudioSession", "_AudioComponentFindNext", "_CFRelease"}.issubset(undefined_names):
            raise RuntimeError("Real AVAudioSession/AudioToolbox/CoreFoundation imports missing")
        if undefined_names.intersection({"_dlopen", "_dlsym"}):
            raise RuntimeError("Unexpected runtime dynamic linking")
        probe, probe_dep = dest / "miniaudio_api_probe.o", objdir / "probe.d"
        run(common + ["-Wall", "-Wextra", "-Werror", "-MD", "-MF", probe_dep,
                      "-MT", "dependency-target", "-c", source, "-o", probe], target + "-probe-compile")
        dependencies["api_probe"] = check_dependencies(probe_dep, sdk, resource)
        smoke = dest / "miniaudio-api-link"
        frameworks = ["AVFoundation", "AudioToolbox", "CoreFoundation", "Foundation"]
        link_flags = [flag for name in frameworks for flag in ("-framework", name)]
        run([clang, "-target", triple, "-isysroot", sdk, probe, library] + link_flags +
            ["-Wl,-undefined,error", "-Wl,-no_adhoc_codesign", "-o", smoke], target + "-probe-link")
        binary = macho(smoke.read_bytes(), platform, 2)
        sdk_parts = [int(x) for x in sdk_version.split(".")]
        sdk_parts += [0] * (3 - len(sdk_parts))
        sdk_code = (sdk_parts[0] << 16) | (sdk_parts[1] << 8) | sdk_parts[2]
        object_audits = [*members.values(), macho(probe.read_bytes(), platform, 1)]
        if any(item["build"]["sdk"] != sdk_code for item in [*object_audits, binary]):
            raise RuntimeError("Mach-O SDK metadata differs from selected SDK")
        needed = {"/System/Library/Frameworks/" + n + ".framework/" + n for n in frameworks[:3]}
        if not needed.issubset(set(binary["dylibs"])):
            raise RuntimeError("Expected framework dependency missing")
        linked_undefined = run([nm, "-u", smoke], target + "-linked-undefined-symbols")
        if any(line.split()[-1].startswith("_ma_") for line in linked_undefined.splitlines() if line.split()):
            raise RuntimeError("Unresolved miniaudio API after link")
        write_json(dest / "MACHO.json", {"archive_members": members, "api_object": object_audits[-1], "executable": binary})
        write_json(dest / "DEPENDENCIES.json", dependencies)
        receipt["targets"][target] = {"status": "compile_link_pass", "triple": triple,
             "sdk_path": str(sdk), "sdk_version": sdk_version, "clang_version": version,
             "library_sha256": sha(library), "object_sha256": sha(impl), "api_link_sha256": sha(smoke),
             "frameworks": frameworks, "actual_dependencies": binary["dylibs"]}
    receipt["status"] = "compile_link_pass_both_targets"
except Exception as exc:
    receipt["status"] = "failed"
    receipt["error"] = str(exc)
    print("miniaudio probe failed: " + str(exc), file=sys.stderr)
finally:
    try:
        after = source_hashes()
        manifest(publish / "SOURCES.after.sha256", after)
        if before and before != after:
            receipt["status"], receipt["error"] = "failed", "Own source changed during probe"
        if vendor_before:
            vendor_after = {rel: sha(vendor / rel) for rel in PINS}
            manifest(publish / "VENDOR.after.sha256", vendor_after)
            if vendor_before != vendor_after:
                receipt["status"], receipt["error"] = "failed", "Vendor source changed during probe"
    except Exception as exc:
        receipt["status"], receipt["error"] = "failed", "Final source audit: " + str(exc)
    write_json(publish / "BUILD_RECEIPT.json", receipt)
    values = {str(path.relative_to(publish)): sha(path)
              for path in publish.rglob("*") if path.is_file() and path.name != "ARTIFACTS.sha256"}
    manifest(publish / "ARTIFACTS.sha256", values)
print(receipt["status"] + "; no target executable was run")
sys.exit(0 if receipt["status"] == "compile_link_pass_both_targets" else 1)
PY

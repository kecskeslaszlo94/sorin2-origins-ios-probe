#!/bin/bash
# Public GIFLIB 5.2.2 eight-unit static library only. No signing, installation or execution.
set -euo pipefail
export LC_ALL=C
if [ "$#" -eq 1 ] && { [ "$1" = --help ] || [ "$1" = -h ]; }; then
    printf '%s\n' 'Usage: bash tools/ios/build_gif_probe.sh --run-id ID' \
      'macOS/full Xcode required. Downloads one hash-pinned public GIFLIB release.' \
      'Builds and links ARM64 iOS + iOS Simulator; never runs either executable.'
    exit 0
fi
[ "$#" -eq 2 ] && [ "$1" = --run-id ] || { echo 'Expected --run-id ID' >&2; exit 2; }
case "$2" in ''|*[!A-Za-z0-9._-]*|.|..) echo 'Unsafe run ID' >&2; exit 2 ;; esac
[ "$(uname -s)" = Darwin ] || { echo 'Full macOS/Xcode required' >&2; exit 2; }
command -v python3 >/dev/null
root=$(cd "$(dirname "$0")/../.." && pwd -P)
python3 - "$root" "$2" <<'PY'
import hashlib, json, os, pathlib, shlex, shutil, signal, struct, subprocess, sys, tarfile, time

ROOT = pathlib.Path(sys.argv[1]).resolve()
RUN_ID = sys.argv[2]
URL = "https://downloads.sourceforge.net/project/giflib/giflib-5.x/giflib-5.2.2.tar.gz"
SHA256 = "be7ffbd057cadebe2aa144542fd90c6838c6a083b5e8a9048b8ee3b66b29d5fb"
# Official release: all selected files are checked by SHA-256 before use.
PINS = {'COPYING': '0c9b7990ecdca88b676db232c226548ac408b279f550d424d996f0d83591dd8e', 'dgif_lib.c': '57a46b88ae3442056f4c6f639d77ff35acbd366b7a5c507089fa410ed0ba22d5', 'egif_lib.c': 'cc71bdbdd677502d648e8d49d745a9b90dccc1bb080b602ee248bc8a64ae2118', 'gif_err.c': '5e95585c5416b9d0c98f4be96a1b024addacd84e92bcf3ed86a675b5245d58ca', 'gif_font.c': '96d9475a1fc66ceb89e8c31dc4b28ddae4e405383328c93ebbf0e34489491b9a', 'gif_hash.c': '7e313842b8826e4ad6c10c2b23bda10f89cc712519cf767cfabdb1bf8376e9af', 'gif_hash.h': 'dbd6ba7c1bf7ef6ead6aaf4ba7149cb82964186e5cf88ccd4580aaa44891b75c', 'gif_lib.h': '153c9b429d0be6799ad655e6bbea0ed89ecf5a9ecf94d439d5d992bd4adc0c72', 'gif_lib_private.h': '242a041a249c7c4897aa5c3fff64d52fd8c75e8b25f73ea9d8c7268d78833d64', 'gifalloc.c': '0e48bc6537abb01b5186d658d85cbeb3ef27e02464419f83e3c8a43721a3c74b', 'openbsd-reallocarray.c': 'd3b7f4fc3d9ae4e207829d6148443879829988bef2a63843fc60b6ad83d4f01e', 'quantize.c': '45e65d2171b2b81856d88650a2ebdb26319845f36a9c0f78590690683e7d41f6', 'Makefile': '2518a392fe024ce5c0c05edac05575c669abb289fbb0dcaa35d2bb9e3b72e15d'}
UNITS = ('dgif_lib.c', 'egif_lib.c', 'gif_err.c', 'gif_hash.c', 'gifalloc.c', 'gif_font.c', 'openbsd-reallocarray.c', 'quantize.c')
INPUTS = ("source/ios/native_deps_probe/gif_api_probe.c",
          "tools/ios/build_gif_probe.sh", "workflow/ios-gif-probe.yml")
STOP = ROOT / "work/20261201_port_progress/OVERNIGHT_STOP_20261201.json"
deadline = time.monotonic() + 900
out = ROOT / "build/gif_probe" / RUN_ID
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
    "signed": False, "game_compatibility": "not established",
    "source_commit": os.environ.get("GITHUB_SHA"),
    "source_url": URL, "source_sha256": SHA256,
    "source_units": list(UNITS), "targets": {},
    "excluded": "All other vendor units and the private/old Extern header; no game source",
    "source_basis": "Official Makefile SOURCES seven units plus public quantize.c from USOURCES",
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
    candidates = (ROOT.parent / ".github/workflows/ios-gif-probe.yml",
                  ROOT / "tools/ios/github-actions-gif-probe.yml")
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
    command_deadline = time.monotonic() + remaining
    try:
        while True:
            guard()
            if time.monotonic() >= command_deadline:
                raise RuntimeError(label + " timed out")
            try:
                stdout, stderr = process.communicate(timeout=0.2)
                break
            except subprocess.TimeoutExpired:
                pass
    except BaseException:
        if process.poll() is None:
            os.killpg(process.pid, signal.SIGKILL)
        stdout, stderr = process.communicate()
        (logs / (label + ".stdout")).write_bytes(stdout)
        (logs / (label + ".stderr")).write_bytes(stderr)
        raise
    (logs / (label + ".stdout")).write_bytes(stdout)
    (logs / (label + ".stderr")).write_bytes(stderr)
    if process.returncode:
        raise RuntimeError(label + " exited " + str(process.returncode))
    return stdout.decode("utf-8", errors="strict").strip()

def extract_subset(archive):
    # Audit every member first; only exact allowlisted source files are written.
    found, names, total = {}, set(), 0
    with tarfile.open(archive, "r:gz") as tar:
        for member in tar.getmembers():
            path = pathlib.PurePosixPath(member.name)
            if (not member.name or "\\" in member.name or path.is_absolute() or
                ".." in path.parts or path.parts[0] != "giflib-5.2.2" or
                member.name in names or not (member.isdir() or member.isfile())):
                raise RuntimeError("Unsafe/duplicate/non-regular tar member")
            names.add(member.name)
            if member.size < 0 or member.size > 32 * 1024 * 1024:
                raise RuntimeError("Oversized tar member")
            total += member.size
            if total > 64 * 1024 * 1024:
                raise RuntimeError("Archive expanded-size limit")
            rel = "/".join(path.parts[1:])
            if member.isfile() and rel in PINS:
                stream = tar.extractfile(member)
                data = stream.read()
                if hashlib.sha256(data).hexdigest() != PINS[rel]:
                    raise RuntimeError("Vendor preimage mismatch: " + rel)
                found[rel] = data
    if set(found) != set(PINS):
        raise RuntimeError("Missing allowlisted vendor files")
    for rel, data in found.items():
        dest = vendor / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(data)
    write_json(publish / "VENDOR_PINNED_FILES.json", PINS)
    shutil.copyfile(vendor / "COPYING", publish / "COPYING")
    shutil.copytree(vendor, publish / "public_source")

def check_dependencies(depfile, sdk, resource):
    text = depfile.read_text().replace("\\\n", " ")
    tokens = shlex.split(text)
    if not tokens or tokens[0] != "dependency-target:":
        raise RuntimeError("Unexpected dependency-file format")
    allowed_vendor = {str((vendor / rel).resolve()) for rel in PINS}
    own = str((ROOT / INPUTS[0]).resolve())
    roots = (sdk.resolve(), resource.resolve())
    verified = {}
    for token in tokens[1:]:
        path = pathlib.Path(token).resolve()
        name = str(path)
        if name != own and name not in allowed_vendor and not any(
                path == base or base in path.parents for base in roots):
            raise RuntimeError("Unapproved compiler dependency: " + name)
        if not path.is_file():
            raise RuntimeError("Missing compiler dependency: " + name)
        verified[name] = sha(path)
    return verified

def macho(data, platform, filetype, sdk_version):
    if len(data) < 32 or struct.unpack_from("<I", data)[0] != 0xfeedfacf:
        raise RuntimeError("Expected thin little-endian Mach-O64")
    magic, cpu, subtype, kind, ncmds, sizeofcmds, flags, reserved = struct.unpack_from("<8I", data)
    if cpu != 0x0100000c or kind != filetype:
        raise RuntimeError("Unexpected Mach-O CPU/file type")
    if sizeofcmds > len(data) - 32 or ncmds > sizeofcmds // 8:
        raise RuntimeError("Invalid load command bounds")
    pos, builds, dylibs = 32, [], []
    for _ in range(ncmds):
        if pos + 8 > 32 + sizeofcmds or pos + 8 > len(data):
            raise RuntimeError("Truncated load command")
        cmd, size = struct.unpack_from("<II", data, pos)
        if size < 8 or pos + size > len(data) or pos + size > 32 + sizeofcmds:
            raise RuntimeError("Invalid load command")
        if cmd == 0x32:
            if size < 24:
                raise RuntimeError("Short build version command")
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
    parts = [int(x) for x in sdk_version.split(".")]
    parts += [0] * (3 - len(parts))
    expected_sdk = (parts[0] << 16) | (parts[1] << 8) | parts[2]
    if builds[0]["sdk"] not in ({0, expected_sdk} if filetype == 1 else {expected_sdk}):
        raise RuntimeError("Unexpected Mach-O SDK version")
    if any(lib != "/usr/lib/libSystem.B.dylib" for lib in dylibs):
        raise RuntimeError("Unexpected dynamic library dependency")
    return {"cpu": "arm64", "filetype": kind, "build": builds[0], "dylibs": dylibs}

def audit_archive(path, platform, sdk_version):
    data = path.read_bytes()
    if not data.startswith(b"!<arch>\n"):
        raise RuntimeError("Expected static ar archive")
    pos, members = 8, {}
    while pos < len(data):
        header = data[pos:pos + 60]
        if len(header) != 60 or header[58:60] != b"\x60\n":
            raise RuntimeError("Invalid ar header")
        size = int(header[48:58].decode().strip())
        if size < 0:
            raise RuntimeError("Negative ar member size")
        rawname = header[:16].decode().strip()
        payload = data[pos + 60:pos + 60 + size]
        if len(payload) != size:
            raise RuntimeError("Truncated ar member")
        if rawname.startswith("#1/"):
            length = int(rawname[3:])
            if length <= 0 or length > len(payload):
                raise RuntimeError("Invalid ar extended name length")
            name = payload[:length].rstrip(b"\0").decode()
            payload = payload[length:]
        else:
            name = rawname.rstrip("/")
        if not name.startswith("__.SYMDEF") and name not in ("", "/"):
            if name in members:
                raise RuntimeError("Duplicate object")
            members[name] = macho(payload, platform, 1, sdk_version)
        if size % 2 and data[pos + 60 + size:pos + 61 + size] != b"\n":
            raise RuntimeError("Invalid ar padding")
        pos += 60 + size + size % 2
    if pos != len(data):
        raise RuntimeError("Invalid ar alignment/trailing bytes")
    if set(members) != {x[:-2] + ".o" for x in UNITS}:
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
    receipt["host"] = run(["uname", "-a"], "host")
    if run(["uname", "-m"], "host-architecture") != "x86_64":
        raise RuntimeError("Expected standard Intel host; targets remain ARM64")
    receipt["xcode"] = run(["xcodebuild", "-version"], "xcode")
    receipt["xcode_select_dir"] = run(["xcode-select", "-p"], "developer-dir")
    receipt["developer_dir"] = os.environ.get("DEVELOPER_DIR", receipt["xcode_select_dir"])
    archive = out / "giflib-5.2.2.tar.gz"
    run(["curl", "--silent", "--show-error", "--fail", "--location", "--proto", "=https", "--proto-redir", "=https",
         "--max-redirs", "3", "--connect-timeout", "20", "--max-time", "120",
         "--output", archive, URL], "download", 125)
    archive_bytes = archive.read_bytes()
    if hashlib.sha256(archive_bytes).hexdigest() != SHA256:
        raise RuntimeError("Release archive hash mismatch")
    extract_subset(archive)
    vendor_before = {rel: sha(vendor / rel) for rel in PINS}
    manifest(publish / "VENDOR.before.sha256", vendor_before)
    required = {"_DGifOpen", "_DGifSlurp", "_DGifCloseFile", "_EGifOpen",
                "_EGifCloseFile", "_EGifPutLine", "_GifQuantizeBuffer", "_GifErrorString",
                "_GifMakeMapObject", "_GifFreeMapObject", "_openbsd_reallocarray"}
    for target, sdkname, triple, platform in (
            ("device", "iphoneos", "arm64-apple-ios18.0", 2),
            ("simulator", "iphonesimulator", "arm64-apple-ios18.0-simulator", 7)):
        guard()
        dest = publish / target
        dest.mkdir()
        objdir = out / target
        objdir.mkdir()
        sdk = pathlib.Path(run(["xcrun", "--sdk", sdkname, "--show-sdk-path"], target + "-sdk"))
        sdk_version = run(["xcrun", "--sdk", sdkname, "--show-sdk-version"], target + "-sdk-version")
        clang = run(["xcrun", "--sdk", sdkname, "--find", "clang"], target + "-clang")
        ar = run(["xcrun", "--sdk", sdkname, "--find", "ar"], target + "-ar")
        nm = run(["xcrun", "--sdk", sdkname, "--find", "nm"], target + "-nm")
        resource = pathlib.Path(run([clang, "-print-resource-dir"], target + "-resource"))
        version = run([clang, "--version"], target + "-clang-version")
        if "Apple clang" not in version or not sdk.is_dir():
            raise RuntimeError("Expected Apple clang and installed SDK")
        common = [clang, "-target", triple, "-isysroot", str(sdk), "-std=c11", "-O2",
                  "-fno-lto", "-I", str(vendor)]
        # Preserve upstream fallback; do not guess HAVE_REALLOCARRAY or platform features.
        vendor_flags = []
        objects, deps, object_audits = [], {}, {}
        for unit in UNITS:
            obj = objdir / (unit[:-2] + ".o")
            dep = objdir / (unit[:-2] + ".d")
            run(common + vendor_flags + ["-MD", "-MF", dep, "-MT", "dependency-target",
                                        "-c", vendor / unit, "-o", obj],
                target + "-" + unit[:-2])
            deps[unit] = check_dependencies(dep, sdk, resource)
            object_audits[obj.name] = macho(obj.read_bytes(), platform, 1, sdk_version)
            objects.append(obj)
        library = dest / "libgif.a"
        run([ar, "rcs", library] + objects, target + "-archive")
        members = audit_archive(library, platform, sdk_version)
        defined = run([nm, "-g", "-U", library], target + "-defined-symbols")
        names = {line.split()[-1] for line in defined.splitlines() if line.split()}
        if not required.issubset(names):
            raise RuntimeError("GIF API symbol coverage failed: " + repr(sorted(required - names)))
        probe_obj, probe_dep = objdir / "gif_api_probe.o", objdir / "gif_api_probe.d"
        run(common + ["-Wall", "-Wextra", "-Werror", "-MD", "-MF", probe_dep,
                      "-MT", "dependency-target", "-c", ROOT / INPUTS[0], "-o", probe_obj],
            target + "-probe-compile")
        deps["own_probe"] = check_dependencies(probe_dep, sdk, resource)
        object_audits[probe_obj.name] = macho(probe_obj.read_bytes(), platform, 1, sdk_version)
        smoke = dest / "gif_api_probe"
        run([clang, "-target", triple, "-isysroot", sdk, probe_obj, library,
             "-Wl,-undefined,error", "-Wl,-no_adhoc_codesign", "-o", smoke],
            target + "-probe-link")
        audit = {"objects": object_audits, "archive_members": members,
                 "executable": macho(smoke.read_bytes(), platform, 2, sdk_version)}
        write_json(dest / "MACHO.json", audit)
        write_json(dest / "DEPENDENCIES.json", deps)
        receipt["targets"][target] = {"status": "compile_link_pass", "triple": triple,
                                      "sdk_path": str(sdk), "sdk_version": sdk_version,
                                      "clang_version": version}
    header_dest = publish / "include"
    header_dest.mkdir()
    for rel in PINS:
        if rel.endswith(".h"):
            shutil.copyfile(vendor / rel, header_dest / rel)
    receipt["status"] = "compile_link_pass_both_targets"
except Exception as exc:
    receipt["status"] = "failed"
    receipt["error"] = str(exc)
    print("GIF probe failed: " + str(exc), file=sys.stderr)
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

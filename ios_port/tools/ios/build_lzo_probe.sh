#!/bin/bash
# Public LZO 2.10 LZO1X subset only. No signing, installation or execution.
set -euo pipefail
export LC_ALL=C
if [ "$#" -eq 1 ] && { [ "$1" = --help ] || [ "$1" = -h ]; }; then
    printf '%s\n' 'Usage: bash tools/ios/build_lzo_probe.sh --run-id ID' \
      'macOS/full Xcode required. Downloads one hash-pinned public LZO release.' \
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
URL = "https://www.oberhumer.com/opensource/lzo/download/lzo-2.10.tar.gz"
SHA256 = "c0f892943208266f9b6543b3ae308fab6284c5c90e627931446fb49b4221a072"
SHA1 = "4924676a9bae5db58ef129dc1cebce3baa3c4b5d"
# Content pins verified against public LZO 2.10 mirror; archive is official.
PINS = {
    "src/lzo1x_1.c": "a659393f2862aba4c61e585dd613459b29cf0844",
    "src/lzo1x_9x.c": "6337f143c79b235270e230216f5b813c7da314ba",
    "src/lzo1x_d1.c": "68faf48e8744540bbb9ab234ca34589d387f04a8",
    "src/lzo1x_d2.c": "8b7c316af751145144faf73382a19421b0c145e1",
    "src/lzo_init.c": "31fdabe52d6a01dd2dfe3a08cc85c47fe0ba830f",
    "src/lzo_util.c": "f1d72e31e67ce4d822deeec921d1edca4c7f6486",
    "src/lzo_str.c": "beac725c9e4c5aaf3b7d01ffd8dccc907f7e0471",
    "src/lzo_conf.h": "aa9a2b6b853873a8d1c5bd9d22787e474547cf00",
    "src/config1x.h": "f3c93efbbb4ee976d2471b87d36b6d00aee6d88c",
    "src/lzo1x_c.ch": "be19b2b741a1794cb9bb7e98cedea483727ad272",
    "src/lzo1x_d.ch": "b6c6d9947cb6c1f22772accf1e1ca954d7839879",
    "src/lzo1_d.ch": "bedc7ce8c4cc06a4240a8b963f614a5a660e32d3",
    "src/lzo_supp.h": "a2c90210d85a5a9763c0462c760fc71696ec79da",
    "src/lzo_func.h": "f3ac8e344072e47d9f91aada62f2f104a1776e42",
    "src/lzo_ptr.h": "8d7ee4483552ce1692a36d0c89a507be79f6256f",
    "src/lzo_dict.h": "e48addb17ce24ee6b77725abb24d426a63973d21",
    "src/lzo_dll.ch": "d66839e1b6b6759c9e74b519ffce6c81965e8405",
    "src/lzo_mchw.ch": "94bedc3d96d68652ce41d4bce50415cd516f5068",
    "src/lzo_swd.ch": "20bc46175d996f9560eb42f98a1b35d5251ca037",
    "include/lzo/lzoconf.h": "f9a8bdbee7d2de6ebcec8c7d8d04d231820af3e2",
    "include/lzo/lzodefs.h": "c3e2bcf5d837be7311103444089637a3be7f1468",
    "include/lzo/lzo1x.h": "a11151407280bd2f5d0592f4f4d2c58d37b307d5",
    "COPYING": "d159169d1050894d3ea3b98e1c965c4058208fe1"
}
UNITS = ("lzo1x_1.c", "lzo1x_9x.c", "lzo1x_d1.c", "lzo1x_d2.c",
         "lzo_init.c", "lzo_util.c", "lzo_str.c")
INPUTS = ("source/ios/native_deps_probe/lzo_api_probe.c",
          "tools/ios/build_lzo_probe.sh", "workflow/ios-lzo-probe.yml")
STOP = ROOT / "work/20261201_port_progress/OVERNIGHT_STOP_20261201.json"
deadline = time.monotonic() + 900
out = ROOT / "build/lzo_probe" / RUN_ID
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
    "source_url": URL, "source_sha256": SHA256, "source_sha1": SHA1,
    "source_units": ["src/" + x for x in UNITS], "targets": {},
    "excluded": "All other vendor translation units, including every LZO1F unit",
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
    candidates = (ROOT.parent / ".github/workflows/ios-lzo-probe.yml",
                  ROOT / "tools/ios/github-actions-lzo-probe.yml")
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
                ".." in path.parts or path.parts[0] != "lzo-2.10" or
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
                git_blob = hashlib.sha1(b"blob " + str(len(data)).encode() + b"\0" + data).hexdigest()
                if git_blob != PINS[rel]:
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
    if any(lib != "/usr/lib/libSystem.B.dylib" for lib in dylibs):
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
    receipt["xcode"] = run(["xcodebuild", "-version"], "xcode")
    receipt["xcode_select_dir"] = run(["xcode-select", "-p"], "developer-dir")
    receipt["developer_dir"] = os.environ.get("DEVELOPER_DIR", receipt["xcode_select_dir"])
    archive = out / "lzo-2.10.tar.gz"
    run(["curl", "--fail", "--location", "--proto", "=https", "--proto-redir", "=https",
         "--max-redirs", "3", "--connect-timeout", "20", "--max-time", "120",
         "--output", archive, URL], "download", 125)
    archive_bytes = archive.read_bytes()
    if hashlib.sha256(archive_bytes).hexdigest() != SHA256 or hashlib.sha1(archive_bytes).hexdigest() != SHA1:
        raise RuntimeError("Release archive hash mismatch")
    extract_subset(archive)
    vendor_before = {rel: sha(vendor / rel) for rel in PINS}
    manifest(publish / "VENDOR.before.sha256", vendor_before)
    required = {"___lzo_init_v2", "_lzo_version", "_lzo1x_1_compress",
                "_lzo1x_999_compress", "_lzo1x_decompress", "_lzo1x_decompress_safe"}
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
                  "-fno-lto", "-I", str(vendor / "include"), "-I", str(vendor / "src")]
        # This is upstream CMake's documented no-generated-config path, not a feature cache.
        vendor_flags = ["-DLZO_CFG_NO_CONFIG_HEADER=1"]
        objects, deps = [], {}
        for unit in UNITS:
            obj = objdir / (unit[:-2] + ".o")
            dep = objdir / (unit[:-2] + ".d")
            run(common + vendor_flags + ["-MD", "-MF", dep, "-MT", "dependency-target",
                                        "-c", vendor / "src" / unit, "-o", obj],
                target + "-" + unit[:-2])
            deps[unit] = check_dependencies(dep, sdk, resource)
            objects.append(obj)
        library = dest / "liblzo1x.a"
        run([ar, "rcs", library] + objects, target + "-archive")
        members = audit_archive(library, platform)
        defined = run([nm, "-g", "-U", library], target + "-defined-symbols")
        names = {line.split()[-1] for line in defined.splitlines() if line.split()}
        if not required.issubset(names) or any("lzo1f" in name.lower() for name in names):
            raise RuntimeError("LZO API symbol coverage/exclusion failed")
        probe_obj, probe_dep = objdir / "lzo_api_probe.o", objdir / "lzo_api_probe.d"
        run(common + ["-Wall", "-Wextra", "-Werror", "-MD", "-MF", probe_dep,
                      "-MT", "dependency-target", "-c", ROOT / INPUTS[0], "-o", probe_obj],
            target + "-probe-compile")
        deps["own_probe"] = check_dependencies(probe_dep, sdk, resource)
        smoke = dest / "lzo_api_probe"
        run([clang, "-target", triple, "-isysroot", sdk, probe_obj, library,
             "-Wl,-undefined,error", "-Wl,-no_adhoc_codesign", "-o", smoke],
            target + "-probe-link")
        audit = {"archive_members": members, "executable": macho(smoke.read_bytes(), platform, 2)}
        write_json(dest / "MACHO.json", audit)
        write_json(dest / "DEPENDENCIES.json", deps)
        receipt["targets"][target] = {"status": "compile_link_pass", "triple": triple,
                                      "sdk_path": str(sdk), "sdk_version": sdk_version,
                                      "clang_version": version}
    header_dest = publish / "include/lzo"
    header_dest.mkdir(parents=True)
    for rel in PINS:
        if rel.startswith("include/lzo/"):
            shutil.copyfile(vendor / rel, header_dest / pathlib.Path(rel).name)
    receipt["status"] = "compile_link_pass_both_targets"
except Exception as exc:
    receipt["status"] = "failed"
    receipt["error"] = str(exc)
    print("LZO probe failed: " + str(exc), file=sys.stderr)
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

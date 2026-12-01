#!/bin/bash
# Own upstream-only FreeType probe. Does not execute a target binary.
set -euo pipefail
if [ "${1:-}" = --help ]; then
    echo 'Usage: build_freetype_probe.sh --run-id NEW_IDENTIFIER'
    echo 'Requires existing macOS/Xcode, CMake, Ninja, Git and Python 3.'
    echo 'Builds ARM64 device/simulator static libraries and links API probes only.'
    exit 0
fi
[ "$#" -eq 2 ] && [ "$1" = --run-id ] || { echo 'Expected --run-id NEW_IDENTIFIER' >&2; exit 2; }
case "$2" in ''|*[!A-Za-z0-9._-]*|.|..) echo 'Unsafe run identifier' >&2; exit 2 ;; esac
[ "${#2}" -le 80 ] || exit 2
script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$script_dir/../.." && pwd -P)
export LC_ALL=C
export GIT_TERMINAL_PROMPT=0
export PYTHONDONTWRITEBYTECODE=1
python3 - "$root" "$2" <<'PY_FREETYPE'
import hashlib, json, os, pathlib, platform, re, shutil, struct, subprocess, sys, time

root = pathlib.Path(sys.argv[1]).resolve()
run_id = sys.argv[2]
if sys.platform != 'darwin':
    raise SystemExit('Requires macOS; no build attempted')
for tool in ('git', 'cmake', 'ninja', 'xcrun', 'xcodebuild'):
    if not shutil.which(tool):
        raise SystemExit('Missing existing tool: ' + tool)
out = root / 'build/native_deps_probe' / run_id / 'freetype'
if out.exists() or any(p.is_symlink() for p in (out, *out.parents)):
    raise SystemExit('Output exists or has a symlink ancestor')
out.mkdir(parents=True)
pub = out / 'publish'
logs = pub / 'logs'
logs.mkdir(parents=True)
source = out / 'upstream'
commit = '42608f77f20749dd6ddc9e0536788eaad70ea4b5'
tree = 'd28e1763fa7d7114bb5f984be296dce388bc0cf1'
tag = '534ad3456055ee1f65ecde3bcf22a656a31514d1'
repo = 'https://github.com/freetype/freetype.git'
probe_source = root / 'source/ios/native_deps_probe/freetype_api_probe.c'
inputs = {'source/ios/native_deps_probe/freetype_api_probe.c': probe_source,
          'tools/ios/build_freetype_probe.sh': root / 'tools/ios/build_freetype_probe.sh'}
workflow = root / 'tools/ios/github-actions-freetype-probe.yml'
if not workflow.is_file():
    workflow = root.parent / '.github/workflows/ios-freetype-probe.yml'
if not workflow.is_file() or workflow.is_symlink():
    raise SystemExit('Missing explicit workflow input')
inputs['workflow/ios-freetype-probe.yml'] = workflow
env = dict(os.environ)
for name in ('CFLAGS', 'CPPFLAGS', 'CXXFLAGS', 'LDFLAGS', 'CMAKE_PREFIX_PATH', 'PKG_CONFIG_PATH', 'PYTHONHOME', 'PYTHONPATH'):
    env.pop(name, None)
receipt = {'version': '2.13.3', 'run_id': run_id, 'repository': repo, 'commit': commit, 'tree': tree,
           'tag_object': tag, 'tag_signature_verified': False, 'tag_signature_note': 'Not verified here; prior metadata reports unknown_key',
           'host_architecture': platform.machine(), 'status': 'incomplete', 'platforms': {},
           'target_execution': False, 'font_e2e': False, 'game_sources': False, 'signing_step': False}
commands = []

def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def write(name, value):
    (pub / name).write_text(json.dumps(value, indent=2) + '\n')

def run(label, args, cwd=root, timeout=180):
    receipt['current_step'] = label
    started = time.monotonic()
    try:
        p = subprocess.run([str(x) for x in args], cwd=cwd, env=env, text=True,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout)
        code, output = p.returncode, p.stdout
    except subprocess.TimeoutExpired as error:
        code, output = 124, error.stdout or ''
        if isinstance(output, bytes):
            output = output.decode(errors='replace')
        output += '\nCommand exceeded bounded timeout.'
    (logs / (label + '.log')).write_text(output)
    commands.append({'step': label, 'argv': [str(x) for x in args], 'exit_code': code,
                     'seconds': round(time.monotonic() - started, 3)})
    if code:
        raise RuntimeError(label + ' failed with exit ' + str(code))
    return output.strip()

def input_hashes():
    result = []
    for name, path in inputs.items():
        if not path.is_file() or path.is_symlink():
            raise RuntimeError('Missing or symlinked own input: ' + name)
        result.append({'path': name, 'sha256': sha(path)})
    return result

def source_hashes():
    entries = subprocess.check_output(['git', 'ls-files', '--stage', '-z'], cwd=source).decode().split('\0')
    expected_links = {'subprojects/dlg': '72dfcc858c040c54a6a0b88fcb7e70ee186d3167'}
    result, links = [], {}
    for entry in filter(None, entries):
        metadata, name = entry.split('\t', 1)
        mode, object_id, stage = metadata.split()
        if stage != '0':
            raise RuntimeError('Conflicted upstream index: ' + name)
        p = source / name
        if mode == '160000':
            if expected_links.get(name) != object_id or p.is_symlink() or (p.exists() and (not p.is_dir() or any(p.iterdir()))):
                raise RuntimeError('Unexpected or initialized upstream gitlink: ' + name)
            links[name] = object_id
            result.append({'path': name, 'git_mode': mode, 'gitlink_commit': object_id, 'fetched': False})
            continue
        if mode not in ('100644', '100755') or p.is_symlink() or not p.is_file():
            raise RuntimeError('Unexpected nonregular tracked source: ' + name)
        result.append({'path': name, 'git_mode': mode, 'sha256': sha(p)})
    if links != expected_links:
        raise RuntimeError('Pinned upstream gitlink inventory differs')
    return result

def parse_macho(data, label, expected_platform, expected_type):
    if len(data) < 32:
        raise RuntimeError('Truncated Mach-O: ' + label)
    magic, cpu, subtype, typ, count, size, flags, reserved = struct.unpack_from('<8I', data)
    if (magic, cpu, typ) != (0xfeedfacf, 0x100000c, expected_type):
        raise RuntimeError('Wrong target Mach-O: ' + label)
    p, builds = 32, []
    for unused in range(count):
        cmd, n = struct.unpack_from('<II', data, p)
        if n < 8 or p + n > 32 + size:
            raise RuntimeError('Bad load command: ' + label)
        if cmd == 0x32:
            _, _, target, minimum, sdk, tools = struct.unpack_from('<6I', data, p)
            builds.append({'platform': target, 'minimum': minimum, 'sdk': sdk})
        p += n
    if p != 32 + size or len(builds) != 1 or builds[0]['platform'] != expected_platform or builds[0]['minimum'] != 18 << 16:
        raise RuntimeError('Wrong platform or minimum OS: ' + label)
    return builds[0]

def inspect_archive(path, target):
    data = path.read_bytes()
    if not data.startswith(b'!<arch>\n'):
        raise RuntimeError('Not a static archive')
    pos, members = 8, []
    while pos < len(data):
        h = data[pos:pos+60]
        if len(h) != 60 or h[58:60] != b'`\n':
            raise RuntimeError('Malformed archive header')
        name, size = h[:16].decode().strip(), int(h[48:58])
        body = data[pos+60:pos+60+size]
        if len(body) != size:
            raise RuntimeError('Truncated archive member')
        if name.startswith('#1/'):
            length = int(name[3:])
            name, body = body[:length].rstrip(b'\0').decode(), body[length:]
        name = name.rstrip('/')
        if not name.startswith('__.SYMDEF') and name not in ('', '/SYM64'):
            members.append({'name': name, **parse_macho(body, name, target, 1)})
        pos += 60 + size + size % 2
    if pos != len(data) or not members:
        raise RuntimeError('Invalid or empty archive')
    return members

try:
    before = input_hashes()
    write('INPUTS.before.json', before)
    for name, path in inputs.items():
        dest = pub / 'inputs' / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(path, dest)
    receipt['xcode'] = run('xcode', ['xcodebuild', '-version'])
    receipt['cmake'] = run('cmake-version', ['cmake', '--version'])
    receipt['ninja'] = run('ninja-version', ['ninja', '--version'])
    run('git-init', ['git', 'init', str(source)])
    run('git-remote', ['git', 'remote', 'add', 'origin', repo], source)
    run('git-fetch-tag', ['git', 'fetch', '--depth=1', 'origin', 'refs/tags/VER-2-13-3:refs/tags/VER-2-13-3'], source)
    if run('tag-object', ['git', 'rev-parse', 'refs/tags/VER-2-13-3'], source) != tag:
        raise RuntimeError('Upstream tag moved')
    if run('tag-commit', ['git', 'rev-parse', 'refs/tags/VER-2-13-3^{commit}'], source) != commit:
        raise RuntimeError('Upstream tag commit mismatch')
    run('git-checkout', ['git', 'checkout', '--detach', commit], source)
    if run('source-tree', ['git', 'rev-parse', 'HEAD^{tree}'], source) != tree:
        raise RuntimeError('Upstream tree mismatch')
    snapshot = source_hashes()
    write('SOURCE.before.json', snapshot)
    for name in ('LICENSE.TXT', 'docs/FTL.TXT', 'src/bdf/README', 'src/pcf/README', 'src/gzip/zlib.h', 'src/autofit/ft-hb.c', 'src/autofit/ft-hb.h'):
        dest = pub / 'licenses' / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source / name, dest)
    (pub / 'LICENSE_SELECTION.txt').write_text('FTL selected for this upstream-only probe. Preserve FreeType attribution in product documentation. See LICENSE.TXT, docs/FTL.TXT and component notices. No game integration or runtime/font result.\n')
    shutil.copyfile(probe_source, pub / 'freetype_api_probe.c')
    for sdk_name, platform_id, triple in (('iphoneos', 2, 'arm64-apple-ios18.0'), ('iphonesimulator', 7, 'arm64-apple-ios18.0-simulator')):
        receipt['platforms'][sdk_name] = {'status': 'building'}
        sdk = pathlib.Path(run(sdk_name+'-sdk', ['xcrun', '--sdk', sdk_name, '--show-sdk-path'])).resolve()
        clang = run(sdk_name+'-clang', ['xcrun', '--sdk', sdk_name, '--find', 'clang'])
        compiler_version = run(sdk_name+'-clang-version', [clang, '--version'])
        if 'Apple clang' not in compiler_version:
            raise RuntimeError('Expected SDK Apple Clang')
        sdk_version = run(sdk_name+'-sdk-version', ['xcrun', '--sdk', sdk_name, '--show-sdk-version'])
        zlib, zinclude = sdk / 'usr/lib/libz.tbd', sdk / 'usr/include'
        if not zlib.is_file() or not (zinclude/'zlib.h').is_file():
            raise RuntimeError('Missing SDK zlib input')
        build, stage = out / sdk_name / 'build', out / sdk_name / 'stage'
        target = pub / sdk_name
        target.mkdir()
        flags = ['-DCMAKE_SYSTEM_NAME=iOS', '-DCMAKE_OSX_SYSROOT='+str(sdk), '-DCMAKE_OSX_ARCHITECTURES=arm64',
                 '-DCMAKE_OSX_DEPLOYMENT_TARGET=18.0', '-DCMAKE_C_COMPILER='+clang, '-DCMAKE_BUILD_TYPE=Release',
                 '-DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY', '-DCMAKE_EXPORT_COMPILE_COMMANDS:BOOL=ON',
                 '-DBUILD_SHARED_LIBS:BOOL=OFF', '-DBUILD_FRAMEWORK:BOOL=OFF', '-DCMAKE_POSITION_INDEPENDENT_CODE:BOOL=ON',
                 '-DCMAKE_INTERPROCEDURAL_OPTIMIZATION:BOOL=OFF', '-DCMAKE_INSTALL_LIBDIR=lib',
                 '-DCMAKE_INSTALL_INCLUDEDIR=include', '-DFT_DISABLE_ZLIB:BOOL=OFF', '-DFT_REQUIRE_ZLIB:BOOL=ON',
                 '-DFT_DISABLE_BZIP2:BOOL=ON', '-DFT_DISABLE_PNG:BOOL=ON', '-DFT_DISABLE_HARFBUZZ:BOOL=ON', '-DFT_DISABLE_BROTLI:BOOL=ON',
                 '-DCMAKE_FIND_ROOT_PATH='+str(sdk), '-DCMAKE_FIND_ROOT_PATH_MODE_PROGRAM=NEVER',
                 '-DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY', '-DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY',
                 '-DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY', '-DZLIB_ROOT='+str(sdk),
                 '-DZLIB_LIBRARY='+str(zlib), '-DZLIB_INCLUDE_DIR='+str(zinclude)]
        cache_path = build/'CMakeCache.txt'
        try:
            run(sdk_name+'-configure', ['cmake', '-S', source, '-B', build, '-G', 'Ninja', *flags])
        finally:
            cache_present = cache_path.is_file()
            cache_entries = {}
            if cache_present:
                shutil.copyfile(cache_path, target/'CMakeCache.configure.txt')
                cache_text = cache_path.read_text()
                for key, kind, value in re.findall(r'^([^/#\n][^:\n]*):([^=\n]+)=(.*)$', cache_text, re.M):
                    if key.startswith(('BUILD_', 'FT_', 'ZLIB_', 'CMAKE_OSX_', 'CMAKE_FIND_ROOT_PATH',
                                       'CMAKE_POSITION_INDEPENDENT_CODE', 'CMAKE_INTERPROCEDURAL_OPTIMIZATION')):
                        cache_entries[key] = {'type': kind, 'value': value}
            write(sdk_name+'-CONFIGURE_CACHE.json', {'cache_present': cache_present, 'entries': cache_entries})
        cache = cache_path.read_text()
        for key, value in (('BUILD_SHARED_LIBS', 'OFF'), ('BUILD_FRAMEWORK', 'OFF'), ('FT_REQUIRE_ZLIB', 'ON'),
                           ('FT_DISABLE_BZIP2', 'ON'), ('FT_DISABLE_PNG', 'ON'), ('FT_DISABLE_HARFBUZZ', 'ON'), ('FT_DISABLE_BROTLI', 'ON')):
            if not re.search(r'^'+key+r':BOOL='+value+r'$', cache, re.M):
                raise RuntimeError('Unexpected configured option: '+key)
        if 'IOS_PLATFORM:' in cache or re.search(r'^ZLIB_(?:LIBRARY[^:]*|INCLUDE_DIR):[^=]+=/(?:usr/local|opt/homebrew)', cache, re.M):
            raise RuntimeError('Legacy iOS toolchain or host zlib contamination')
        for key, expected_path in (('CMAKE_OSX_SYSROOT', sdk), ('ZLIB_LIBRARY', zlib), ('ZLIB_INCLUDE_DIR', zinclude)):
            found = re.search(r'^'+key+r':[^=]+=([^\n]+)$', cache, re.M)
            if not found or pathlib.Path(found[1]).resolve() != expected_path.resolve():
                raise RuntimeError('Configured path differs from selected SDK: '+key)
        run(sdk_name+'-build', ['cmake', '--build', build, '--target', 'freetype', '--parallel', '2'], timeout=420)
        run(sdk_name+'-install', ['cmake', '--install', build, '--prefix', stage])
        library = stage / 'lib/libfreetype.a'
        headers = stage / 'include/freetype2'
        if not library.is_file() or library.is_symlink() or not (headers/'ft2build.h').is_file():
            raise RuntimeError('Missing static library or installed headers')
        option = (headers/'freetype/config/ftoption.h').read_text()
        if re.search(r'^#define\s+FT_DEBUG_LOGGING\b', option, re.M):
            raise RuntimeError('Unexpected dlg logging dependency enabled')
        if not re.search(r'^#define\s+FT_CONFIG_OPTION_SYSTEM_ZLIB\b', option, re.M):
            raise RuntimeError('Generated headers do not use SDK zlib')
        for macro in ('USE_BZIP2', 'USE_PNG', 'USE_HARFBUZZ', 'USE_BROTLI'):
            if re.search(r'^#define\s+FT_CONFIG_OPTION_'+macro+r'\b', option, re.M):
                raise RuntimeError('Unexpected optional dependency: '+macro)
        compile_commands = (build/'compile_commands.json').read_text()
        if re.search(r'(?:-I\s*|-L\s*|-isystem\s*)/(?:usr/local|opt/homebrew)', compile_commands):
            raise RuntimeError('Host include/library path in compile commands')
        executable = target / 'freetype-api-link-probe'
        run(sdk_name+'-api-link', [clang, '-target', triple, '-isysroot', sdk, '-std=c99', '-O0',
                                  '-I', headers, probe_source, library, zlib, '-o', executable])
        nm = run(sdk_name+'-symbols', ['xcrun', 'nm', '-gU', library])
        for symbol in ('FT_Init_FreeType', 'FT_New_Memory_Face', 'FT_Done_FreeType', 'FT_Done_Face'):
            if not re.search(r'\b_'+symbol+r'$', nm, re.M):
                raise RuntimeError('Missing archive API definition: '+symbol)
        undefined = run(sdk_name+'-api-undefined', ['xcrun', 'nm', '-u', executable])
        if re.search(r'\b_FT_', undefined):
            raise RuntimeError('Unresolved FreeType API in linked probe')
        deps = run(sdk_name+'-api-dependencies', ['xcrun', 'otool', '-L', executable])
        for line in deps.splitlines()[1:]:
            dependency = line.strip().split(' (',1)[0]
            if dependency and dependency not in ('/usr/lib/libSystem.B.dylib', '/usr/lib/libz.1.dylib'):
                raise RuntimeError('Unexpected dynamic dependency: '+dependency)
        members = inspect_archive(library, platform_id)
        probe_header = parse_macho(executable.read_bytes(), str(executable), platform_id, 2)
        parts = [int(x) for x in sdk_version.split('.')]
        parts += [0] * (3 - len(parts))
        packed_sdk = (parts[0] << 16) | (parts[1] << 8) | parts[2]
        if any(m['sdk'] != packed_sdk for m in members) or probe_header['sdk'] != packed_sdk:
            raise RuntimeError('Archive or link probe SDK metadata differs from selected SDK')
        shutil.copyfile(library, target/'libfreetype.a')
        shutil.copytree(headers, target/'include')
        shutil.copyfile(build/'CMakeCache.txt', target/'CMakeCache.txt')
        shutil.copyfile(build/'compile_commands.json', target/'compile_commands.json')
        write(sdk_name+'-MACHO.json', {'archive_members': members, 'link_probe': probe_header})
        receipt['platforms'][sdk_name] = {'status': 'static-and-link-verified-not-executed', 'sdk': str(sdk),
            'sdk_version': sdk_version, 'triple': triple, 'library_sha256': sha(library), 'members': len(members),
            'sdk_zlib_sha256': sha(zlib), 'sdk_zlib_header_sha256': sha(zinclude/'zlib.h')}
    after = input_hashes()
    write('INPUTS.after.json', after)
    if before != after:
        raise RuntimeError('Own probe input changed during build')
    end = source_hashes()
    write('SOURCE.after.json', end)
    if snapshot != end or run('source-final-status', ['git', 'status', '--porcelain', '--untracked-files=all'], source):
        raise RuntimeError('Upstream source changed during build')
    receipt['status'] = 'both-static-libraries-and-api-links-verified-not-executed'
except Exception as error:
    receipt['status'] = 'failed'
    receipt['error'] = str(error)
    raise
finally:
    final_integrity_error = None
    try:
        if 'before' in locals():
            observed_inputs = input_hashes()
            write('INPUTS.after.json', observed_inputs)
            receipt['own_inputs_unchanged'] = before == observed_inputs
            if before != observed_inputs:
                final_integrity_error = 'Own inputs changed at final gate'
        if 'snapshot' in locals():
            observed_source = source_hashes()
            write('SOURCE.after.json', observed_source)
            receipt['upstream_source_unchanged'] = snapshot == observed_source
            if snapshot != observed_source:
                final_integrity_error = 'Upstream source changed at final gate'
    except Exception as error:
        final_integrity_error = str(error)
    if final_integrity_error:
        receipt['status'] = 'failed'
        receipt['final_integrity_error'] = final_integrity_error
    write('COMMANDS.json', commands)
    write('RECEIPT.json', receipt)
    files = sorted(p for p in pub.rglob('*') if p.is_file() and p.name != 'ARTIFACTS.sha256')
    (pub/'ARTIFACTS.sha256').write_text(''.join(sha(p)+'  '+p.relative_to(pub).as_posix()+'\n' for p in files))
    if final_integrity_error and sys.exc_info()[0] is None:
        raise RuntimeError(final_integrity_error)
PY_FREETYPE

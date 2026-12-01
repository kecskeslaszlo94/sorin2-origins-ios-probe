#!/bin/bash
# Own narrow Python 2.7 embedding probe. No download/sign/install/launch.
set -euo pipefail
export LC_ALL=C
usage() {
    cat <<'HELP'
Usage: bash tools/ios/build_python_app_probe.sh device|simulator \
  --sdk iphoneos|iphonesimulator --python-source PATH --evidence-dir PATH \
  --library PATH --library-sha256 HEX --pyconfig PATH --pyconfig-sha256 HEX \
  [--date YYYYMMDD] [--module-set core|base7|game_boot] [--simulator-arch arm64|x86_64]

Supply the pinned CPython 2.7.18 upstream source and the matching target static
library/generated pyconfig from the same verified R2 evidence artifact.
Requires existing full Xcode and Python 3; never downloads dependencies.
Builds iOS15 app+archive; device is ARM64, simulator defaults to ARM64.
An x86_64 simulator requires its own measured library/config evidence and Intel host.
No interpreter execution, signing, upload, install or phone interaction.
core (default) accepts the earlier core receipt without a module_set field.
base7 requires matching verified library evidence and all seven native checks.
game_boot requires the verified 36-module library and pinned 40-file wrapper closure.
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
module_set=core
module_set_seen=no
simulator_arch=arm64
simulator_arch_seen=no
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
        --simulator-arch)
            [ "$simulator_arch_seen" = no ] || die 'Duplicate simulator architecture.'
            simulator_arch=$2; simulator_arch_seen=yes ;;
        --module-set)
            [ "$module_set_seen" = no ] || die 'Duplicate module set.'
            module_set=$2; module_set_seen=yes ;;
        *) die "Unknown option: $1" ;;
    esac
    shift 2
done
case "$module_set" in core|base7|game_boot) ;; *) die 'Module set must be core, base7 or game_boot.' ;; esac
case "$simulator_arch" in arm64|x86_64) ;; *) die 'Simulator architecture must be arm64 or x86_64.' ;; esac
target_arch=arm64
if [ "$simulator_arch" = x86_64 ]; then
    [ "$platform" = simulator ] || die 'x86_64 is simulator-only.'
    target_arch=x86_64
    triple=x86_64-apple-ios15.0-simulator
fi
[ "$sdk" = "$expected_sdk" ] || die 'Explicit SDK must match platform.'
[ -d "$upstream" ] && [ -d "$evidence" ] && [ -f "$library" ] && [ -f "$pyconfig" ] || die 'Missing explicit upstream/evidence/library/pyconfig input.'
for digest in "$library_sha" "$pyconfig_sha"; do
    case "$digest" in *[!0-9a-fA-F]*|'') die 'SHA256 must contain exactly 64 hex digits.' ;; esac
    [ "${#digest}" -eq 64 ] || die 'SHA256 must contain exactly 64 hex digits.'
done
case "$build_date" in ????????) case "$build_date" in *[!0-9]*) die 'Date must be eight digits.' ;; esac ;; *) die 'Date must be eight digits.' ;; esac
[ "$(uname -s)" = Darwin ] || die 'An actual app build requires macOS and Xcode; no build started.'
[ "$target_arch" != x86_64 ] || [ "$(uname -m)" = x86_64 ] || die 'x86_64 simulator requires Intel host.'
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
on_exit() { code=$?; if [ "$completed" != yes ]; then printf 'status=failed_or_incomplete\nmodule_set=%s\nexit_code=%s\nNo runtime PASS.\n' "$module_set" "$code" > "$out/BUILD_RECEIPT.txt"; fi; }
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
    printf 'platform=%s\nsdk=%s\nsdk_path=%s\nsdk_version=%s\ntarget=%s\narchitecture=%s\n' "$platform" "$sdk" "$sdk_path" "$(xcrun --sdk "$sdk" --show-sdk-version)" "$triple" "$target_arch"
} > "$out/TOOLCHAIN.txt"

run python3 - "$source_dir" "$upstream" "$evidence" "$library" "$library_sha" "$pyconfig" "$pyconfig_sha" "$sdk" "$out" "$module_set" "$target_arch" "$triple" <<'PY'
import hashlib, json, pathlib, re, shutil, sys
source, upstream, evidence, library, library_sha, pyconfig, pyconfig_sha, sdk, out, module_set, target_arch, triple = sys.argv[1:]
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
if receipt.get('module_set', 'core') != module_set:
    raise SystemExit('Python library module set differs from requested app mode')
if receipt.get('target_arch', 'arm64') != target_arch:
    raise SystemExit('Python library architecture differs from selected target')
if sdk == 'iphonesimulator' and receipt.get('iphonesimulator_triple', triple) != triple:
    raise SystemExit('Python simulator library triple mismatch')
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
    if name in manifest: raise SystemExit('Duplicate artifact manifest path')
    manifest[name]=digest.lower()
for path, relative, wanted in ((library,'libraries/'+sdk+'-libpython2.7.a',library_sha),(pyconfig,sdk+'-pyconfig.h',pyconfig_sha)):
    if sha(path) != wanted.lower() or manifest.get(relative) != wanted.lower():
        raise SystemExit('Artifact SHA256/manifest mismatch: '+relative)
measured_abi={}
if target_arch == 'x86_64':
    required={'target':'simulator','simulator_arch':'x86_64','target_arch':'x86_64',
              'host_architecture':'x86_64','abi_simulator':'measured-not-executed',
              'iphonesimulator_triple':triple,
              'iphonesimulator_python_platform':'darwin-x86_64-iphonesimulator'}
    if any(receipt.get(k)!=v for k,v in required.items()):
        raise SystemExit('Explicit measured x86_64 simulator receipt required')
    abi_verified={}
    def measured_member(name):
        path=checked(evidence/name,evidence)
        if manifest.get(name)!=sha(path): raise SystemExit('Measured ABI evidence hash mismatch: '+name)
        abi_verified[name]=sha(path)
        return path
    measured_member('RECEIPT.json')
    measured_member('INPUTS.after.sha256')
    target_meta=json.loads(measured_member('TARGET_PATCH_MANIFEST.json').read_text())
    if target_meta.get('commit')!=metadata['commit'] or target_meta.get('tree')!=metadata['tree']:
        raise SystemExit('ABI metadata upstream pin mismatch')
    selected=target_meta.get('simulator_targets',{}).get('x86_64',{})
    if selected != {'target_arch':'x86_64','triple':triple,'configure_host':'x86_64-apple-darwin',
                    'python_platform':'darwin-x86_64-iphonesimulator'}:
        raise SystemExit('Explicit x86_64 simulator target metadata required')
    input_rows={}
    for line in measured_member('INPUTS.before.sha256').read_text().splitlines():
        digest,name=line.split(None,1)
        if name in input_rows: raise SystemExit('Duplicate library source hash row')
        input_rows[name]=digest
    if input_rows.get('source/ios/python_probe/abi_probe.c')!='90c4c477153a3f893a11dd21d17e7fa3fcea2695856bad2391b0b076fd04396e':
        raise SystemExit('ABI measurement source differs from the reviewed probe')
    ir=measured_member('abi/simulator.ll').read_text()
    if not re.search(r'^target triple = "x86_64-apple-ios15\.0(?:\.0)?-simulator"$',ir,re.M):
        raise SystemExit('Measured ABI IR targets another architecture/platform')
    predefined=measured_member('abi/simulator-predefined.txt').read_text()
    if not re.search(r'^#define __x86_64__ 1$',predefined,re.M) or re.search(r'^#define __(?:arm64|aarch64)__',predefined,re.M):
        raise SystemExit('Measured SDK CPU macros are not x86_64')
    config_text=pyconfig.read_text()
    for metric,macro in {'pointer':'VOID_P','long':'LONG','long_double':'LONG_DOUBLE',
                         'size_t':'SIZE_T','fpos_t':'FPOS_T','off_t':'OFF_T',
                         'wchar_t':'WCHAR_T','pthread_t':'PTHREAD_T'}.items():
        values=re.findall(r'^@abi_sizeof_'+metric+r' = .*?constant i64 ([0-9]+),',ir,re.M)
        configs=re.findall(r'^#define SIZEOF_'+macro+r' ([0-9]+)$',config_text,re.M)
        if len(values)!=1 or configs!=values:
            raise SystemExit('Measured ABI/pyconfig mismatch: '+metric)
        measured_abi[metric]=int(values[0])
    fields=set('pointer long long_double size_t fpos_t off_t wchar_t pthread_t va_list'.split())
    sizes={}; alignments={}
    for kind,dest in (('sizeof',sizes),('alignof',alignments)):
        rows=re.findall(r'^@abi_'+kind+r'_([a-z_]+) = .*?constant i64 ([0-9]+),',ir,re.M)
        if len(rows)!=9 or {name for name,value in rows}!=fields or any(int(v)<=0 for n,v in rows):
            raise SystemExit('Incomplete measured ABI values')
        dest.update({name:int(value) for name,value in rows})
    if not re.search(r'^@abi_char_bit = .*?constant i64 8,',ir,re.M):
        raise SystemExit('ABI target is not octet based')
    proof=json.loads(measured_member('abi/simulator-VERIFIED.json').read_text())
    for key,wanted in {'schema_version':1,'status':'verified','target_arch':'x86_64',
                       'target_triple':triple,'python_platform':'darwin-x86_64-iphonesimulator',
                       'cross_compiling':True,'runtime_verified':False,
                       'measured_sizes':sizes,'measured_alignments':alignments}.items():
        if proof.get(key)!=wanted: raise SystemExit('Measured ABI proof mismatch: '+key)
    if proof.get('llvm_target_triple') not in ('x86_64-apple-ios15.0-simulator','x86_64-apple-ios15.0.0-simulator'):
        raise SystemExit('ABI proof LLVM triple mismatch')
    expected_config={'SIZEOF_'+macro:measured_abi[metric] for metric,macro in {
        'pointer':'VOID_P','long':'LONG','long_double':'LONG_DOUBLE','size_t':'SIZE_T',
        'fpos_t':'FPOS_T','off_t':'OFF_T','wchar_t':'WCHAR_T','pthread_t':'PTHREAD_T'}.items()}
    if proof.get('pyconfig_sizes')!=expected_config: raise SystemExit('ABI proof pyconfig size mismatch')
    proof_hashes=proof.get('input_sha256',{})
    for key,path in {'abi_ir':measured_member('abi/simulator.ll'),
                     'predefined':measured_member('abi/simulator-predefined.txt'),
                     'pyconfig':pyconfig,'configure_stdout':measured_member('logs/iphonesimulator-configure.log')}.items():
        if proof_hashes.get(key)!=sha(path): raise SystemExit('ABI proof input hash mismatch: '+key)
    if proof_hashes.get('abi_source')!=input_rows['source/ios/python_probe/abi_probe.c'] or not re.fullmatch(r'[0-9a-f]{64}',proof_hashes.get('makefile','')):
        raise SystemExit('ABI source/Makefile proof missing')
    measured_abi=sizes
    (out/'PYTHON_ABI_INPUTS.json').write_text(json.dumps({'evidence':str(evidence.resolve()),'verified':abi_verified,
        'target_arch':target_arch,'proof':proof},indent=2)+'\n')
if module_set in ('base7','game_boot'):
    family=module_set
    prefix='GAME_BOOT' if family=='game_boot' else 'BASE7'
    module_count=36 if family=='game_boot' else 27
    for key, wanted in {family+'_sources':'verified', family+'_'+sdk:family+'-static-verified-not-executed'}.items():
        if receipt.get(key) != wanted: raise SystemExit('Native module receipt mismatch: '+key)
    verified={}
    def member(name):
        path=checked(evidence/name,evidence)
        digest=sha(path)
        if manifest.get(name) != digest: raise SystemExit('Native module evidence hash mismatch: '+name)
        verified[name]=digest
        return path
    def hashes(path):
        entries={}
        for line in path.read_text().splitlines():
            digest,name=line.split(None,1)
            if name in entries or not re.match(r'^[0-9a-f]{64}$',digest):
                raise SystemExit('Invalid or duplicate base7 hash row')
            entries[name]=digest
        return entries
    for name in ('RECEIPT.json','INPUTS.before.sha256','INPUTS.after.sha256'):
        member(name)
    native_names=('mathmodule.c','_math.c','_math.h','_struct.c','binascii.c',
                  '_collectionsmodule.c','itertoolsmodule.c','_functoolsmodule.c','zlibmodule.c')
    pinned={'Modules/'+name:sha(checked(upstream/'Modules'/name,upstream)) for name in native_names}
    expected_native=dict(zip(('Modules/'+name for name in native_names), (
        '463a61e3fce13ed866d90b4ce4717bd89efa5006f2f4d593f30a3aea82f5736d',
        'c346fb7eb01890041b3888e5b53f7bedf534c8c44fe107486cdcbf7f0c582cf0',
        '9d1a830f976c7d0dd064909ebaefd68ae3057a18cf42cf126cc340d19e8244ab',
        'f3904cc1e5cb481518718216e28eebd082c16e870f1468472cd6af0853c027ba',
        '1e7bcc1fdb7315051443d5a57cfca44a851a9009191844043db32ce663af6380',
        'e8f0984cf260fb240dfac3766da465921ae0b895f5133375e17b16e41fe82a0c',
        'a4c350104c8680adc5c8ce53a7dfe03a02adf145a6ccb0ed450976533231abfc',
        'dcca38fb95c25941f3b0c85d3b66aba80ad6dc5c7d4b4cf62d9335bda790b2f3',
        '71d4ea1d5a71e2480efe5c932a8f55b6edd06fb60c72ed8fad87f815140ce8b0')))
    if family=='game_boot':
        extra=metadata['game_boot_native']
        expected_paths=set(('Modules/timemodule.c Modules/_randommodule.c Modules/md5module.c Modules/md5.c Modules/md5.h '
                            'Modules/shamodule.c Modules/sha256module.c Modules/sha512module.c Modules/_io/_iomodule.c '
                            'Modules/_io/bufferedio.c Modules/_io/bytesio.c Modules/_io/fileio.c Modules/_io/iobase.c '
                            'Modules/_io/stringio.c Modules/_io/textio.c Modules/_io/_iomodule.h '
                            'Modules/operator.c Modules/datetimemodule.c').split())
        if len(extra)!=18 or set(entry['path'] for entry in extra)!=expected_paths:
            raise SystemExit('Incomplete game_boot native source pins')
        expected_native.update({entry['path']:entry['sha256'] for entry in extra})
        pinned.update({entry['path']:sha(checked(upstream/entry['path'],upstream)) for entry in extra})
    if pinned != expected_native: raise SystemExit('Pinned native source hash mismatch')
    for phase in ('expected','before','after'):
        if hashes(member(prefix+'_SOURCES.'+phase+'.sha256')) != pinned:
            raise SystemExit('Native module pinned native source provenance mismatch: '+phase)
    definitions=hashes(member(prefix+'_DEFINITIONS.before.sha256'))
    if definitions != hashes(member(prefix+'_DEFINITIONS.after.sha256')):
        raise SystemExit('Native module definition drift')
    required_definitions={family+'/Setup.local',family+'/zlib-probe.c',family+'/check-'+family+'.py'}
    if family=='game_boot': required_definitions.add(family+'/sdk-api-probe.c')
    if set(definitions) != required_definitions:
        raise SystemExit('Unexpected base7 definitions')
    for name,digest in definitions.items():
        if sha(member(name)) != digest: raise SystemExit('Native module definition hash mismatch')
    setup_sha=definitions[family+'/Setup.local']
    if receipt.get(family+'_setup_sha256') != setup_sha:
        raise SystemExit('Native module setup receipt mismatch')
    if sha(member(family+'/'+sdk+'-Setup.local')) != setup_sha:
        raise SystemExit('Native module target setup differs from template')
    for phase in ('before','configured','after','final'):
        if hashes(member(family+'/'+sdk+'-Setup.'+phase+'.sha256')) != {'Modules/Setup.local':setup_sha}:
            raise SystemExit('Native module target setup drift: '+phase)
    config=member(family+'/'+sdk+'-config.c')
    for phase in ('before','after'):
        if hashes(member(family+'/'+sdk+'-config.'+phase+'.sha256')) != {'Modules/config.c':sha(config)}:
            raise SystemExit('Native module generated config drift')
    baseline=set('thread signal posix errno pwd _sre _codecs _weakref zipimport _symtable xxsubtype marshal imp _ast __main__ __builtin__ sys exceptions gc _warnings'.split())
    additions={'math':'initmath','_struct':'init_struct','binascii':'initbinascii',
               '_collections':'init_collections','itertools':'inititertools',
               '_functools':'init_functools','zlib':'initzlib'}
    if family=='game_boot':
        additions.update({'time':'inittime','_random':'init_random','_md5':'init_md5',
                          '_sha':'init_sha','_sha256':'init_sha256','_sha512':'init_sha512','_io':'init_io',
                          'operator':'initoperator','datetime':'initdatetime'})
    rows=re.findall(r'\{\s*"([^"]+)"\s*,\s*([A-Za-z_][A-Za-z0-9_]*|0)\s*\}',config.read_text())
    if len(rows)!=module_count or set(name for name,fn in rows)!=baseline.union(additions):
        raise SystemExit('Unexpected native module name set for requested mode')
    if any(dict(rows).get(name)!=fn for name,fn in additions.items()):
        raise SystemExit('Native module config init mapping mismatch')
    registry=json.loads(member(family+'/'+sdk+'-MODULES.json').read_text())
    if (registry.get('module_set')!=family or registry.get('module_count')!=module_count or
            len(registry.get('modules',[]))!=module_count or set(registry['modules'])!=baseline.union(additions) or
            registry.get('required_defined_init_symbols')!=sorted('_'+fn for fn in additions.values()) or
            registry.get('runtime_verified') is not False):
        raise SystemExit('Native module registry evidence mismatch')
    (out/('PYTHON_'+prefix+'_INPUTS.json')).write_text(json.dumps({'evidence':str(evidence.resolve()),
        'verified':verified,'native_sources':pinned,'module_set':family},indent=2)+'\n')
config_text=pyconfig.read_text()
if not re.search(r'^#define SIZEOF_VOID_P 8$',config_text,re.M): raise SystemExit('pyconfig does not describe the selected 64-bit target')
include=out/'include'; include.mkdir()
app=out/'OriginsPythonProbe.app'; app.mkdir()
home=app/'Python'; lib=home/'lib/python2.7'; (lib/'lib-dynload').mkdir(parents=True)
stdlib=metadata['stdlib']+(metadata['game_boot_stdlib'] if module_set=='game_boot' else [])
source_hashes=[]
for entry in metadata['headers']+stdlib+[metadata['license']]:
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
(out/'PYTHON_INPUT.json').write_text(json.dumps({'commit':metadata['commit'],'sdk':sdk,'module_set':module_set,'architecture':target_arch,'triple':triple,'measured_abi':measured_abi,'library':str(library),'library_sha256':library_sha.lower(),'pyconfig':str(pyconfig),'pyconfig_sha256':pyconfig_sha.lower()},indent=2)+'\n')
print('Pinned headers/minimal Lib and matching library/pyconfig provenance: PASS')
PY

run xcrun lipo -archs "$out/libpython2.7.a"
[ "$(xcrun lipo -archs "$out/libpython2.7.a")" = "$target_arch" ] || die 'Python archive CPU differs from selected architecture.'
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
compile_mode=(-DORIGINS_PYTHON_BASE7=0 -DORIGINS_PYTHON_GAME_BOOT=0)
module_libraries=()
if [ "$module_set" != core ]; then
    for symbol in _initmath _init_struct _initbinascii _init_collections _inititertools _init_functools _initzlib; do
        grep -Eq "^[[:space:]]*[0-9a-fA-F]+[[:space:]]+T[[:space:]]+${symbol}$" "$out/ARCHIVE_SYMBOLS.txt" || die "Base7 defined init symbol missing: $symbol"
    done
    compile_mode=(-DORIGINS_PYTHON_BASE7=1 -DORIGINS_PYTHON_GAME_BOOT=0)
    if [ "$module_set" = game_boot ]; then
        compile_mode=(-DORIGINS_PYTHON_BASE7=1 -DORIGINS_PYTHON_GAME_BOOT=1)
        for symbol in _inittime _init_random _init_md5 _init_sha _init_sha256 _init_sha512 _init_io _initoperator _initdatetime; do
            grep -Eq "^[[:space:]]*[0-9a-fA-F]+[[:space:]]+T[[:space:]]+${symbol}$" "$out/ARCHIVE_SYMBOLS.txt" || die "Game_boot init symbol missing: $symbol"
        done
        for object in timemodule.o _randommodule.o md5module.o md5.o shamodule.o sha256module.o sha512module.o _iomodule.o bufferedio.o bytesio.o fileio.o iobase.o stringio.o textio.o operator.o datetimemodule.o; do
            [ "$(grep -Fxc "$object" "$out/ARCHIVE_MEMBERS.txt")" -eq 1 ] || die "Game_boot object missing or duplicate: $object"
        done
    fi
    module_libraries=(-lz)
fi
app="$out/OriginsPythonProbe.app"
run "$clang" -target "$triple" -isysroot "$sdk_path" -std=c++14 -O2 -Wall -Wextra \
    "${compile_mode[@]}" -I "$out/include" -c "$source_dir/Embedding.cpp" -o "$out/Embedding.o"
run "$clang" -target "$triple" -isysroot "$sdk_path" -std=c++14 -fobjc-arc -O2 -Wall -Wextra \
    -I "$out/include" -c "$source_dir/main.mm" -o "$out/main.o"
# Both measured iOS target configs request -ldl and CoreFoundation. Keep these
# explicit; do not rely on UIKit/Foundation transitive linkage or host LIBS.
run "$clang" -target "$triple" -isysroot "$sdk_path" "$out/main.o" "$out/Embedding.o" \
    "$out/libpython2.7.a" -framework UIKit -framework Foundation \
    -framework CoreFoundation -ldl "${module_libraries[@]}" -o "$app/OriginsPythonProbe"
run ditto "$source_dir/Info.plist" "$app/Info.plist"
run python3 -c 'import pathlib,plistlib,sys; p=pathlib.Path(sys.argv[1]); d=plistlib.loads(p.read_bytes()); sdk=sys.argv[2]; d.update(CFBundleSupportedPlatforms=["iPhoneOS" if sdk=="iphoneos" else "iPhoneSimulator"],DTPlatformName=sdk,DTSDKName=sdk+sys.argv[3]); p.write_bytes(plistlib.dumps(d,sort_keys=False))' "$app/Info.plist" "$sdk" "$(xcrun --sdk "$sdk" --show-sdk-version)"
run plutil -lint "$app/Info.plist"
[ "$(plutil -extract CFBundleIdentifier raw -o - "$app/Info.plist")" = eu.sorin2.origins.pythonprobe ] || die 'Bundle ID mismatch.'
[ "$(xcrun lipo -archs "$app/OriginsPythonProbe")" = "$target_arch" ] || die 'App CPU differs from selected architecture.'
run xcrun vtool -show-build "$app/OriginsPythonProbe"
[ "$(xcrun vtool -show-build "$app/OriginsPythonProbe" | awk '$1 == "platform" {print $2}')" = "$macho_name" ] || die 'Wrong app Mach-O platform.'
xcrun otool -L "$app/OriginsPythonProbe" > "$out/APP_DEPENDENCIES.txt"
if [ "$module_set" != core ]; then
    grep -Eq '/usr/lib/libz(\.[0-9]+)*\.dylib' "$out/APP_DEPENDENCIES.txt" || die 'Base7 app must link selected SDK libz.'
fi
if codesign -d --verbose=4 "$app/OriginsPythonProbe" > "$out/APP_CODESIGN.txt" 2>&1; then
    grep -q 'Signature=adhoc' "$out/APP_CODESIGN.txt" || die 'Unexpected signing identity.'
else
    grep -q 'code object is not signed at all' "$out/APP_CODESIGN.txt" || die 'Unrecognized signature state.'
fi
[ ! -e "$app/_CodeSignature" ] && [ ! -e "$app/embedded.mobileprovision" ] || die 'Unexpected signing material.'
mkdir "$out/artifacts"
run ditto "$app" "$out/artifacts/OriginsPythonProbe.app"
run tar -czf "$out/artifacts/OriginsPythonProbe-${platform}-${target_arch}-unsigned.app.tar.gz" -C "$out/artifacts" OriginsPythonProbe.app
if [ "$platform" = device ]; then
    mkdir -p "$out/package/Payload"
    run ditto "$app" "$out/package/Payload/OriginsPythonProbe.app"
    run ditto -c -k --sequesterRsrc --keepParent "$out/package/Payload" "$out/artifacts/OriginsPythonProbe-unsigned.ipa"
fi
hash_inputs > "$out/SOURCES.after.sha256"
cmp "$out/SOURCES.before.sha256" "$out/SOURCES.after.sha256" || die 'Own source changed during build.'
run python3 - "$source_dir" "$upstream" "$library" "$library_sha" "$pyconfig" "$pyconfig_sha" "$out" "$module_set" <<'PY'
import hashlib,json,pathlib,sys
source,upstream,library,library_sha,config,config_sha,out,module_set=sys.argv[1:]
source,upstream,out=map(pathlib.Path,(source,upstream,out)); m=json.loads((source/'UPSTREAM.json').read_text())
def sha(path):
    h=hashlib.sha256()
    with pathlib.Path(path).open('rb') as f:
        for b in iter(lambda:f.read(1024*1024),b''): h.update(b)
    return h.hexdigest()
lines=[]
stdlib=m['stdlib']+(m['game_boot_stdlib'] if module_set=='game_boot' else [])
for e in m['headers']+stdlib+[m['license']]:
    digest=sha(upstream/e['path'])
    if digest!=e['sha256']: raise SystemExit('Pinned source changed during app build')
    lines.append(digest+'  '+e['path'])
(out/'PYTHON_SOURCE.after.sha256').write_text('\n'.join(lines)+'\n')
if sha(library)!=library_sha.lower() or sha(config)!=config_sha.lower(): raise SystemExit('Library/config changed during app build')
for filename in ('PYTHON_BASE7_INPUTS.json','PYTHON_GAME_BOOT_INPUTS.json','PYTHON_ABI_INPUTS.json'):
    if (out/filename).exists():
        native=json.loads((out/filename).read_text())
        for name,digest in native['verified'].items():
            if sha(pathlib.Path(native['evidence'])/name)!=digest: raise SystemExit('Native evidence changed during app build')
        for name,digest in native.get('native_sources',{}).items():
            if sha(upstream/name)!=digest: raise SystemExit('Native source changed during app build')
PY
cmp "$out/PYTHON_SOURCE.before.sha256" "$out/PYTHON_SOURCE.after.sha256"
(cd "$out/artifacts" && find . -type f -print | sort | while IFS= read -r f; do shasum -a 256 "$f"; done) > "$out/ARTIFACTS.sha256"
printf 'status=python_app_candidate_built\nplatform=%s\nmodule_set=%s\narchitecture=%s\ntriple=%s\nminimum_ios=15.0\nNOT VERIFIED: interpreter execution, imports, Unicode, C++ bridge, finalization, full stdlib/native modules or phone E2E.\n' "$platform" "$module_set" "$target_arch" "$triple" > "$out/BUILD_RECEIPT.txt"
completed=yes
printf 'Python app build candidate only: %s\n' "$out/artifacts"

#!/bin/bash
# Public Crypto++ scalar static library/API-link probe; never executes target code.
set -euo pipefail
export LC_ALL=C
export GIT_TERMINAL_PROMPT=0
if [ "$#" -eq 1 ] && { [ "$1" = --help ] || [ "$1" = -h ]; }; then
    printf '%s\n' 'Usage: bash tools/ios/build_cryptopp_probe.sh --target device|simulator --run-id ID' \
      'Requires full Xcode, Python 3 and Make; fetches only pinned public Crypto++.' \
      'ARM64 / iOS18 / C++14 / libc++ / ASM off. No target execution or signing.'
    exit 0
fi
target= run_id=
while [ "$#" -gt 0 ]; do
    [ "$#" -ge 2 ] || { echo 'Missing option value' >&2; exit 2; }
    case "$1" in
        --target) [ -z "$target" ] || exit 2; target=$2 ;;
        --run-id) [ -z "$run_id" ] || exit 2; run_id=$2 ;;
        *) echo 'Unknown option' >&2; exit 2 ;;
    esac
    shift 2
done
case "$target" in device|simulator) ;; *) echo 'Invalid target' >&2; exit 2 ;; esac
case "$run_id" in ''|*[!A-Za-z0-9._-]*|.|..) echo 'Unsafe run ID' >&2; exit 2 ;; esac
[ "${#run_id}" -le 80 ] || exit 2
[ "$(uname -s)" = Darwin ] || { echo 'Actual macOS/Xcode required; no build started' >&2; exit 2; }
command -v python3 >/dev/null
root=$(cd "$(dirname "$0")/../.." && pwd -P)
python3 - "$root" "$target" "$run_id" <<'PY'
import hashlib, json, os, pathlib, re, shlex, shutil, signal, struct, subprocess, sys, time

ROOT=pathlib.Path(sys.argv[1]).resolve(); TARGET=sys.argv[2]; RUN_ID=sys.argv[3]
PIN='9dcc26c58213abb8351fbb1b2a7a1d2c667366e4'
TREE='62a4633d381a6c855c3a00a8b878ae37df72afa7'
URL='https://github.com/weidai11/cryptopp.git'
LIST_SHA='ba99e1e7f9da988feea44b76f7676f927ce109cf2a595a550945ca674dd73a51'
CRITICAL={
    'GNUmakefile-cross':'7ef3ed4584498d516bb03543f93f8b1868561263db97c8a4238e1071c217dbdb',
    'config.h':'c9004931ad78512582e16239bb4f426fbe4291c9326e78ad6e0d3c77cbf7681c',
    'License.txt':'f29d65ae3f0c8e327284f193524643ffb4d682fcca3e1740a5c6cbab0e720583',
}
SDK='iphoneos' if TARGET=='device' else 'iphonesimulator'
PLATFORM=2 if TARGET=='device' else 7
TRIPLE='arm64-apple-ios18.0'+('' if TARGET=='device' else '-simulator')
EXPECTED_HOST='x86_64' if TARGET=='device' else 'arm64'
STOP=ROOT/'work/20261201_port_progress/OVERNIGHT_STOP_20261201.json'
OUT=ROOT/'build/cryptopp_probe'/RUN_ID
for path in (ROOT/'build',OUT.parent,OUT):
    if path.is_symlink(): raise SystemExit('Symlink output path rejected')
if OUT.exists(): raise SystemExit('Output exists; preserve evidence and choose a new run ID')
if STOP.exists(): raise SystemExit('Stop marker present')
OUT.mkdir(parents=True)
PUB=OUT/'publish';PUB.mkdir();LOG=PUB/'logs';LOG.mkdir()
SOURCE=OUT/'upstream';BUILD=OUT/'target'
deadline=time.monotonic()+1080
commands=[]; own_before={}; upstream_before={}; tracked=[]; build_inputs={}
receipt={'schema':1,'status':'incomplete','target':TARGET,'sdk':SDK,'triple':TRIPLE,
         'architecture':'arm64','minimum_ios':'18.0','cxx_standard':'c++14','asm':'disabled',
         'upstream_url':URL,'upstream_commit':PIN,'upstream_tree':TREE,
         'expected_library_objects':173,'source_commit':os.environ.get('GITHUB_SHA'),
         'runtime_executed':False,'explicit_signing_performed':False,'game_compatibility':'not established'}

def sha(path): return hashlib.sha256(path.read_bytes()).hexdigest()
def write_json(path,value): path.write_text(json.dumps(value,indent=2,sort_keys=True)+'\n',encoding='utf-8')
def manifest(path,values):
    path.write_text(''.join(digest+'  '+name+'\n' for name,digest in sorted(values.items())),encoding='utf-8')
def guard():
    if STOP.exists(): raise RuntimeError('Stop marker present')
    if time.monotonic()>=deadline: raise RuntimeError('1080 second probe budget exhausted')
def run(args,label,timeout=120,cwd=None):
    guard();args=[str(x) for x in args]
    entry={'label':label,'argv':args,'started_utc':time.strftime('%Y-%m-%dT%H:%M:%SZ',time.gmtime())}
    commands.append(entry);write_json(PUB/'COMMANDS.json',commands)
    process=subprocess.Popen(args,cwd=cwd,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE,start_new_session=True)
    expires=min(deadline,time.monotonic()+timeout)
    try:
        while True:
            guard()
            if time.monotonic()>=expires: raise RuntimeError(label+' timed out')
            try: stdout,stderr=process.communicate(timeout=min(1,max(.01,expires-time.monotonic())));break
            except subprocess.TimeoutExpired: pass
    except BaseException:
        try: os.killpg(process.pid,signal.SIGKILL)
        except ProcessLookupError: pass
        stdout,stderr=process.communicate()
        raise
    finally:
        if process.poll() is None:
            os.killpg(process.pid,signal.SIGKILL);stdout,stderr=process.communicate()
        (LOG/(label+'.stdout')).write_bytes(stdout)
        (LOG/(label+'.stderr')).write_bytes(stderr)
        entry['exit_code']=process.returncode
        write_json(PUB/'COMMANDS.json',commands)
    if process.returncode: raise RuntimeError(label+' exited '+str(process.returncode))
    return stdout.decode('utf-8',errors='strict').strip()
def checked(base,name):
    rel=pathlib.PurePosixPath(name)
    if rel.is_absolute() or '..' in rel.parts or '\n' in name or '\r' in name:
        raise RuntimeError('Unsafe source path')
    path=base.joinpath(*rel.parts)
    for part in (path,*path.parents):
        if part==base.parent: break
        if part.is_symlink(): raise RuntimeError('Symlink source path')
    if not path.is_file(): raise RuntimeError('Missing source file '+name)
    return path
def hashes(base,names): return {name:sha(checked(base,name)) for name in names}
def own_inputs():
    paths={'source/ios/native_deps_probe/cryptopp_api_probe.cpp':ROOT/'source/ios/native_deps_probe/cryptopp_api_probe.cpp',
           'tools/ios/build_cryptopp_probe.sh':ROOT/'tools/ios/build_cryptopp_probe.sh'}
    candidates=[ROOT/'tools/ios/github-actions-cryptopp-probe.yml',ROOT.parent/'.github/workflows/ios-cryptopp-probe.yml']
    existing=[p for p in candidates if p.is_file()]
    if not existing or any(p.is_symlink() for p in existing): raise RuntimeError('Missing/symlinked workflow')
    if len({sha(p) for p in existing})!=1: raise RuntimeError('Local and published workflow differ')
    paths['workflow/ios-cryptopp-probe.yml']=existing[0]
    if any(not p.is_file() or p.is_symlink() for p in paths.values()): raise RuntimeError('Invalid own input')
    return paths
def source_list(base):
    make=(base/'GNUmakefile-cross').read_text(encoding='utf-8')
    rule='SRCS := cryptlib.cpp cpu.cpp integer.cpp $(filter-out cryptlib.cpp cpu.cpp integer.cpp pch.cpp simple.cpp cryptlib_bds.cpp,$(sort $(wildcard *.cpp)))'
    if rule not in make: raise RuntimeError('Pinned public source-list rule changed')
    tests=re.search(r'^TESTSRCS := (.+)$',make,re.M)
    if not tests: raise RuntimeError('Public test source list missing')
    exclude=set(tests.group(1).split())|{'pch.cpp','simple.cpp','cryptlib_bds.cpp'}
    first=['cryptlib.cpp','cpu.cpp','integer.cpp']
    names=first+sorted(p.name for p in base.glob('*.cpp') if p.name not in exclude and p.name not in first)
    if len(names)!=173 or hashlib.sha256(('\n'.join(names)+'\n').encode()).hexdigest()!=LIST_SHA:
        raise RuntimeError('Public library source list differs from the 173 pinned units')
    return names
def version_code(text):
    parts=[int(x) for x in text.split('.')]
    if len(parts)>3: raise RuntimeError('Unrecognized SDK version')
    parts += [0]*(3-len(parts))
    return (parts[0]<<16)|(parts[1]<<8)|parts[2]
def check_macros(text):
    macros={name:value.strip() for name,value in re.findall(r'^#define[ \t]+([A-Za-z_][A-Za-z0-9_]*)[ \t]+([^\n]*)$',text,re.M)}
    for name,value in [('__APPLE__','1'),('__MACH__','1'),('CRYPTOPP_VERSION','820'),
                       ('CRYPTOPP_DISABLE_ASM','1'),('CRYPTOPP_BOOL_ARMV8','1'),('CRYPTOPP_NO_CPU_FEATURE_PROBES','1'),
                       ('__ENVIRONMENT_IPHONE_OS_VERSION_MIN_REQUIRED__','180000')]:
        if macros.get(name)!=value: raise RuntimeError('Target macro mismatch: '+name)
    if not any(macros.get(name)=='1' for name in ('__arm64__','__aarch64__')):
        raise RuntimeError('Missing ARM64 macro')
    for name in ('NEON','ASIMD','AES','SHA','PMULL','CRC32'):
        if macros.get('CRYPTOPP_ARM_'+name+'_AVAILABLE')=='1': raise RuntimeError('Unexpected hardware acceleration')
def macho(data,expected_type,sdk_version):
    if len(data)<32: raise RuntimeError('Truncated Mach-O')
    magic,cpu,subtype,filetype,ncmds,size,flags,reserved=struct.unpack_from('<IiiIIIII',data)
    if magic!=0xfeedfacf or cpu!=0x100000c or filetype!=expected_type:
        raise RuntimeError('Expected ARM64 Mach-O file type '+str(expected_type))
    offset=32;build=[]
    if 32+size>len(data): raise RuntimeError('Truncated load commands')
    for unused in range(ncmds):
        if offset+8>32+size: raise RuntimeError('Truncated load command')
        cmd,length=struct.unpack_from('<II',data,offset)
        if length<8 or offset+length>32+size: raise RuntimeError('Invalid load command')
        if cmd in (0x24,0x25,0x2f,0x30): raise RuntimeError('Legacy minimum-version command')
        if cmd==0x32:
            if length<24: raise RuntimeError('Invalid build-version command')
            platform,minimum,sdk,tools=struct.unpack_from('<IIII',data,offset+8)
            build.append((platform,minimum,sdk))
        offset+=length
    # Relocatable Mach-O objects may encode SDK 0; the final link must encode
    # the selected SDK. Platform and deployment minimum are strict for both.
    if (offset!=32+size or len(build)!=1 or build[0][:2]!=(PLATFORM,18<<16) or
            build[0][2] not in ({0,sdk_version} if expected_type==1 else {sdk_version})):
        raise RuntimeError('Mach-O platform/minimum/SDK mismatch: '+repr(build))
    return {'cpu':'arm64','filetype':filetype,'platform':PLATFORM,'minimum':'18.0','sdk_code':build[0][2]}
def archive_members(data):
    if not data.startswith(b'!<arch>\n'): raise RuntimeError('Expected regular ar archive')
    offset=8;members={}
    while offset<len(data):
        if offset+60>len(data): raise RuntimeError('Truncated ar header')
        header=data[offset:offset+60];offset+=60
        if header[58:60]!=b'`\n': raise RuntimeError('Invalid ar header')
        length=int(header[48:58].decode('ascii').strip())
        body=data[offset:offset+length]
        if len(body)!=length: raise RuntimeError('Truncated ar member')
        offset+=length+(length%2)
        name=header[:16].decode('ascii').strip()
        if name.startswith('#1/'):
            n=int(name[3:]);name=body[:n].rstrip(b'\0').decode('utf-8');body=body[n:]
        else: name=name.rstrip('/')
        if name.startswith('__.SYMDEF') or name in ('','/','/SYM64'): continue
        if '/' in name or name in members or not name.endswith('.o'): raise RuntimeError('Unexpected/duplicate archive member '+name)
        members[name]=body
    if offset!=len(data): raise RuntimeError('Invalid ar alignment')
    return members

code=1
try:
    paths=own_inputs();own_before={name:sha(p) for name,p in paths.items()}
    manifest(PUB/'INPUTS.before.sha256',own_before)
    own_dir=PUB/'own';own_dir.mkdir()
    for name,p in paths.items(): shutil.copyfile(p,own_dir/p.name)
    for tool in ('git','make','xcrun','xcodebuild','sw_vers'):
        if not shutil.which(tool): raise RuntimeError('Missing existing tool '+tool)
    host=run(['uname','-m'],'host-arch')
    if host!=EXPECTED_HOST: raise RuntimeError('Unexpected host architecture for target')
    run(['sw_vers'],'macos-version');run(['xcodebuild','-version'],'xcode-version')
    sdk_path=run(['xcrun','--sdk',SDK,'--show-sdk-path'],'sdk-path')
    sdk_text=run(['xcrun','--sdk',SDK,'--show-sdk-version'],'sdk-version')
    sdk_version=version_code(sdk_text)
    if sdk_version<(18<<16): raise RuntimeError('SDK older than minimum target')
    clang=run(['xcrun','--sdk',SDK,'--find','clang++'],'clang-path')
    libtool=run(['xcrun','--sdk',SDK,'--find','libtool'],'libtool-path')
    ranlib=run(['xcrun','--sdk',SDK,'--find','ranlib'],'ranlib-path')
    compiler=run([clang,'--version'],'clang-version')
    if 'Apple clang' not in compiler: raise RuntimeError('Expected Apple clang')
    receipt.update(host=host,sdk_path=sdk_path,sdk_version=sdk_text)
    # These settings are process-local; no credentials/configuration are logged.
    os.environ.update(GIT_TERMINAL_PROMPT='0',GIT_ASKPASS='/usr/bin/false',
                      GIT_CONFIG_GLOBAL=os.devnull,GIT_CONFIG_NOSYSTEM='1')
    run(['git','init',SOURCE],'source-init')
    run(['git','-C',SOURCE,'remote','add','origin',URL],'source-origin')
    run(['git','-C',SOURCE,'-c','credential.helper=','-c','http.extraHeader=','fetch','--no-tags','--depth=1','origin',PIN],'source-fetch',180)
    run(['git','-C',SOURCE,'checkout','--detach','FETCH_HEAD'],'source-checkout')
    if run(['git','-C',SOURCE,'rev-parse','HEAD'],'source-head')!=PIN: raise RuntimeError('Wrong source commit')
    if run(['git','-C',SOURCE,'rev-parse','HEAD^{tree}'],'source-tree')!=TREE: raise RuntimeError('Wrong source tree')
    if run(['git','-C',SOURCE,'status','--porcelain=v1','--untracked-files=all'],'source-clean'): raise RuntimeError('Upstream not clean')
    tracked=run(['git','-C',SOURCE,'ls-files','-z'],'source-files').split('\0')
    tracked=[name for name in tracked if name]
    upstream_before=hashes(SOURCE,tracked);manifest(PUB/'UPSTREAM.before.sha256',upstream_before)
    for name,digest in CRITICAL.items():
        if upstream_before.get(name)!=digest: raise RuntimeError('Pinned critical source mismatch: '+name)
    shutil.copyfile(SOURCE/'License.txt',PUB/'License.txt')
    shutil.copytree(SOURCE,BUILD,ignore=shutil.ignore_patterns('.git'))
    # Upstream make creates this from the same public template when absent.
    # Create it before measuring target inputs; it is excluded from LIBOBJS.
    shutil.copyfile(BUILD/'adhoc.cpp.proto',BUILD/'adhoc.cpp')
    units=source_list(BUILD)
    (PUB/'LIBRARY_SOURCES.txt').write_text('\n'.join(units)+'\n',encoding='utf-8')
    build_inputs=hashes(BUILD,tracked+['adhoc.cpp'])
    manifest(PUB/'TARGET_INPUTS.before.sha256',build_inputs)
    flags=['-target',TRIPLE,'-isysroot',sdk_path,'-std=c++14','-stdlib=libc++','-O2','-DNDEBUG',
           '-fPIC','-fexceptions','-frtti','-DCRYPTOPP_DISABLE_ASM=1']
    receipt['flags']=flags
    macro_text=run([clang,*flags,'-I',BUILD,'-dM','-E','-x','c++','-include','config.h','/dev/null'],'target-macros')
    check_macros(macro_text)
    run(['make','-f','GNUmakefile-cross','-j2','libcryptopp.a','IS_IOS=1','IS_ANDROID=0','IS_ARM_EMBEDDED=0','IOS_ARCH=arm64',
         'CXX='+shlex.quote(clang),'AR='+shlex.quote(libtool),'ARFLAGS=-static -o','RANLIB='+shlex.quote(ranlib),
         'CXXFLAGS='+shlex.join(flags)],'static-library',900,BUILD)
    archive=BUILD/'libcryptopp.a'
    expected={name[:-4]+'.o' for name in units}
    members=archive_members(archive.read_bytes())
    if set(members)!=expected or len(members)!=173: raise RuntimeError('Archive differs from 173 expected object names')
    audits={name:macho(data,1,sdk_version) for name,data in members.items()}
    write_json(PUB/'ARCHIVE_AUDIT.json',audits)
    run(['xcrun','ar','-t',archive],'archive-members')
    run(['xcrun','nm','-g',archive],'archive-symbols')
    undefined=run(['xcrun','nm','-u',archive],'archive-undefined')
    if 'android_getCpu' in undefined: raise RuntimeError('Unexpected Android CPU dependency')
    smoke=PUB/('cryptopp-'+TARGET+'-api-link')
    run([clang,*flags,'-I',BUILD,paths['source/ios/native_deps_probe/cryptopp_api_probe.cpp'],archive,'-o',smoke],'api-link')
    write_json(PUB/'SMOKE_MACHO.json',macho(smoke.read_bytes(),2,sdk_version))
    deps=run(['xcrun','otool','-L',smoke],'smoke-dependencies')
    dep_names=[line.strip().split(' (',1)[0] for line in deps.splitlines()[1:] if line.strip()]
    allowed={'/usr/lib/libc++.1.dylib','/usr/lib/libSystem.B.dylib'}
    if not dep_names or any(name not in allowed for name in dep_names): raise RuntimeError('Unexpected dynamic dependency')
    run(['xcrun','vtool','-show-build',smoke],'smoke-build-version')
    shutil.copyfile(archive,PUB/'libcryptopp.a')
    include=PUB/'include/cryptopp';include.mkdir(parents=True)
    for name in tracked:
        if '/' not in name and name.endswith('.h') and name!='resource.h': shutil.copyfile(SOURCE/name,include/name)
    extras={p.relative_to(BUILD).as_posix() for p in BUILD.rglob('*') if p.is_file()}-set(build_inputs)
    if extras!=expected|{'libcryptopp.a'}: raise RuntimeError('Unexpected target build output files')
    receipt.update(status='static-library-and-api-link-verified-not-executed',archive_objects=len(members),
                   library_sha256=sha(PUB/'libcryptopp.a'),smoke_sha256=sha(smoke),upstream='verified',inputs='unchanged')
    code=0
except BaseException as exc:
    receipt['error']=str(exc)
    print('Crypto++ probe failed: '+str(exc),file=sys.stderr)
finally:
    try:
        if own_before:
            after={name:sha(p) for name,p in own_inputs().items()};manifest(PUB/'INPUTS.after.sha256',after)
            if after!=own_before: raise RuntimeError('Own inputs changed')
        if upstream_before:
            after=hashes(SOURCE,tracked);manifest(PUB/'UPSTREAM.after.sha256',after)
            if after!=upstream_before: raise RuntimeError('Upstream source changed')
        if build_inputs:
            after=hashes(BUILD,list(build_inputs));manifest(PUB/'TARGET_INPUTS.after.sha256',after)
            if after!=build_inputs: raise RuntimeError('Target source inputs changed')
    except BaseException as exc:
        code=1;receipt['error']=str(exc);receipt['status']='input-verification-failed'
    receipt['exit_code']=code
    write_json(PUB/'BUILD_RECEIPT.json',receipt)
    payload={p.relative_to(PUB).as_posix():sha(p) for p in PUB.rglob('*') if p.is_file() and p.name!='ARTIFACTS.sha256'}
    manifest(PUB/'ARTIFACTS.sha256',payload)
print('Crypto++ result: '+receipt['status']+'; runtime_executed=false')
raise SystemExit(code)
PY

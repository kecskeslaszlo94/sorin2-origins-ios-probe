#!/bin/bash
# Own, hash-selected simulator app only. No signing or device interaction.
set -euo pipefail
export LC_ALL=C
unset PYTHONHOME PYTHONPATH PYTHONSTARTUP
export PYTHONDONTWRITEBYTECODE=1
script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$script_dir/../.." && pwd -P)
usage() {
    echo 'Usage: run_simulator_app_probe.sh graphics|python --archive FILE --sha256 HEX --output NEW_DIRECTORY'
    echo '       run_simulator_app_probe.sh --cleanup-only OUTPUT_DIRECTORY [OWNER_TOKEN]'
    echo 'Exit 0 means screenshot captured and own simulator deleted; launch may be unconfirmed. NOT functional PASS.'
}
if [ "${1:-}" = --help ]; then usage; exit 0; fi
mode=run; kind=; archive=; digest=; output=; token=
if [ "${1:-}" = --cleanup-only ]; then
    [ "$#" -ge 2 ] && [ "$#" -le 3 ] || { usage; exit 2; }
    mode=cleanup; output=$2; token=${3:-}
else
    [ "$#" -ge 1 ] || { usage; exit 2; }
    kind=$1; shift
    case "$kind" in graphics|python) ;; *) usage; exit 2 ;; esac
    while [ "$#" -gt 0 ]; do
        [ "$#" -ge 2 ] || { usage; exit 2; }
        case "$1" in
            --archive) [ -z "$archive" ] || exit 2; archive=$2 ;;
            --sha256) [ -z "$digest" ] || exit 2; digest=$2 ;;
            --output) [ -z "$output" ] || exit 2; output=$2 ;;
            *) usage; exit 2 ;;
        esac
        shift 2
    done
    [ -n "$archive" ] && [ -n "$output" ] && [[ "$digest" =~ ^[[:xdigit:]]{64}$ ]] || { usage; exit 2; }
    token=$(python3 -c 'import uuid; print(uuid.uuid4())')
    finish() {
        code=$?
        trap - EXIT INT TERM HUP
        set +e
        bash "$script_dir/run_simulator_app_probe.sh" --cleanup-only "$output" "$token"
        cleanup_code=$?
        [ "$cleanup_code" -eq 0 ] || code=1
        exit "$code"
    }
    trap finish EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP
fi
python3 - "$mode" "$root" "$kind" "$archive" "$digest" "$output" "$token" <<'PY_SIMULATOR'
import hashlib, json, os, pathlib, plistlib, re, shutil, struct, subprocess, sys, tarfile, time, uuid

mode, root, kind, archive, expected, output, token = sys.argv[1:]
root = pathlib.Path(root).resolve()
raw_out = pathlib.Path(output).absolute()
if any(p.is_symlink() for p in (raw_out, *raw_out.parents)):
    raise SystemExit('Symlinked output path')
out = raw_out.resolve()
base = root / 'work/20261201_port_progress/simulator_runtime'
out.relative_to(base)  # Only this task's own output tree is writable.
if out == base or any(p.is_symlink() for p in (out, *out.parents)):
    raise SystemExit('Unsafe or symlinked output path')
if any(c in str(out) for c in '\r\n'):
    raise SystemExit('Line break in output path')
if subprocess.check_output(['uname', '-s'], text=True).strip() != 'Darwin':
    raise SystemExit('Requires macOS; no simulator action attempted')
deadline = time.monotonic() + 240

def write(name, value):
    (out / name).write_text(json.dumps(value, indent=2) + '\n')

def evidence_hashes():
    files = sorted(p for p in out.iterdir() if p.is_file() and
                   (p.suffix in ('.json','.jsonl','.log','.png')))
    (out/'EVIDENCE.sha256').write_text(''.join(hashlib.sha256(p.read_bytes()).hexdigest()+'  '+p.name+'\n' for p in files))

def run(label, args, timeout=30, check=True, cleanup=False, output_filter=None):
    limit = timeout if cleanup else min(timeout, max(0.1, deadline-time.monotonic()))
    started = time.time()
    try:
        p = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                           text=True, timeout=limit)
        code, stdout, stderr = p.returncode, p.stdout, p.stderr
    except subprocess.TimeoutExpired as e:
        code = 124
        stdout = e.stdout or ''
        stderr = e.stderr or ''
        if isinstance(stdout, bytes): stdout = stdout.decode(errors='replace')
        if isinstance(stderr, bytes): stderr = stderr.decode(errors='replace')
        stderr += '\nCommand exceeded bounded timeout.'
    if output_filter:
        stdout = '\n'.join(line for line in stdout.splitlines() if re.search(output_filter,line))+'\n'
    (out / (label+'.stdout.log')).write_text(stdout)
    (out / (label+'.stderr.log')).write_text(stderr)
    with (out / 'COMMANDS.jsonl').open('a') as f:
        f.write(json.dumps({'step':label, 'argv':args, 'started_unix':started,
                            'elapsed_seconds':time.time()-started, 'exit_code':code})+'\n')
    if check and code:
        raise RuntimeError(label+' failed with exit '+str(code))
    return code, stdout

def devices(data):
    return [(runtime, d) for runtime, entries in data['devices'].items() for d in entries]

if mode == 'cleanup':
    if not out.exists() or not (out/'OWNER.json').exists():
        raise SystemExit(0)
    owner = json.loads((out/'OWNER.json').read_text())
    if token and owner.get('token') != token:
        raise SystemExit(0)  # This invocation did not create the existing output.
    if not re.fullmatch(r'OriginsProbe-(graphics|python)-[0-9a-f-]{36}', owner['name']):
        raise SystemExit('Invalid ownership record')
    code, raw = run('cleanup-list-before', ['xcrun','simctl','list','devices','--json'], 10, False, True)
    if code: raise SystemExit('Cannot verify simulator ownership for cleanup')
    current = devices(json.loads(raw))
    matches = [(r,d) for r,d in current if d.get('name') == owner['name']
               and r == owner['runtime'] and d['udid'] not in owner['initial_udids']]
    if owner.get('udid'):
        matches = [(r,d) for r,d in matches if d['udid'] == owner['udid']]
    if len(matches) > 1: raise SystemExit('Ambiguous own simulator; refusing cleanup')
    if matches:
        _, d = matches[0]
        udid = d['udid']
        if not re.fullmatch(r'[0-9A-Fa-f-]{36}', udid): raise SystemExit('Invalid own UDID')
        if d.get('state') != 'Shutdown':
            run('cleanup-shutdown', ['xcrun','simctl','shutdown',udid], 15, False, True)
        run('cleanup-delete', ['xcrun','simctl','delete',udid], 15, False, True)
        _, raw = run('cleanup-list-after', ['xcrun','simctl','list','devices','--json'], 10, True, True)
        gone = all(x['udid'] != udid for _,x in devices(json.loads(raw)))
    else:
        udid = owner.get('udid')
        gone = not udid or all(x['udid'] != udid for _,x in current)
    write('CLEANUP.json', {'own_udid':udid, 'deleted_and_absent':gone,
                           'other_simulators_touched':False})
    evidence_hashes()
    if not gone: raise SystemExit('Own simulator still exists after cleanup')
    raise SystemExit(0)

if out.exists(): raise SystemExit('Output exists; preserve it and use a new directory')
out.mkdir(parents=True)
receipt = {'kind':kind, 'status':'incomplete', 'functional_pass':None,
           'screenshot_is_functional_proof':False, 'runtime_limit_seconds':240}
try:
    source = root/'tools/ios/run_simulator_app_probe.sh'
    inputs = [source]
    for candidate in (root/'tools/ios/github-actions-simulator-app-run.yml',root.parent/'.github/workflows/ios-simulator-app-run.yml'):
        if candidate.is_file(): inputs.append(candidate)
    write('SOURCE.json', {'inputs':[{'path':str(p.relative_to(root)) if p.is_relative_to(root) else '../.github/workflows/ios-simulator-app-run.yml', 'sha256':hashlib.sha256(p.read_bytes()).hexdigest()} for p in inputs]})
    path = pathlib.Path(archive)
    if not path.is_file() or path.is_symlink() or any(p.is_symlink() for p in path.parents):
        raise RuntimeError('Archive must be a regular non-symlinked file')
    if path.stat().st_size > 256*1024*1024: raise RuntimeError('Archive too large')
    actual = hashlib.sha256(path.read_bytes()).hexdigest()
    if actual != expected.lower(): raise RuntimeError('Archive SHA256 mismatch')
    name = 'OriginsGraphicsProbe' if kind == 'graphics' else 'OriginsPythonProbe'
    bundle = 'eu.sorin2.origins.'+('graphicsprobe' if kind == 'graphics' else 'pythonprobe')
    app_root = name+'.app'
    allow = {app_root+'/'+name, app_root+'/Info.plist'}
    pinned = {}
    if kind == 'graphics':
        allow.update(app_root+'/'+x for x in ('ANGLE-LICENSE.txt','APACHE-2.0.txt','THIRD_PARTY_NOTICES.txt'))
        allow.update(app_root+'/Frameworks/'+n+'.framework/'+leaf
                     for n in ('libEGL','libGLESv2') for leaf in (n,'Info.plist'))
    else:
        meta = json.loads((root/'source/ios/python_app_probe/UPSTREAM.json').read_text(encoding='utf-8-sig'))
        for entry in meta['stdlib']:
            rel = pathlib.PurePosixPath(entry['path']).relative_to('Lib')
            dest = app_root+'/Python/lib/python2.7/'+str(rel)
            allow.add(dest); pinned[dest] = entry['sha256']
        allow.update((app_root+'/CPYTHON-LICENSE.txt',app_root+'/Python/probe/probe_smoke.py'))
    dirs = {app_root}
    for file in allow:
        dirs.update(str(p) for p in pathlib.PurePosixPath(file).parents if str(p) != '.')
    if kind == 'python': dirs.add(app_root+'/Python/lib/python2.7/lib-dynload')
    extracted = out/'extracted'; extracted.mkdir()
    with tarfile.open(path,'r:gz') as package:
        members = package.getmembers()
        if len(members) > 512: raise RuntimeError('Too many tar members')
        seen = set(); size = 0
        for member in members:
            rel = pathlib.PurePosixPath(member.name)
            key = str(rel)
            if rel.is_absolute() or '..' in rel.parts or '\\' in member.name or key in seen:
                raise RuntimeError('Unsafe or duplicate tar member')
            seen.add(key)
            if member.isdir() and key in dirs: continue
            if member.type not in (tarfile.REGTYPE,tarfile.AREGTYPE) or key not in allow:
                raise RuntimeError('Non-allowlisted tar member: '+key)
            size += member.size
            if size > 256*1024*1024: raise RuntimeError('Expanded archive too large')
        if not allow.issubset(seen): raise RuntimeError('Missing app files')
        for member in members:
            if not member.isfile(): continue
            dest = extracted/member.name
            dest.parent.mkdir(parents=True,exist_ok=True)
            with package.extractfile(member) as a, dest.open('wb') as b: shutil.copyfileobj(a,b)
            dest.chmod(0o755 if dest.name in (name,'libEGL','libGLESv2') else 0o644)
            if member.name in pinned and hashlib.sha256(dest.read_bytes()).hexdigest() != pinned[member.name]:
                raise RuntimeError('Pinned stdlib file changed')
    app = extracted/app_root
    info = plistlib.loads((app/'Info.plist').read_bytes())
    minimum = '18.0' if kind == 'graphics' else '15.0'
    if info.get('CFBundleIdentifier') != bundle or info.get('CFBundleExecutable') != name:
        raise RuntimeError('Unexpected bundle identity')
    if info.get('CFBundleSupportedPlatforms') != ['iPhoneSimulator'] or info.get('MinimumOSVersion') != minimum:
        raise RuntimeError('Unexpected app platform/minimum')
    def macho(binary):
        data = binary.read_bytes()
        if len(data)<32 or struct.unpack_from('<I',data)[0] != 0xfeedfacf:
            raise RuntimeError('Expected thin Mach-O64')
        _,cpu,_,filetype,ncmds,sizeofcmds,_,_ = struct.unpack_from('<8I',data)
        if cpu != 0x100000c: raise RuntimeError('Expected ARM64')
        p=32; builds=[]
        for _ in range(ncmds):
            cmd, length=struct.unpack_from('<2I',data,p)
            if length<8 or p+length>32+sizeofcmds or p+length>len(data): raise RuntimeError('Bad load command')
            if cmd == 0x32: builds.append(struct.unpack_from('<3I',data,p+8))
            p += length
        if p != 32+sizeofcmds or len(builds)!=1 or builds[0][0]!=7:
            raise RuntimeError('Expected iOS Simulator build metadata')
        return filetype, builds[0][1]
    typ, min_encoded = macho(app/name)
    major, minor = map(int, minimum.split('.'))
    if typ!=2 or min_encoded!=(major<<16 | minor<<8): raise RuntimeError('Executable minimum mismatch')
    if kind == 'graphics':
        for lib in ('libEGL','libGLESv2'):
            typ, minimum_lib = macho(app/'Frameworks'/(lib+'.framework')/lib)
            if typ!=6 or minimum_lib>min_encoded: raise RuntimeError('Framework target mismatch')
    receipt.update(archive_sha256=actual,bundle_id=bundle,minimum_ios=minimum)
    # Record the selected tools without changing DEVELOPER_DIR or services.
    _,developer=run('developer-directory',['xcode-select','--print-path'],10)
    _,xcode_version=run('xcode-version',['xcodebuild','-version'],10)
    _,simctl_path=run('simctl-path',['xcrun','--find','simctl'],10)
    write('TOOLCHAIN.json', {'xcode_select_path':developer.strip(),
                            'developer_dir_override':os.environ.get('DEVELOPER_DIR'),
                            'xcode_version':xcode_version.strip(),
                            'simctl_path':simctl_path.strip(),
                            'main_budget_seconds':240,'first_inventory_limit_seconds':120})
    # One first call, with more of the existing deadline available for startup.
    # A slow CoreSimulator initialization is a hypothesis, not a proven cause.
    code,raw=run('inventory',['xcrun','simctl','list','--json'],120,False)
    if code:
        if code==124:
            diagnostics=[]
            for label,args,limit,filter_pattern in (
                ('inventory-timeout-processes',['ps','-axo','pid,ppid,stat,etime,comm'],3,
                 r'CoreSimulator|simdiskimaged|simctl'),
                ('inventory-timeout-system-log',['log','show','--last','2m','--style','compact',
                 '--predicate','process == "simdiskimaged" OR process == "CoreSimulatorService"'],8,None)):
                if deadline-time.monotonic()<=1:
                    diagnostics.append({'step':label,'skipped':'main deadline exhausted'})
                    continue
                status,_=run(label,args,limit,False,output_filter=filter_pattern)
                diagnostics.append({'step':label,'exit_code':status})
            write('INVENTORY_TIMEOUT.json', {'root_cause':'unknown', 'inventory_limit_seconds':120,
                                             'remaining_main_seconds':max(0,deadline-time.monotonic()),
                                             'diagnostics':diagnostics,'retried':False})
        raise RuntimeError('inventory failed with exit '+str(code))
    inv=json.loads(raw)
    packed=lambda v: sum(int(n)*m for n,m in zip((v.split('.')+['0','0'])[:3],(65536,256,1)))
    pairs=[]
    types={x['identifier']:x for x in inv['devicetypes'] if x['name'].startswith('iPhone')}
    for runtime in inv['runtimes']:
        if not runtime.get('isAvailable') or '.iOS-' not in runtime['identifier'] or packed(runtime['version'])<min_encoded: continue
        supported={x['identifier'] if isinstance(x,dict) else x for x in runtime.get('supportedDeviceTypes',[])}
        for identifier,device in types.items():
            compatible=identifier in supported if supported else (isinstance(device.get('minRuntimeVersion'),int) and isinstance(device.get('maxRuntimeVersion'),int) and device['minRuntimeVersion']<=packed(runtime['version'])<=device['maxRuntimeVersion'])
            if compatible: pairs.append((packed(runtime['version']),device['name'],runtime,device))
    if not pairs: raise RuntimeError('No explicitly compatible available iPhone/runtime')
    _,_,runtime,device=max(pairs,key=lambda x:(x[0],x[1]))
    owner={'token':token,'name':'OriginsProbe-'+kind+'-'+str(uuid.uuid4()),
           'runtime':runtime['identifier'],'device_type':device['identifier'],
           'initial_udids':[d['udid'] for _,d in devices(inv)],'udid':None}
    write('OWNER.json',owner)
    _,raw=run('create',['xcrun','simctl','create',owner['name'],owner['device_type'],owner['runtime']],20)
    udid=raw.strip()
    if not re.fullmatch(r'[0-9A-Fa-f-]{36}',udid) or udid in owner['initial_udids']:
        raise RuntimeError('Invalid newly created simulator identifier')
    owner['udid']=udid; write('OWNER.json',owner)
    _,raw=run('created-ownership',['xcrun','simctl','list','devices','--json'],10)
    matching=[d for r,d in devices(json.loads(raw)) if r==owner['runtime']
              and d.get('udid')==udid and d.get('name')==owner['name']]
    if len(matching)!=1: raise RuntimeError('Created simulator ownership could not be verified')
    run('boot',['xcrun','simctl','boot',udid],20)
    run('bootstatus',['xcrun','simctl','bootstatus',udid,'-b'],150)
    run('install',['xcrun','simctl','install',udid,str(app)],45)
    launch_code,launch=run('launch',['xcrun','simctl','launch',udid,bundle],20,False)
    match=re.search(re.escape(bundle)+r':\s*([1-9][0-9]*)',launch)
    uncertain = launch_code != 0 or not match
    receipt.update(own_udid=udid,runtime=runtime['identifier'],device_type=device['identifier'],
                   launch_exit_code=launch_code,launch_pid=int(match[1]) if match else None,
                   launch_outcome='timed_out' if launch_code==124 else ('no_pid' if not match else 'pid_returned'))
    if launch_code not in (0,124): raise RuntimeError('launch failed with exit '+str(launch_code))
    # A timed-out simctl client does not establish whether the app started.
    # Observe once without issuing another launch or spending the settling delay.
    if not uncertain:
        if deadline-time.monotonic()<=10: raise RuntimeError('Insufficient time left for screenshot')
        time.sleep(10)
    remaining = deadline-time.monotonic()
    if remaining<=0.1: raise RuntimeError('Insufficient time left for screenshot')
    screenshot_code,_=run('screenshot',['xcrun','simctl','io',udid,'screenshot',str(out/'screenshot.png')],min(15,remaining),False)
    receipt.update(screenshot_attempted=True,screenshot_exit_code=screenshot_code)
    if screenshot_code: raise RuntimeError('screenshot failed with exit '+str(screenshot_code))
    png=(out/'screenshot.png').read_bytes()
    if png[:8] != b'\x89PNG\r\n\x1a\n' or len(png)<24: raise RuntimeError('Invalid screenshot output')
    receipt.update(status='launch_unconfirmed_screenshot_captured' if uncertain else 'launch_and_screenshot_captured',
                   screenshot_sha256=hashlib.sha256(png).hexdigest(),
                   screenshot_dimensions=struct.unpack_from('>2I',png,16))
except Exception as error:
    receipt.update(status='failed',error=str(error))
    raise
finally:
    write('RUNTIME.json',receipt)
    evidence_hashes()
PY_SIMULATOR

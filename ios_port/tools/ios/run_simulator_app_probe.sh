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
    echo '       [--simulator-arch arm64|x86_64] [--module-set core|base7|game_boot] [--python-evidence DIRECTORY]'
    echo '       run_simulator_app_probe.sh --cleanup-only OUTPUT_DIRECTORY [OWNER_TOKEN]'
    echo 'Exit 0 means screenshot captured and own simulator deleted; launch may be unconfirmed. NOT functional PASS.'
}
if [ "${1:-}" = --help ]; then usage; exit 0; fi
mode=run; kind=; archive=; digest=; output=; token=
simulator_arch=arm64; module_set=core; python_evidence=; arch_seen=no; module_seen=no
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
            --simulator-arch) [ "$arch_seen" = no ] || exit 2; simulator_arch=$2; arch_seen=yes ;;
            --module-set) [ "$module_seen" = no ] || exit 2; module_set=$2; module_seen=yes ;;
            --python-evidence) [ -z "$python_evidence" ] || exit 2; python_evidence=$2 ;;
            *) usage; exit 2 ;;
        esac
        shift 2
    done
    [ -n "$archive" ] && [ -n "$output" ] && [[ "$digest" =~ ^[[:xdigit:]]{64}$ ]] || { usage; exit 2; }
    case "$simulator_arch" in arm64|x86_64) ;; *) usage; exit 2 ;; esac
    case "$module_set" in core|base7|game_boot) ;; *) usage; exit 2 ;; esac
    if [ "$kind" = graphics ]; then
        [ "$simulator_arch" = arm64 ] && [ "$module_set" = core ] && [ -z "$python_evidence" ] || { usage; exit 2; }
    elif [ "$simulator_arch" = x86_64 ] || [ "$module_set" != core ]; then
        [ -n "$python_evidence" ] || { echo 'Verified Python app evidence required.' >&2; exit 2; }
    fi
    if [ "$simulator_arch" = x86_64 ]; then
        selected_developer=/Applications/Xcode_26.2.app/Contents/Developer
        [ -z "${DEVELOPER_DIR:-}" ] || [ "$DEVELOPER_DIR" = "$selected_developer" ] || {
            echo 'Unexpected DEVELOPER_DIR for Intel runtime.' >&2; exit 2;
        }
        export DEVELOPER_DIR="$selected_developer"
    fi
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
python3 - "$mode" "$root" "$kind" "$archive" "$digest" "$output" "$token" "$simulator_arch" "$module_set" "$python_evidence" <<'PY_SIMULATOR'
import hashlib, json, math, os, pathlib, plistlib, re, shutil, struct, subprocess, sys, tarfile, time, uuid

mode, root, kind, archive, expected, output, token, simulator_arch, module_set, python_evidence = sys.argv[1:]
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
cold_profile = mode == 'run' and simulator_arch == 'x86_64'
started_monotonic = time.monotonic()
started_unix = time.time()
total_deadline = None
cleanup_deadline = None
if cold_profile:
    deadline = started_monotonic + 540
    total_deadline = started_monotonic + 600
if mode == 'run' and simulator_arch == 'x86_64':
    if kind != 'python' or subprocess.check_output(['uname','-m'],text=True).strip() != 'x86_64':
        raise SystemExit('x86_64 runtime is Python-only on an Intel host')
    selected='/Applications/Xcode_26.2.app/Contents/Developer'
    if not pathlib.Path(selected).is_dir(): raise SystemExit('Installed Xcode26.2 required; no download allowed')
    if os.environ.get('DEVELOPER_DIR') not in (None,'',selected):
        raise SystemExit('Unexpected DEVELOPER_DIR for Intel runtime')
    os.environ['DEVELOPER_DIR']=selected
    if not re.search(r'^Xcode 26\.2$',subprocess.check_output(['xcodebuild','-version'],text=True,timeout=15),re.M):
        raise SystemExit('Selected Xcode is not26.2')

def write(name, value):
    (out / name).write_text(json.dumps(value, indent=2) + '\n')

def evidence_hashes():
    files = sorted(p for p in out.iterdir() if p.is_file() and
                   (p.suffix in ('.json','.jsonl','.log','.png')))
    (out/'EVIDENCE.sha256').write_text(''.join(hashlib.sha256(p.read_bytes()).hexdigest()+'  '+p.name+'\n' for p in files))

def run(label, args, timeout=30, check=True, cleanup=False, output_filter=None):
    end = cleanup_deadline if cleanup else deadline
    limit = timeout if cleanup and end is None else min(timeout, max(0, end-time.monotonic()))
    started = time.time()
    try:
        if limit <= 0:
            raise subprocess.TimeoutExpired(args, 0, output='', stderr='Shared deadline exhausted; no process started.')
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
    if not out.exists(): raise SystemExit(0)
    result={'status':'unverified','deleted_and_absent':False,'other_simulators_touched':False}
    can_write=True
    try:
        owner=json.loads((out/'OWNER.json').read_text())
        if token and owner.get('token')!=token:
            can_write=False  # Not this invocation's output: do not overwrite it.
            raise SystemExit(0)
        if not re.fullmatch(r'OriginsProbe-(graphics|python)-[0-9a-f-]{36}',owner['name']):
            raise RuntimeError('Invalid ownership name')
        if owner.get('output',str(out))!=str(out): raise RuntimeError('Ownership output binding mismatch')
        if not isinstance(owner.get('initial_udids'),list): raise RuntimeError('Missing initial exclusion list')
        udid=owner.get('udid')
        if udid and (not re.fullmatch(r'[0-9A-Fa-f-]{36}',udid) or udid in owner['initial_udids']):
            raise RuntimeError('Invalid or pre-existing own UUID')
        identity={key:owner.get(key) for key in ('token','name','runtime','device_type','udid','initial_udids','architecture','budget_sha256')}
        identity['output']=str(out)
        binding=hashlib.sha256(json.dumps(identity,sort_keys=True).encode()).hexdigest()
        result.update(own_udid=udid,owner_binding=binding)
        is_cold=owner.get('architecture')=='x86_64'
        budget=None
        if is_cold:
            budget_path=out/'BUDGET.json'
            if budget_path.is_symlink() or hashlib.sha256(budget_path.read_bytes()).hexdigest()!=owner.get('budget_sha256'):
                raise RuntimeError('Cold boot budget hash mismatch')
            budget=json.loads(budget_path.read_text())
            if any(budget.get(k)!=v for k,v in {'schema':1,'profile':'python-x86-coldboot','architecture':'x86_64',
                   'output':str(out),'owner_token':owner['token'],'main_seconds':540,'total_seconds':600,'cleanup_seconds':60,
                   'monotonic_clock':time.get_clock_info('monotonic').implementation}.items()):
                raise RuntimeError('Cold boot budget binding mismatch')
            for key in ('started_monotonic','main_deadline','total_deadline','started_unix'):
                if type(budget.get(key)) not in (int,float) or not math.isfinite(budget[key]):
                    raise RuntimeError('Invalid budget clock value')
            start=budget['started_monotonic']
            if (not math.isclose(budget['main_deadline'],start+540,rel_tol=0,abs_tol=1e-6) or
                not math.isclose(budget['total_deadline'],start+600,rel_tol=0,abs_tol=1e-6) or time.monotonic()<start):
                raise RuntimeError('Budget clock/deadline mismatch')
            total_deadline=budget['total_deadline']
        # A previous verified absence is reusable even after the time budget.
        previous_path=out/'CLEANUP.json'
        if previous_path.is_file() and not previous_path.is_symlink() and udid:
            previous=json.loads(previous_path.read_text())
            snapshot=previous.get('absence_snapshot')
            if (previous.get('status')=='verified-absent' and previous.get('deleted_and_absent') is True and
                previous.get('owner_binding')==binding and snapshot in ('cleanup-list-before.stdout.log','cleanup-list-after.stdout.log')):
                path=out/snapshot
                if (path.is_file() and not path.is_symlink() and hashlib.sha256(path.read_bytes()).hexdigest()==previous.get('absence_snapshot_sha256') and
                    all(d['udid']!=udid for _,d in devices(json.loads(path.read_text())))):
                    result.update(status='verified-absent',deleted_and_absent=True,reused_verified_absence=True,
                                  absence_snapshot=snapshot,absence_snapshot_sha256=previous['absence_snapshot_sha256'])
                    raise SystemExit(0)
        if is_cold:
            cleanup_path=out/'CLEANUP_BUDGET.json'
            if cleanup_path.exists():
                if cleanup_path.is_symlink(): raise RuntimeError('Symlinked cleanup budget')
                saved=json.loads(cleanup_path.read_text())
                if saved.get('owner_binding')!=binding or saved.get('budget_sha256')!=owner['budget_sha256']:
                    raise RuntimeError('Cleanup budget binding mismatch')
                start=saved.get('started_monotonic'); end=saved.get('deadline')
                if (type(start) not in (int,float) or type(end) not in (int,float) or
                    not math.isfinite(start) or not math.isfinite(end) or start<budget['started_monotonic'] or
                    time.monotonic()<start or not math.isclose(end,min(total_deadline,start+60),rel_tol=0,abs_tol=1e-6)):
                    raise RuntimeError('Invalid persisted cleanup deadline')
                cleanup_deadline=end
            else:
                start=time.monotonic();cleanup_deadline=min(total_deadline,start+60)
                write('CLEANUP_BUDGET.json',{'owner_binding':binding,'budget_sha256':owner['budget_sha256'],
                                          'started_monotonic':start,'deadline':cleanup_deadline})
            result.update(cleanup_deadline=cleanup_deadline,total_deadline=total_deadline)
            if time.monotonic()>=cleanup_deadline: raise RuntimeError('Persisted cleanup budget exhausted; no process started')
        code,raw=run('cleanup-list-before',['xcrun','simctl','list','devices','--json'],10,False,True)
        candidate=None; snapshot_name='cleanup-list-before.stdout.log'
        if code==0:
            current=devices(json.loads(raw))
            matches=[(r,d) for r,d in current if d.get('name')==owner['name'] and r==owner['runtime'] and d['udid'] not in owner['initial_udids']]
            if udid: matches=[(r,d) for r,d in matches if d['udid']==udid]
            if len(matches)>1: raise RuntimeError('Ambiguous own simulator; refusing cleanup')
            if matches:
                _,candidate=matches[0];udid=candidate['udid']
            elif udid and any(d['udid']==udid for _,d in current):
                raise RuntimeError('Own UUID metadata mismatch; refusing cleanup')
            elif not udid:
                raise RuntimeError('No verified own UUID')
        elif code==124:
            # Only a successfully verified, hash-bound creation snapshot permits
            # this fallback. Never infer ownership from a name or boot timeout.
            proof_path=out/'CREATED_OWNERSHIP.json'; snapshot=out/'created-ownership.stdout.log'
            if (not udid or owner.get('output')!=str(out) or not owner.get('token') or
                proof_path.is_symlink() or snapshot.is_symlink() or
                hashlib.sha256(proof_path.read_bytes()).hexdigest()!=owner.get('ownership_proof_sha256')):
                raise RuntimeError('Fresh list timed out and no verified ownership proof')
            proof=json.loads(proof_path.read_text())
            if proof.get('status')!='verified' or proof.get('identity')!=identity or proof.get('snapshot_sha256')!=hashlib.sha256(snapshot.read_bytes()).hexdigest():
                raise RuntimeError('Creation ownership proof binding mismatch')
            old=devices(json.loads(snapshot.read_text()))
            matches=[d for r,d in old if r==owner['runtime'] and d.get('name')==owner['name'] and d.get('udid')==udid]
            if len(matches)!=1 or sum(d.get('udid')==udid for _,d in old)!=1:
                raise RuntimeError('Creation snapshot does not uniquely own this UUID')
            candidate=matches[0];result['fallback']='verified-created-snapshot'
        else:
            raise RuntimeError('Fresh ownership list failed; no fallback for non-timeout errors')
        result['own_udid']=udid
        if candidate is not None:
            if not re.fullmatch(r'[0-9A-Fa-f-]{36}',udid) or udid in owner['initial_udids']:
                raise RuntimeError('Refusing to touch pre-existing/invalid UUID')
            if candidate.get('state')!='Shutdown' or code==124:
                run('cleanup-shutdown',['xcrun','simctl','shutdown',udid],15,False,True)
            run('cleanup-delete',['xcrun','simctl','delete',udid],15,False,True)
            code,raw=run('cleanup-list-after',['xcrun','simctl','list','devices','--json'],10,False,True)
            snapshot_name='cleanup-list-after.stdout.log'
            if code: raise RuntimeError('Cleanup absence unverified: final list failed or timed out')
            current=devices(json.loads(raw))
        gone=all(d['udid']!=udid for _,d in current)
        if not gone: raise RuntimeError('Own simulator still exists after cleanup')
        result.update(status='verified-absent',deleted_and_absent=True,absence_snapshot=snapshot_name,
                      absence_snapshot_sha256=hashlib.sha256((out/snapshot_name).read_bytes()).hexdigest())
        raise SystemExit(0)
    except Exception as error:
        result['error']=str(error)
        raise SystemExit(1)
    finally:
        if can_write:
            write('CLEANUP.json',result)
            evidence_hashes()

if out.exists(): raise SystemExit('Output exists; preserve it and use a new directory')
out.mkdir(parents=True)
if cold_profile:
    write('BUDGET.json',{'schema':1,'profile':'python-x86-coldboot','architecture':'x86_64',
          'output':str(out),'owner_token':token,'main_seconds':540,'total_seconds':600,'cleanup_seconds':60,
          'started_monotonic':started_monotonic,'started_unix':started_unix,
          'main_deadline':deadline,'total_deadline':total_deadline,
          'monotonic_clock':time.get_clock_info('monotonic').implementation})
receipt = {'kind':kind, 'status':'incomplete', 'functional_pass':None,
           'screenshot_is_functional_proof':False, 'runtime_limit_seconds':600 if cold_profile else 240,
           'main_limit_seconds':540 if cold_profile else 240,
           'architecture':simulator_arch,'module_set':module_set if kind=='python' else None}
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
    app_hashes = None
    if kind == 'graphics':
        allow.update(app_root+'/'+x for x in ('ANGLE-LICENSE.txt','APACHE-2.0.txt','THIRD_PARTY_NOTICES.txt'))
        allow.update(app_root+'/Frameworks/'+n+'.framework/'+leaf
                     for n in ('libEGL','libGLESv2') for leaf in (n,'Info.plist'))
    else:
        current_meta = json.loads((root/'source/ios/python_app_probe/UPSTREAM.json').read_text(encoding='utf-8-sig'))
        meta=current_meta
        if python_evidence:
            evidence=pathlib.Path(python_evidence).resolve(strict=True)
            def evidence_file(name):
                path=evidence/name
                if path.is_symlink() or any(p.is_symlink() for p in path.parents) or not path.is_file():
                    raise RuntimeError('Invalid Python evidence file: '+name)
                return path
            provenance=json.loads(evidence_file('PROVENANCE.json').read_text())
            if provenance.get('app_tar_sha256')!=actual or provenance.get('architecture')!=simulator_arch:
                raise RuntimeError('Python evidence is not bound to this app tar/architecture')
            if not re.fullmatch(r'[0-9a-f]{40}',provenance.get('source_sha','')):
                raise RuntimeError('Python app source SHA missing')
            required_evidence={'UPSTREAM.json','probe_smoke.py','CPYTHON-LICENSE.txt','SOURCES.before.sha256',
                               'SOURCES.after.sha256','BUILD_RECEIPT.txt','PYTHON_INPUT.json','ARTIFACTS.sha256'}
            if set(provenance.get('files',{}))!=required_evidence:
                raise RuntimeError('Incomplete Python evidence file binding')
            for evidence_name,digest in provenance['files'].items():
                if evidence_name not in {'UPSTREAM.json','probe_smoke.py','CPYTHON-LICENSE.txt','SOURCES.before.sha256',
                                'SOURCES.after.sha256','BUILD_RECEIPT.txt','PYTHON_INPUT.json','ARTIFACTS.sha256'}:
                    raise RuntimeError('Unexpected Python evidence member')
                if hashlib.sha256(evidence_file(evidence_name).read_bytes()).hexdigest()!=digest:
                    raise RuntimeError('Python evidence changed: '+evidence_name)
            before=evidence_file('SOURCES.before.sha256').read_bytes()
            if before!=evidence_file('SOURCES.after.sha256').read_bytes():
                raise RuntimeError('Python app source changed during build')
            def hashes(text):
                result={}
                for line in text.splitlines():
                    digest,name=line.split(None,1)
                    if name.startswith('./'): name=name[2:]
                    if name in result or not re.fullmatch(r'[0-9a-f]{64}',digest):
                        raise RuntimeError('Invalid/duplicate Python hash manifest')
                    result[name]=digest
                return result
            source_hashes=hashes(before.decode())
            for evidence_name in ('UPSTREAM.json','probe_smoke.py','CPYTHON-LICENSE.txt'):
                if source_hashes.get('source/ios/python_app_probe/'+evidence_name)!=hashlib.sha256(evidence_file(evidence_name).read_bytes()).hexdigest():
                    raise RuntimeError('App source manifest mismatch: '+evidence_name)
            meta=json.loads(evidence_file('UPSTREAM.json').read_text())
            if (meta.get('commit'),meta.get('tree')) != ('8d21aa21f2cbc6d50aab3f420bb23be1d081dac4','8133f47ade097d9fa33954a0211ea16b9088bfd3'):
                raise RuntimeError('Unapproved CPython pin')
            fields=dict(line.split('=',1) for line in evidence_file('BUILD_RECEIPT.txt').read_text().splitlines() if '=' in line)
            if any(fields.get(k)!=v for k,v in {'status':'python_app_candidate_built','platform':'simulator',
                                               'module_set':module_set,'architecture':simulator_arch}.items()):
                raise RuntimeError('Python app build receipt mismatch')
            inputs=json.loads(evidence_file('PYTHON_INPUT.json').read_text())
            if inputs.get('commit')!=meta['commit'] or inputs.get('sdk')!='iphonesimulator' or inputs.get('module_set')!=module_set:
                raise RuntimeError('Python library/app input mismatch')
            if simulator_arch=='x86_64' and (inputs.get('architecture')!='x86_64' or inputs.get('triple')!='x86_64-apple-ios15.0-simulator' or not inputs.get('measured_abi')):
                raise RuntimeError('Measured x86_64 app inputs required')
            app_hashes=hashes(evidence_file('ARTIFACTS.sha256').read_text())
            tar_name='OriginsPythonProbe-simulator-'+simulator_arch+'-unsigned.app.tar.gz'
            if app_hashes.get(tar_name)!=actual: raise RuntimeError('App artifact manifest does not bind this tar')
            pinned[app_root+'/Python/probe/probe_smoke.py']=hashlib.sha256(evidence_file('probe_smoke.py').read_bytes()).hexdigest()
        elif module_set!='core' or simulator_arch!='arm64':
            raise RuntimeError('Verified Python app evidence required for this mode')
        stdlib=meta['stdlib']+(meta['game_boot_stdlib'] if module_set=='game_boot' else [])
        expected_stdlib=current_meta['stdlib']+(current_meta['game_boot_stdlib'] if module_set=='game_boot' else [])
        if stdlib!=expected_stdlib or len(stdlib)!=(40 if module_set=='game_boot' else 7):
            raise RuntimeError('Python stdlib closure differs from the approved exact pins')
        for entry in stdlib:
            rel = pathlib.PurePosixPath(entry['path']).relative_to('Lib')
            dest = app_root+'/Python/lib/python2.7/'+str(rel)
            allow.add(dest); pinned[dest] = entry['sha256']
        allow.update((app_root+'/CPYTHON-LICENSE.txt',app_root+'/Python/probe/probe_smoke.py'))
        pinned[app_root+'/CPYTHON-LICENSE.txt']=meta['license']['sha256']
        if app_hashes is not None:
            for app_member in allow:
                if app_member not in app_hashes: raise RuntimeError('App member absent from artifact manifest: '+app_member)
                if app_member in pinned and pinned[app_member]!=app_hashes[app_member]: raise RuntimeError('Pinned app member mismatch: '+app_member)
                pinned[app_member]=app_hashes[app_member]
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
        expected_cpu=0x1000007 if simulator_arch=='x86_64' else 0x100000c
        if cpu != expected_cpu: raise RuntimeError('App CPU differs from selected simulator architecture')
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
                            'main_budget_seconds':540 if cold_profile else 240,
                            'total_budget_seconds':600 if cold_profile else None,
                            'first_inventory_limit_seconds':120})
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
        if simulator_arch=='x86_64' and packed(runtime['version'])!=packed('26.2'): continue
        if simulator_arch=='x86_64' and runtime.get('supportedArchitectures') and 'x86_64' not in runtime['supportedArchitectures']: continue
        supported={x['identifier'] if isinstance(x,dict) else x for x in runtime.get('supportedDeviceTypes',[])}
        for identifier,device in types.items():
            compatible=identifier in supported if supported else (isinstance(device.get('minRuntimeVersion'),int) and isinstance(device.get('maxRuntimeVersion'),int) and device['minRuntimeVersion']<=packed(runtime['version'])<=device['maxRuntimeVersion'])
            if compatible: pairs.append((packed(runtime['version']),device['name'],runtime,device))
    if not pairs: raise RuntimeError('No explicitly compatible available iPhone/runtime')
    _,_,runtime,device=max(pairs,key=lambda x:(x[0],x[1]))
    owner={'token':token,'name':'OriginsProbe-'+kind+'-'+str(uuid.uuid4()),
           'runtime':runtime['identifier'],'device_type':device['identifier'],
           'initial_udids':[d['udid'] for _,d in devices(inv)],'udid':None,
           'output':str(out),'architecture':simulator_arch,
           'budget_sha256':hashlib.sha256((out/'BUDGET.json').read_bytes()).hexdigest() if cold_profile else None}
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
    identity={key:owner.get(key) for key in ('token','name','runtime','device_type','udid','initial_udids','architecture','budget_sha256')}
    identity['output']=str(out)
    write('CREATED_OWNERSHIP.json',{'status':'verified','identity':identity,
          'snapshot_sha256':hashlib.sha256((out/'created-ownership.stdout.log').read_bytes()).hexdigest()})
    owner['ownership_proof_sha256']=hashlib.sha256((out/'CREATED_OWNERSHIP.json').read_bytes()).hexdigest()
    write('OWNER.json',owner)
    run('boot',['xcrun','simctl','boot',udid],20)
    run('bootstatus',['xcrun','simctl','bootstatus',udid,'-b'],420 if cold_profile else 150)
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
    if cold_profile and deadline-time.monotonic()>0:
        try:
            status,_=run('failure-process-state',['ps','-axo','pid,ppid,stat,etime,wchan,comm'],
                         min(15,deadline-time.monotonic()),False,
                         output_filter=r'CoreSimulator|simdiskimaged|simctl|LaunchServices|lsd')
            write('FAILURE_DIAGNOSTICS.json',{'exit_code':status,'maximum_seconds':15,
                  'remaining_main_seconds':max(0,deadline-time.monotonic()),'process_arguments_collected':False})
        except Exception as diagnostic_error:
            receipt['diagnostic_error']=str(diagnostic_error)
    raise
finally:
    write('RUNTIME.json',receipt)
    evidence_hashes()
PY_SIMULATOR

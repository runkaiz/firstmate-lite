import json, os, pathlib, shlex, shutil, socket, subprocess, tempfile, time, traceback
ROOT=pathlib.Path('/home/runkai/.no-mistakes/worktrees/6b05071b95c8/01M9RKNH49TBGPSEPQFF37QEMN')
EVID=pathlib.Path('/home/runkai/.no-mistakes/evidence/01M9RKNH49TBGPSEPQFF37QEMN')
LAB=pathlib.Path(tempfile.mkdtemp(prefix='.lv-',dir=ROOT))
ENV=os.environ.copy()
for k in list(ENV):
    if k.startswith('FM_') or k.startswith('HERDR_') or k in ('TMUX','TMUX_PANE','TASKS_AXI_FILE','TASKS_AXI_BACKEND'):
        ENV.pop(k,None)
ENV.update(FM_HOME=str(LAB/'home'),TMPDIR=str(LAB),NM_HOME=str(LAB/'nm'),FM_PROCEVENT_CLAIM_ROOT=str(LAB/'claims'),GIT_CONFIG_GLOBAL='/dev/null',GIT_CONFIG_NOSYSTEM='1')
LOG=open(EVID/'extension-cli-transcript.txt','w',buffering=1)
RESULTS=[]
PROCS=[]
SESSION=None

def note(s):
    print(s,flush=True);LOG.write(s+'\n')

def run(args,expect=0,env=None,cwd=ROOT,timeout=45):
    args=[str(x) for x in args]
    note('$ '+shlex.join(args))
    p=subprocess.run(args,cwd=cwd,env=env or ENV,text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=timeout)
    note(p.stdout.rstrip()+'\n[exit '+str(p.returncode)+']')
    if expect=='nonzero': assert p.returncode!=0,'unexpected success'
    elif expect is not None: assert p.returncode==expect,'unexpected exit'
    return p.stdout

def scenario(name,fn):
    try:
        fn();RESULTS.append(dict(name=name,result='pass',live=True,evidence='extension-cli-transcript.txt',reason=''))
        note('SCENARIO PASS: '+name)
    except Exception as ex:
        note(traceback.format_exc());RESULTS.append(dict(name=name,result='fail',live=True,evidence='extension-cli-transcript.txt',reason=str(ex)))

def cmd(script,*args,**kwargs): return run([ROOT/'bin'/script,*args],**kwargs)

def removed():
    for name in ['fm-on.sh','fm-remote-task.sh','fm-remote-job-worker.sh','fm-remote-doctor.sh','fm-remote-file.sh','fm-remote-delta-read.sh','fm-remote-entrypoint.sh']:
        out=run(['bash',ROOT/'bin'/name,'--help'],expect='nonzero')
        assert 'No such file or directory' in out
    for args in [('ship','demo','--mode','local-only','--machine','retired'),('ship','demo','--mode','local-only','--machine=retired')]:
        cmd('fm-brief.sh',*args,expect='nonzero')
    cmd('fm-spawn.sh','ship',str(LAB/'project'),'--mode','local-only','--yolo','off','--machine','retired',expect='nonzero')
    cmd('fm-spawn.sh','ship',str(LAB/'project'),'--mode','local-only','--yolo','off','--backend','herdr-remote',expect='nonzero')
    for name in ['remote-bind','pack-transfer','receive-transfer-bind','retire-transfer']:
        out=cmd('fm-extension.sh',name,expect='nonzero');assert 'unknown command' in out.lower()
    cmd('fm-procevent.sh','extension-bind','receive-transfer-bind',expect='nonzero')
    cmd('fm-procevent.sh','extension-retirement','transfer',expect='nonzero')
    cmd('fm-procevent.sh','register','remote-reply','legacy-reply','--','/usr/bin/true',expect='nonzero')
    assert not list((LAB/'home/data').glob('*/brief.md'))
    assert not list((LAB/'home/state').glob('*.meta'))
    note('No worker metadata or brief was published by rejected remote requests.')

def stale():
    home=LAB/'home';work=LAB/'old-work';work.mkdir()
    meta=home/'state/legacy.meta'
    content=f'backend=herdr-remote\nwindow=retired-machine:p99\nendpoint_task_id=legacy\nworktree={work}\nproject=demo\nkind=ship\nharness=claude\nmachine_id=retired-machine\nmachine_label=retired\nherdr_workspace_id=w99\nherdr_tab_id=t99\nherdr_pane_id=p99\nmode=local-only\nyolo=off\n'
    meta.write_text(content)
    out=cmd('fm-send.sh','legacy','continue',expect='nonzero'); assert 'unsupported' in out.lower() or 'unknown' in out.lower()
    cmd('fm-control.sh','legacy','interrupt',expect='nonzero')
    cmd('fm-teardown.sh','legacy',expect='nonzero')
    out=cmd('fm-crew-state.sh','legacy');assert 'unsupported backend: herdr-remote' in out or 'unknown' in out
    assert meta.read_text()==content and work.is_dir()
    assert not (home/'state/legacy.inbox').exists()
    note('Legacy remote metadata and worktree preserved; no steering inbox created.')
    remote=home/'state/old-supervisor.meta'
    rc=f'kind=secondmate\nremote_host=unused.invalid\nwindow=old:p1\nworktree={work}\nproject=demo\n'
    remote.write_text(rc)
    cmd('fm-send.sh','old-supervisor','continue',expect='nonzero')
    out=cmd('fm-crew-state.sh','old-supervisor');assert 'retired-supervisor' in out
    assert remote.read_text()==rc

def extensions():
    package=EVID/'extension-package';shutil.copytree(ROOT/'docs/examples/process-event-extension',package,dirs_exist_ok=True)
    for f in package.iterdir(): f.chmod(0o755 if f.suffix=='.mjs' else 0o644)
    cmd('fm-extension.sh','bind',os.path.relpath(package,ROOT),'--adapter','file-signal','--trust-same-user-code','--consent','artifact-references')
    listing=cmd('fm-extension.sh','list');assert 'org.firstmate.example.file-signal' in listing
    cmd('fm-extension.sh','verify','org.firstmate.example.file-signal')
    inspect=cmd('fm-extension.sh','inspect','org.firstmate.example.file-signal')
    (EVID/'local-extension-inspect.txt').write_text(inspect)
    signal=LAB/'signal.txt'
    registration=cmd('fm-procevent.sh','register-extension','file-signal','live-file','--config-ref','file:'+str(signal))
    p=subprocess.Popen([str(ROOT/'bin/fm-procevent.sh'),'start','live-file'],cwd=ROOT,env=ENV,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True)
    PROCS.append(p)
    time.sleep(0.75)
    signal.write_text('project build 42 completed through a local extension\n')
    out,_=p.communicate(timeout=35);note('fm-procevent start output:\n'+out);assert p.returncode==0
    files=list((LAB/'home/state/procevent-inbox').rglob('*.result'))
    if not files: files=[p for p in (LAB/'home/state/procevent-inbox').rglob('*') if p.is_file() and 'project build 42' in p.read_text(errors='replace')]
    assert files,'captured result missing'
    capture=files[0];payload=capture.read_text();note('CAPTURE '+str(capture)+'\n'+payload)
    assert 'project build 42 completed through a local extension' in payload
    (EVID/'local-extension-result.txt').write_text(payload)
    cmd('fm-procevent.sh','classify',os.path.relpath(capture,ROOT))
    cmd('fm-procevent.sh','handled','live-file','1')
    token=next(line.split(': ',1)[1] for line in registration.splitlines() if line.startswith('owner-token: '))
    cmd('fm-procevent.sh','retire','live-file','--if-owner',token)
    assert not (LAB/'home/state/procevent/live-file.source').exists()
    info=json.loads(inspect)
    # The emitted inspect protocol owns binding identity, not implementation text.
    digest=info.get('binding_digest')
    if digest is None:
        binding=LAB/'home/config/extensions.d/org.firstmate.example.file-signal.json'
        import hashlib
        digest='sha256:'+hashlib.sha256(binding.read_bytes()).hexdigest()
    cmd('fm-extension.sh','retire-binding','org.firstmate.example.file-signal','--if-binding-digest',digest)
    assert 'org.firstmate.example.file-signal' not in cmd('fm-extension.sh','list')

def tmuxssh():
    sock=LAB/'s'
    shim=LAB/'shim';shim.mkdir()
    (shim/'tmux').write_text('#!/bin/sh\nexec /usr/bin/tmux -S '+shlex.quote(str(sock))+' "$@"\n');(shim/'tmux').chmod(0o755)
    tenv=ENV.copy();tenv['PATH']=str(shim)+':'+tenv['PATH']
    run(['tmux','new-session','-d','-x','120','-y','40','-s','primary','bash --noprofile --norc'],env=tenv)
    def backend(code): return run(['bash','-c','. bin/fm-backend.sh; fm_backend_source tmux; '+code],env=tenv)
    backend('fm_backend_source tmux && fm_backend_tmux_create_task primary fm-ssh '+shlex.quote(str(LAB)))
    backend('fm_backend_tmux_send_text_line primary:fm-ssh '+shlex.quote("printf 'local-worker-%s\\n' ready"))
    time.sleep(1)
    capture=backend('fm_backend_capture tmux primary:fm-ssh 80');assert 'local-worker-ready' in capture
    for name in ['host','client']:
        run(['ssh-keygen','-q','-t','ed25519','-N','','-f',LAB/name])
    shutil.copyfile(LAB/'client.pub',LAB/'authorized_keys');(LAB/'authorized_keys').chmod(0o600)
    with socket.socket() as s: s.bind(('127.0.0.1',0));port=s.getsockname()[1]
    config=LAB/'sshd_config'
    config.write_text(f'Port {port}\nListenAddress 127.0.0.1\nHostKey {LAB}/host\nPidFile {LAB}/sshd.pid\nAuthorizedKeysFile {LAB}/authorized_keys\nStrictModes no\nPasswordAuthentication no\nKbdInteractiveAuthentication no\nUsePAM no\nLogLevel VERBOSE\n')
    run(['/usr/bin/sshd','-t','-f',config])
    p=subprocess.Popen(['/usr/bin/sshd','-D','-e','-f',str(config)],env=ENV,cwd=ROOT,stdout=open(LAB/'sshd.log','w'),stderr=subprocess.STDOUT);PROCS.append(p)
    for _ in range(50):
        if p.poll() is not None: raise RuntimeError('disposable sshd failed: '+(LAB/'sshd.log').read_text())
        try:
            with socket.create_connection(('127.0.0.1',port),timeout=0.1): break
        except OSError: time.sleep(0.1)
    ssh=['ssh','-F','/dev/null','-i',str(LAB/'client'),'-p',str(port),'-o','BatchMode=yes','-o','IdentitiesOnly=yes','-o','StrictHostKeyChecking=no','-o','UserKnownHostsFile='+str(LAB/'known_hosts'),'runkai@127.0.0.1',"printf 'ordinary-ssh-%s\\n' executed"]
    backend('fm_backend_tmux_send_text_line primary:fm-ssh '+shlex.quote(shlex.join(ssh)))
    for _ in range(60):
        cap=subprocess.run(['tmux','capture-pane','-p','-t','primary:fm-ssh','-S','-100'],env=tenv,text=True,capture_output=True).stdout
        if 'ordinary-ssh-executed' in cap: break
        time.sleep(0.2)
    note('WORKER PANE CAPTURE:\n'+cap);(EVID/'ssh-worker-pane.txt').write_text(cap)
    note('DISPOSABLE SSH SERVER:\n'+(LAB/'sshd.log').read_text())
    assert 'ordinary-ssh-executed' in cap,'SSH did not execute from real worker pane'
    assert 'Accepted publickey' in (LAB/'sshd.log').read_text()
    backend('fm_backend_kill tmux primary:fm-ssh')
    run(['tmux','list-windows','-t','primary','-F','#{window_name}'],env=tenv)
    run(['tmux','kill-server'],env=tenv)

def herdr():
    global SESSION
    henv=ENV.copy();henv['FM_HERDR_LAB_STATE_DIR']=str(LAB/'herdr-state')
    SESSION=cmd('fm-herdr-lab.sh','name','remove-remote',env=henv).strip()
    try:
        cmd('fm-herdr-lab.sh','provision',SESSION,env=henv)
        cmd('fm-herdr-lab.sh','run',SESSION,'status','--json',env=henv)
        # Route every adapter CLI call through the trusted helper. This is a forwarding shim, not a fake Herdr implementation.
        shim=LAB/'herdr-shim';shim.mkdir()
        (shim/'herdr').write_text('#!/usr/bin/env python3\nimport os,sys\na=sys.argv[1:]\nfor i in range(len(a)-1):\n if a[i]=="--session":\n  session=a[i+1];del a[i:i+2];break\nelse:\n os.execv('+repr(shutil.which('herdr'))+', ["herdr",*a])\nos.execv('+repr(str(ROOT/'bin/fm-herdr-lab.sh'))+', ["fm-herdr-lab.sh","run",session,*a])\n')
        (shim/'herdr').chmod(0o755)
        # Helper calls resolve the real executable rather than recursively entering this shim.
        # A shell function below invokes helper with the original PATH instead.
        henv['HERDR_SESSION']=SESSION
        realpath=henv['PATH']
        code='''set -e
. bin/fm-backend.sh
fm_backend_source herdr
herdr() { PATH="$ORIGINAL_PATH" "$PWD/bin/fm-herdr-lab.sh" run "$HERDR_SESSION" "$@"; }
raw=$(fm_backend_herdr_container_ensure "$FM_HOME")
container=${raw%%$'\\t'*}; seed=${raw#*$'\\t'}
ids=$(fm_backend_herdr_create_task "$container" fm-local-proof "$FM_HOME" "$seed")
read -r tab pane <<< "$ids"
target="$HERDR_SESSION:$pane"
fm_backend_herdr_send_text_line "$target" "printf 'herdr-local-%s\\\\n' executed"
sleep 1
fm_backend_capture herdr "$target" 80
fm_backend_kill herdr "$target"
'''
        # Adapter supplies --session; remove that one explicit identity before helper re-adds it.
        code=code.replace('herdr() { PATH="$ORIGINAL_PATH" "$PWD/bin/fm-herdr-lab.sh" run "$HERDR_SESSION" "$@"; }','herdr() { local -a a=(); while [ "$#" -gt 0 ]; do if [ "$1" = --session ]; then shift 2; else a+=("$1"); shift; fi; done; PATH="$ORIGINAL_PATH" "$PWD/bin/fm-herdr-lab.sh" run "$HERDR_SESSION" "${a[@]}"; }')
        henv['ORIGINAL_PATH']=realpath
        out=run(['bash','-c',code],env=henv,timeout=60)
        assert 'herdr-local-executed' in out
        RESULTS.append(dict(name='Local Herdr worker creation, command delivery, capture and close',result='pass',live=True,evidence='extension-cli-transcript.txt',reason=''))
    finally:
        cmd('fm-herdr-lab.sh','teardown',SESSION,env=henv)

try:
    cmd('fm-lab-home.sh','create',LAB/'home')
    scenario('Local extension binds, captures a real event, classifies and retires',extensions)
finally:
    for p in PROCS:
        if p.poll() is None:
            p.terminate()
            try:p.wait(timeout=5)
            except subprocess.TimeoutExpired:p.kill();p.wait()
    subprocess.run(['/usr/bin/tmux','-S',str(LAB/'s'),'kill-server'],cwd=ROOT,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
    # Retire only this disposable home's event sources, if any remain.
    subprocess.run([str(ROOT/'bin/fm-procevent.sh'),'sweep-home'],env=ENV,cwd=ROOT,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
    for parent, dirs, files in os.walk(LAB):
        os.chmod(parent,0o700)
    shutil.rmtree(LAB)
    note('Disposable home, local keys, SSH daemon, tmux server and workspace fixtures removed.')
    (EVID/'extension-scenario-results.json').write_text(json.dumps(RESULTS,indent=2)+'\n')
    LOG.close()
print(json.dumps(RESULTS,indent=2))

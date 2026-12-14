import os, pathlib, subprocess, shlex, time, re, shutil

root=pathlib.Path('/home/runkai/.no-mistakes/worktrees/6b05071b95c8/01M9SJYE553R2V0AE7VZDYKP3F')
evidence=pathlib.Path('/home/runkai/.no-mistakes/evidence/01M9SJYE553R2V0AE7VZDYKP3F')
log=(evidence/'live-core-supervision.txt').open('w')
base=os.environ.copy()
for k in list(base):
    if k.startswith('FM_') or k in ('TMUX','NO_MISTAKES_GATE'): base.pop(k)
base.update(TMPDIR=str(root/'.v/tmp'),FM_POLL='1',FM_SIGNAL_GRACE='0',FM_CHECK_INTERVAL='999999',FM_HEARTBEAT='999999',FM_SECONDMATE_LIVENESS_SECS='999999')
def run(args,env,ok=(0,),**kw):
    p=subprocess.run(args,cwd=root,env=env,text=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=45,**kw)
    log.write('$ '+shlex.join(map(str,args))+'\n'+p.stdout+p.stderr+f'[exit {p.returncode}]\n'); log.flush()
    if ok is not None: assert p.returncode in ok,p.stdout+p.stderr
    return p
def new(name):
    h=root/'.v'/name
    if h.exists():
        assert (h/'.fm-lab-home').exists()
        shutil.rmtree(h)
    run(['bash','bin/fm-lab-home.sh','create',str(h)],base)
    return h,dict(base,FM_HOME=str(h))
def bash(cmd,env,**kw): return run(['bash','-c',cmd],env,**kw)
def drain(env): return run(['bash','bin/fm-wake-drain.sh'],env)
def ack(p,env):
    m=re.search(r'--ack-through ([0-9]+) --recovery-generation ([A-Za-z0-9._-]+)',p.stderr)
    assert m,p.stderr
    run(['bash','bin/fm-wake-drain.sh','--ack-through',m[1],'--recovery-generation',m[2]],env)

# Real drain with an empty queue: no external tool or backend is substituted.
h,env=new('backstop3')
run(['bash','bin/fm-watch-checkpoint.sh','--seconds','1'],env,ok=(124,))
(h/'state/done.status').write_text('done: standalone completion\n')
(h/'state/failed.status').write_text('failed: standalone failure\n')
(h/'state/work.status').write_text('working: routine progress\n')
p=drain(env)
assert 'done done: standalone completion' in p.stdout and 'failed failed: standalone failure' in p.stdout
assert 'working: routine progress' not in p.stdout
snapshots=[row.split('\t') for row in (h/'state/.main.status-wake-presented').read_text().splitlines()]
assert {row[1] for row in snapshots}=={'done','failed'} and all(row[0].startswith('recovery:') for row in snapshots)
log.write('Persisted terminal presentation snapshots:\n'+(h/'state/.main.status-wake-presented').read_text())
ack(p,env)
assert not drain(env).stdout
bash('. bin/fm-wake-lib.sh; fm_wake_append signal done.status "signal: done.status"',env)
p=drain(env)
assert 'latest wake-EVENT observed at drain, not current state: done.status: done: standalone completion' in p.stdout
ack(p,env)
assert not drain(env).stdout
(h/'state/done.status').write_text('failed: replacement status generation\n')
assert 'replacement status generation' in drain(env).stdout
for i in range(30): (h/f'state/cap{i:02d}.status').write_text(f'done: {i:0200}\n')
first=drain(env); second=drain(env)
assert 'more omitted (byte cap)' in first.stdout
assert len(re.findall(r'^cap\d\d done:',first.stdout+second.stdout,re.M))==30
assert not drain(env).stdout
log.write('OBSERVED: standalone terminal recovery, no replay, delayed signal annotation, generation replacement, and byte-cap continuation all preserved.\n')

# Real foreground checkpoint, including stale removed-feature flags.
h,env=new('monitor')
(h/'config/supervision-host').touch()
(h/'state/.afk').touch()
(h/'state/.afk-contract').write_text('mode=away\n')
p=run(['bash','bin/fm-watch-checkpoint.sh','--seconds','2'],env,ok=(124,))
assert 'checkpoint: no actionable wake within 2s' in p.stdout
assert not (h/'state/.watch.lock/pid').exists()
p=drain(env)
if 'WAKE_ACK_REQUIRED' in p.stderr: ack(p,env)
# Watcher must still surface a terminal signal despite legacy away/host flags.
(h/'state/terminal.status').write_text('done: direct core watcher result\n')
p=run(['bash','bin/fm-watch-checkpoint.sh','--seconds','15'],env)
assert 'signal:' in p.stdout and 'terminal.status' in p.stdout,p.stdout
p=drain(env)
assert 'done: direct core watcher result' in p.stdout
# An event that arrives AFTER presentation must survive an older acknowledgement.
bash('. bin/fm-wake-lib.sh; fm_wake_append check newer "check: arrived during handling"',env)
ack(p,env)
q=drain(env)
assert 'check: arrived during handling' in q.stdout
ack(q,env)
assert not drain(env).stdout
log.write('OBSERVED: legacy away/host flags do not intercept core monitoring; checkpoint timeout cleans its lock; terminal signal wakes; presentation is durable; older acknowledgement preserves a newer wake.\n')

# Home-scoped proactive state is rendered through the public instruction path.
h,env=new('policy')
assert 'PROACTIVE MODE: off' in run(['bash','bin/fm-proactive.sh','status'],env).stdout
run(['bash','bin/fm-proactive.sh','on'],env)
for harness in ('claude','codex','omp','agy'):
    p=run(['bash','bin/fm-supervision-instructions.sh','--harness',harness],env)
    assert 'PROACTIVE MODE: on' in p.stdout
    assert not re.search(r'fm-(?:supervision-host|host-mirror|branch-|afk-|supervise-daemon)|/afk|/quiet',p.stdout)
    if harness=='codex': assert 'fm-watch-checkpoint.sh' in p.stdout
    if harness=='claude': assert 'fm-claude-stop-autoarm.sh' in p.stdout
    if harness=='omp': assert 'fm_watch_arm_omp' in p.stdout
    if harness=='agy': assert 'fm-watch-arm.sh' in p.stdout
run(['bash','bin/fm-proactive.sh','off'],env)
assert 'PROACTIVE MODE: off' in run(['bash','bin/fm-supervision-instructions.sh','--harness','codex'],env).stdout
log.write('OBSERVED: proactive preference persists on/off and the emitted instructions route all four primary harnesses to their core monitor protocol.\n')
log.close()

import os, pathlib, subprocess, shlex, time, json
root=pathlib.Path('/home/runkai/.no-mistakes/worktrees/6b05071b95c8/01M9SJYE553R2V0AE7VZDYKP3F')
h=root/'.v/o'
ev=pathlib.Path('/home/runkai/.no-mistakes/evidence/01M9SJYE553R2V0AE7VZDYKP3F')
log=(ev/'live-omp-monitor.txt').open('w')
env=os.environ.copy()
for k in list(env):
    if k.startswith('FM_') or k in ('TMUX','NO_MISTAKES_GATE','CLAUDECODE','PI_CODING_AGENT','GROK_AGENT','CURSOR_AGENT','CURSOR_INVOKED_AS'): env.pop(k)
env.update(FM_HOME=str(h),TMUX_TMPDIR=str(h/'tmux'),TMPDIR=str(root/'.v/tmp'),OMP_SKIP_SETUP='1',FM_OMP_HARNESS='omp',FM_POLL='1',FM_SIGNAL_GRACE='0',FM_CHECK_INTERVAL='999999',FM_HEARTBEAT='999999')
def run(args,ok=(0,)):
    p=subprocess.run(args,env=env,cwd=root,text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=30)
    log.write('$ '+shlex.join(args)+'\n'+p.stdout+f'[exit {p.returncode}]\n');log.flush()
    if ok is not None: assert p.returncode in ok,p.stdout
    return p.stdout
def tm(*args,**kw): return run(['tmux','-L','fm-lab',*args],**kw)
def waitfor(pred,seconds=70):
    end=time.monotonic()+seconds
    while time.monotonic()<end:
        if pred(): return
        time.sleep(.25)
    raise AssertionError('timeout waiting for live omp condition')
def frames():
    rows=[]
    if not (ev/'omp-rpc.jsonl').exists(): return rows
    for line in (ev/'omp-rpc.jsonl').read_text().splitlines():
        try: rows.append(json.loads(line))
        except ValueError: pass
    return rows
def send(frame):
    log.write('RPC INPUT '+json.dumps(frame)+'\n');log.flush()
    os.write(fd,(json.dumps(frame)+'\n').encode())
fd=None
try:
    if h.exists():
        import shutil
        assert (h/'.fm-lab-home').exists()
        shutil.rmtree(h)
    run(['bash','bin/fm-lab-home.sh','create',str(h)])
    (h/'tmux').mkdir()
    (h/'config/supervision-host').touch()
    fifo=h/'rpc.in';os.mkfifo(fifo);fd=os.open(fifo,os.O_RDWR|os.O_NONBLOCK)
    command=shlex.join(['omp','--mode','rpc','--no-session','--cwd',str(root),'--config',str(root/'.omp/fm-worker-overlay.yml')])+' < '+shlex.quote(str(fifo))+' > '+shlex.quote(str(ev/'omp-rpc.jsonl'))+' 2> '+shlex.quote(str(ev/'omp-stderr.txt'))
    tm('new-session','-d','-s','primary','-x','120','-y','40','-c',str(root),'-e','FM_HOME='+str(h),command)
    waitfor(lambda:any(f.get('type')=='ready' for f in frames()))
    waitfor(lambda:(h/'state/.omp-watch-extension-loaded').exists())
    send({'id':'commands','type':'get_commands'})
    waitfor(lambda:any(f.get('id')=='commands' for f in frames()),20)
    send({'id':'startup','type':'bash','command':'bash bin/fm-session-start.sh'})
    waitfor(lambda:any(f.get('id')=='startup' for f in frames()),40)
    response=next(f for f in frames() if f.get('id')=='startup')
    log.write('STARTUP RESPONSE '+json.dumps(response)+'\n');log.flush()
    assert response.get('success') is True,response
    send({'id':'arm','type':'prompt','message':'/fm-watch-arm-omp'})
    waitfor(lambda:(h/'state/.watch.lock/pid').exists(),35)
    before=(h/'state/.watch.lock/pid').read_text().strip()
    log.write('Real watcher PID before wake: '+before+'\n');log.flush()
    (h/'state/probe.status').write_text('done: live omp monitor probe\n')
    waitfor(lambda:(h/'state/.watch-cycle-exits.log').exists() and 'successor=started:' in (h/'state/.watch-cycle-exits.log').read_text(),40)
    waitfor(lambda:any('FIRSTMATE WATCHER WAKE: signal:' in json.dumps(f) for f in frames()),20)
    send({'id':'stop-probe','type':'abort'})
    log.write('Cycle ledger:\n'+(h/'state/.watch-cycle-exits.log').read_text())
    log.write('Real watcher PID after wake: '+(h/'state/.watch.lock/pid').read_text())
    for f in frames():
        if 'FIRSTMATE WATCHER WAKE:' in json.dumps(f) or f.get('id') in ('arm','commands'):
            log.write(json.dumps(f)+'\n')
    log.write('OBSERVED: installed omp loaded the tracked extension, armed the core watcher despite a legacy host flag, delivered the signal directly, and started a successor watcher.\n')
finally:
    if fd is not None: os.close(fd)
    if (h/'state/.watch.lock/pid').exists(): run(['bash','bin/fm-watch-arm.sh','--stop'],ok=None)
    tm('kill-server',ok=None)
    log.close()

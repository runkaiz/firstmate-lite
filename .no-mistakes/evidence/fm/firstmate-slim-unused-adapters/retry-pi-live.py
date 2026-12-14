import os,pathlib,subprocess,time,json,shlex,shutil,signal
root=pathlib.Path('/home/runkai/.no-mistakes/worktrees/6b05071b95c8/01M9S1M0YSMNTC8ND00QF1GB4E')
evidence=pathlib.Path('/home/runkai/.no-mistakes/evidence/01M9S1M0YSMNTC8ND00QF1GB4E')
lab=root/'.lab'
assert not lab.exists()
env=os.environ.copy()
for key in list(env):
    if key.startswith(('FM_','GIT_','HERDR_')) or key in ['TMUX','CLAUDECODE','PI_CODING_AGENT','CODEX_HOME','CLAUDE_CONFIG_DIR','PI_CODING_AGENT_DIR','OMP_CONFIG_DIR','OMP_PROFILE','OMP_WORKTREE']:
        env.pop(key,None)
env.update(FM_HOME=str(lab),TMUX_TMPDIR=str(lab/'tmux'),TMPDIR=str(lab),TERM='xterm-256color')
def run(args,timeout=40):
    return subprocess.run(args,cwd=root,env=env,text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=timeout)
def tmux(*args): return run(['tmux','-L','fm-lab','-f','/dev/null',*args])
def probe(target):
    return run(['bash','-c','. bin/fm-tmux-lib.sh; fm_tmux_composer_state "$1"','_',target]).stdout.strip()
record={}
home=lab/'omp'
try:
    p=run(['bin/fm-lab-home.sh','create',str(lab)]);assert p.returncode==0,p.stdout
    (lab/'tmux').mkdir();(lab/'config'/'supervision-host-off').touch()
    home=lab/'pi';home.mkdir()
    command=shlex.join(['env','-u','NO_MISTAKES_GATE','-u','FM_GATE_REFUSE_BYPASS','HOME='+str(home),'pi','--tui-mode','regular'])+'; exec bash --noprofile --norc'
    target='primary:fm-pi'
    p=tmux('new-session','-d','-s','primary','-n','fm-pi','-x','200','-y','45','-c',str(root),'-e','FM_HOME='+str(lab),command);assert p.returncode==0,p.stdout
    sock=tmux('display-message','-p','-t',target,'#{socket_path}').stdout.strip();env['TMUX']=sock+',1,0'
    for _ in range(30):
        pane=tmux('capture-pane','-p','-t',target).stdout
        if 'Trust project folder?' in pane:tmux('send-keys','-t',target,'Enter')
        if probe(target)=='empty':break
        time.sleep(1)
    record['empty']=probe(target)
    (evidence/'retry-pi-idle.txt').write_text(tmux('capture-pane','-p','-t',target).stdout)
    assert record['empty']=='empty',record
    (lab/'state'/'pi.meta').write_text(f'harness=pi\nkind=scout\nwindow={target}\nworktree={root}\nproject={root}\n')
    tmux('send-keys','-t',target,'-l','Unsubmitted local composer check');time.sleep(1)
    record['pending']=probe(target)
    p=run(['bin/fm-control.sh','pi','exit']);record['pending_exit']={'rc':p.returncode,'output':p.stdout}
    assert record['pending']=='pending' and p.returncode!=0 and 'pending text' in p.stdout,record
    tmux('send-keys','-t',target,'C-u');time.sleep(1)
    record['cleared']=probe(target);assert record['cleared']=='empty',record
    p=run(['bin/fm-control.sh','pi','interrupt']);record['interrupt']={'rc':p.returncode,'output':p.stdout};assert p.returncode==0,record
    p=run(['bin/fm-control.sh','pi','exit'],timeout=55);record['exit']={'rc':p.returncode,'output':p.stdout}
    assert p.returncode==0 and 'stopped pi' in p.stdout,record
    record['endpoint_preserved']=tmux('display-message','-p','-t',target,'#{pane_id}').returncode==0
    assert record['endpoint_preserved']
    print(json.dumps(record),flush=True)
finally:
    (evidence/'retry-pi-results.json').write_text(json.dumps(record,indent=2))
    tmux('kill-server')
    if lab.exists():shutil.rmtree(lab)
    print('Private Pi lab removed.',flush=True)

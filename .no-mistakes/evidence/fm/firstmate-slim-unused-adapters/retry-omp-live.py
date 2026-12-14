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
    (lab/'tmux').mkdir();(lab/'runtime').mkdir(mode=0o700);home.mkdir()
    (lab/'config'/'supervision-host-off').touch()
    env['XDG_RUNTIME_DIR']=str(lab/'runtime')
    args=['env','-u','NO_MISTAKES_GATE','-u','FM_GATE_REFUSE_BYPASS','HOME='+str(home),'FM_OMP_HARNESS=omp','OMP_SKIP_SETUP=1','omp','--config',str(root/'.omp/fm-worker-overlay.yml'),'--auto-approve','--cwd',str(root),'--model','openai/gpt-5.2','--thinking','high']
    command=shlex.join(args)+'; exec bash --noprofile --norc'
    target='primary:fm-omp'
    p=tmux('new-session','-d','-s','primary','-n','fm-omp','-x','200','-y','45','-c',str(root),'-e','FM_HOME='+str(lab),command);assert p.returncode==0,p.stdout
    sock=tmux('display-message','-p','-t',target,'#{socket_path}').stdout.strip();env['TMUX']=sock+',1,0'
    for _ in range(35):
        pane=tmux('capture-pane','-p','-t',target).stdout
        if 'to change thinking effort' in pane:break
        time.sleep(1)
    record['startup']=pane
    (evidence/'retry-omp-idle.txt').write_text(pane)
    assert 'to change thinking effort' in pane,pane
    styled=tmux('capture-pane','-e','-p','-t',target,'-S','0','-E','-').stdout
    (evidence/'retry-omp-idle.ansi').write_text(styled)
    cy=tmux('display-message','-p','-t',target,'#{cursor_y}').stdout.strip()
    parent=run(['git','show','HEAD^:bin/fm-composer-lib.sh']);assert parent.returncode==0
    (lab/'previous-composer.sh').write_text(parent.stdout)
    prior=run(['bash','-c','. "$1"; fm_composer_classify_screen "styled=1\ncursor=1\nidentity=1\nrows=0" "$(cat "$2")" "$3"','_',str(lab/'previous-composer.sh'),str(evidence/'retry-omp-idle.ansi'),cy])
    record['previous_commit_verdict']=prior.stdout.strip()
    record['empty']=probe(target)
    print('Live OMP idle: '+record['empty']+'; pre-fix classifier on identical capture: '+record['previous_commit_verdict'],flush=True)
    assert record['empty']=='empty',record
    (lab/'state'/'omp.meta').write_text(f'harness=omp\nkind=scout\nwindow={target}\nworktree={root}\nproject={root}\n')
    for idx,typed in enumerate(['Unsubmitted local composer check','⇧⇥ to change thinking effort']):
        tmux('send-keys','-t',target,'-l',typed);time.sleep(1)
        pending=probe(target)
        refusal=run(['bin/fm-control.sh','omp','exit'])
        after=tmux('capture-pane','-p','-t',target).stdout
        (evidence/f'retry-omp-pending-{idx}.txt').write_text(after)
        record['pending-'+str(idx)]={'typed':typed,'verdict':pending,'rc':refusal.returncode,'output':refusal.stdout,'input_preserved':typed in after}
        print(json.dumps(record['pending-'+str(idx)]),flush=True)
        assert pending=='pending' and refusal.returncode!=0 and 'visibly holds pending text' in refusal.stdout and typed in after,record
        tmux('send-keys','-t',target,'C-u');time.sleep(1)
        assert probe(target)=='empty'
    p=run(['bin/fm-control.sh','omp','exit'],timeout=55)
    record['exit']={'rc':p.returncode,'output':p.stdout}
    record['endpoint_preserved']=tmux('display-message','-p','-t',target,'#{pane_id}').returncode==0
    record['agent_after_exit']=run(['bash','-c','. bin/fm-backend.sh; fm_backend_source tmux; fm_backend_agent_state tmux "$1"','_',target]).stdout.strip()
    (evidence/'retry-omp-after-exit.txt').write_text(tmux('capture-pane','-p','-t',target).stdout)
    print(json.dumps({k:v for k,v in record.items() if k not in ['startup']}),flush=True)
    assert p.returncode==0 and 'stopped omp' in p.stdout and record['endpoint_preserved'] and record['agent_after_exit']=='dead',record
finally:
    (evidence/'retry-omp-results.json').write_text(json.dumps(record,indent=2))
    tmux('kill-server')
    for line in subprocess.check_output(['ps','-u',str(os.getuid()),'-o','pid=,comm='],text=True).splitlines():
        pid,comm=line.strip().split(None,1)
        if comm!='omp daemon':continue
        try:
            values=dict(x.split(b'=',1) for x in pathlib.Path('/proc/'+pid+'/environ').read_bytes().split(b'\0') if b'=' in x)
            if values.get(b'HOME',b'').decode()==str(home):os.kill(int(pid),signal.SIGTERM)
        except (FileNotFoundError,ProcessLookupError):pass
    time.sleep(1)
    if lab.exists():shutil.rmtree(lab)
    print('Private tmux server, lab HOME, and HOME-matched OMP daemon removed.',flush=True)

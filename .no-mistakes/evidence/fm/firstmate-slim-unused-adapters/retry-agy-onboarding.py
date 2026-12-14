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
    assert run(['bin/fm-lab-home.sh','create',str(lab)]).returncode==0
    (lab/'tmux').mkdir()
    (lab/'config'/'supervision-host-off').touch()
    home=lab/'agy';home.mkdir()
    command=shlex.join(['env','HOME='+str(home),'agy'])+'; exec bash'
    p=tmux('new-session','-d','-s','primary','-n','agy','-x','200','-y','45','-c',str(root),command)
    assert p.returncode==0,p.stdout
    time.sleep(4)
    screens=[]
    for step in range(4):
        pane=tmux('capture-pane','-p','-t','primary:agy').stdout
        screens.append(pane)
        if 'Choose your color scheme' in pane:
            tmux('send-keys','-t','primary:agy','Enter');time.sleep(3)
        else: break
    (evidence/'retry-agy-onboarding.txt').write_text('\n--- captured screen ---\n'.join(screens))
    print(screens[-1],flush=True)
finally:
    tmux('kill-server')
    shutil.rmtree(lab)

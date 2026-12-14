import os, pathlib, subprocess, tempfile, time, json, shlex

root = pathlib.Path('/home/runkai/.no-mistakes/worktrees/6b05071b95c8/01M9S1M0YSMNTC8ND00QF1GB4E')
evidence = pathlib.Path('/home/runkai/.no-mistakes/evidence/01M9S1M0YSMNTC8ND00QF1GB4E')
lab = root/'.lab'
lab.mkdir()
env = os.environ.copy()
for key in list(env):
    if key.startswith('FM_') or key in ['NO_MISTAKES_GATE','TMUX','HERDR_ENV','HERDR_SOCKET_PATH','HERDR_PANE_ID','CLAUDECODE','PI_CODING_AGENT','CURSOR_AGENT','CURSOR_INVOKED_AS','GEMINI_CLI','GROK_AGENT','ATLASSIAN_AGENT_TYPE','ROVODEV_CLI','CODEX_HOME','CLAUDE_CONFIG_DIR','PI_CODING_AGENT_DIR']:
        env.pop(key,None)
env.update(FM_HOME=str(lab),TMUX_TMPDIR=str(lab/'tmux'))

def run(args, **kwargs):
    return subprocess.run(args, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, **kwargs)

def tmux(*args):
    return run(['tmux','-L','fm-lab',*args])

try:
    p=run(['bin/fm-lab-home.sh','create',str(lab)])
    assert p.returncode == 0, p.stdout
    (lab/'tmux').mkdir()
    (lab/'config'/'supervision-host-off').touch()
    p=tmux('new-session','-d','-s','primary','-x','200','-y','45','-c',str(root),'bash')
    assert p.returncode==0,p.stdout
    for harness in ['claude','codex','pi','agy']:
        home=lab/harness
        home.mkdir()
        if harness=='claude':
            cmd='claude'
        else:
            cmd='env '+shlex.quote('HOME='+str(home))+' '+shlex.quote(harness)
            if harness=='omp': cmd='env OMP_SKIP_SETUP=1 '+cmd
        p=tmux('new-window','-d','-t','primary:','-n',harness,'-c',str(root),cmd)
        assert p.returncode==0,p.stdout
        print('started '+harness,flush=True)
    time.sleep(12)
    probes=[]
    for harness in ['claude','codex','pi','agy']:
        target='primary:'+harness
        pane=tmux('capture-pane','-p','-t',target).stdout
        (evidence/('retry-'+harness+'-startup.txt')).write_text(pane)
        pid=tmux('display-message','-p','-t',target,'#{pane_pid}').stdout.strip()
        p=run(['bin/fm-harness.sh','ancestry-descent',pid],timeout=20)
        # Production backend probes address the server through TMUX, exactly as a pane tool does.
        sock=tmux('display-message','-p','-t',target,'#{socket_path}').stdout.strip()
        probe_env=env.copy(); probe_env['TMUX']=sock+',1,0'
        probe=subprocess.run(['bash','-c','. bin/fm-backend.sh; fm_backend_source tmux; printf "agent="; fm_backend_agent_state tmux "$1"; printf "\ncomposer="; . bin/fm-tmux-lib.sh; fm_tmux_composer_state "$1"; printf "\n"','_',target],env=probe_env,text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=20)
        row={'harness':harness,'ancestry':p.stdout.strip(),'probe':probe.stdout.strip(),'pane':pane}
        assert p.stdout.strip()=='comm '+harness, row
        assert 'agent=alive' in probe.stdout, row
        probes.append(row)
        print(json.dumps({k:v for k,v in row.items() if k!='pane'}),flush=True)
    (evidence/'retry-retained-startup.json').write_text(json.dumps(probes,indent=2))
    target='primary:pi'
    pane=tmux('capture-pane','-p','-t',target).stdout
    if 'Trust project folder?' in pane:
        tmux('send-keys','-t',target,'Enter');time.sleep(4)
    # Ensure regular Pi TUI mode rather than compact rendering.
    pane=tmux('capture-pane','-p','-t',target).stdout
    (evidence/'retry-pi-current.txt').write_text(pane)

finally:
    tmux('kill-server')
    import shutil
    shutil.rmtree(lab)
    print('private fm-lab tmux server and lab home removed',flush=True)

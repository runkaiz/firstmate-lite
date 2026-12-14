exec(open('.gate-test-tmp/live.py').read().split('try:\n')[0])
import shutil,signal
try:
    assert run(['bin/fm-lab-home.sh','create',str(lab)]).returncode==0
    (lab/'tmux').mkdir();(lab/'runtime').mkdir(mode=0o700)
    (lab/'config'/'supervision-host-off').touch()
    home=lab/'omp';home.mkdir()
    env['XDG_RUNTIME_DIR']=str(lab/'runtime')
    args=['env','HOME='+str(home),'XDG_RUNTIME_DIR='+str(lab/'runtime'),'OMP_SKIP_SETUP=1','omp','--config',str(root/'.omp/fm-worker-overlay.yml'),'--auto-approve','--cwd',str(root),'--model','openai/gpt-5.2','--thinking','high']
    command=shlex.join(args)+'; exec bash'
    p=tmux('new-session','-d','-s','primary','-n','fm-omp','-x','200','-y','45','-c',str(root),command)
    assert p.returncode==0,p.stdout
    time.sleep(10)
    target='primary:fm-omp'
    sock=tmux('display-message','-p','-t',target,'#{socket_path}').stdout.strip()
    env['TMUX']=sock+',1,0'
    def probe():
        return run(['bash','-c','. bin/fm-tmux-lib.sh; fm_tmux_composer_state "$1"','_',target],timeout=25).stdout.strip()
    pane=tmux('capture-pane','-p','-t',target).stdout
    (evidence/'omp-composer.txt').write_text(pane)
    styled=tmux('capture-pane','-e','-p','-t',target,'-S','0','-E','-').stdout
    cy=tmux('display-message','-p','-t',target,'#{cursor_y}').stdout.strip()
    (evidence/'omp-composer.ansi').write_text(styled)
    initial=probe()
    before=run(['bash','-c','. .gate-test-tmp/base-composer-lib.sh; fm_composer_classify_screen "styled=1\ncursor=1\nidentity=1\nrows=0" "$(cat "$1")" "$2"','_',str(evidence/'omp-composer.ansi'),cy],timeout=15)
    print('omp initial='+initial+' base='+before.stdout,flush=True)
    tmux('send-keys','-t',target,'-l','Unsubmitted local composer check');time.sleep(1)
    pending=probe();tmux('send-keys','-t',target,'C-u');time.sleep(1);cleared=probe()
    (lab/'state'/'omp.meta').write_text(f'harness=omp\nkind=scout\nwindow={target}\nworktree={root}\nproject={root}\n')
    p=run(['bin/fm-control.sh','omp','exit'],timeout=45)
    record={'initial':initial,'base':before.stdout,'pending':pending,'cleared':cleared,'exit_rc':p.returncode,'exit_output':p.stdout,'pane':pane}
    (evidence/'omp-interactive-results.json').write_text(json.dumps(record,indent=2))
    print(json.dumps({k:v for k,v in record.items() if k!='pane'}),flush=True)
finally:
    tmux('kill-server')
    # Reap only a daemon whose own environment proves this run's private HOME.
    for line in subprocess.check_output(['ps','-u',str(os.getuid()),'-o','pid=,comm='],text=True).splitlines():
        pid,comm=line.strip().split(None,1)
        if comm != 'omp daemon': continue
        try:
            values=dict(x.split(b'=',1) for x in pathlib.Path('/proc/'+pid+'/environ').read_bytes().split(b'\0') if b'=' in x)
            if values.get(b'HOME',b'').decode()==str(home): os.kill(int(pid),signal.SIGTERM)
        except (FileNotFoundError,ProcessLookupError):pass
    time.sleep(1)
    shutil.rmtree(lab)
    print('omp lab and owned daemon removed',flush=True)

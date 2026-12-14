exec(open('.gate-test-tmp/live.py').read().split('try:\n')[0])
import shutil

def probe(target):
    sock=tmux('display-message','-p','-t',target,'#{socket_path}').stdout.strip()
    env['TMUX']=sock+',1,0'
    return run(['bash','-c','. bin/fm-tmux-lib.sh; fm_tmux_composer_state "$1"','_',target],timeout=25).stdout.strip()

try:
    assert run(['bin/fm-lab-home.sh','create',str(lab)]).returncode==0
    (lab/'tmux').mkdir()
    (lab/'config'/'supervision-host-off').touch()
    assert tmux('new-session','-d','-s','primary','-x','200','-y','45','-c',str(root),'bash').returncode==0
    records=[]
    for h in ['pi','omp']:
        home=lab/h; home.mkdir()
        args=[h]
        if h=='pi': args+=['--tui-mode','regular']
        else: args+=['--config',str(root/'.omp/fm-worker-overlay.yml'),'--auto-approve','--cwd',str(root)]
        command=shlex.join(['env','HOME='+str(home),'OMP_SKIP_SETUP=1',*args])+'; exec bash'
        target='primary:fm-'+h
        assert tmux('new-window','-d','-t','primary:','-n','fm-'+h,'-c',str(root),command).returncode==0
        time.sleep(5)
        pane=tmux('capture-pane','-p','-t',target).stdout
        if h=='pi' and 'Trust project folder?' in pane:
            tmux('send-keys','-t',target,'Enter')
            time.sleep(4)
        pane=tmux('capture-pane','-p','-t',target).stdout
        (evidence/(h+'-composer.txt')).write_text(pane)
        empty=probe(target)
        styled=tmux('capture-pane','-e','-p','-t',target,'-S','0','-E','-').stdout
        cy=tmux('display-message','-p','-t',target,'#{cursor_y}').stdout.strip()
        (evidence/(h+'-composer.ansi')).write_text(styled)
        before=run(['bash','-c','. .gate-test-tmp/base-composer-lib.sh; fm_composer_classify_screen "styled=1\ncursor=1\nidentity=1\nrows=0" "$(cat "$1")" "$2"','_',str(evidence/(h+'-composer.ansi')),cy],timeout=15)
        print(h+' base screen classification='+before.stdout,flush=True)
        print(h+' initial='+empty,flush=True)
        tmux('send-keys','-t',target,'-l','Unsubmitted local composer check')
        time.sleep(1)
        pending=probe(target)
        print(h+' typed='+pending,flush=True)
        tmux('send-keys','-t',target,'C-u')
        time.sleep(1)
        cleared=probe(target)
        print(h+' cleared='+cleared,flush=True)
        (lab/'state'/(h+'.meta')).write_text(f'harness={h}\nkind=scout\nwindow={target}\nworktree={root}\nproject={root}\n')
        p=run(['bin/fm-control.sh',h,'interrupt'],timeout=40)
        interrupt={'rc':p.returncode,'output':p.stdout}
        print(h+' interrupt='+str(interrupt),flush=True)
        p=run(['bin/fm-control.sh',h,'exit'],timeout=45)
        exit_result={'rc':p.returncode,'output':p.stdout}
        print(h+' exit='+str(exit_result),flush=True)
        records.append({'harness':h,'empty':empty,'base_screen_classification':before.stdout,'cursor_y':cy,'pending':pending,'cleared':cleared,'interrupt':interrupt,'exit':exit_result,'pane':pane})
    (evidence/'interactive-results.json').write_text(json.dumps(records,indent=2))
finally:
    tmux('kill-server')
    shutil.rmtree(lab)
    print('interactive lab removed',flush=True)

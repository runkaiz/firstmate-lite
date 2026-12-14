exec(open('.gate-test-tmp/live.py').read().split('try:\n')[0])
import shutil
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
    (evidence/'agy-onboarding.txt').write_text('\n--- captured screen ---\n'.join(screens))
    print(screens[-1],flush=True)
finally:
    tmux('kill-server')
    shutil.rmtree(lab)

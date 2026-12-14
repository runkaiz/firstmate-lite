import os,pathlib,subprocess,shlex,time,shutil
root=pathlib.Path('/home/runkai/.no-mistakes/worktrees/6b05071b95c8/01M9SJYE553R2V0AE7VZDYKP3F')
h=root/'.v/guard'
ev=pathlib.Path('/home/runkai/.no-mistakes/evidence/01M9SJYE553R2V0AE7VZDYKP3F')
log=(ev/'live-turnend-guard.txt').open('w')
env=os.environ.copy()
for k in list(env):
    if k.startswith('FM_') or k in ('TMUX','NO_MISTAKES_GATE'): env.pop(k)
env.update(FM_HOME=str(h),FM_ROOT_OVERRIDE=str(h),TMPDIR=str(root/'.v/tmp'),FM_SUPERVISION_MODEL='persistent',FM_POLL='1',FM_SIGNAL_GRACE='0',FM_CHECK_INTERVAL='999999',FM_HEARTBEAT='999999')
def run(args,ok=(0,),**kw):
    p=subprocess.run(args,cwd=root,env=kw.pop('env',env),text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=35,**kw)
    log.write('$ '+shlex.join(args)+'\n'+p.stdout+f'[exit {p.returncode}]\n');log.flush()
    assert p.returncode in ok,p.stdout
    return p
watch=None
try:
    if h.exists():
        assert (h/'.fm-lab-home').exists()
        shutil.rmtree(h)
    run(['bash','bin/fm-lab-home.sh','create',str(h)])
    # A disposable plain checkout is required by the guard's primary scope.
    run(['git','-C',str(h),'init','-q'])
    (h/'AGENTS.md').symlink_to(root/'AGENTS.md')
    (h/'bin').symlink_to(root/'bin',target_is_directory=True)
    (h/'state/probe.meta').write_text('window=unavailable:fm-probe\nharness=codex\nkind=ship\n')
    (h/'state/.afk').touch()
    (h/'state/.afk-contract').write_text('mode=away\n')
    p=run(['bash','bin/fm-turnend-guard.sh'],ok=(2,),input='{"session_id":"lab","stop_hook_active":false}')
    assert 'watcher' in p.stdout
    run(['bash','bin/fm-turnend-guard.sh'],input='{"session_id":"lab","stop_hook_active":true}')
    # Use a real arm and its real watcher; no PID or health evidence is forged.
    output=(h/'arm.log').open('w')
    arm_env=env.copy();arm_env.pop('FM_ROOT_OVERRIDE')
    watch=subprocess.Popen(['bash',str(root/'bin/fm-watch-arm.sh')],cwd=root,env=arm_env,stdout=output,stderr=subprocess.STDOUT,text=True)
    for _ in range(120):
        if (h/'state/.watch.lock/pid').exists() and (h/'state/.last-watcher-beat').exists(): break
        time.sleep(.1)
    else: raise AssertionError('real arm did not establish live watcher')
    run(['bash','bin/fm-turnend-guard.sh'],input='{"session_id":"lab","stop_hook_active":false}')
    run(['bash','bin/fm-watch-arm.sh','--stop'],env=arm_env)
    watch.wait(timeout=15)
    run(['bash','bin/fm-turnend-guard.sh'],ok=(2,),input='{"session_id":"lab","stop_hook_active":false}')
    output.close()
    log.write('Arm transcript:\n'+(h/'arm.log').read_text())
    log.write('OBSERVED: absent/stopped watcher blocks turn end, a real live arm permits it, follow-up loop guard permits once, and legacy away flags provide no bypass.\n')
finally:
    if watch and watch.poll() is None:
        run(['bash','bin/fm-watch-arm.sh','--stop'],ok=(0,1),env=arm_env)
        watch.wait(timeout=15)
    log.close()

import os, pathlib, subprocess, time, shlex, re, json

root = pathlib.Path('/home/runkai/.no-mistakes/worktrees/6b05071b95c8/01M9SJYE553R2V0AE7VZDYKP3F')
home = root / '.v/h'
evidence = pathlib.Path('/home/runkai/.no-mistakes/evidence/01M9SJYE553R2V0AE7VZDYKP3F')
log = (evidence / 'live-stopped-worker-guard.txt').open('w')
env = os.environ.copy()
for key in list(env):
    if key.startswith('FM_') or key in ('TMUX', 'NO_MISTAKES_GATE'):
        env.pop(key)
env.update(FM_HOME=str(home), TMUX_TMPDIR=str(home/'tmux'), TMPDIR=str(root/'.v/tmp'), FM_CONTROL_EXIT_WAIT='20', FM_SEND_SLEEP='0.1')

def run(args, ok=(0,), **kw):
    p = subprocess.run(args, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60, **kw)
    log.write('$ '+shlex.join(map(str,args))+'\n'+p.stdout+f'[exit {p.returncode}]\n')
    log.flush()
    if ok is not None:
        assert p.returncode in ok, p.stdout
    return p

def tm(*args, **kw):
    return run(['tmux', '-L', 'fm-lab', *args], **kw)

def screen(target):
    return tm('capture-pane', '-p', '-t', target).stdout

try:
    tm('new-session','-d','-s','primary','-x','120','-y','40','-c',str(root),'-e','FM_HOME='+str(home),'codex --disable hooks --no-daemon')
    work = root/'.v/w'
    work.mkdir(exist_ok=True)
    (work/'uncommitted.txt').write_text('preserve this work\n')
    launch = root/'.v/worker.sh'
    launch.write_text('#!/bin/bash\ncodex --disable hooks --no-daemon -c '+shlex.quote('projects."'+str(work)+'".trust_level="trusted"')+'\nexec bash --noprofile --norc\n')
    tm('new-window', '-t', 'primary', '-n', 'fm-probe', '-c', str(work), 'bash '+shlex.quote(str(launch)))
    time.sleep(3)
    if 'Update available' in screen('primary:fm-probe'):
        tm('send-keys', '-t', 'primary:fm-probe', 'Escape')
    for _ in range(40):
        s = screen('primary:fm-probe')
        if 'context left' in s or 'OpenAI Codex' in s:
            time.sleep(4)
            break
        time.sleep(.5)
    else:
        raise AssertionError('Codex did not reach its running UI')
    env['TMUX'] = tm('display-message', '-p', '-t', 'primary:fm-probe', '#{socket_path},1,0').stdout.strip()
    meta = home/'state/probe.meta'
    meta.write_text(f'window=primary:fm-probe\nbackend=tmux\nendpoint_task_id=probe\nworktree={work}\nproject={work}\nharness=codex\nkind=ship\nspawn_gen=s123.456.789\npr=https://github.com/o/r/pull/1\n')
    lib = '. bin/fm-pr-lib.sh; '
    run(['bash','-c',lib+'fm_pr_poll_prepare "$FM_HOME/state" probe github https://github.com/o/r/pull/1 github.com o/r 1 bin/fm-pr-poll.sh && fm_pr_poll_publish_prepared && fm_pr_poll_artifacts_valid "$FM_HOME/state" probe bin/fm-pr-poll.sh && echo "PR poll authenticated before exit"'])
    registration = (home/'state/probe.pr-poll-registration').read_bytes()
    run(['bash','bin/fm-send.sh','probe','--key','Escape'])
    # Current Codex UI is refused by the existing composer parser. Reproduce
    # the stopped-agent failure boundary by stopping only this lab's real CLI.
    pane_pid = int(tm('display-message','-p','-t','primary:fm-probe','#{pane_pid}').stdout)
    table = subprocess.check_output(['ps','-eo','pid=,ppid=,comm='],text=True)
    processes = [line.split(None,2) for line in table.splitlines() if len(line.split(None,2)) == 3]
    descendants = {pane_pid}
    for _ in range(12):
        descendants.update(int(pid) for pid,ppid,_ in processes if int(ppid) in descendants)
    targets = [int(pid) for pid,_,comm in processes if int(pid) in descendants and comm == 'codex']
    assert targets, 'real lab Codex process not found'
    for pid in targets:
        os.kill(pid,15)
    log.write('SETUP: terminated only the lab worker Codex process to leave its actual shell endpoint.\n')
    time.sleep(2)
    screen('primary:fm-probe')
    run(['bash','bin/fm-control.sh','probe','exit'])
    s = screen('primary:fm-probe')
    assert 'worker_stopped=s123.456.789' in meta.read_text()
    run(['bash','-c',lib+'fm_pr_poll_artifacts_valid "$FM_HOME/state" probe bin/fm-pr-poll.sh && printf "PR poll remains authenticated after exit: %s\\n" "$FM_PR_META_URL"'])
    assert registration == (home/'state/probe.pr-poll-registration').read_bytes()
    run(['bash','bin/fm-control.sh','probe','exit'])
    for target, payload in [('probe','/help'), ('primary:fm-probe','printf unsafe > injected.txt')]:
        p = run(['bash','bin/fm-send.sh',target,payload],ok=None)
        assert p.returncode != 0 and 'nothing was typed' in p.stdout
    p = run(['bash','bin/fm-send.sh','probe','--key','Enter'],ok=None)
    assert p.returncode != 0 and 'nothing was typed' in p.stdout
    run(['bash','bin/fm-send.sh','probe','preserved inbox message after exit'])
    assert not (work/'injected.txt').exists()
    assert (work/'uncommitted.txt').read_text() == 'preserve this work\n'
    # Even loss of the stop receipt cannot authorize injection into a bare shell.
    saved = meta.read_text()
    meta.write_text(saved.replace('worker_stopped=s123.456.789\n',''))
    p = run(['bash','bin/fm-send.sh','primary:fm-probe','printf unsafe > injected.txt'],ok=None)
    assert p.returncode != 0 and 'no confirmed live worker' in p.stdout
    meta.write_text(saved)
    for bad in ['worker_stopped=legacy\n','worker_stopped=bad/value\n','unexpected_field=1\n']:
        meta.write_text(saved+bad)
        p = run(['bash','-c',lib+'fm_pr_poll_artifacts_valid "$FM_HOME/state" probe bin/fm-pr-poll.sh'],ok=None)
        assert p.returncode != 0
    meta.write_text(saved)
    screen('primary:fm-probe')
    log.write('OBSERVED: real Codex exited; endpoint and uncommitted work preserved; text and raw-key delivery refused; inbox enqueue preserved; authenticated PR poll unchanged; invalid metadata refused; no shell command executed.\n')
finally:
    tm('kill-server',ok=None)
    log.close()

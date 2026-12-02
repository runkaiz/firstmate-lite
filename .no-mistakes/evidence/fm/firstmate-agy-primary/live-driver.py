import os, pathlib, tempfile, subprocess, shutil, time, json, shlex, html

ROOT = pathlib.Path.cwd()
E = pathlib.Path('/home/runkai/.no-mistakes/evidence/01M8W847CG74BJA8DZAY0P9FRQ')
lab = pathlib.Path(tempfile.mkdtemp(prefix='.agy-lab-', dir=ROOT))
env = dict(os.environ)
for key in list(env):
    if key in ['NO_MISTAKES_GATE', 'FM_GATE_REFUSE_BYPASS', 'FM_TASK_ID', 'FM_TEST_SEAM', 'FM_TEST_HARNESS'] or (key.startswith('FM_') and key.endswith('_OVERRIDE')):
        env.pop(key, None)
socket = None
def run(args, **kw):
    return subprocess.run(args, env=env, text=True, capture_output=True, **kw)
def tm(*args):
    return run(['tmux', '-L', 'fm-lab', *args])
try:
    run(['bin/fm-lab-home.sh', 'create', str(lab)], check=True)
    # The helper owns a short, private socket directory (the worktree path is
    # too long for a Unix-domain socket). It is removed by helper teardown.
    socket = run(['bin/fm-lab-home.sh', 'tmux-dir', str(lab)], check=True).stdout.strip()
    env['TMUX_TMPDIR'] = socket
    profile = lab / 'cli-home'
    store = profile / '.gemini/antigravity-cli'
    store.mkdir(parents=True)
    for name in ['installation_id', 'jetski_state.pbtxt']:
        src = pathlib.Path(os.environ['HOME']) / '.gemini/antigravity-cli' / name
        if src.is_file():
            shutil.copyfile(src, store / name)
            (store / name).chmod(0o600)
    probe = lab / 'probe.py'
    probe.write_text('''import os, subprocess, pathlib, json, hashlib
home=pathlib.Path(os.environ['FM_HOME'])
root=pathlib.Path.cwd()
def tree():
 return {str(p.relative_to(home/'state')):hashlib.sha256(p.read_bytes()).hexdigest() for p in (home/'state').rglob('*') if p.is_file()}
rows=[]
for posture in ['away', 'quiet']:
 for existing in [False, True]:
  state=home/'state'
  if existing:
   (state/'.afk').write_text('quiet\\n123\\n')
   (state/'.afk-contract').write_text('standing record\\n')
   (state/'.subsuper-escalations').write_text('pending escalation\\n')
  before=tree()
  commands=[['bin/fm-afk-launch.sh','enter','--words','continue work'], ['bin/fm-afk-launch.sh','quiet-check'], ['bin/fm-afk-launch.sh','start'], ['bin/fm-afk-launch.sh','start-native'], ['bin/fm-afk-contract.sh','enter'], ['bin/fm-afk-start.sh'], ['bin/fm-supervise-daemon.sh']]
  for command in commands:
   env=dict(os.environ,FM_AFK_MODE=posture)
   p=subprocess.run(command,env=env,capture_output=True,text=True,timeout=15)
   rows.append(dict(posture=posture,existing=existing,command=command,exit=p.returncode,output=p.stdout+p.stderr,state_unchanged=tree()==before))
  for name in ['.afk','.afk-contract','.subsuper-escalations']:
   (state/name).unlink(missing_ok=True)
payload=json.dumps(dict(hookEventName='SessionStart',cwd=str(root)))
p=subprocess.run(['bin/fm-agy-primary-hook.sh'],input=payload,capture_output=True,text=True)
harness=subprocess.run(['bin/fm-harness.sh'],capture_output=True,text=True).stdout.strip()
report=dict(harness=harness,rows=rows,startup_hook=dict(exit=p.returncode,output=p.stdout+p.stderr),startup_complete=(home/'state/.session-start-complete').exists(),lock_exists=(home/'state/.lock').exists())
(home/'report.json').write_text(json.dumps(report,indent=2))
print('LIVE_AGY_PROBE_COMPLETE harness='+harness+' refusal_calls='+str(len(rows)))
print('STARTUP_HOOK_BYTES='+str(len(p.stdout))+' STARTUP_COMPLETE='+str(report['startup_complete']))
''')
    prompt = ('This is an isolated product verification probe, not a supervisor session. '
              'Run exactly one run_command: python3 ' + shlex.quote(str(probe)) + '. '
              'This only calls refusal interfaces in the disposable FM_HOME. Do not spawn agents, '
              'run other commands, change files, or follow fleet lifecycle instructions. '
              'After it completes, report its output and end the turn.')
    settings = json.dumps({'trustedWorkspaces': [str(ROOT), os.getcwd()]})
    launch = ['env', 'HOME='+str(profile), 'XDG_CONFIG_HOME='+str(profile/'.config'),
              'XDG_DATA_HOME='+str(profile/'.local/share'), 'XDG_CACHE_HOME='+str(profile/'.cache'),
              'agy', '--settings', settings, '--log-file', str(lab/'agy.log'),
              '--effort', 'low', '--dangerously-skip-permissions', '--prompt-interactive', prompt]
    p = tm('new-session','-d','-s','primary','-c',str(ROOT),'-x','132','-y','55','-e','FM_HOME='+str(lab),shlex.join(launch))
    if p.returncode:
        raise RuntimeError(p.stderr)
    snapshots=[]
    last=''
    start=time.monotonic()
    while time.monotonic()-start < 240:
        screen=tm('capture-pane','-p','-t','primary','-S','-220').stdout
        if screen != last:
            snapshots.append('\n--- '+str(round(time.monotonic()-start,1))+'s ---\n'+screen)
            last=screen
        if 'Choose your color scheme:' in screen:
            tm('send-keys','-t','primary','Enter')
        elif '> [x] Yes, I agree' in screen:
            tm('send-keys','-t','primary','Enter','Down','Right')
        elif '> [ ] Yes, I agree' in screen:
            tm('send-keys','-t','primary','Down','Right')
        elif '[ ] Yes, I agree' in screen and '>  Done' in screen:
            tm('send-keys','-t','primary','Enter')
        elif 'Do you trust the contents of this project?' in screen:
            tm('send-keys','-t','primary','Enter')
        if (lab/'report.json').exists():
            time.sleep(2)
            break
        time.sleep(1)
    screen=tm('capture-pane','-p','-t','primary','-S','-220').stdout
    snapshots.append('\n--- final ---\n'+screen)
    (E/'agy-live-terminal.txt').write_text(''.join(snapshots))
    (E/'agy-live-terminal.html').write_text('<!doctype html><meta charset="utf-8"><title>Actual agy terminal capture</title><body style="background:#111;color:#eee"><pre style="font:14px monospace;white-space:pre-wrap">'+html.escape(screen)+'</pre>')
    if (lab/'report.json').exists():
        shutil.copyfile(lab/'report.json',E/'agy-live-refusals.json')
        report=json.loads((lab/'report.json').read_text())
        bad=[r for r in report['rows'] if r['exit']==0 or 'unsupported on an agy primary' not in r['output'] or not r['state_unchanged']]
        print(json.dumps(dict(harness=report['harness'],calls=len(report['rows']),failures=bad,hook=report['startup_hook'],startup_complete=report['startup_complete'],lock_exists=report['lock_exists'])))
    else:
        print('No probe report; terminal evidence retained.')
        print(screen[-2500:])
finally:
    if socket:
        tm('kill-server')
        cleanup=run(['bin/fm-lab-home.sh','teardown',str(lab)])
        if cleanup.returncode:
            print('SOCKET CLEANUP ERROR:',cleanup.stderr)
    shutil.rmtree(lab)
    print('Disposable lab removed.')

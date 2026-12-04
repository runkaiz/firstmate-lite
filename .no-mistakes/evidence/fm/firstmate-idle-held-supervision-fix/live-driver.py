import json, os, pathlib, shutil, subprocess, time

ROOT = pathlib.Path.cwd()
SCRATCH = ROOT / '.test-idle'
EVIDENCE = pathlib.Path('/home/runkai/.no-mistakes/evidence/01M918HX79ZN2EGV4Z2FB48M6E')
LAB = SCRATCH / 'home'
PROFILE = SCRATCH / 'profile'
base = os.environ.copy()
for key in list(base):
    if key.startswith('FM_') or key in ('NO_MISTAKES_GATE', 'TMUX', 'TMUX_PANE', 'CLAUDECODE', 'PI_CODING_AGENT', 'CURSOR_AGENT'):
        base.pop(key, None)
base['FM_HOME'] = str(LAB)
base['NM_HOME'] = str(SCRATCH / 'nm')
base['FM_POLL'] = '1'
base['FM_SIGNAL_GRACE'] = '1'
base['FM_HEARTBEAT'] = '999999'
base['FM_CHECK_INTERVAL'] = '999999'
base['FM_GUARD_GRACE'] = '999999'

def run(args, env=None, check=True):
    p = subprocess.run(args, cwd=ROOT, env=env or base, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if check and p.returncode:
        raise RuntimeError(f'{args}: exit={p.returncode}\n{p.stdout}')
    return p

def log(text):
    print(text, flush=True)
    with (EVIDENCE / 'live-idle.log').open('a') as f:
        f.write(text + '\n')

def status(label, expected):
    p = run(['bash', '-c', '. bin/fm-supervision-lib.sh; fm_supervision_status "$FM_HOME/state"; printf "needed=%s in_flight=%s sources=%s checks=%s queue=%s\\n" "$FM_SUP_NEEDED" "$FM_SUP_IN_FLIGHT" "$FM_SUP_SOURCES" "$FM_SUP_CHECKS" "$FM_SUP_QUEUE_PENDING"'])
    log(label + ': ' + p.stdout.strip())
    assert ('needed=' + expected) in p.stdout, p.stdout

socketdir = None
try:
    (EVIDENCE / 'live-idle.log').write_text('Real product lab: isolated home, real tmux and Antigravity CLI; no fake harness or inventory.\n')
    run(['bin/fm-lab-home.sh', 'create', str(LAB)])
    socketdir = run(['bin/fm-lab-home.sh', 'tmux-dir', str(LAB)]).stdout.strip()
    base['TMUX_TMPDIR'] = socketdir
    def tmux(*args, check=True):
        return run(['tmux', '-L', 'fm-lab', *args], check=check)
    (LAB / 'config/backend').write_text('tmux\n')
    (LAB / 'config/backlog-backend').write_text('markdown\n')
    project = SCRATCH / 'project'
    project.mkdir()
    run(['git', '-C', str(project), 'init', '-q', '-b', 'main'])
    # Only the two login identity files used by the repository's live agy test
    # are copied. No history, settings, hooks, or operator workspace data.
    profile = PROFILE / '.gemini/antigravity-cli'
    profile.mkdir(parents=True)
    original_profile = pathlib.Path(os.environ['HOME']) / '.gemini/antigravity-cli'
    for name in ('installation_id', 'jetski_state.pbtxt'):
        source = original_profile / name
        if source.is_file():
            shutil.copyfile(source, profile / name)
    (profile / 'settings.json').write_text(json.dumps({'trustedWorkspaces': [str(ROOT)], 'theme': 'dark'}))
    # Three deliberately retained, stopped records plus one unresolved recovery
    # record. All endpoints refer only to the private lab server.
    for task, kind, mode in [('parked-scout', 'scout', ''), ('parked-local', 'ship', 'local-only'), ('parked-pr', 'ship', 'direct-PR')]:
        run(['bin/fm-captain-hold.sh', 'hold', task, '--title', task, '--reason', 'Preserve stopped local copy pending a decision'])
        (LAB / 'state' / (task + '.meta')).write_text(f'window=primary:fm-{task}\nproject={project}\nworktree={project}\nbranch=main\nkind={kind}\nmode={mode}\n')
        (project / (task + '.txt')).write_text('preserved unlanded local work\n')
    recovery = LAB / 'state/recovery.meta'
    recovery.write_text(f'window=primary:fm-recovery\nproject={project}\nworktree={project}\nkind=scout\n')
    prompt = '''This is a bounded live integration test of the actual Antigravity primary and Firstmate watcher in a disposable FM_HOME. You are the product under test, not a developer. Do not delegate, inspect the fleet, run session startup, or edit any files. Run exactly these steps with run_command:
1. Run `FM_AGY_SESSION_START_HOOK=1 bin/fm-lock.sh` to acquire the disposable home's session lock. This explicit marker is needed because native startup stands down in this gate worktree.
2. Run `bin/fm-watch-arm.sh` as its own run_command, with WaitMsBeforeAsync:1000 and IsDaemon:false. Omit NotificationTimeoutSeconds. This is expected to stay running initially. Reply briefly that it is armed, and let the composer become idle.
3. When that background command completes, report its exact output. The external test driver retires the final unresolved record. If it says `watcher: idle - no work needs supervision`, run `bin/fm-watch-arm.sh` once more as its own run_command with the same parameters. It should immediately return the same idle line. Then reply TEST_COMPLETE and stop. Never rearm again. Do not run any other commands.'''
    launch_env = base.copy()
    launch_env['HOME'] = str(PROFILE)
    launch_env['XDG_CONFIG_HOME'] = str(PROFILE / '.config')
    launch_env['XDG_DATA_HOME'] = str(PROFILE / '.local/share')
    launch_env['XDG_CACHE_HOME'] = str(PROFILE / '.cache')
    # tmux new-session creates a 132x55 pty before the real TUI starts; tmux
    # continuously drains and records its terminal output.
    command = [shutil.which('agy'), '--log-file', str(SCRATCH / 'agy-live.log'), '--model', 'gemini-4-carbon-low', '--effort', 'low', '--dangerously-skip-permissions', '--prompt-interactive', prompt]
    import shlex
    launch = shlex.join(['env', '-i', *[f'{k}={v}' for k,v in launch_env.items()], *command])
    tmux('-f', '/dev/null', 'new-session', '-d', '-s', 'primary', '-x', '132', '-y', '55', '-c', str(ROOT), launch)
    started = False
    last_screen = ''
    for n in range(360):
        screen = tmux('capture-pane', '-p', '-t', 'primary', '-S', '-160', check=False).stdout
        last_screen = screen
        (EVIDENCE / 'agy-primary-latest.txt').write_text(screen)
        if 'Choose your color scheme:' in screen:
            tmux('send-keys', '-t', 'primary', 'Enter')
        elif '> [x] Yes, I agree' in screen:
            tmux('send-keys', '-t', 'primary', 'Enter', 'Down', 'Right')
        elif '> [ ] Yes, I agree' in screen:
            tmux('send-keys', '-t', 'primary', 'Down', 'Right')
        elif '[ ] Yes, I agree' in screen and '>  Done' in screen:
            tmux('send-keys', '-t', 'primary', 'Enter')
        if (LAB / 'state/.watch.lock/pid').is_file():
            started = True
            break
        if n % 30 == 0:
            log(f'Waiting for actual agy watcher: {n / 2:.0f}s; screen tail: {screen[-450:]}')
        time.sleep(.5)
    if not started:
        raise RuntimeError('The real agy primary did not arm the watcher within 180 seconds. See agy-primary-latest.txt.')
    (EVIDENCE / 'agy-primary-armed.txt').write_text(last_screen)
    socket = str(pathlib.Path(socketdir) / f'tmux-{os.getuid()}/fm-lab')
    base['TMUX'] = socket
    watcher = (LAB / 'state/.watch.lock/pid').read_text().strip()
    primary_pid = tmux('display-message', '-p', '-t', 'primary', '#{pane_pid}').stdout.strip()
    log('Actual primary ancestry: ' + run(['bin/fm-harness.sh', 'ancestry', primary_pid]).stdout.strip())
    log('Session lock: ' + (LAB / 'state/.lock').read_text().strip())
    log(f'Armed watcher pid={watcher}; actual primary pid={primary_pid}')
    status('Unheld stopped record must keep recovery supervision', 'true')
    # A held task with a real live agy endpoint must remain in flight.
    live = LAB / 'state/live-held.meta'
    run(['bin/fm-captain-hold.sh', 'hold', 'live-held', '--title', 'Live held task', '--reason', 'Test live endpoint guard'])
    live.write_text(f'window=primary:0\nproject={project}\nworktree={project}\nkind=scout\n')
    recovery.unlink()
    status('A hold cannot hide a real live Antigravity process', 'true')
    time.sleep(3)
    assert (LAB / 'state/.watch.lock/pid').read_text().strip() == watcher
    log('Same watcher remained armed while the held endpoint was alive.')
    live.unlink()
    status('Only stopped held scout/local-only/direct-PR records remain', 'false')
    for n in range(240):
        screen = tmux('capture-pane', '-p', '-t', 'primary', '-S', '-200', check=False).stdout
        (EVIDENCE / 'agy-primary-latest.txt').write_text(screen)
        delivery = LAB / 'state/.watch-deliveries.log'
        if not (LAB / 'state/.watch.lock').exists() and delivery.is_file() and 'watcher: idle - no work needs supervision' in delivery.read_text():
            log('Running watcher delivered idle and removed its lock.')
            break
        time.sleep(.5)
    else:
        raise RuntimeError('Running watcher failed to exit idle after the last active need retired.')
    (EVIDENCE / 'watch-deliveries.log').write_text(delivery.read_text())
    ledger = LAB / 'state/.watch-cycle-exits.log'
    if ledger.exists():
        (EVIDENCE / 'watch-cycle-exits.log').write_text(ledger.read_text())
    for n in range(240):
        screen = tmux('capture-pane', '-p', '-t', 'primary', '-S', '-240', check=False).stdout
        (EVIDENCE / 'agy-primary-latest.txt').write_text(screen)
        if 'TEST_COMPLETE' in screen and 'watcher: idle - no work needs supervision' in screen and '? for shortcuts' in screen:
            log('Real Antigravity received background completion and re-arm returned idle.')
            (EVIDENCE / 'agy-primary-completed.txt').write_text(screen)
            break
        time.sleep(.5)
    else:
        raise RuntimeError('Antigravity did not acknowledge idle completion and finish the no-arm probe.')
    assert not (LAB / 'state/.watch.lock').exists()
    for task in ('parked-scout', 'parked-local', 'parked-pr'):
        assert (LAB / 'state' / (task + '.meta')).is_file()
        assert (project / (task + '.txt')).read_text() == 'preserved unlanded local work\n'
    log('All three held metadata records and their unlanded local files remain intact.')
    # Real no-mistakes CLI, isolated empty inventory; no run is initialized or controlled.
    log('Required-pipeline inventory query:\n' + run(['no-mistakes', 'axi'], check=False).stdout)
    log('LIVE_PRIMARY_PASS')
finally:
    if socketdir:
        run(['tmux', '-L', 'fm-lab', 'kill-server'], check=False)
        run(['bin/fm-lab-home.sh', 'teardown', str(LAB)], check=False)
    for path in (LAB, PROFILE, SCRATCH / 'project', SCRATCH / 'nm'):
        shutil.rmtree(path, ignore_errors=True)
    log('Disposed lab primary, private tmux server, profile, task copies, and home.')

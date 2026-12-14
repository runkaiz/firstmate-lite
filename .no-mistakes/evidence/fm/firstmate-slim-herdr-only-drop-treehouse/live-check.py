import os, pathlib, subprocess, json, shutil, hashlib, time, html

root = pathlib.Path('/home/runkai/.no-mistakes/worktrees/6b05071b95c8/01M9T7GBEKYR4YV016KA6MBH2D')
evidence = pathlib.Path('/home/runkai/.no-mistakes/evidence/01M9T7GBEKYR4YV016KA6MBH2D')
world = root / '.test-phase/manual'
world.mkdir()
env = dict(os.environ)
for key in list(env):
    if key.startswith('HERDR_') or key.startswith('FM_') or key in ('GIT_DIR', 'GIT_COMMON_DIR', 'GIT_WORK_TREE', 'TASKS_AXI_FILE', 'TASKS_AXI_BACKEND'):
        env.pop(key)
env.update(TMPDIR=str(root / '.test-phase/tmp'), FM_HERDR_LAB_STATE_DIR=str(root / '.test-phase/lab-state'), GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1')
lab = world / 'home'
log = (evidence / 'native-live-transcript.log').open('w')
def run(args, expected=0, extra=None):
    log.write('\n$ ' + ' '.join(map(str,args)) + '\n'); log.flush()
    p = subprocess.run(list(map(str,args)), env={**env, **(extra or {})}, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    log.write(p.stdout + f'[exit={p.returncode}]\n'); log.flush()
    assert p.returncode == expected, p.stdout
    return p.stdout
helper = root / 'bin/fm-herdr-lab.sh'
session = run([helper, 'name', 'native-proof']).strip()
env['HERDR_SESSION'] = session
try:
    run([root / 'bin/fm-lab-home.sh', 'create', lab])
    run([helper, 'provision', session])
    env.update(FM_HOME=str(lab), FM_SPAWN_NO_GUARD='1', VALIDATION_ROOT=str(root), VALIDATION_REAL_HERDR=shutil.which('herdr'), VALIDATION_REAL_PATH=env['PATH'], BASH_ENV=str(root / '.test-phase/helper-env'))
    transport = world / 'transport'
    transport.mkdir()
    shutil.copy(root / '.test-phase/herdr-transport', transport / 'herdr')
    (transport / 'herdr').chmod(0o755)
    env['PATH'] = str(transport) + ':' + env['PATH']
    project = world / 'project'
    run(['git', 'init', '-q', '-b', 'main', project])
    (project / 'README.md').write_text('native live proof\n')
    run(['git', '-C', project, 'add', '.'])
    run(['git', '-C', project, '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', 'commit', '-qm', 'initial'])
    (lab / 'config/git-worktree-root').write_text(str(world / 'copies') + '\n')
    (lab / 'config/backlog-backend').write_text('manual\n')
    (lab / 'data/projects.md').write_text('- project [local-only]\n')
    intent = world / 'intent.txt'; intent.write_text('Exercise one isolated native task and safely preserve its artifacts.\n')
    spec = world / 'spec.txt'; spec.write_text('Use the isolated lab and leave the source project unchanged.\n')
    run([root / 'bin/fm-brief.sh', 'proof', 'project', '--mode', 'local-only', '--herdr-lab', '--project', project, '--intent-file', intent, '--spec-file', spec])
    run([helper, 'run', session, 'workspace', 'create', '--cwd', project, '--label', 'firstmate', '--no-focus'])
    spawn = [root / 'bin/fm-spawn.sh', 'proof', project, "sh -c 'echo native-lab-ready'", '--mode', 'local-only', '--yolo', 'off']
    run(spawn)
    meta = lab / 'state/proof.meta'
    fields = dict(line.split('=',1) for line in meta.read_text().splitlines() if '=' in line)
    assert fields['allocator'] == 'git' and fields['backend'] == 'herdr'
    wt = pathlib.Path(fields['worktree'])
    assert wt != project and wt.is_dir()
    run(['git', '-C', project, 'worktree', 'list', '--porcelain'])
    run([helper, 'run', session, 'workspace', 'list'])
    screen = run([helper, 'run', session, 'pane', 'read', fields['herdr_pane_id'], '--format', 'text'])
    (evidence / 'native-pane.txt').write_text(screen)
    (evidence / 'native-pane.html').write_text('<!doctype html><meta charset="utf-8"><title>Live Herdr task pane</title><body style="background:#111;color:#ddd"><pre style="white-space:pre-wrap">' + html.escape(screen) + '</pre>')
    shutil.copy(meta, evidence / 'native-task.meta')
    shutil.copy(lab / 'state/proof.git-worktree', evidence / 'native-reservation.txt')
    pane = fields['herdr_pane_id']
    report = [helper, 'run', session, 'pane', 'report-agent', pane, '--source', 'live-test', '--agent', 'codex']
    run(report + ['--state', 'working', '--seq', '1'])
    wait_args = ['bash', '-c', '. "$1/bin/fm-backend.sh"; fm_backend_source herdr; fm_backend_wait_transition herdr "$2" 8 "$3" "$2:$4"', '_', str(root), session, str(lab / 'state'), pane]
    log.write('\n$ fm_backend_wait_transition herdr [owned lab session] 8 [lab state] [task pane]\n'); log.flush()
    waiter = subprocess.Popen(wait_args, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    time.sleep(1)
    run(report + ['--state', 'blocked', '--message', 'live event proof', '--seq', '2'])
    transition, _ = waiter.communicate(timeout=12)
    log.write(transition + f'\n[wait transition exit={waiter.returncode}]\n'); log.flush()
    assert waiter.returncode == 0 and 'blocked' in transition
    run([helper, 'run', session, 'pane', 'release-agent', pane, '--source', 'live-test', '--agent', 'codex', '--seq', '3'])
    (wt / 'README.md').write_text('unique tracked work\n')
    with meta.open('a') as f:
        f.write('durable_note=retain-on-reclaim-failure\n')
    reservation = (lab / 'state/proof.git-worktree').read_bytes()
    run([helper, 'stop', session])
    run([helper, 'provision', session])
    fault = world / 'delivery-rejected'
    run(spawn, expected=1, extra={'VALIDATION_FAIL_LAUNCH':str(fault)})
    assert fault.exists(), 'failure did not reach injected launch transport'
    assert 'durable_note=retain-on-reclaim-failure' in meta.read_text()
    assert (lab / 'state/proof.git-worktree').read_bytes() == reservation
    assert (wt / 'README.md').read_text() == 'unique tracked work\n'
    log.write('\nConfirmed failed live restart reclaim retained metadata, ownership reservation, and unique tracked work.\n')
    run([helper, 'stop', session])
    run([helper, 'provision', session])
    run(spawn)
    assert (wt / 'README.md').read_text() == 'unique tracked work\n'
    teardown = [root / 'bin/fm-teardown.sh', 'proof']
    run(teardown, expected=1)
    assert meta.is_file() and (wt / 'README.md').read_text() == 'unique tracked work\n'
    (wt / 'README.md').write_text('native live proof\n')
    (wt / 'report.txt').write_text('irreplaceable task artifact\n')
    digest = hashlib.sha256((wt / 'report.txt').read_bytes()).hexdigest()
    run(teardown, expected=1)
    assert meta.is_file() and (wt / 'report.txt').is_file()
    run(teardown + ['--force'], expected=1)
    assert meta.is_file() and (wt / 'report.txt').is_file()
    run(teardown + ['--preserve-untracked', 'report.txt'])
    assert not meta.exists() and not wt.exists()
    preserved = lab / 'data/proof/preserved-artifacts'
    copies = list(preserved.rglob('report.txt'))
    assert len(copies) == 1 and hashlib.sha256(copies[0].read_bytes()).hexdigest() == digest
    for f in preserved.rglob('*'):
        if f.is_file():
            run(['cat', f])
            shutil.copy(f, evidence / ('preserved-' + f.name))
    run([helper, 'run', session, 'workspace', 'list'])
    # Removed settings must refuse before allocating anything.
    (lab / 'config/backend').write_text('tmux\n')
    run(spawn, expected=1)
    (lab / 'config/backend').unlink()
    (lab / 'config/worktree-allocator').write_text('treehouse\n')
    run(spawn, expected=1)
    (lab / 'config/worktree-allocator').unlink()
    # A persisted legacy record is a public migration boundary, never disposable.
    legacy = lab / 'state/legacy.meta'
    legacy_fields = dict(fields, allocator='treehouse', worktree=str(project), endpoint_task_id='legacy', harness='codex', branch='fm/legacy')
    legacy.write_text(''.join(k + '=' + v + '\n' for k,v in legacy_fields.items()))
    run([root / 'bin/fm-brief.sh', 'legacy', 'project', '--mode', 'local-only', '--herdr-lab', '--project', project, '--intent-file', intent, '--spec-file', spec])
    original = legacy.read_bytes()
    refusal = run([root / 'bin/fm-spawn.sh', 'legacy', '--relaunch'], expected=1)
    assert 'Treehouse' in refusal
    run([root / 'bin/fm-teardown.sh', 'legacy'], expected=1)
    assert legacy.read_bytes() == original
    # Exercise the unconfigured copy root while dispatching against the shared
    # installation prefix that formerly collided with that root.
    xdg = world / 'xdg'
    xdg.mkdir()
    install = xdg / 'firstmate'
    run(['git', 'clone', '--quiet', '--no-hardlinks', project, install])
    (lab / 'config/git-worktree-root').unlink()
    env['XDG_DATA_HOME'] = str(xdg)
    (lab / 'data/projects.md').write_text('- firstmate [local-only]\n')
    run([root / 'bin/fm-brief.sh', 'defaultcopy', 'firstmate', '--mode', 'local-only', '--herdr-lab', '--project', install, '--intent-file', intent, '--spec-file', spec])
    run([root / 'bin/fm-spawn.sh', 'defaultcopy', install, "sh -c 'echo default-root-ready'", '--mode', 'local-only', '--yolo', 'off'])
    default_fields = dict(line.split('=',1) for line in (lab / 'state/defaultcopy.meta').read_text().splitlines() if '=' in line)
    default_wt = pathlib.Path(default_fields['worktree'])
    assert default_wt.samefile(xdg / 'firstmate-task-copies/defaultcopy/worktree')
    assert not run(['git', '-C', install, 'status', '--porcelain']).strip()
    run([root / 'bin/fm-teardown.sh', 'defaultcopy'])
    assert not default_wt.exists()
    log.write('\nVerified: dirty and force refusals retain work; explicit preservation retains exact artifact bytes; removed selections and legacy retirement refuse without data loss.\n')
finally:
    # Invoke the helper with the original PATH; it owns all session lifecycle.
    env['PATH'] = os.environ['PATH']
    run([helper, 'teardown', session])
    for d, dirs, files in os.walk(world):
        os.chmod(d, 0o700)
    shutil.rmtree(world)
    log.close()

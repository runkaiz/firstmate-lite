import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess

ROOT = Path('/home/runkai/.no-mistakes/worktrees/6b05071b95c8/01M8T07VPWA2YSCYF3RR0SER00')
EVIDENCE = Path('/home/runkai/.no-mistakes/evidence/01M8T07VPWA2YSCYF3RR0SER00')
WORLD = ROOT / '.validation-data-bloat/live'
ENV = {k: v for k, v in os.environ.items() if not k.startswith('FM_') and not k.startswith('TASKS_AXI')}
ENV.update(GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1', GIT_AUTHOR_NAME='Validation', GIT_AUTHOR_EMAIL='validation@example.invalid', GIT_COMMITTER_NAME='Validation', GIT_COMMITTER_EMAIL='validation@example.invalid', TMUX='/proc/self/cwd/.validation-data-bloat/socket,0,0', TMPDIR=str(ROOT / '.validation-data-bloat'))
log = (EVIDENCE / 'live-cleanup-transcript.log').open('w')
results = []

def run(args, env=None, check=True, record=False):
    p = subprocess.run([str(x) for x in args], cwd=ROOT, env=env or ENV, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if record:
        log.write('$ ' + ' '.join(str(x) for x in args) + '\n' + p.stdout + f'\nexit={p.returncode}\n')
        log.flush()
    if check and p.returncode:
        raise AssertionError(p.stdout)
    return p

def write(path, content='generated\n'):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content)

def case(name, ignores=''):
    base = WORLD / name
    home, proj, copies = base / 'home', base / 'project', base / 'copies'
    run(['bash', ROOT / 'bin/fm-lab-home.sh', 'create', home])
    proj.mkdir(parents=True)
    run(['git', '-C', proj, 'init', '-q', '-b', 'main'])
    write(proj / 'README.md', 'tracked\n')
    write(proj / '.gitignore', ignores)
    run(['git', '-C', proj, 'add', '.'])
    run(['git', '-C', proj, 'commit', '-qm', 'base'])
    head = run(['git', '-C', proj, 'rev-parse', 'HEAD']).stdout.strip()
    env = ENV | {'FM_HOME': str(home)}
    write(home / 'config/backlog-backend', 'manual\n')
    write(home / 'config/worktree-allocator', 'git\n')
    write(home / 'config/git-worktree-root', str(copies) + '\n')
    allocated = run(['bash', '-c', '. "$1/bin/fm-git-worktree-lib.sh"; fm_git_worktree_allocate "$2/state" "$3" "$2" "$4" "$5" "$6" refs/heads/main || exit; printf "ALLOCATED=%s\\n" "$FM_GIT_WORKTREE_PATH"', 'bash', ROOT, home, name, proj, copies, head], env)
    allocated_path = next(line.removeprefix('ALLOCATED=') for line in allocated.stdout.splitlines() if line.startswith('ALLOCATED='))
    wt = copies / name / 'worktree'
    write(home / f'state/{name}.meta', f'window=fm-lab-data-bloat:fm-{name}\nendpoint_task_id={name}\nbackend=tmux\nworktree={allocated_path}\nproject={proj}\nkind=ship\nspawn_gen=s1792922400.123.456\nallocator=git\nmode=local-only\nbranch=fm/{name}\n')
    return home, proj, wt, env

def teardown(c, name, *paths, okay=True):
    args = ['bash', ROOT / 'bin/fm-teardown.sh', name]
    for path in paths:
        args.extend(['--preserve-untracked', path])
    p = run(args, c[3], check=False, record=True)
    if okay and p.returncode:
        trace = run(['bash', '-x', *args[1:]], c[3], check=False)
        (EVIDENCE / f'setup-trace-{name}.log').write_text(trace.stdout)
    assert (p.returncode == 0) == okay, p.stdout
    if okay:
        assert not c[2].exists()
        assert not (c[0] / f'state/{name}.meta').exists()
    else:
        assert c[2].is_dir()
        assert (c[0] / f'state/{name}.meta').is_file()
    return p.stdout

def scenario(name, f):
    log.write('\nSCENARIO: ' + name + '\n')
    try:
        f()
        results.append({'name': name, 'result': 'pass'})
        log.write('OBSERVED: all filesystem, content and command-result assertions passed.\n')
    except Exception as e:
        results.append({'name': name, 'result': 'fail', 'error': str(e)})
        log.write('FAIL: ' + str(e) + '\n')
    log.flush()

def generated():
    n = 'generated'
    c = case(n, 'weights/\n.cache/\nruntime-copies/\nbuild/\n')
    for d in ['weights', '.cache', 'runtime-copies', 'build', 'node_modules', '__pycache__']:
        write(c[2] / d / 'payload')
    with (c[2] / 'weights/model.bin').open('wb') as f:
        f.truncate(128 * 1024 * 1024)
    teardown(c, n)
    assert not (c[0] / f'data/{n}/preserved-artifacts').exists()
    log.write('OBSERVED: 128 MiB model plus caches, runtime copies and build output removed; no preserved-artifacts directory.\n')

def mixed():
    n = 'mixed'
    c = case(n, '.cache/\n')
    write(c[2] / '.cache/payload')
    write(c[2] / 'proof/report.txt', 'unique evidence\n')
    teardown(c, n, okay=False)
    assert (c[2] / '.cache/payload').exists()
    teardown(c, n, 'proof')
    keep = c[0] / f'data/{n}/preserved-artifacts'
    assert (keep / 'files/proof/report.txt').read_text() == 'unique evidence\n'
    assert not (keep / 'files/.cache').exists()
    log.write('OBSERVED: unnamed evidence first refused; explicit evidence preserved byte-exactly with journal/receipt; generated cache discarded.\n')
    log.write((keep / 'receipt').read_text())

def budget():
    n = 'budget'
    c = case(n)
    write(c[2] / 'node_modules/payload')
    write(c[2] / 'proof/small.txt', 'must remain\n')
    with (c[2] / 'proof/large.bin').open('wb') as f:
        f.truncate(65 * 1024 * 1024)
    out = teardown(c, n, 'proof', okay=False)
    assert 'exceeds 64 MiB' in out and 'proof' in out
    assert (c[2] / 'proof/large.bin').stat().st_size == 65 * 1024 * 1024
    assert (c[2] / 'node_modules/payload').exists()
    assert not (c[0] / f'data/{n}/preserved-artifacts').exists()
    (c[2] / 'proof/large.bin').unlink()
    teardown(c, n, 'proof')
    log.write('OBSERVED: over-budget request left both evidence and generated output untouched; retry with small evidence succeeded.\n')

def unique_work():
    n = 'unique-work'
    c = case(n)
    write(c[2] / 'node_modules/payload')
    write(c[2] / 'README.md', 'uncommitted work\n')
    teardown(c, n, okay=False)
    assert (c[2] / 'node_modules/payload').exists()
    run(['git', '-C', c[2], 'add', 'README.md'])
    run(['git', '-C', c[2], 'commit', '-qm', 'unlanded'])
    teardown(c, n, okay=False)
    assert (c[2] / 'node_modules/payload').exists()
    log.write('OBSERVED: dirty tracked file and then unlanded commit each prevented generated-output removal.\n')

def ambiguous():
    n = 'ambiguous'
    c = case(n)
    write(c[2] / 'weights/unique.bin', 'unique weights\n')
    teardown(c, n, okay=False)
    teardown(c, n, 'weights')
    assert (c[0] / f'data/{n}/preserved-artifacts/files/weights/unique.bin').read_text() == 'unique weights\n'
    log.write('OBSERVED: unignored weights refused automatic deletion and were preserved on explicit request.\n')

def symlink():
    n = 'symlink'
    c = case(n)
    target = c[0] / 'data/external-proof'
    write(target / 'sentinel', 'outside target\n')
    (c[2] / 'node_modules').symlink_to(target, target_is_directory=True)
    teardown(c, n, okay=False)
    teardown(c, n, 'node_modules')
    assert (target / 'sentinel').read_text() == 'outside target\n'
    assert (c[0] / f'data/{n}/preserved-artifacts/files/node_modules').is_symlink()
    log.write('OBSERVED: symlink was preserved without following or deleting its target.\n')

def nested():
    n = 'nested'
    c = case(n, 'runtime/\n')
    remote = c[1].parent / 'origin'
    remote.mkdir()
    run(['git', '-C', remote, 'init', '-q', '-b', 'main'])
    write(remote / 'README.md', 'remote\n')
    run(['git', '-C', remote, 'add', '.'])
    run(['git', '-C', remote, 'commit', '-qm', 'remote base'])
    clone = c[2] / 'runtime'
    run(['git', 'clone', '-q', remote, clone])
    write(clone / 'untracked', 'unique clone evidence\n')
    teardown(c, n, okay=False)
    assert (clone / 'untracked').read_text() == 'unique clone evidence\n'
    (clone / 'untracked').unlink()
    write(clone / 'README.md', 'unique commit\n')
    run(['git', '-C', clone, 'add', '.'])
    run(['git', '-C', clone, 'commit', '-qm', 'unique local commit'])
    teardown(c, n, okay=False)
    assert run(['git', '-C', clone, 'log', '-1', '--format=%s']).stdout.strip() == 'unique local commit'
    run(['git', '-C', remote, 'fetch', '-q', clone, 'main:refs/heads/from-clone'])
    run(['git', '-C', clone, 'fetch', '-q', 'origin'])
    teardown(c, n)
    assert not (c[0] / f'data/{n}/preserved-artifacts').exists()
    log.write('OBSERVED: untracked clone evidence and unique commits each prevented discard; after remote custody was proven, clean clone discarded without preservation.\n')

try:
    WORLD.mkdir(parents=True)
    run(['tmux', '-f', '/dev/null', '-S', '/proc/self/cwd/.validation-data-bloat/socket', 'new-session', '-d', '-s', 'fm-lab-data-bloat', '-x', '120', '-y', '40', '-c', ROOT, 'sleep 600'], record=True)
    for title, test in [('Discard recognized generated output without copying it into task data', generated), ('Preserve explicitly named unique evidence while discarding caches', mixed), ('Refuse over-budget preservation before moving or deleting anything, then retry', budget), ('Refuse deletion with tracked edits or unlanded commits', unique_work), ('Preserve ambiguous unignored model weights', ambiguous), ('Preserve symlinks without touching their targets', symlink), ('Retain nested clones with unique work; discard only remotely retained clean clones', nested)]:
        scenario(title, test)
finally:
    run(['tmux', '-S', '/proc/self/cwd/.validation-data-bloat/socket', 'kill-server'], check=False, record=True)
    shutil.rmtree(WORLD)
    (EVIDENCE / 'live-cleanup-results.json').write_text(json.dumps(results, indent=2) + '\n')
    log.close()
print(json.dumps(results, indent=2))
raise SystemExit(any(x['result'] != 'pass' for x in results))

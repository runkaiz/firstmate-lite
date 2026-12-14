import os, sys, json, time, tempfile, subprocess, shutil
from pathlib import Path

root = Path('/home/runkai/.no-mistakes/worktrees/6b05071b95c8/01M9SA1XGZT05DNDVN80QREV85')
evidence = Path('/home/runkai/.no-mistakes/evidence/01M9SA1XGZT05DNDVN80QREV85')
lab = Path(tempfile.mkdtemp(prefix='fm-lab.', dir=root / '.test-phase'))
env = dict(os.environ)
for k in list(env):
    if k.startswith('FM_') or k.startswith('TASKS_AXI_') or k in ('TMUX', 'TMUX_PANE', 'HERDR_ENV', 'HERDR_SESSION', 'HERDR_SOCKET_PATH', 'HERDR_PANE_ID'):
        env.pop(k, None)
env.update(FM_HOME=str(lab), FM_PROCEVENT_CLAIM_ROOT=str(lab / 'claims'), TMPDIR=str(root / '.test-phase/tmp'))
log = open(evidence / 'live-cli-transcript.txt', 'w', buffering=1)

def note(s):
    print(s, flush=True)
    log.write(s + '\n')

def run(script, *args, expected=0, extra=None):
    cmd = [str(root / 'bin' / script), *map(str,args)]
    note('$ ' + ' '.join([script, *map(str,args)]))
    p = subprocess.run(cmd, env=env | (extra or {}), text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=40)
    note(p.stdout.rstrip() + '\n[exit=' + str(p.returncode) + ']')
    if expected is None:
        assert p.returncode != 0
    else:
        assert p.returncode == expected, (cmd, p.stdout)
    return p.stdout

def wait_result(id):
    for _ in range(250):
        files = list((lab / 'state/procevent-inbox').glob(id + '.*.result'))
        if files:
            p = files[0]
            # Capture precedes publication; wait for the durable notification too.
            q = lab / 'state/.wake-queue'
            if q.exists() and id in q.read_text():
                note('Captured outcome:\n' + p.read_text())
                note('Durable notifications:\n' + q.read_text())
                assert p.stat().st_mode & 0o777 == 0o600
                return p
        time.sleep(.1)
    raise AssertionError('No captured notification for ' + id)

try:
    run('fm-lab-home.sh', 'create', lab)
    (lab / '.tasks.toml').write_text('backend = "markdown"\n[markdown]\npath = "data/backlog.md"\narchive = "data/done-archive.md"\ndone_keep = 10\n')
    (lab / 'data/backlog.md').write_text('## In flight\n\n## Queued\n\n## Done\n')
    (lab / 'config/backend').write_text('tmux\n')
    note('SCENARIO: real when watcher fires exactly once and acknowledgement deduplicates')
    trigger = lab / 'ready'
    action = lab / 'action.sh'
    actionlog = lab / 'action.log'
    action.write_text('#!/bin/bash\nprintf "executed\\n" >> "$1"\nprintf "literal argument: %s\\n" "$2"\n')
    action.chmod(0o700)
    literal = 'spaces ; $(touch NEVER)'
    run('fm-procevent-when.sh', 'arm', 'acceptance', '--interval', '0.1', '--stable', '2', '--condition', '/usr/bin/test', '-e', trigger, '--action', action, actionlog, literal)
    run('fm-procevent.sh', 'reconcile')
    run('fm-procevent.sh', 'list')
    trigger.touch()
    result = wait_result('when-acceptance')
    assert run('fm-procevent.sh', 'classify', result).strip() == 'fired'
    assert literal in result.read_text()
    run('fm-procevent.sh', 'reconcile')
    run('fm-procevent.sh', 'handled', 'when-acceptance', '1')
    assert run('fm-procevent.sh', 'handled', 'when-acceptance', '1').startswith('already-handled:')
    assert actionlog.read_text() == 'executed\n'
    assert not (root / 'NEVER').exists()
    note('Observed action count: 1; result mode: 0600; literal argument preserved')
    run('fm-procevent-when.sh', 'retire', 'acceptance')

    note('SCENARIO: changed action is refused without running it')
    run('fm-procevent-when.sh', 'arm', 'tamper', '--interval', '0.1', '--stable', '1', '--condition', '/usr/bin/test', '-e', trigger, '--action', action, lab / 'tampered.log', 'tamper')
    action.write_text(action.read_text() + '# changed after registration\n')
    run('fm-procevent.sh', 'reconcile')
    result = wait_result('when-tamper')
    assert run('fm-procevent.sh', 'classify', result).strip() == 'rejected'
    assert not (lab / 'tampered.log').exists()
    run('fm-procevent.sh', 'handled', 'when-tamper', '1')
    run('fm-procevent-when.sh', 'retire', 'tamper')

    note('SCENARIO: missing quota tool produces a terminal captured error')
    # Real system utilities, with no quota-axi executable and no credential access.
    quota_env = {'PATH': '/usr/bin:/bin'}
    assert shutil.which('quota-axi', path=quota_env['PATH']) is None
    run('fm-procevent-quota.sh', 'arm', '--interval', '1', extra=quota_env, expected=None)
    run('fm-procevent.sh', 'register', 'quota', 'quota', '--', root / 'bin/fm-procevent-quota.sh', 'poll', '--interval', '1', extra=quota_env)
    run('fm-procevent.sh', 'reconcile', extra=quota_env)
    result = wait_result('quota')
    assert run('fm-procevent.sh', 'classify', result, extra=quota_env).strip() == 'error'
    run('fm-procevent.sh', 'handled', 'quota', '1')
    run('fm-procevent-quota.sh', 'retire', extra=quota_env)

    note('SCENARIO: unsupported extension and retired supervisor entrypoints refuse')
    run('fm-procevent.sh', 'register-extension', 'removed', 'source', '--config-ref', 'unused', expected=None)
    run('fm-procevent.sh', 'extension-bind', 'bind', expected=None)
    run('fm-procevent.sh', 'register', 'lavish', 'removed-board', '--', '/usr/bin/touch', lab / 'forbidden', expected=None)
    run('fm-harness.sh', 'secondmate', expected=None)
    run('fm-brief.sh', 'old', 'fixture', '--secondmate', expected=None)
    run('fm-brief.sh', 'old', 'fixture', '--no-projects', expected=None)
    assert not (lab / 'forbidden').exists()
    assert not (lab / 'state/procevent/removed-board.source').exists()
    run('fm-procevent-ci.sh', 'arm', 'nonexistent', expected=None)

    note('SCENARIO: native captain hold and exact answer remain usable; fleet summary is plain text')
    run('fm-captain-hold.sh', 'hold', 'review-choice', '--title', 'Choose review path', '--reason', 'Choose whether to proceed', '--repo', 'fixture')
    run('fm-captain-hold.sh', 'open', 'review-choice')
    snapshot = json.loads(run('fm-fleet-snapshot.sh', '--json'))
    assert snapshot['schema'] == 'fm-fleet-snapshot.v1'
    row = next(r for r in snapshot['backlog']['records'] if r.get('id') == 'review-choice')
    assert row['captain_actionable'] is True
    text = run('fm-fleet-view.sh')
    assert 'Choose review path' in text and '<html' not in text.lower()
    (evidence / 'fleet-view.txt').write_text(text)
    answer = lab / 'answer.txt'
    answer.write_text('Proceed with the plain-text review.\n')
    run('fm-captain-hold.sh', 'answer', 'review-choice', '--decision-file', answer)
    run('fm-captain-hold.sh', 'answer', 'review-choice', '--decision-file', answer)
    snapshot = json.loads(run('fm-fleet-snapshot.sh', '--json'))
    row = next(r for r in snapshot['backlog']['records'] if r.get('id') == 'review-choice')
    assert row['state'] == 'done' and row['captain_actionable'] is False, row
    assert 'Proceed with the plain-text review.' in row['body_lines']
    note('Persisted task row:\n' + json.dumps(row, indent=2))

    note('SCENARIO: ordinary scout scaffold delivers a plain-text report contract')
    intent = lab / 'intent.txt'
    spec = lab / 'spec.txt'
    intent.write_text('Investigate the fixture and produce a text report.\n')
    spec.write_text('Read only the fixture project and record the result.\n')
    run('fm-brief.sh', 'text-scout', 'fixture', '--scout', '--intent-file', intent, '--spec-file', spec)
    brief = (lab / 'data/text-scout/brief.md').read_text()
    assert 'Investigate the fixture and produce a text report.' in brief
    assert 'lavish-axi' not in brief and 'fm-procevent-lavish' not in brief
    (evidence / 'generated-scout-brief.txt').write_text(brief)
    (lab / 'config/crew-harness').write_text('codex\n')
    assert run('fm-harness.sh', 'crew').strip() == 'codex'

    note('SCENARIO: preserved retired supervisor home refuses startup without modifying its data')
    (lab / '.fm-secondmate-home').write_text('historical\n')
    before = {str(p.relative_to(lab)): p.read_bytes() for p in lab.rglob('*') if p.is_file()}
    run('fm-bootstrap.sh', 'detect', expected=None)
    run('fm-session-start.sh', expected=None)
    after = {str(p.relative_to(lab)): p.read_bytes() for p in lab.rglob('*') if p.is_file()}
    assert before == after
    (lab / '.fm-secondmate-home').unlink()
    note('ALL DIRECT CLI SCENARIOS PASSED')
finally:
    try:
        run('fm-procevent.sh', 'sweep-home')
    finally:
        shutil.rmtree(lab)
        note('Disposable home removed')
        log.close()

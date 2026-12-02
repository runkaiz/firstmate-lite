import os
from pathlib import Path
import shutil
import subprocess

root = Path('/home/runkai/.no-mistakes/worktrees/6b05071b95c8/01M8T07VPWA2YSCYF3RR0SER00')
evidence = Path('/home/runkai/.no-mistakes/evidence/01M8T07VPWA2YSCYF3RR0SER00')
world = root / '.validation-data-bloat/brief-world'
env = {k:v for k,v in os.environ.items() if not k.startswith('FM_') and not k.startswith('TASKS_AXI')}
env.update(FM_HOME=str(world / 'home'), GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1', TMPDIR=str(root / '.validation-data-bloat'), TMUX='/proc/self/cwd/.validation-data-bloat/absent-socket,0,0')
log = (evidence / 'generated-instructions-transcript.log').open('w')

def call(*args):
    p = subprocess.run([str(x) for x in args], cwd=root, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    log.write('$ ' + ' '.join(str(x) for x in args) + '\n' + p.stdout + f'exit={p.returncode}\n')
    log.flush()
    assert p.returncode == 0, p.stdout

try:
    world.mkdir()
    call('bash', root / 'bin/fm-lab-home.sh', 'create', world / 'home')
    (world / 'intent.txt').write_text('Keep task evidence small and prevent generated-output accumulation.\n')
    (world / 'spec.txt').write_text('Verify the task output storage instructions.\n')
    for name, flags in [('scout', ['--scout']), ('ship', ['--mode', 'local-only'])]:
        call('bash', root / 'bin/fm-brief.sh', name, 'disposable-project', *flags, '--intent-file', world / 'intent.txt', '--spec-file', world / 'spec.txt')
        generated = world / f'home/data/{name}/brief.md'
        text = generated.read_text()
        assert 'for reports, ledgers, logs and small evidence' in text or 'for the report, ledgers, logs and small evidence' in text
        assert 'task\'s temporary directory or a shared cache' in text
        shutil.copyfile(generated, evidence / f'generated-{name}-brief.md')
    (world / 'home/state/scout.meta').write_text('kind=scout\nwindow=fm-lab-data-bloat:fm-scout\nbackend=tmux\nspawn_gen=s1792922400.123.456\n')
    call('bash', root / 'bin/fm-promote.sh', 'scout', '--mode', 'local-only', '--yolo', 'off')
    promoted = world / 'home/data/scout/brief.md'
    instructions = world / 'home/data/scout/ship-instructions.md'
    assert "follow the brief's rules for storing task output" in instructions.read_text()
    assert 'Put bulky regenerable output' in promoted.read_text()
    shutil.copyfile(promoted, evidence / 'generated-promoted-brief.md')
    shutil.copyfile(instructions, evidence / 'generated-ship-instructions.md')
    log.write('OBSERVED: generated scout and ship instructions reserve durable task data for small evidence and route bulky output to temporary storage/shared cache; promoted instructions retain those rules.\n')
finally:
    shutil.rmtree(world)
    log.close()
print('Generated scout, ship and promoted instructions verified as delivered Markdown interfaces.')

import os
from pathlib import Path
import shutil
import subprocess

root = Path('/home/runkai/.no-mistakes/worktrees/6b05071b95c8/01M8T07VPWA2YSCYF3RR0SER00')
evidence = Path('/home/runkai/.no-mistakes/evidence/01M8T07VPWA2YSCYF3RR0SER00')
world = root / '.validation-data-bloat/comparison'
env = {k:v for k,v in os.environ.items() if not k.startswith('FM_')}
env.update(GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1', GIT_AUTHOR_NAME='Validation', GIT_AUTHOR_EMAIL='validation@example.invalid', GIT_COMMITTER_NAME='Validation', GIT_COMMITTER_EMAIL='validation@example.invalid', TMPDIR=str(root / '.validation-data-bloat'))

def run(args):
    return subprocess.run([str(x) for x in args], cwd=root, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)

world.mkdir()
try:
    old = world / 'base-lib.sh'
    p = run(['git', 'show', '11b5ee4d61b9f091b496824b120f419a7ddc134e:bin/fm-git-worktree-lib.sh'])
    assert p.returncode == 0
    old.write_text(p.stdout)
    with (evidence / 'before-after-retention.log').open('w') as log:
        for version, lib in [('base', old), ('target', root / 'bin/fm-git-worktree-lib.sh')]:
            repo = world / version
            repo.mkdir()
            assert run(['git', '-C', repo, 'init', '-q']).returncode == 0
            (repo / 'README').write_text('tracked\n')
            assert run(['git', '-C', repo, 'add', '.']).returncode == 0
            assert run(['git', '-C', repo, 'commit', '-qm', 'base']).returncode == 0
            (repo / 'node_modules').mkdir()
            (repo / 'node_modules/package').write_text('generated\n')
            with (repo / 'unique-proof.bin').open('wb') as f:
                f.truncate(65 * 1024 * 1024)
            keep = world / f'{version}-preserved'
            p = run(['bash', '-c', '. "$1"; fm_git_worktree_preserve "$2" "$3" node_modules unique-proof.bin', 'bash', lib, repo, keep])
            log.write(f'{version}: same request containing node_modules and 65 MiB unique proof\n' + p.stdout + f'exit={p.returncode}\n')
            if version == 'base':
                assert p.returncode == 0
                assert (keep / 'files/unique-proof.bin').stat().st_size == 65 * 1024 * 1024
                assert (keep / 'files/node_modules/package').is_file()
                log.write('OBSERVED: base moved generated dependencies and oversized proof into permanent task preservation.\n')
            else:
                assert p.returncode != 0 and 'exceeds 64 MiB' in p.stdout
                assert (repo / 'node_modules/package').is_file()
                assert (repo / 'unique-proof.bin').stat().st_size == 65 * 1024 * 1024
                assert not keep.exists()
                log.write('OBSERVED: target refused before moving or discarding either input, with no preservation directory created.\n')
finally:
    shutil.rmtree(world)
print('Reproduced base accumulation and target atomic refusal with identical executable-interface inputs.')

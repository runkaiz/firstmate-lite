import os, pathlib, shutil, sqlite3, subprocess, time

ROOT=pathlib.Path.cwd()
SCRATCH=ROOT/'.test-idle'
LAB=SCRATCH/'matrix-home'
PROJECT=SCRATCH/'matrix-project'
INVENTORY=SCRATCH/'inventory'
EVIDENCE=pathlib.Path('/home/runkai/.no-mistakes/evidence/01M918HX79ZN2EGV4Z2FB48M6E')
env=os.environ.copy()
for key in list(env):
    if key.startswith('FM_') or key in ('TMUX','TMUX_PANE'):
        env.pop(key,None)
env.update(FM_HOME=str(LAB),NM_HOME=str(INVENTORY))
def run(args,check=True,cwd=ROOT):
    p=subprocess.run(args,cwd=cwd,env=env,text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
    if check and p.returncode:
        raise RuntimeError(f'{args}: {p.returncode}\n{p.stdout}')
    return p
def log(msg):
    print(msg,flush=True)
    with (EVIDENCE/'live-boundaries.log').open('a') as f: f.write(msg+'\n')
def status(label,expected):
    p=run(['bash','-c','. bin/fm-supervision-lib.sh; fm_supervision_status "$FM_HOME/state"; printf "needed=%s in_flight=%s sources=%s checks=%s queue=%s\\n" "$FM_SUP_NEEDED" "$FM_SUP_IN_FLIGHT" "$FM_SUP_SOURCES" "$FM_SUP_CHECKS" "$FM_SUP_QUEUE_PENDING"'])
    log(label+': '+p.stdout.strip())
    assert 'needed='+expected in p.stdout, p.stdout
def write_meta(mode='mode=no-mistakes\n',extra=''):
    meta.write_text(f'window=primary:fm-stopped\nproject={PROJECT}\nworktree={PROJECT}\nbranch=main\nkind=ship\n'+mode+extra)
def inventory(rows):
    # This is a disposable dataset for the real installed CLI, not a running
    # validation pipeline. No init, run, rerun, control, or push command is used.
    with sqlite3.connect(INVENTORY/'state.sqlite') as db:
        db.execute('delete from runs')
        for identity,branch,state,created in rows:
            db.execute('insert into runs (id,repo_id,branch,head_sha,base_sha,status,created_at,updated_at) values (?,?,?,?,?,?,?,?)',(identity,'lab-repo',branch,head,head,state,created,created))
    p=run(['no-mistakes','axi'],cwd=PROJECT)
    log('Real no-mistakes overview for seeded disposable inventory:\n'+p.stdout)

socketdir=None
try:
    (EVIDENCE/'live-boundaries.log').write_text('Actual Firstmate interfaces and installed no-mistakes CLI against disposable task and inventory datasets. Inventory rows are synthetic test data; no pipeline is launched.\n')
    run(['bin/fm-lab-home.sh','create',str(LAB)])
    socketdir=run(['bin/fm-lab-home.sh','tmux-dir',str(LAB)]).stdout.strip()
    env['TMUX_TMPDIR']=socketdir
    run(['tmux','-L','fm-lab','-f','/dev/null','new-session','-d','-s','primary','-x','100','-y','30','sleep 300'])
    env['TMUX']=str(pathlib.Path(socketdir)/f'tmux-{os.getuid()}/fm-lab')
    (LAB/'config/backend').write_text('tmux\n')
    (LAB/'config/backlog-backend').write_text('markdown\n')
    PROJECT.mkdir()
    run(['git','-C',str(PROJECT),'init','-q','-b','main'])
    run(['git','-C',str(PROJECT),'-c','user.name=Lab Test','-c','user.email=lab@example.invalid','commit','-q','--allow-empty','-m','Disposable inventory fixture'])
    head=run(['git','-C',str(PROJECT),'rev-parse','HEAD']).stdout.strip()
    run(['bin/fm-captain-hold.sh','hold','stopped','--title','Stopped ship','--reason','Preserve this disposable copy'])
    meta=LAB/'state/stopped.meta'
    # Let the real CLI migrate its empty store, then supply a known disposable
    # repository and records in that actual persisted schema.
    run(['no-mistakes','axi'],check=False,cwd=PROJECT)
    with sqlite3.connect(INVENTORY/'state.sqlite') as db:
        db.execute('insert into repos (id,working_path,upstream_url,default_branch,created_at) values (?,?,?,?,?)',('lab-repo',str(PROJECT),'https://example.invalid/lab/repo.git','main',int(time.time()*1000)))
    write_meta()
    inventory([])
    status('Legacy CLI without a runs table conservatively retains supervision','true')
    for state in ('completed','failed','cancelled'):
        inventory([('01LABTERMINAL','main',state,10)])
        status('Required pipeline: '+state+' permits idle','false')
    for state in ('pending','running'):
        inventory([('01LABACTIVE','main',state,10)])
        status('Required pipeline: '+state+' retains supervision','true')
    inventory([('01LABOLDER','main','running',10),('01LABNEWER','main','completed',20)])
    status('A newer terminal run cannot hide an older active run','true')
    inventory([('01LABHIDDEN','main','running',1)]+[(f'01LABRECENT{i:02}','main','completed',20+i) for i in range(25)])
    status('A capped CLI overview cannot hide an older active run','true')
    inventory([('01LABOTHER','other-branch','running',10)])
    status('An unrelated branch does not retain this stopped ship','false')
    # Unusable inventory remains truly unusable: the same installed CLI returns
    # repo-not-initialized against an empty isolated NM_HOME.
    env['NM_HOME']=str(SCRATCH/'unavailable-inventory')
    log('Unusable actual CLI inventory:\n'+run(['no-mistakes','axi'],check=False,cwd=PROJECT).stdout)
    for record in ('mode=local-only\n','mode=direct-PR\n'):
        write_meta(record)
        status('Exact '+record.strip()+' does not require a pipeline','false')
    for record in ('','mode=\n','mode=no-mistakes\n','mode=unknown\n','mode=local-only \n','mode=direct-pr\n','mode=local-only\nmode=local-only\n','mode=direct-PR\nmode=direct-PR\n','mode=local-only\nmode=no-mistakes\n'):
        write_meta(record)
        status('Unavailable inventory with '+repr(record)+' conservatively stays supervised','true')
    env['NM_HOME']=str(INVENTORY)
    inventory([('01LABTERMINAL','main','completed',10)])
    for record in ('','mode=unknown\n','mode=local-only\nmode=local-only\n','mode=direct-PR\nmode=no-mistakes\n'):
        write_meta(record)
        status('Positive inactive evidence permits idle for '+repr(record),'false')
    env['NM_HOME']=str(SCRATCH/'unavailable-inventory')
    write_meta('mode=local-only\n')
    status('Baseline stopped held local ship','false')
    # The public queue producer supplies a real durable wake.
    run(['bash','-c','. bin/fm-wake-lib.sh; fm_wake_append check lab "check: disposable queued wake"'])
    status('An unacknowledged wake prevents idle','true')
    (LAB/'state/.wake-queue').unlink()
    check=LAB/'state/lab.check.sh'
    check.write_text('#!/usr/bin/env bash\nexit 0\n')
    check.chmod(0o700)
    log(run(['bin/fm-check-register.sh','lab']).stdout.strip())
    status('An intentionally registered custom check prevents idle','true')
    log(run(['bin/fm-check-unregister.sh','lab']).stdout.strip())
    log(run(['bin/fm-procevent.sh','register','ci','lab-source','--','/usr/bin/true']).stdout.strip())
    status('A registered process-event source prevents idle','true')
    log(run(['bin/fm-procevent.sh','retire','lab-source']).stdout.strip())
    for sidecar in ('stopped.pr-poll','stopped.pr-poll-registration','stopped.pr-poll-retirement','.control-stopped.lock'):
        path=LAB/'state'/sidecar
        path.touch()
        status('Pending '+sidecar+' prevents suppressing supervision','true')
        path.unlink()
    write_meta('mode=local-only\n','window=primary:another\n')
    status('A duplicate endpoint cannot be mistaken for stopped work','true')
    write_meta('mode=local-only\n')
    backlog=LAB/'data/backlog.md'
    backlog.rename(LAB/'data/backlog.saved')
    backlog.mkdir()
    status('An unreadable hold inventory prevents idle','true')
    backlog.rmdir()
    (LAB/'data/backlog.saved').rename(backlog)
    run(['bin/fm-captain-hold.sh','hold','stopped','--reason','Deferred until an explicit decision','--when','explicit test decision'])
    status('A deliberately deferred stopped ship remains idle','false')
    status('All boundary fixtures retired; held copy is still idle','false')
    baseline=SCRATCH/'base-supervision.sh'
    baseline.write_text(run(['git','show','370f9f18f4ebb531d9d3dbda5e2e9def4f49f58a:bin/fm-supervision-lib.sh']).stdout)
    p=run(['bash','-c','. "$1"; fm_supervision_status "$FM_HOME/state"; printf "needed=%s in_flight=%s\\n" "$FM_SUP_NEEDED" "$FM_SUP_IN_FLIGHT"','_',str(baseline)])
    log('Same retained held fixture with executable base implementation: '+p.stdout.strip())
    assert 'needed=true in_flight=1' in p.stdout
    status('Same retained held fixture with target implementation','false')
    assert meta.is_file() and PROJECT.is_dir()
    log('LIVE_BOUNDARIES_PASS')
finally:
    if socketdir:
        run(['tmux','-L','fm-lab','kill-server'],check=False)
        run(['bin/fm-lab-home.sh','teardown',str(LAB)],check=False)
    for path in (LAB,PROJECT,INVENTORY,SCRATCH/'unavailable-inventory'):
        shutil.rmtree(path,ignore_errors=True)
    log('Disposed private server, task home, repository, and synthetic inventory dataset.')

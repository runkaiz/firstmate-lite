import os,pathlib,subprocess as s,time,shutil,json,shlex,html
root=pathlib.Path.cwd(); lab=root/'.h'; ev=pathlib.Path('/home/runkai/.no-mistakes/evidence/01M9PWNHJ89WQM5V531DJYQ202')
log=open(ev/'agy-herdr.log','w',buffering=1)
env=os.environ.copy()
for k in list(env):
    if k.startswith(('FM_','HERDR_')) or k in ['NO_MISTAKES_GATE','TMUX','NO_COLOR']: env.pop(k,None)
env.update(HOME=str(lab/'app'),XDG_CONFIG_HOME=str(lab/'xc'),XDG_DATA_HOME=str(lab/'xd'),XDG_CACHE_HOME=str(lab/'cache'),FM_HERDR_LAB_STATE_DIR=str(lab/'tripwire'),TERM='xterm-256color',COLORTERM='truecolor',FORCE_COLOR='1',TMPDIR=str(lab))
session='fm-lab-agy-'+str(os.getpid()); pane=None; prepared=False
def run(args,check=True,e=None):
    p=s.run([str(x) for x in args],env=e or env,text=True,stdout=s.PIPE,stderr=s.STDOUT)
    if check and p.returncode: raise RuntimeError(str(args)+': '+p.stdout)
    return p
def say(t): print(t,flush=True); log.write(t+'\n')
def helper(*a,check=True): return run(['bin/fm-herdr-lab.sh',*a],check=check)
def h(*a,check=True): return helper('run',session,*a,check=check).stdout
def screen(): return h('pane','read',pane,'--source','visible')
def probe():
    return run(['bash','-c','. bin/backends/herdr.sh; fm_backend_herdr_composer_state "$1"','probe',session+':'+pane],e=control).stdout.strip()
def await_state(want):
    for _ in range(80):
        state=probe()
        if state==want: say('composer='+state); return
        time.sleep(.3)
    raise RuntimeError('wanted '+want+' got '+state+'\n'+screen())
def save(name):
    t=screen(); (ev/(name+'.txt')).write_text(t)
    (ev/(name+'.ansi')).write_text(h('pane','read',pane,'--source','visible','--format','ansi'))
    (ev/(name+'.html')).write_text('<!doctype html><meta charset="utf-8"><title>'+name+'</title><body style="background:#171717;color:#eee"><h2>'+name+'</h2><p>Actual agy viewport captured from the isolated Herdr lab.</p><pre style="white-space:pre-wrap;font:14px/1.35 monospace">'+html.escape(t)+'</pre></body>')
try:
    run(['bin/fm-lab-home.sh','create',lab])
    profile=lab/'app/.gemini/antigravity-cli'; profile.mkdir(parents=True)
    for name in ['installation_id','jetski_state.pbtxt']:
        src=pathlib.Path(os.environ['HOME'])/'.gemini/antigravity-cli'/name
        if src.is_file(): shutil.copyfile(src,profile/name)
    work=lab/'workspace'; work.mkdir()
    run(['git','-C',work,'init','-q']); run(['git','-C',work,'-c','user.name=Lab','-c','user.email=lab@local','commit','--allow-empty','-qm','fixture'])
    (profile/'settings.json').write_text(json.dumps({'trustedWorkspaces':[str(work)]}))
    (lab/'config/backlog-backend').write_text('manual\n')
    helper('prepare',session); prepared=True
    say('prepare '+session)
    say(helper('provision',session).stdout)
    out=json.loads(h('workspace','create','--cwd',work,'--label','fm-agy-live','--no-focus'))
    pane=out['result']['root_pane']['pane_id']; workspace=out['result']['workspace']['workspace_id']; tab=out['result']['tab']['tab_id']
    # Guard every adapter-issued Herdr command through the named lab helper.
    shim=lab/'shim'; shim.mkdir()
    (shim/'herdr').write_text('#!/usr/bin/env python3\nimport os,sys\na=sys.argv[1:]\nif len(a)<2 or a[-2:]!=["--session",'+repr(session)+']: sys.exit(97)\nos.execve('+repr(str(root/'bin/fm-herdr-lab.sh'))+', ["fm-herdr-lab.sh","run",'+repr(session)+']+a[:-2],dict(os.environ,PATH='+repr(env['PATH'])+'))\n')
    (shim/'herdr').chmod(0o755)
    control=env.copy(); control.update(FM_HOME=str(lab),HERDR_SESSION=session,PATH=str(shim)+':'+env['PATH'])
    h('pane','run',pane,'agy --effort low --dangerously-skip-permissions')
    for _ in range(100):
        t=screen()
        if '? for shortcuts' in t: break
        if 'Choose your color scheme:' in t: h('pane','send-keys',pane,'enter')
        elif '> [x] Yes, I agree' in t: h('pane','send-keys',pane,'enter','down','right')
        elif '> [ ] Yes, I agree' in t: h('pane','send-keys',pane,'down','right')
        elif '[ ] Yes, I agree' in t and '>  Done' in t: h('pane','send-keys',pane,'enter')
        elif 'Do you trust the contents of this project?' in t: h('pane','send-keys',pane,'enter')
        time.sleep(.4)
    h('pane','send-keys',pane,'esc'); time.sleep(.6)
    save('herdr-agy-idle'); say(h('agent','get',pane)); await_state('empty')
    say('PASS Herdr native agy identity proves the palette-8 idle composer empty')
    draft='Herdr doorbell '+('wrapped draft remains intact '*7).strip()
    h('pane','send-text',pane,draft); await_state('pending'); time.sleep(.6); save('herdr-agy-draft')
    p=run(['bash','-c','. bin/fm-backend.sh; . bin/fm-task-inbox-lib.sh; fm_task_inbox_composer_holds herdr "$1" "$2"','holds',session+':'+pane,draft],e=control,check=False)
    say('Herdr inbox composer_holds rc='+str(p.returncode)+'\n'+p.stdout); assert p.returncode==0
    say('PASS Herdr wrapped draft remains pending and the inbox recognizes its exact content')
    h('pane','send-keys',pane,'ctrl+u'); await_state('empty')
    meta=f'backend=herdr\nwindow={session}:{pane}\nendpoint_task_id=probe\nherdr_session={session}\nherdr_workspace_id={workspace}\nherdr_tab_id={tab}\nherdr_pane_id={pane}\nharness=agy\nkind=scout\nproject={work}\nworktree={work}\n'
    (lab/'state/probe.meta').write_text(meta)
    p=run(['bin/fm-control.sh','probe','exit'],e=control,check=False); say('Herdr exit rc='+str(p.returncode)+'\n'+p.stdout); assert p.returncode==0
    save('herdr-agy-exited-shell'); await_state('unknown')
    say('PASS Herdr exit stops agy; stale separated prompt over the remaining shell is unknown')
finally:
    if prepared:
        p=helper('teardown',session,check=False); say('lab teardown rc='+str(p.returncode)+'\n'+p.stdout)
        if p.returncode: raise RuntimeError('lab teardown failed; retaining '+str(lab))
    time.sleep(.7)
    if lab.exists(): shutil.rmtree(lab)
    log.close()

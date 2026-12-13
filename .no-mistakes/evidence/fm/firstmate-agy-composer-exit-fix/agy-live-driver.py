import os, pathlib, subprocess as s, time, shutil, json, html

root=pathlib.Path.cwd()
lab=root/'.l'
evidence=pathlib.Path('/home/runkai/.no-mistakes/evidence/01M9PWNHJ89WQM5V531DJYQ202')
evidence.mkdir(parents=True,exist_ok=True)
log=open(evidence/'agy-live.log','w',buffering=1)
base=os.environ.copy()
for k in list(base):
    if k.startswith('FM_') or k in ['NO_MISTAKES_GATE','TMUX']:
        base.pop(k,None)
base['TMUX_TMPDIR']=str(root)
base['TMPDIR']=str(lab)
base.pop('NO_COLOR',None)
base.update(TERM='screen-256color',COLORTERM='truecolor',FORCE_COLOR='1')
def run(args,env=None,check=True):
    p=s.run([str(x) for x in args],env=env or base,text=True,stdout=s.PIPE,stderr=s.STDOUT)
    if check and p.returncode: raise RuntimeError(f'{args}: {p.returncode}: {p.stdout}')
    return p
def tm(*args,check=True): return run(['tmux','-L','fm-lab',*args],check=check).stdout
def say(x): print(x,flush=True); log.write(x+'\n')
def screen(): return tm('capture-pane','-p','-t','primary:fm-probe')
def save(name):
    text=screen()
    (evidence/(name+'.ansi')).write_text(tm('capture-pane','-e','-p','-t','primary:fm-probe'))
    (evidence/(name+'.txt')).write_text(text)
    (evidence/(name+'.html')).write_text('<!doctype html><meta charset="utf-8"><title>'+html.escape(name)+'</title><body style="background:#171717;color:#eee"><h2>'+html.escape(name)+'</h2><p>Actual agy 1.5.30 tmux viewport, captured during this run.</p><pre style="font:14px/1.35 monospace;white-space:pre-wrap">'+html.escape(text)+'</pre></body>')
    return text
def probe(kind='state'):
    expr={'state':'fm_tmux_composer_state primary:fm-probe','identity':'fm_tmux_composer_identity primary:fm-probe','extract':'p=$(fm_tmux_composer_capture primary:fm-probe); fm_composer_extract_selected_content styled=1 "$p"'}[kind]
    return run(['bash','-c','. bin/fm-composer-lib.sh; . bin/fm-tmux-lib.sh; '+expr],env=control,check=False).stdout.strip()
def await_state(want):
    for _ in range(60):
        v=probe()
        if v==want: say('composer='+v+' identity='+probe('identity')); return
        time.sleep(.3)
    save('unexpected-'+want)
    raise RuntimeError('expected '+want+' got '+v)

try:
    run(['bin/fm-lab-home.sh','create',lab])
    app=lab/'app'; profile=app/'.gemini/antigravity-cli'; profile.mkdir(parents=True)
    # Stage only login identity required by the vendor; never modify the source.
    for name in ['installation_id','jetski_state.pbtxt']:
        src=pathlib.Path(os.environ['HOME'])/'.gemini/antigravity-cli'/name
        if src.is_file(): shutil.copyfile(src,profile/name)
    work=lab/'workspace'; work.mkdir()
    run(['git','-C',work,'init','-q'])
    run(['git','-C',work,'-c','user.name=Lab','-c','user.email=lab@local','commit','--allow-empty','-qm','fixture'])
    (profile/'settings.json').write_text(json.dumps({'trustedWorkspaces':[str(work)]}))
    shim=lab/'shim'; shim.mkdir()
    (shim/'tmux').write_text('#!/bin/sh\nexec /usr/bin/tmux -L fm-lab "$@"\n'); (shim/'tmux').chmod(0o755)
    control=base.copy(); control['PATH']=str(shim)+':'+base['PATH']; control['FM_HOME']=str(lab)
    (lab/'config/backend').write_text('tmux\n'); (lab/'config/backlog-backend').write_text('manual\n')
    launch_env=base.copy(); launch_env.update(HOME=str(app),XDG_CONFIG_HOME=str(app/'.config'),XDG_DATA_HOME=str(app/'.local/share'),XDG_CACHE_HOME=str(app/'.cache'),FM_HOME=str(lab))
    # Nonzero geometry is supplied before agy starts.
    run(['tmux','-L','fm-lab','-f','/dev/null','new-session','-d','-s','primary','-n','fm-probe','-x','100','-y','35','-c',work,'bash --noprofile --norc'],env=launch_env)
    tm('send-keys','-t','primary:fm-probe','-l','agy --effort low --dangerously-skip-permissions')
    tm('send-keys','-t','primary:fm-probe','Enter')
    for _ in range(90):
        text=screen()
        if '? for shortcuts' in text: break
        if 'Choose your color scheme:' in text: tm('send-keys','-t','primary:fm-probe','Enter')
        elif '> [x] Yes, I agree' in text: tm('send-keys','-t','primary:fm-probe','Enter','Down','Right')
        elif '> [ ] Yes, I agree' in text: tm('send-keys','-t','primary:fm-probe','Down','Right')
        elif '[ ] Yes, I agree' in text and '>  Done' in text: tm('send-keys','-t','primary:fm-probe','Enter')
        elif 'Do you trust the contents of this project?' in text: tm('send-keys','-t','primary:fm-probe','Enter')
        time.sleep(.5)
    tm('send-keys','-t','primary:fm-probe','Escape')
    time.sleep(.6)
    save('agy-idle')
    await_state('empty')
    say('PASS idle live agy composer is empty')
    draft='doorbell draft '+('wrapped input remains safe '*8).strip()
    tm('send-keys','-t','primary:fm-probe','-l',draft)
    await_state('pending')
    for _ in range(30):
        if probe('extract')==draft: break
        time.sleep(.2)
    save('agy-wrapped-draft')
    extracted=probe('extract'); say('extracted='+extracted)
    assert extracted==draft,(draft,extracted)
    p=run(['bash','-c','. bin/fm-backend.sh; . bin/fm-task-inbox-lib.sh; fm_task_inbox_composer_holds tmux primary:fm-probe "$1"','probe',draft],env=control,check=False)
    say('inbox composer_holds rc='+str(p.returncode)+'\n'+p.stdout)
    assert p.returncode==0
    say('PASS wrapped draft extraction exactly equals typed text')
    (lab/'state/probe.meta').write_text(f'backend=tmux\nwindow=primary:fm-probe\nharness=agy\nkind=scout\nproject={work}\nworktree={work}\n')
    p=run(['bin/fm-control.sh','probe','exit'],env=control,check=False)
    say('draft exit rc='+str(p.returncode)+'\n'+p.stdout)
    assert p.returncode!=0 and 'visibly holds pending text' in p.stdout and probe()=='pending'
    assert probe('extract')==draft
    say('PASS exit refuses and preserves pending draft')
    tm('send-keys','-t','primary:fm-probe','C-u'); await_state('empty')
    tm('send-keys','-t','primary:fm-probe','-l','Write a 1500-word essay on the history of glass. Do not use tools.')
    tm('send-keys','-t','primary:fm-probe','Enter')
    for _ in range(100):
        if 'esc to cancel' in screen().lower(): break
        time.sleep(.3)
    assert 'esc to cancel' in screen().lower()
    save('agy-busy')
    state=probe(); say('busy composer='+state+' identity='+probe('identity'))
    assert state!='empty'
    p=run(['bin/fm-control.sh','probe','interrupt'],env=control,check=False)
    say('interrupt rc='+str(p.returncode)+'\n'+p.stdout); assert p.returncode==0
    await_state('empty')
    say('PASS active agy is not mistaken for an empty idle composer; interruption restores empty')
    p=run(['bin/fm-control.sh','probe','exit'],env=control,check=False)
    say('idle exit rc='+str(p.returncode)+'\n'+p.stdout)
    assert p.returncode==0
    save('agy-exited-shell'); await_state('unknown')
    assert not probe('identity')
    say('PASS real fm-control exit stops agy; stale rules over shell remain unknown')
    tm('send-keys','-t','primary:fm-probe','-l',"PS1='> '")
    tm('send-keys','-t','primary:fm-probe','Enter')
    time.sleep(.4)
    save('agy-dead-shell-angle-prompt'); await_state('unknown')
    assert not probe('identity')
    say('PASS a real shell using the > prompt cannot borrow the stale agy rules as identity')
    # Allocate a real native worker copy through the product's allocation API.
    copies=root/'.c'
    p=run(['bash','-c','. bin/fm-git-worktree-lib.sh; b=$(git -C "$2" rev-parse HEAD); r=$(git -C "$2" symbolic-ref HEAD); fm_git_worktree_allocate "$1/state" cleanup "$1" "$2" "$3" "$b" "$r"; printf "%s" "$FM_GIT_WORKTREE_PATH"','allocate',lab,work,copies],env=control)
    native=pathlib.Path(p.stdout.strip().splitlines()[-1])
    (profile/'settings.json').write_text(json.dumps({'trustedWorkspaces':[str(work),str(native)]}))
    tm('rename-window','-t','primary:fm-probe','fm-cleanup')
    tm('send-keys','-t','primary:fm-cleanup','-l','cd '+str(native)+' && agy --effort low --dangerously-skip-permissions')
    tm('send-keys','-t','primary:fm-cleanup','Enter')
    for _ in range(80):
        t=tm('capture-pane','-p','-t','primary:fm-cleanup')
        if '? for shortcuts' in t and 'Antigravity CLI' in t: break
        time.sleep(.3)
    tm('send-keys','-t','primary:fm-cleanup','Escape'); time.sleep(.5)
    p=run(['bash','-c','. bin/fm-composer-lib.sh; . bin/fm-tmux-lib.sh; fm_tmux_composer_state primary:fm-cleanup'],env=control)
    assert p.stdout=='empty',p.stdout
    (lab/'state/cleanup.meta').write_text(f'allocator=git\nspawn_gen={int(time.time())}\nbackend=tmux\nwindow=primary:fm-cleanup\nharness=agy\nkind=ship\nmode=local-only\nproject={work}\nworktree={native}\n')
    (lab/'state/cleanup.status').write_text('done: isolated cleanup probe finished\n')
    p=run(['bin/fm-teardown.sh','cleanup'],env=control,check=False)
    say('automatic cleanup rc='+str(p.returncode)+'\n'+p.stdout)
    assert p.returncode==0
    assert not native.exists() and not (lab/'state/cleanup.meta').exists()
    assert not (lab/'state/cleanup.git-worktree').exists()
    say('PASS fm-teardown automatically stops idle agy, removes its copy and retires records')
finally:
    tm('kill-server',check=False)
    time.sleep(.7)
    for _ in range(5):
        try:
            if lab.exists(): shutil.rmtree(lab)
            break
        except OSError: time.sleep(.3)
    if (root/'.c').exists(): shutil.rmtree(root/'.c')
    sock=root/('tmux-'+str(os.getuid()))
    if sock.exists(): shutil.rmtree(sock)
    log.close()

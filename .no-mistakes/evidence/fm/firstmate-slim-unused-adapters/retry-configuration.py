import os,pathlib,subprocess,json,shutil
root=pathlib.Path('/home/runkai/.no-mistakes/worktrees/6b05071b95c8/01M9S1M0YSMNTC8ND00QF1GB4E')
lab=root/'.lab-config'
lab.mkdir()
evidence=pathlib.Path('/home/runkai/.no-mistakes/evidence/01M9S1M0YSMNTC8ND00QF1GB4E')
env=os.environ.copy()
for key in list(env):
    if key.startswith('FM_') or key.startswith('GIT_') or key in ['TASKS_AXI_FILE','TASKS_AXI_BACKEND']:
        env.pop(key,None)
env.update(FM_HOME=str(lab),TYPESAFE_API_KEY='unused-test-key-not-sent',TMPDIR=str(lab),GIT_CONFIG_GLOBAL='/dev/null',GIT_CONFIG_NOSYSTEM='1')
def run(args,**kwargs):
    return subprocess.run(args,env=env,text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,**kwargs)
try:
    assert run(['bin/fm-lab-home.sh','create',str(lab)]).returncode==0
    brief=lab/'brief.md'
    brief.write_text('Disposable configuration validation: NEVER_SEND_LAB_MARKER\n')
    (lab/'config'/'dispatch-never-send').write_text('NEVER_SEND_LAB_MARKER\n')
    refused=[]
    for harness in ['cursor','opencode','grok','kimi','gemini','muse','rovo','devin']:
        p=run(['bin/fm-spawn.sh','retired-'+harness,str(root),'--scout','--harness',harness,'--backend','tmux'],timeout=30)
        refused.append(f'$ bin/fm-spawn.sh retired-{harness} <project> --scout --harness {harness} --backend tmux\nexit={p.returncode}\n{p.stdout}')
        assert p.returncode!=0 and f"unknown harness '{harness}'" in p.stdout,refused[-1]
        assert not (lab/'state'/f'retired-{harness}.meta').exists()
    (evidence/'retry-removed-adapters.txt').write_text('\n'.join(refused)+'\nNo task metadata was created by any refused spawn.\n')
    print('All eight retired adapters refused before any launch or task metadata.',flush=True)
    logs=[]
    for h in ['cursor','opencode','grok','kimi','gemini','muse','rovo','devin','agy','claude','codex','omp','pi']:
        profile={'harness':h,'provider':{'agy':'agy','claude':'claude','codex':'codex'}.get(h,'openai')}
        if h=='agy':profile.update(model='gemini-3.8-flash-high',effort='high')
        (lab/'config'/'crew-dispatch.json').write_text(json.dumps({'rules':[{'when':'Disposable configuration validation','use':profile}]}))
        p=run(['bin/fm-dispatch-resolve.sh',str(brief)],timeout=20)
        logs.append(f'$ fm-dispatch-resolve.sh <brief> # harness={h}'+(' model=gemini-3.8-flash-high' if h=='agy' else '')+f'\nexit={p.returncode}\n{p.stdout}')
        if h in ['agy','claude','codex','omp','pi']:
            assert p.returncode==0 and 'never-send' in p.stdout,logs[-1]
        else:
            assert p.returncode==2 and 'verified harness' in p.stdout,logs[-1]
    (evidence/'retry-dispatch-validation.txt').write_text('\n'.join(logs))
    print('dispatch: eight removed harness profiles rejected; five retained profiles accepted before never-send; agy Gemini model accepted',flush=True)
    repo=lab/'project';repo.mkdir()
    assert run(['git','init','-q',str(repo)]).returncode==0
    assert run(['git','-C',str(repo),'-c','user.name=Lab','-c','user.email=lab@example.invalid','commit','--allow-empty','-qm','lab']).returncode==0
    wt=lab/'worker'
    assert run(['git','-C',str(repo),'worktree','add','-qb','lab-worker',str(wt)]).returncode==0
    userhome=lab/'isolated-user';userhome.mkdir()
    childenv=env.copy();childenv['HOME']=str(userhome)
    p=subprocess.run(['bin/fm-agy-trust.sh',str(wt),str(repo)],env=childenv,text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=20)
    assert p.returncode==0,p.stdout
    settings=json.loads((userhome/'.gemini/antigravity-cli/settings.json').read_text())
    assert str(wt) in settings['trustedWorkspaces']
    p2=subprocess.run(['bin/fm-agy-trust.sh',str(repo),str(repo)],env=childenv,text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=20)
    assert p2.returncode!=0 and 'primary checkout' in p2.stdout
    (evidence/'retry-agy-trust.txt').write_text('$ fm-agy-trust.sh <linked-worker> <project>\n'+p.stdout+'Persisted ~/.gemini/antigravity-cli/settings.json (disposable HOME):\n'+json.dumps(settings,indent=2)+'\n$ fm-agy-trust.sh <primary> <primary>\n'+p2.stdout)
    print('agy trust: real helper persisted Antigravity settings under .gemini; primary checkout refused',flush=True)
finally:
    shutil.rmtree(lab)

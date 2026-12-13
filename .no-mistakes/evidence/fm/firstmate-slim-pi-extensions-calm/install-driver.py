import os, subprocess, pathlib, shutil, json
R=pathlib.Path("/home/runkai/.no-mistakes/worktrees/6b05071b95c8/01M9RRF7VZ5840X4FK4491CWT0")
E=pathlib.Path("/home/runkai/.no-mistakes/evidence/01M9RRF7VZ5840X4FK4491CWT0")
D=R/".tools/install"
D.mkdir()
e=os.environ.copy()
for k in list(e):
    if k.startswith("FM_"): e.pop(k,None)
e.update(HOME=str(D/"user"),XDG_DATA_HOME=str(D/"xdg"),GIT_CONFIG_GLOBAL="/dev/null",GIT_CONFIG_NOSYSTEM="1")
log=[]
def run(args):
    p=subprocess.run(list(map(str,args)),cwd=R,env=e,text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
    log.append("$ "+" ".join(map(str,args))+"\n"+p.stdout+f"exit={p.returncode}\n")
    assert p.returncode==0
try:
    code=D/"xdg/firstmate"
    run(["git","clone","--quiet","--no-hardlinks",R,code])
    run(["git","-C",code,"remote","set-url","origin","https://github.com/runkaiz/firstmate-lite.git"])
    home=D/"home"
    run(["bin/fm-install.sh",home])
    run(["bin/fm-install.sh",home])
    checks={"bin_linked":(home/"bin").samefile(code/"bin"),"claude_settings_linked":(home/".claude/settings.json").samefile(code/".claude/settings.json"),"no_pi_home_resources":not (home/".pi").exists(),"no_pi_code_resources":not (code/".pi").exists(),"no_calm_skill":not os.path.lexists(code/".agents/skills/firstmate-calm"),"no_claude_calm_mod":not (code/".claude/mods/firstmate-calm").exists()}
    log.append(json.dumps(checks,indent=2)+"\n")
    assert all(checks.values())
    (E/"installation-live.txt").write_text("".join(log))
finally:
    for parent,dirs,files in os.walk(D): os.chmod(parent,0o700)
    shutil.rmtree(D)

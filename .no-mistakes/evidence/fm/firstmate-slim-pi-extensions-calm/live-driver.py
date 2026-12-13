import os, subprocess, pathlib, time, json, shutil
ROOT=pathlib.Path("/home/runkai/.no-mistakes/worktrees/6b05071b95c8/01M9RRF7VZ5840X4FK4491CWT0")
E=pathlib.Path("/home/runkai/.no-mistakes/evidence/01M9RRF7VZ5840X4FK4491CWT0")
L=ROOT/".tools/m"
ID="probe-"+str(os.getpid())
env=os.environ.copy()
for k in list(env):
    if k.startswith("FM_") or k.startswith("NO_MISTAKES") or k in ("TMUX", "TASKS_AXI_FILE", "TASKS_AXI_BACKEND", "CLAUDECODE", "PI_CODING_AGENT", "CURSOR_AGENT", "CURSOR_INVOKED_AS", "GEMINI_CLI"):
        env.pop(k,None)
env.update(FM_HOME=str(L), HOME=str(L/"user"), PI_CODING_AGENT_DIR=str(L/"pi"), TMUX_TMPDIR=str(L/"t"), TMPDIR=str(L/"tmp"), XDG_CACHE_HOME=str(L/"cache"), XDG_CONFIG_HOME=str(L/"user/.config"), PI_OFFLINE="1", DISABLE_AUTOUPDATER="1", TERM="xterm-256color", GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1")
log=open(E/"pi-worker-live.log","w",buffering=1)
def run(args, check=True, timeout=90):
    log.write("$ "+" ".join(map(str,args))+"\n")
    r=subprocess.run(list(map(str,args)),cwd=ROOT,env=env,text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=timeout)
    log.write(r.stdout+f"[exit={r.returncode}]\n")
    if check and r.returncode: raise RuntimeError(str(args))
    return r

def tm(*args,**kwargs): return run(["tmux","-L","fm-lab",*args],**kwargs)
try:
    run(["bin/fm-lab-home.sh","create",L])
    for d in ("t","tmp","user","pi","cache"): (L/d).mkdir()
    (L/"config/backend").write_text("tmux\n")
    (L/"config/worktree-allocator").write_text("git\n")
    (L/"config/git-worktree-root").write_text(str(ROOT/".tools/copies")+"\n")
    (L/"config/supervision-host-off").touch()
    (L/"config/backlog-backend").write_text("manual\n")
    (L/"state/.last-watcher-beat").touch()
    project=L/"projects/notes"; project.mkdir()
    run(["git","-C",project,"init","-q","-b","main"])
    (project/"notes.txt").write_text("Disposable Pi worker validation project.\n")
    run(["git","-C",project,"add","notes.txt"])
    run(["git","-C",project,"-c","user.name=Lab","-c","user.email=lab@example.invalid","commit","-qm","initial"])
    (L/"data/projects.md").write_text("- notes [local-only] - disposable worker test\n")
    (L/"intent").write_text("Read notes.txt and report its contents. Do not modify the project.\n")
    (L/"spec").write_text("Perform only the requested read, then return a concise report. Do not invoke a validation pipeline or publish anything.\n")
    for task in (ID, "retired"):
        run(["bin/fm-brief.sh",task,"notes","--scout","--intent-file",L/"intent","--spec-file",L/"spec"])
    tm("-f","/dev/null","new-session","-d","-s","primary","-x","120","-y","40","-c",ROOT,"bash --noprofile --norc")
    pane=tm("display-message","-p","-t","primary","#{socket_path},#{session_id},#{pane_id}").stdout.strip().split(",")
    env["TMUX"]=pane[0]+",0,"+pane[1].lstrip("$")
    env["TMUX_PANE"]=pane[2]
    r=run(["bin/fm-spawn.sh","retired",project,"--scout","--harness","pi-signed"],check=False)
    assert r.returncode!=0 and "unknown harness 'pi-signed'" in r.stdout
    assert not (L/"state/retired.meta").exists()
    (E/"retired-variant.txt").write_text(r.stdout+f"exit={r.returncode}; no task metadata created\n")
    r=run(["bin/fm-spawn.sh",ID,project,"--scout","--harness","pi"],check=False,timeout=120)
    time.sleep(4)
    initial=tm("capture-pane","-p","-t","primary:fm-"+ID,"-S","-250",check=False)
    if "Trust project folder?" in initial.stdout:
        tm("send-keys","-t","primary:fm-"+ID,"Down","Down","Enter")
        time.sleep(6)
    for f in (L/"state").glob(ID+".*"):
        if f.suffix in (".meta",".busy-state",".status"):
            log.write("STATE "+f.name+"\n"+f.read_text()+"\n")
            shutil.copyfile(f,E/("pi-"+f.name))
    windows=tm("list-windows","-a","-F","#{session_name}:#{window_name} #{pane_id} #{pane_width}x#{pane_height}").stdout
    (E/"pi-windows.txt").write_text(windows)
    target="primary:fm-"+ID
    capture=tm("capture-pane","-p","-t",target,"-S","-250",check=False)
    (E/"pi-worker-terminal.txt").write_text(capture.stdout)
    assert r.returncode==0, "spawn failed"
    assert "Trust project folder?" not in capture.stdout, "trust not cleared"
    assert "No models" in capture.stdout or "No model" in capture.stdout or "provider" in capture.stdout, "inspect worker output"
    tm("send-keys","-t",target,"-l", "! "+str(ROOT/"bin/fm-harness.sh")+" | tee "+str(L/"detected-harness"))
    tm("send-keys","-t",target,"Enter")
    for _ in range(30):
        if (L/"detected-harness").exists(): break
        time.sleep(0.2)
    assert (L/"detected-harness").read_text().strip()=="pi", "real Pi subprocess detection failed"
    capture=tm("capture-pane","-p","-t",target,"-S","-250")
    (E/"pi-worker-harness.txt").write_text(capture.stdout)
    sessions=list((L/"pi").glob("sessions/**/*.jsonl"))
    if sessions:
        run(["pi","--export",sessions[-1],E/"pi-worker-session.html"],check=False)
    run(["bin/fm-control.sh",ID,"exit"],check=False,timeout=45)
finally:
    if (L/"t"/("tmux-"+str(os.getuid()))/"fm-lab").exists():
        tm("kill-server",check=False)
    for d in (L, ROOT/".tools/copies"):
        if d.exists():
            for parent,dirs,files in os.walk(d): os.chmod(parent,0o700)
    shutil.rmtree(L,ignore_errors=True)
    shutil.rmtree(ROOT/".tools/copies",ignore_errors=True)
    log.write("Disposable lab removed.\n")
    log.close()

#!/usr/bin/env python3
"""Prueba de estudio aislada. Requiere una compilación BC_STRESS_TEST y ffmpeg."""
import argparse, datetime, json, os, re, shutil, socket, subprocess, tempfile, time
from pathlib import Path

def power():
    report = subprocess.check_output(["pmset", "-g", "batt"], text=True)
    charge = re.search(r"(\d+)%", report)
    return "AC Power" in report, int(charge[1]) if charge else 0

def validate(f, height, report, full):
    probe = json.loads(subprocess.check_output(["ffprobe", "-v", "error", "-show_streams",
        "-show_format", "-of", "json", str(f)],timeout=60))
    duration = float(probe["format"]["duration"])
    streams = probe["streams"]
    assert duration > 0 and any(s["codec_type"]=="audio" for s in streams), f
    if f.suffix!=".wav":
        assert any(s.get("height")==height and s.get("width")==height*16//9 for s in streams), f
    if full:
        subprocess.run(["ffmpeg","-nostdin","-v","error","-xerror","-threads","3","-i",str(f),
            "-map","0","-f","null","-"],check=True,timeout=max(45,duration*2))
    record = dict(file=f.parent.name+"/"+f.name,seconds=duration,decoded=full,
        streams=[{k:t.get(k) for k in ("codec_name","width","height","nb_frames","duration")} for t in streams])
    with report.open("a") as file:
        file.write(json.dumps(record,ensure_ascii=False)+"\n")
    return duration

def run():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app",type=Path)
    parser.add_argument("report",type=Path)
    parser.add_argument("--seconds",type=int,default=330)
    parser.add_argument("--height",type=int,choices=(1080,2160),default=1080)
    parser.add_argument("--language",choices=("es","en"),default="es")
    parser.add_argument("--iso",action="store_true")
    parser.add_argument("--diagnostics",action="store_true")
    parser.add_argument("--rtmp",action="store_true")
    args=parser.parse_args()
    os.umask(0o077)
    exe=args.app.resolve()/"Contents/MacOS/MesaRealizacion"
    if b"--qa-studio" not in exe.read_bytes() or not 1<=args.seconds<=43200:
        parser.error("Compilación o duración no válidas")
    if not all(shutil.which(k) for k in ("ffmpeg","ffprobe","pmset")):
        parser.error("Faltan FFmpeg o pmset")
    long=args.seconds>1200
    def stop():
        plugged,charge=power()
        return (not plugged and (long or charge<40)) or shutil.disk_usage("/private/tmp").free<30*1024**3
    if stop(): parser.error("Falta alimentación eléctrica o espacio libre")
    args.report.mkdir(exist_ok=False,parents=True)
    report=args.report.resolve()
    root=Path(tempfile.mkdtemp(dir="/private/tmp",prefix="bc-studio-"))
    home=root/"isolated-qa"
    (home/"Movies").mkdir(parents=True)
    (home/"QA_ONLY").touch()
    print("Prueba temporal",root,flush=True)
    subprocess.run(["ffmpeg","-v","error","-nostdin","-f","lavfi","-i","testsrc2=size=640x360:rate=30000/1001",
        "-f","lavfi","-i","sine=frequency=440:sample_rate=48000","-t","10","-af","volume=0.1","-c:v","libx264",
        "-preset","ultrafast","-pix_fmt","yuv420p","-c:a","aac","-ac","2",str(home/"signal.mp4")],check=True)
    receiver=None
    port=0
    seconds={}
    completed=set()
    def audit(f,rate,full=True):
        if f in completed: return
        val=validate(f,rate,report/"archivos.jsonl",full)
        seconds[f.parent.name]=seconds.get(f.parent.name,0)+val
        completed.add(f)
        if long: f.unlink()
    proc=None
    try:
        if args.rtmp:
            with socket.socket() as sock:
                sock.bind(("127.0.0.1",0))
                port=sock.getsockname()[1]
            path="rtmp://127.0.0.1:%d/live/qa"%port
            with (report/"receptor.log").open("w") as log:
                # Fragment the local receiver too, so a long run stays bounded.
                receiver=subprocess.Popen(["ffmpeg","-v","error","-nostdin","-listen","1","-i",path,
                    "-c","copy","-f","segment","-segment_time","300","-reset_timestamps","1",
                    str(root/"rtmp-%04d.flv")],stderr=log)
            time.sleep(.6)
        env=dict(os.environ,HOME=str(home),CFFIXED_USER_HOME=str(home),QA_HEIGHT=str(args.height),
            QA_SECONDS=str(args.seconds),QA_ISO=str(int(args.iso)),QA_PORT=str(port),
            QA_DIAG=str(int(args.diagnostics)))
        start=time.monotonic()
        with (report/"motor.log").open("w") as log:
            proc=subprocess.Popen([str(exe),"--qa-studio","-BCProInterfaceLanguage",args.language],
                env=env,cwd=home,stdout=log,stderr=subprocess.STDOUT)
        print(datetime.datetime.now().isoformat(),proc.pid,flush=True)
        def parts(final):
            for path in sorted((home/"Movies").glob("*/*")):
                files=sorted(f for f in path.glob("*") if f.suffix in (".wav",".mp4"))
                for f in files if final else files[:-1]: audit(f,args.height,not long or int(f.stem)%12==1)
            files=sorted(root.glob("rtmp-*.flv"))
            for f in files if final else files[:-1]: audit(f,1080,not long or f.name.endswith("0000.flv"))
        while proc.poll() is None:
            if stop() or (report/"STOP").exists() or time.monotonic()-start>args.seconds+150:
                (home/"STOP").touch()
                break
            if long: parts(False)
            try: proc.wait(timeout=5)
            except subprocess.TimeoutExpired: pass
        code=proc.wait(timeout=45)
        if receiver: receiver.wait(timeout=20)
        if code: raise RuntimeError("Motor terminó con código %s"%code)
        if args.diagnostics:
            shutil.copyfile(home/"panel.png",report/"panel.png")
            sample=validate(home/"check.mp4",1080,report/"archivos.jsonl",True)
            if not 4.5<=sample<=6: raise ValueError("Duración de ensayo inesperada")
        parts(True)
        print(seconds,flush=True)
        if (len(seconds)!=1+3*args.iso+args.rtmp or
            any(abs(t-args.seconds)>max(2,args.seconds*.002) for t in seconds.values())):
            raise ValueError("Duración o número de salidas inesperado")
        text=(report/"motor.log").read_text(errors="replace")
        (report/"metricas.txt").write_text("\n".join(x for x in text.splitlines() if x.startswith(
           ("PROFILE","GUARDS","QA ","DIAG ","END ","INF Output '","ERR ")))+"\n")
        (report/"resultado.json").write_text(json.dumps(dict(requested=args.seconds,totals=seconds,
            temporary_media_removed=True),ensure_ascii=False,indent=2))
        shutil.rmtree(root)
    finally:
        if proc and proc.poll() is None:
            (home/"STOP").touch()
            try: proc.wait(timeout=30)
            except subprocess.TimeoutExpired: proc.terminate()
        if receiver and receiver.poll() is None: receiver.terminate()

if __name__=="__main__": run()

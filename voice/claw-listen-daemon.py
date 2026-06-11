#!/usr/bin/env python3
# claw-listen-daemon.py — MODO ESCUCHA CONTINUA, unificado con claw-talk/clawbar.
# v2: CAPTURA y PROCESO desacoplados (hilo de captura + worker con COLA) → te sigue escuchando
# mientras Jarvis piensa, y ENCOLA lo que digas. Detector de voz mejorado (onset/debounce +
# ratio sobre piso de ruido) para distinguir RUIDO de VOZ antes de mandar a Whisper. Mutea el mic
# mientras Jarvis habla (evita oírse a sí mismo). Todo LOCAL (Whisper+Kokoro en la 2060), cero gasto.
import os, sys, time, wave, subprocess, array, json, tempfile, pathlib, re, threading, queue, urllib.request

XDG = os.environ.get("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}")
def load_env():
    for p in ("/datos/claw-voice/clawbar.env", os.path.expanduser("~/.config/clawbar/clawbar.env")):
        if os.path.exists(p):
            for ln in open(p):
                m=re.match(r'\s*(?:export\s+)?([A-Z_]+)=(.*)', ln)
                if m:
                    val=re.sub(r'\s+#.*$','',m.group(2)).strip().strip('"').strip("'")
                    if val: os.environ.setdefault(m.group(1), val)
            break
load_env()

AUDIO_CTR = os.environ.get("AUDIO_CTR","claw-audio"); AUDIO_PORT=os.environ.get("AUDIO_PORT","8000")
def audio_base():
    try:
        ip=subprocess.run(["docker","inspect","-f","{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}",AUDIO_CTR],
            capture_output=True,text=True,timeout=5).stdout.split()
        if ip: return f"{ip[0]}:{AUDIO_PORT}"
    except Exception: pass
    return os.environ.get("VOZ_SPEACHES","172.24.0.2:8000")
A=audio_base()
STT_MODEL=os.environ.get("STT_MODEL","deepdml/faster-whisper-large-v3-turbo-ct2")
TTS_MODEL=os.environ.get("TTS_MODEL","speaches-ai/Kokoro-82M-v1.0-ONNX-fp16")
VOICE=os.environ.get("VOICE","ef_dora"); LANG=os.environ.get("LANG_STT","es")
CLAW_CTR=os.environ.get("CLAW_CTR","claw"); AGENT=os.environ.get("AGENT","main")
SESSION=os.environ.get("SESSION","desktop-voice")
SIGNAL=os.environ.get("CLAWBAR_WAYBAR_SIGNAL","8")
STATE_FILE=pathlib.Path(os.environ.get("CLAWBAR_STATE_FILE", f"{XDG}/clawbar.state"))
PAUSE_FLAG=pathlib.Path(os.path.expanduser("~/.config/clawbar/listen-paused")); PAUSE_FLAG.parent.mkdir(parents=True,exist_ok=True)
RATE=16000; FRAME_MS=20; FRAME=int(RATE*FRAME_MS/1000)*2
SIL_HANG=float(os.environ.get("VAD_SILENCE_MS","900"))/1000.0
MIN_UTT =float(os.environ.get("VAD_MIN_SPEECH_MS","350"))/1000.0
GAIN  =float(os.environ.get("VOZ_GAIN","2.2"))
THRESH=int(os.environ.get("VOZ_THRESH","260"))
NMULT =float(os.environ.get("VOZ_NOISE_MULT","1.6"))
ONSET =int(os.environ.get("VOZ_ONSET","4"))        # frames de voz seguidos para ARRANCAR (anti-ruido/click)
COOLDOWN=float(os.environ.get("VOZ_COOLDOWN","0.4"))# pausa tras hablar (no captar la cola del TTS)
MIC   =os.environ.get("MIC_TARGET","")

def rms_of(c):
    a=array.array("h"); a.frombytes(c)
    return int((sum(x*x for x in a)/len(a))**0.5) if len(a) else 0
def amplify(c,g):
    if g==1.0: return c
    a=array.array("h"); a.frombytes(c)
    for i in range(len(a)):
        v=int(a[i]*g); a[i]=32767 if v>32767 else (-32768 if v<-32768 else v)
    return a.tobytes()
def log(*a): print(*a,file=sys.stderr,flush=True)
def notify(t,b=""):
    try: subprocess.run(["notify-send","-a","Claw","-t","6000","-i","audio-input-microphone",t,b],timeout=3)
    except Exception: pass
_last=[None]
def set_state(s):
    if s==_last[0]: return
    _last[0]=s
    try: STATE_FILE.write_text(s)
    except Exception: pass
    try: subprocess.run(["pkill",f"-RTMIN+{SIGNAL}","waybar"],timeout=1)
    except Exception: pass
def stt(w):
    try:
        r=subprocess.run(["curl","-s","-m","30",f"http://{A}/v1/audio/transcriptions","-F",f"file=@{w}",
            "-F",f"model={STT_MODEL}","-F",f"language={LANG}","-F","vad_filter=true","-F","response_format=json"],
            capture_output=True,text=True,timeout=35)
        return json.loads(r.stdout).get("text","").strip()
    except Exception as e: log("[stt]",e); return ""
def think(text):
    try:
        r=subprocess.run(["docker","exec",CLAW_CTR,"openclaw","agent","--agent",AGENT,
            "--session-key",f"agent:{AGENT}:{SESSION}","--json","-m",text],capture_output=True,text=True,timeout=180)
        return json.loads(r.stdout)["result"]["payloads"][0]["text"].strip()
    except Exception as e: log("[think]",e); return ""
def speakable(t):
    # Convierte un reply pensado para TEXTO en algo natural para el OÍDO (Kokoro es malo con símbolos).
    t=re.sub(r'```[\s\S]*?```',' . te lo dejé escrito. ',t)      # bloques de código
    t=re.sub(r'`([^`]*)`',r'\1',t)                                 # inline code: quitar backticks
    t=re.sub(r'\[([^\]]+)\]\((https?://[^)]+)\)',r'\1',t)          # [texto](url) -> texto
    t=re.sub(r'https?://\S+',' el enlace ',t)                      # urls sueltas
    t=re.sub(r'(\*\*|__|\*|_|~~)','',t)                            # bold/italic/strike
    t=re.sub(r'^\s*[#>\-•]+\s*','',t,flags=re.M)                   # headers/bullets
    t=t.replace('&',' y ').replace('%',' por ciento').replace('#',' número ')
    t=re.sub(r'[\U0001F000-\U0001FAFF☀-➿←-⇿⬀-⯿]','',t)  # emojis/flechas
    t=re.sub(r'[`*_>|<>{}]',' ',t)                                 # símbolos sueltos que sobran
    t=re.sub(r'\s+',' ',t).strip()
    return t
def speak(text):
    clean=speakable(text)
    short=" ".join(clean.split(". ")[:3])[:450]
    try:
        w=tempfile.mktemp(suffix=".wav")
        subprocess.run(["curl","-s","-m","30",f"http://{A}/v1/audio/speech","-H","Content-Type: application/json",
            "-d",json.dumps({"model":TTS_MODEL,"input":short,"voice":VOICE,"response_format":"wav"}),"-o",w],timeout=35)
        if os.path.getsize(w)>200 and open(w,'rb').read(1)!=b'{': subprocess.run(["paplay",w],timeout=60)
        os.remove(w)
    except Exception as e: log("[tts]",e)
def wav_of(frames,p):
    with wave.open(p,"wb") as f: f.setnchannels(1);f.setsampwidth(2);f.setframerate(RATE);f.writeframes(b"".join(frames))

# --- FILTRO de relevancia: ¿esto va dirigido a Jarvis o es habla suelta (perros/otros/ruido)? ---
GATE=os.environ.get("VOZ_GATE","on")
GATE_MODEL=os.environ.get("VOZ_GATE_MODEL","qwen3:14b")   # modelo general (entiende contexto social)
OLLAMA=os.environ.get("OLLAMA_URL","http://127.0.0.1:11434")
GATE_WINDOW=float(os.environ.get("VOZ_GATE_WINDOW","300"))  # 5 min: una conversación con Jarvis sigue "activa" aunque haya pausas largas
last_reply=[""]; last_ts=[0.0]
# trato claramente interpersonal (a la esposa) → SUELTO al instante, aunque sea conversación activa
WIFE_MARKERS=re.compile(r'\b(mi amor|mi vida|amorcito|amorci|mija|mijo|cari[ñn]o|gordis|gorda|reina|bebé|cómo te fue|cómo amaneciste|cuéntame qué hiciste|siéntate y)\b', re.I)
def is_for_jarvis(text):
    if GATE!="on": return True
    low=text.lower()
    if "jarvis" in low or "claw" in low: return True           # te nombró → pasa directo
    if WIFE_MARKERS.search(text): return False                 # trato a la esposa → SUELTO directo (cero latencia)
    # SIEMPRE evalúa (aún en conversación activa) para no meterse cuando le habla a su esposa.
    activa=(time.time()-last_ts[0]) < GATE_WINDOW
    reply=last_reply[0][:160]
    if activa:
        ctx=(f'Jarvis venía conversando con Steven (último de Jarvis: "{reply}"). El mensaje PUEDE ser un follow-up. '
             "PERO la esposa de Steven está en casa y a veces él se voltea a hablar con ELLA en medio de la charla.")
        bias=("Si continúa el tema con Jarvis, o es un pedido/pregunta/reporte, o es técnico/operativo → DIRIGIDO. "
              "Si le habla a su esposa (le pregunta cómo le fue, le cuenta algo a ELLA, charla personal de dos, "
              "logística doméstica, ida y vuelta entre dos personas) → SUELTO. Ante la duda en conversación activa, DIRIGIDO.")
    else:
        ctx="Steven NO viene hablando con Jarvis hace rato."
        bias=("DIRIGIDO solo si arranca un pedido/pregunta/tema claro para el asistente (técnico, operativo, agenda, "
              "correos, recordatorios, infra). Si no lo nombra ni pide nada, probablemente le habla a otra persona → SUELTO.")
    prompt=("Un asistente de voz (Jarvis) escucha el micrófono en casa de Steven (vive con su esposa y perros). "
            "Decidí si el mensaje es para Jarvis o es charla con otra persona.\n"
            f"{ctx}\n{bias}\n"
            f'Mensaje: "{text}"\n'
            "Respondé solo: DIRIGIDO o SUELTO. /no_think")
    try:
        body=json.dumps({"model":GATE_MODEL,"prompt":prompt,"stream":False,"think":False,"options":{"temperature":0,"num_predict":6}}).encode()
        req=urllib.request.Request(OLLAMA+"/api/generate",data=body,headers={"Content-Type":"application/json"})
        with urllib.request.urlopen(req,timeout=30) as r:
            ans=json.loads(r.read()).get("response","").strip().upper()
        return "SUELTO" not in ans       # DIRIGIDO o ambiguo → True (no ignorar a Steven)
    except Exception as e:
        log("[gate]",e); return True     # si el filtro falla, NO bloquear

HALU={"gracias por ver el video","gracias por ver","subtítulos realizados por la comunidad de amara.org",
      "subtitulado por la comunidad de amara.org","¡gracias!","gracias",".","you","subscríbete","suscríbete al canal"}
LOOK=("mira","mirá","fijate","fíjate","que ves","qué ves","captura","pantalla","screenshot","el monitor","la imagen","esta pantalla")
NUMS={"uno":"1","dos":"2","tres":"3","cuatro":"4","cinco":"5","seis":"6"}

q=queue.Queue(maxsize=8)
speaking=threading.Event()   # TTS sonando → mutea captura
busy=threading.Event()       # worker procesando → dueño del indicador

def worker():
    while True:
        wavp=q.get()
        busy.set()
        try:
            set_state("transcribing"); text=stt(wavp)
            try: os.remove(wavp)
            except Exception: pass
            low=text.lower().strip(" .¡!¿?")
            if text and len(text)>=2 and any(c.isalpha() for c in text) and low not in HALU:
                log("🗣",text); notify("🗣 vos",text)
                if any(k in low for k in LOOK):
                    set_state("looking")
                    m=re.search(r'monitor\s+(\d|uno|dos|tres|cuatro|cinco|seis)', low)
                    mon=NUMS.get(m.group(1),m.group(1)) if m else ""
                    speaking.set()
                    try: subprocess.run(["/datos/claw-voice/claw-ver", mon, "--", text], timeout=120)
                    except Exception as e: log("[ver]",e)
                    finally: speaking.clear()
                elif not is_for_jarvis(text):
                    log("[suelto, no era para Jarvis]", text[:60])
                    notify("🔇 (no era para mí)", text[:80])
                else:
                    set_state("thinking"); reply=think(text)
                    if reply:
                        log("🛰",reply); notify("💬 Claw",reply[:240]); last_reply[0]=reply; last_ts[0]=time.time()
                        set_state("speaking"); speaking.set()
                        try: speak(reply)
                        finally: speaking.clear()
        finally:
            time.sleep(COOLDOWN)
            if q.empty(): set_state("idle" if PAUSE_FLAG.exists() else "listening")
            busy.clear(); q.task_done()

def main():
    think("(Modo VOZ continuo: tus respuestas se LEEN EN VOZ ALTA. Escribí para el OÍDO, no para la pantalla: "
          "1-2 frases cortas y naturales; NADA de markdown (** ` # -), NADA de emojis, NADA de URLs/links ni "
          "código/comandos dictados. Si hay un link, código o algo técnico, decí 'te lo mando por Telegram/correo' "
          "o describilo en palabras, NO lo deletreés. Hablá como una persona, no como un documento.)")
    log(f"[claw-listen] escuchando (audio {A}, voz {VOICE}, sesión {SESSION}) — cola+worker, onset {ONSET}")
    notify("🎙 Escucha continua activa","Te sigo escuchando aunque piense. Pausá con el panel o Super+V.")
    threading.Thread(target=worker, daemon=True).start()
    rec_cmd=["parecord","--rate",str(RATE),"--channels","1","--format","s16le","--raw"]
    if MIC: rec_cmd[1:1]=["--device",MIC]
    rec=subprocess.Popen(rec_cmd,stdout=subprocess.PIPE)
    noise=300; voiced=0; buf=[]; sil=0.0; spoke=0.0; active=False
    try:
        while True:
            chunk=rec.stdout.read(FRAME)
            if not chunk or len(chunk)<FRAME: continue
            if PAUSE_FLAG.exists():
                if not busy.is_set(): set_state("idle")
                active=False; buf=[]; voiced=0; time.sleep(0.05); continue
            if speaking.is_set():     # Jarvis hablando → no captures (anti-eco)
                active=False; buf=[]; voiced=0; continue
            if not busy.is_set(): set_state("listening")
            chunk=amplify(chunk,GAIN); rms=rms_of(chunk); thr=max(THRESH,int(noise*NMULT))
            if rms>thr:
                voiced+=1
                if not active:
                    if voiced>=ONSET: active=True; buf=[]; spoke=0.0   # onset: arranca solo con voz sostenida
                    else: continue
                buf.append(chunk); sil=0.0; spoke+=FRAME_MS/1000
            else:
                voiced=0
                noise=int(noise*0.95+rms*0.05)
                if active:
                    buf.append(chunk); sil+=FRAME_MS/1000
                    if sil>=SIL_HANG:
                        active=False
                        if spoke>=MIN_UTT:
                            w=tempfile.mktemp(suffix=".wav"); wav_of(buf,w)
                            try: q.put_nowait(w)          # ENCOLA (no bloquea la captura)
                            except queue.Full: os.remove(w); log("[cola llena, descarto]")
                        buf=[]
    except KeyboardInterrupt: pass
    finally:
        set_state("idle"); rec.terminate()

if __name__=="__main__": main()

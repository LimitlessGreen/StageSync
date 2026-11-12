"""KI-Geräusche für „In 80 Tagen um die Welt“ auf Kaggle (GPU T4).

MODEL = "small-sfx"  Stable Audio 3 Small SFX (Mai 2026, für Geräusche gebaut, bis 120 s) – Standard
        "medium"     Stable Audio 3 Medium (bis 380 s, braucht Flash Attention 2 – auf Kaggle nicht eingerichtet)
        "sao1"       Stable Audio Open 1.0 (älter, max. 47 s) als Rückfall
Erzeugt je Prompt mehrere Varianten nach /kaggle/working/out/<id>_<n>.wav plus manifest.json.
Abholen und Importieren: tools/ai_sounds.sh pull
Zugang: alle Modelle sind auf Hugging Face zugangsbeschränkt → Lizenz auf der Modellseite annehmen
(stabilityai/stable-audio-3-small-sfx bzw. stabilityai/stable-audio-open-1.0), Token als privates Kaggle-Dataset
„hf-token“ (Datei hf_token.txt) oder als Kaggle-Secret HF_TOKEN.
"""
import glob, json, os, subprocess, sys, zlib

MODEL = "small-sfx"

# id, Modus in der Bibliothek, Sekunden, Prompt (englisch, konkret, Epoche ~1872: kein Motor, kein Verkehr)
PROMPTS = [
    ("hafen_kai", "loop", 45, "Busy 19th century harbour quay ambience, wooden ships creaking at moorings, ropes, distant shouting dock workers, water lapping against stone, seagulls far away, field recording, no music, no engines"),
    ("dampfer_maschinenraum", "loop", 45, "Inside a paddle steamer engine room, slow heavy steam engine pistons thumping rhythmically, hissing steam, metal clanking, low rumble, field recording, no music"),
    ("schaufelrad", "loop", 40, "Paddle wheel of a steamboat churning through water, rhythmic splashing, steady, close perspective, field recording, no music, no voices"),
    ("offene_see_wind", "loop", 45, "Open sea aboard a wooden sailing ship, wind in the rigging, sails flapping, hull creaking, waves against the bow, field recording, no music, no voices"),
    ("salon_gemurmel", "loop", 45, "Victorian gentlemen's club dining room, quiet murmur of male voices, cutlery and porcelain clinking, fireplace crackling, large wood panelled room, no music"),
    ("bahnhof_halle", "loop", 45, "Large 19th century railway station hall with iron and glass roof, echoing footsteps, distant crowd, steam hissing from an idle locomotive, porters calling, no announcements, no music"),
    ("basar_indien", "loop", 45, "Crowded Indian bazaar street in the 19th century, many voices bargaining, hand bells, cart wheels on dirt, cows, no engines, no cars, no music"),
    ("dschungel_nacht", "loop", 45, "Indian jungle at night, crickets and cicadas, distant animal calls, soft wind in leaves, field recording, no music"),
    ("elefant", "oneshot", 8, "Single elephant trumpeting loudly, close, outdoor, no background"),
    ("pferdekutsche", "loop", 30, "Horse-drawn carriage driving on cobblestones, hooves clopping, wooden wheels rattling, harness jingling, steady pace, no voices, no music"),
    ("praerie_wind", "loop", 45, "Wide open American prairie, steady wind through tall grass, a telegraph wire humming faintly, very sparse, no music, no voices"),
    ("telegraf", "oneshot", 10, "Old telegraph key clicking morse code, mechanical sounder, close microphone, quiet room"),
    ("schiffsglocke", "oneshot", 6, "Single brass ship's bell struck twice, clear ringing decay, outdoor, no background"),
    ("nebelhorn_dampfer", "oneshot", 10, "Deep steamship whistle blast, long single tone, distant echo over water, no background"),
    ("kaminfeuer", "loop", 30, "Fireplace crackling in a quiet room, wood fire, close, no music, no voices"),
    ("schneesturm", "loop", 45, "Blizzard on an open plain, howling wind gusts, blowing snow, no music, no voices"),
]
VARIANTS = 3
NEGATIVE = "music, melody, singing, car, engine, traffic, electronic, synthesizer, low quality, distortion"
STEPS = 100


token = os.environ.get("HF_TOKEN")
for f in glob.glob("/kaggle/input/**/hf_token.txt", recursive=True):
    token = open(f).read().strip()
if not token:
    try:
        from kaggle_secrets import UserSecretsClient
        token = UserSecretsClient().get_secret("HF_TOKEN")
    except Exception:
        pass
if not token:
    sys.exit("Kein Hugging-Face-Token gefunden (Dataset hf-token/hf_token.txt oder Secret HF_TOKEN)")
os.environ["HF_TOKEN"] = token

pip = lambda *a: subprocess.run([sys.executable, "-m", "pip", "install", "-q", *a], check=True)
SA3 = "/kaggle/working/sa3"
if MODEL != "sao1" and os.environ.get("SA3_INNER") != "1":
    # Stable Audio 3 verträgt sich nicht mit den vorinstallierten Kaggle-Paketen → eigene Umgebung mit den
    # festgeschriebenen Versionen der Bibliothek (uv sync), darin läuft dieses Skript ein zweites Mal.
    pip("uv")
    subprocess.run(["git", "clone", "--depth", "1", "https://github.com/Stability-AI/stable-audio-3", SA3], check=True)
    subprocess.run([sys.executable, "-m", "uv", "sync"], cwd=SA3, check=True)
    subprocess.run([sys.executable, "-m", "uv", "pip", "install", "--python", SA3 + "/.venv/bin/python", "soundfile", "numpy"], cwd=SA3, check=True)
    rc = subprocess.run([SA3 + "/.venv/bin/python", os.path.abspath(globals().get("__file__", "/kaggle/src/script.py"))], env={**os.environ, "SA3_INNER": "1"}).returncode
    import shutil
    shutil.rmtree(SA3, ignore_errors=True)        # nur die Ergebnisse als Ausgabe behalten
    sys.exit(rc)
if MODEL == "sao1":
    pip("soundfile", "huggingface_hub")
import numpy as np
import soundfile as sf
import torch
from huggingface_hub import login
login(token=token)
OUT = "/kaggle/working/out"
os.makedirs(OUT, exist_ok=True)


def save(path, audio, sr):
    """Tensor/Array in beliebiger Form ([B,C,T], [C,T], [T,C], [T]) als WAV schreiben."""
    if isinstance(audio, (list, tuple)):
        audio = audio[0]
    for attr in ("audio", "audios", "waveform"):
        if hasattr(audio, attr):
            audio = getattr(audio, attr)
    if hasattr(audio, "detach"):
        audio = audio.detach().float().cpu().numpy()
    x = np.asarray(audio, dtype=np.float32)
    while x.ndim > 2:
        x = x[0]
    if x.ndim == 2 and x.shape[0] < x.shape[1]:
        x = x.T                                   # -> [T, C]
    peak = np.abs(x).max()
    if peak > 1:
        x = x / peak
    sf.write(path, x, int(sr), subtype="PCM_16")


if MODEL == "sao1":
    pip("diffusers>=0.30", "transformers", "accelerate", "torchsde")
    from diffusers import StableAudioPipeline
    pipe = StableAudioPipeline.from_pretrained("stabilityai/stable-audio-open-1.0", torch_dtype=torch.float16, token=token).to("cuda")
    sr = pipe.vae.sampling_rate

    def generate(prompt, secs, seed):
        gen = torch.Generator("cuda").manual_seed(seed)
        return pipe(prompt, negative_prompt=NEGATIVE, num_inference_steps=STEPS, audio_end_in_s=float(min(secs, 47)),
                    generator=gen).audios[0]
else:
    from stable_audio_3 import StableAudioModel
    model = StableAudioModel.from_pretrained(MODEL)
    sr = model.model.sample_rate
    print("Abtastrate:", sr, flush=True)

    def generate(prompt, secs, seed):      # destilliertes Modell: 8 Schritte, cfg 1.0 (Vorgabe der Bibliothek)
        return model.generate(prompt=prompt, duration=float(secs), seed=int(seed % 99999))

manifest = []
for sid, mode, secs, prompt in PROMPTS:
    for i in range(VARIANTS):
        name = f"{sid}_{i + 1}.wav"
        save(f"{OUT}/{name}", generate(prompt, secs, zlib.crc32(sid.encode()) + i), sr)
        manifest.append({"file": name, "id": sid, "variant": i + 1, "mode": mode, "seconds": secs, "prompt": prompt, "model": MODEL})
        json.dump(manifest, open(f"{OUT}/manifest.json", "w"), indent=1, ensure_ascii=False)   # nach jedem Stück sichern
    print(f"{sid}: {VARIANTS} Varianten, {secs} s", flush=True)

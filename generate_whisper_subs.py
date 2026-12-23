"""


generate_whisper_subs.py â€” GÃ©nÃ©ration automatique de sous-titres SDH via Whisper (GPU)


========================================================================================


Lance ce script une fois pour tout transcrire (films + sÃ©ries) via faster-whisper


sur le GPU. Les fichiers .vtt sont enregistrÃ©s dans D:\\Sous-titres\\ avec la mÃªme


arborescence que le NAS.





Usage :


    python generate_whisper_subs.py                   # tout


    python generate_whisper_subs.py --model large-v3  # autre modÃ¨le


    python generate_whisper_subs.py --lang fr         # autre langue


    python generate_whisper_subs.py --resume          # sauter les dÃ©jÃ  faits (dÃ©faut)


    python generate_whisper_subs.py --force           # refaire mÃªme si dÃ©jÃ  prÃ©sents


    python generate_whisper_subs.py --test 1          # 1 film seulement (test)


"""





import argparse


import io


import os


from app.core import hidden_subprocess as subprocess


import sys


import tempfile


import time


from datetime import timedelta


from pathlib import Path





# Force la console Windows en UTF-8 (évite l'affichage Ã©, Ã  etc. dans PowerShell)


if sys.platform == "win32":


    os.system("chcp 65001 > nul")


    sys.stdout = io.TextIOWrapper(sys.stdout.buffer, encoding="utf-8", errors="replace", line_buffering=True)


    sys.stderr = io.TextIOWrapper(sys.stderr.buffer, encoding="utf-8", errors="replace", line_buffering=True)





# â”€â”€ Configuration â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€





NAS_IP = "MON-SERVEUR"


NAS_USER = "utilisateur"


from app.core.api_keys import nas_password  # mot de passe : CV_NAS_PASS ou personal_keys.py, jamais dans le code





FILM_SHARES: list[str] = []


SERIES_SHARES: list[str] = []





VIDEO_EXTS = {".mkv", ".mp4", ".avi", ".mov", ".m4v", ".ts", ".m2ts"}





# Racine de destination sur G:\


G_ROOT = Path(r"D:\Sous-titres")





# Langue whisper et suffixe des fichiers gÃ©nÃ©rÃ©s


LANG = "fr"


FILE_SUFFIX = ".fr.sdh.vtt"





# ModÃ¨le faster-whisper (large-v3 = meilleure qualitÃ©)


DEFAULT_MODEL = "large-v3"





LOG_FILE = G_ROOT / "generation.log"





# â”€â”€ Helpers â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€





def _connect_share(share: str) -> bool:


    """Monte un partage NAS."""


    password = nas_password()


    if not password:


        return Path(share).exists()  # rien de configuré : pas de net use (avertissement au journal)


    try:


        r = subprocess.run(


            ["net", "use", share, password, f"/user:{NAS_USER}", "/persistent:no"],


            capture_output=True, encoding="cp850", timeout=20,


        )


        if r.returncode == 0:


            return True


        combined = (r.stdout + r.stderr).lower()


        if "1219" in combined or "déjà" in combined or "already" in combined:


            return Path(share).exists()


    except Exception:


        pass


    return Path(share).exists()








def _vtt_path(video_path: Path) -> Path:


    r"""


    Calcule le chemin de sortie D:\Sous-titres\... pour un fichier vidéo NAS.


    \\192.168.1.50\Films\2015\Movie.mkv → D:\Sous-titres\Films\2015\Movie.fr.sdh.vtt


    """


    # Sur Windows, drive = '\\\\192.168.1.50\\Films' (serveur + share)


    # anchor = '\\\\192.168.1.50\\Films\\' (root UNC)


    drive = video_path.drive  # '\\\\192.168.1.50\\Films'


    if drive:


        share_name = drive.rstrip('\\').rsplit('\\', 1)[-1]  # 'Films', 'Series1', etc.


        rel = video_path.relative_to(video_path.anchor)  # '2015\\Movie.mkv'


        out = G_ROOT / share_name / rel.parent / (rel.stem + FILE_SUFFIX)


    else:


        out = G_ROOT / (video_path.stem + FILE_SUFFIX)


    return out








def _fmt_time(seconds: float) -> str:


    h = int(seconds // 3600)


    m = int((seconds % 3600) // 60)


    s = seconds % 60


    if h:


        return f"{h:02d}:{m:02d}:{s:06.3f}"


    return f"{m:02d}:{s:06.3f}"








def _seg_to_vtt(segments) -> str:


    """Convertit les segments faster-whisper en texte WebVTT."""


    lines = ["WEBVTT", ""]


    for i, seg in enumerate(segments, 1):


        start = _fmt_time(max(0.0, seg.start))


        end   = _fmt_time(max(0.0, seg.end))


        text  = seg.text.strip()


        if not text:


            continue


        lines.append(str(i))


        lines.append(f"{start} --> {end}")


        lines.append(text)


        lines.append("")


    return "\n".join(lines)








def _log(msg: str, logf=None):


    ts = time.strftime("%H:%M:%S")


    line = f"[{ts}] {msg}"


    print(line, flush=True)


    if logf:


        logf.write(line + "\n")


        logf.flush()








# ── Scan des fichiers ─────────────────────────────────────────────────────────





def collect_videos(shares: list[str]) -> list[Path]:


    videos = []


    for share in shares:


        p = Path(share)


        if not p.exists():


            print(f"  ⚠  Inaccessible : {share}")


            continue


        for f in sorted(p.rglob("*")):


            if f.suffix.lower() in VIDEO_EXTS:


                videos.append(f)


    return videos








# ── Transcription ─────────────────────────────────────────────────────────────







# -- Transcription ------------------------------------------------------------



# Reference mutable [model, model_name, label]

# transcribe() peut la remplacer automatiquement en cas d'erreur CUDA/cuBLAS.

_model_ref: list = []





def _do_transcribe(model, tmp_path, lang):

    """Appelle model.transcribe et materialise le generateur."""

    segments, info = model.transcribe(

        str(tmp_path),

        language=lang,

        task="transcribe",

        vad_filter=True,

        vad_parameters={"min_silence_duration_ms": 500},

        initial_prompt=(

            "Sous-titres complets en francais. "

            "Inclure les dialogues, la musique et les effets sonores importants."

        ),

        beam_size=5,

        word_timestamps=False,

    )

    return list(segments), info






# -- Transcription ------------------------------------------------------------

# Reference mutable [model, model_name, label]
# transcribe() peut la remplacer automatiquement en cas d'erreur CUDA/cuBLAS.
_model_ref: list = []


def _do_transcribe(model, tmp_path, lang):
    """Appelle model.transcribe et materialise le generateur."""
    segments, info = model.transcribe(
        str(tmp_path),
        language=lang,
        task="transcribe",
        vad_filter=True,
        vad_parameters={"min_silence_duration_ms": 500},
        initial_prompt=(
            "Sous-titres complets en francais. "
            "Inclure les dialogues, la musique et les effets sonores importants."
        ),
        beam_size=5,
        word_timestamps=False,
    )
    return list(segments), info


def transcribe(video, logf) -> bool:
    """
    Extrait l'audio avec ffmpeg, transcrit avec faster-whisper, ecrit le .vtt.
    Si le GPU echoue (cuBLAS / CUDA), bascule automatiquement en CPU.
    Retourne True si succes.
    """
    import time as _time
    from app.core import hidden_subprocess as _sp
    import tempfile as _tf
    from pathlib import Path as _P

    out_vtt = _vtt_path(video)
    out_vtt.parent.mkdir(parents=True, exist_ok=True)

    with _tf.NamedTemporaryFile(suffix=".wav", delete=False) as tmp:
        tmp_path = _P(tmp.name)

    try:
        _log(f"  -> Extraction audio : {video.name}", logf)
        extract = _sp.run(
            ["ffmpeg", "-loglevel", "quiet", "-y",
             "-i", str(video), "-vn",
             "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", str(tmp_path)],
            capture_output=True, timeout=600,
        )
        if extract.returncode != 0:
            _log(f"  [ERR] ffmpeg code {extract.returncode}", logf)
            return False

        label   = _model_ref[2] if _model_ref else "?"
        size_mb = video.stat().st_size // 1_000_000
        _log(f"  -> Transcription {label} ({size_mb} Mo)...", logf)
        t0 = _time.time()

        try:
            seg_list, info = _do_transcribe(_model_ref[0], tmp_path, LANG)
        except Exception as exc:
            exc_str = str(exc).lower()
            is_gpu_err = any(x in exc_str for x in
                             ["cublas", "cuda", "cudnn", ".dll", "device"])
            if is_gpu_err and len(_model_ref) >= 3 and "CPU" not in _model_ref[2]:
                _log(f"  [!] Erreur GPU : {exc}", logf)
                _log("  -> Bascule en mode CPU (int8) pour tous les fichiers suivants...", logf)
                from faster_whisper import WhisperModel
                cpu_model = WhisperModel(
                    _model_ref[1], device="cpu", compute_type="int8", cpu_threads=4)
                _model_ref[0] = cpu_model
                _model_ref[2] = "CPU int8"
                _log("  -> Nouvelle tentative en CPU...", logf)
                seg_list, info = _do_transcribe(cpu_model, tmp_path, LANG)
            else:
                raise

        elapsed = _time.time() - t0
        _log(f"  [OK] {len(seg_list)} segments en {elapsed:.0f}s (langue: {info.language})", logf)
        out_vtt.write_text(_seg_to_vtt(seg_list), encoding="utf-8")
        _log(f"  [OK] Sauvegarde : {out_vtt}", logf)
        return True

    except Exception as exc:
        _log(f"  [ERR] {exc}", logf)
        return False
    finally:
        try:
            tmp_path.unlink(missing_ok=True)
        except Exception:
            pass


def main():


    global LANG


    parser = argparse.ArgumentParser(description="Génération sous-titres Whisper GPU")


    parser.add_argument("--model",  default=DEFAULT_MODEL,


                        help="Modèle faster-whisper (default: large-v3)")


    parser.add_argument("--lang",   default=LANG,


                        help="Langue de transcription (default: fr)")


    parser.add_argument("--force",  action="store_true",


                        help="Refaire même si le .vtt existe déjà")


    parser.add_argument("--test",   type=int, default=0,


                        help="Nombre de fichiers à traiter (0 = tous)")


    args = parser.parse_args()





    LANG = args.lang





    # Préparation dossier de sortie


    G_ROOT.mkdir(parents=True, exist_ok=True)





    print("=" * 70)


    print(" GÉNÉRATION SOUS-TITRES WHISPER GPU")


    print(f" Modèle    : {args.model}")


    print(f" Langue    : {LANG}")


    print(f" Sortie    : {G_ROOT}")


    print(f" Force     : {args.force}")


    print("=" * 70)





    # ── Connexion NAS ─────────────────────────────────────────────────────────


    print("\n[1/4] Connexion aux partages NAS...")


    all_shares = FILM_SHARES + SERIES_SHARES


    connected = []


    for share in all_shares:


        if _connect_share(share):


            print(f"  ✓ {share}")


            connected.append(share)


        else:


            print(f"  ✗ {share} (ignoré)")





    if not connected:


        print("Aucun partage accessible. Vérifiez la connexion réseau.")


        sys.exit(1)





    # ── Collecte des vidéos ───────────────────────────────────────────────────


    print("\n[2/4] Scan des fichiers vidéo...")


    videos = collect_videos(connected)


    print(f"  → {len(videos)} fichiers trouvés")





    # Filtre les déjà traités (sauf --force)


    todo = []


    skipped = 0


    for v in videos:


        vtt = _vtt_path(v)


        if vtt.exists() and not args.force:


            skipped += 1


        else:


            todo.append(v)





    print(f"  → {skipped} déjà générés (ignorés)")


    print(f"  → {len(todo)} à traiter")





    if args.test > 0:


        todo = todo[: args.test]


        print(f"  → Mode test : limité à {args.test} fichier(s)")





    if not todo:


        print("\nTout est déjà généré. Utilisez --force pour refaire.")


        return





    # -- Chargement du modele (cascade GPU -> CPU) ----------------------------


    print(f"\n[3/4] Chargement du modele {args.model}...")


    try:


        from faster_whisper import WhisperModel


    except ImportError:


        print("  [ERR] faster_whisper non installe : pip install faster-whisper")


        sys.exit(1)





    loaded_model = None


    loaded_label = ""


    for dev, ctype, label in [


        ("cuda", "float16",  "GPU float16"),


        ("cuda", "int8",     "GPU int8"),


        ("cpu",  "int8",     "CPU int8"),


    ]:


        try:


            kw = {"device": dev, "compute_type": ctype}


            if dev == "cpu":


                kw["cpu_threads"] = 4


            loaded_model = WhisperModel(args.model, **kw)

            # Test rapide pour détecter cuBLAS manquant avant la première vraie transcription
            if dev == "cuda":
                import numpy as _np
                try:
                    list(loaded_model.transcribe(_np.zeros(16000, dtype=_np.float32)))
                except Exception as _e:
                    raise RuntimeError(str(_e)) from _e


            loaded_label = label


            print(f"  [OK] Modele charge ({label})")


            break


        except Exception as e:


            print(f"  [!] {label} indisponible : {e}")





    if loaded_model is None:


        print("  [ERR] Impossible de charger le modele sur GPU ni CPU.")


        sys.exit(1)





    # Stocke dans la reference mutable pour que transcribe() puisse basculer


    _model_ref.clear()


    _model_ref.extend([loaded_model, args.model, loaded_label])





    # ── Transcription ─────────────────────────────────────────────────────────


    print(f"\n[4/4] Transcription de {len(todo)} fichiers...\n")





    with open(LOG_FILE, "a", encoding="utf-8") as logf:


        _log(f"=== Session démarrée : {len(todo)} fichiers ===", logf)





        ok = err = 0


        t_global = time.time()





        for i, video in enumerate(todo, 1):


            eta = ""


            if i > 1 and ok + err > 0:


                avg = (time.time() - t_global) / (i - 1)


                remaining = avg * (len(todo) - i + 1)


                eta = f"  ETA : {str(timedelta(seconds=int(remaining)))}"


            _log(f"\n[{i}/{len(todo)}] {video.name}{eta}", logf)


            _log(f"  Chemin : {video}", logf)





            success = transcribe(video, logf)


            if success:


                ok += 1


            else:


                err += 1





        total_time = time.time() - t_global


        _log(f"\n=== Terminé : {ok} succès, {err} erreurs, durée {str(timedelta(seconds=int(total_time)))} ===", logf)





    print(f"\n{'=' * 70}")


    print(f" TERMINÉ : {ok} sous-titres générés, {err} erreurs")


    print(f" Durée totale : {str(timedelta(seconds=int(total_time)))}")


    print(f" Fichiers dans : {G_ROOT}")


    print(f" Log complet : {LOG_FILE}")


    print("=" * 70)








if __name__ == "__main__":


    main()






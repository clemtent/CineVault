"""Entry point for the Windows maintenance tasks; no server restart."""
from __future__ import annotations

import argparse
import datetime as dt
import json
import os
from pathlib import Path
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))
from app.core import server_maintenance as _schedule


def commands(mode: str, apply: bool) -> list[list[str]]:
    if mode not in {"weekly", "monthly", "hls"}:
        raise ValueError("Mode de maintenance inconnu.")
    python = sys.executable
    if mode == "hls":
        migrate = str(ROOT / "tools" / "cinevault_migrate_video_cache.py")
        hls = str(ROOT / "tools" / "cinevault_hls_cleanup.py")
        options = ["--apply"] if apply else []
        return [[python, "-X", "utf8", migrate, *options, "--max-seconds", "720"],
                [python, "-X", "utf8", hls, *options]]
    backup = str(ROOT / "tools" / "cinevault_backup.py")
    cleanup = str(ROOT / "tools" / "cinevault_cleanup.py")
    if not apply:
        return [[python, "-X", "utf8", backup, "plan"],
                *([[python, "-X", "utf8", cleanup, "monthly"]] if mode == "monthly" else [])]
    # A failed or unavailable backup prevents monthly pruning and file archiving.
    result = [[python, "-X", "utf8", backup, "backup", "--apply",
               *( ["--once-per-week"] if mode == "weekly" else ["--prune"] )]]
    if mode == "monthly":
        result.append([python, "-X", "utf8", cleanup, "monthly", "--apply"])
    return result


def compact_report(payload: dict) -> dict:
    """Keep counts and diagnostics, never thousands of segment names in task logs."""
    summary = {}
    for key, value in payload.items():
        if isinstance(value, list):
            count_key = f"{key}_count"
            if count_key not in payload:
                summary[count_key] = len(value)
        elif isinstance(value, dict):
            summary[key] = compact_report(value)
        elif isinstance(value, str):
            summary[key] = value if len(value) <= 2000 else value[:2000] + "…"
        else:
            summary[key] = value
    return summary


def tool_report(completed: subprocess.CompletedProcess):
    """Rapport JSON d'un outil : stdout, sinon la derniere ligne JSON de stderr.

    En cas d'echec, les outils ecrivent {"ok": false, "error": ...} sur stderr : sans
    cette relecture, la vraie raison (ex. lecteur de sauvegarde absent) etait masquee
    par « rapport JSON invalide »."""
    try:
        return json.loads(completed.stdout)
    except (TypeError, ValueError):
        pass
    for line in reversed(str(completed.stderr or "").strip().splitlines()):
        try:
            payload = json.loads(line)
        except ValueError:
            continue
        if isinstance(payload, dict) and payload.get("error"):
            return payload
    raise ValueError("aucun rapport JSON")


def record_hls_result(step: dict, completed: subprocess.CompletedProcess) -> None:
    """Both stages must confirm success; an unsafe migration stops before pruning."""
    try:
        payload = tool_report(completed)
    except ValueError as error:
        if completed.stdout:
            step["output_excerpt"] = str(completed.stdout)[:1000]
        raise RuntimeError(f"{step['tool']} : rapport JSON invalide.") from error
    if not isinstance(payload, dict):
        raise RuntimeError(f"{step['tool']} : le rapport doit etre un objet JSON.")
    step["report"] = compact_report(payload)
    if completed.returncode or payload.get("ok") is not True:
        detail = payload.get("error") or completed.stderr or f"code {completed.returncode}"
        raise RuntimeError(f"{step['tool']} : {str(detail)[:2000]}")


def verified_monthly_checkpoint(backup: dict) -> bool:
    """Reuse a successful backup only after checking its owned ZIP again."""
    try:
        from tools.cinevault_backup import load_config, within, verify_archive, project_id
        if backup.get("verified") is not True:
            return False
        created = dt.datetime.fromisoformat(backup["created_at"])
        if created.tzinfo is None or not 0 <= (dt.datetime.now(dt.timezone.utc) - created).total_seconds() <= 86400:
            return False
        config = load_config(ROOT / "tools/cinevault_backup_config.json")
        archive = within(Path(backup["archive"]), Path(config["backup_root"]))
        checked = verify_archive(archive, source_id=project_id(ROOT), deep=False)
        return checked["sha256"] == backup.get("sha256")
    except Exception:
        return False


def record_result(step: dict, completed: subprocess.CompletedProcess) -> None:
    if step["tool"] not in ("cinevault_backup.py", "cinevault_cleanup.py"):
        record_hls_result(step, completed)
        return
    try:
        payload = tool_report(completed)
    except ValueError as error:
        raise RuntimeError(f"{step['tool']} : rapport JSON invalide.") from error
    if not isinstance(payload, dict):
        raise RuntimeError(f"{step['tool']} : rapport JSON invalide.")
    step["report"] = compact_report(payload)
    if step["tool"] == "cinevault_backup.py":
        valid = payload.get("ok") is True and payload.get("verified") is True
    else:
        valid = (payload.get("mode") in ("apply", "already_complete") and payload.get("ok") is not False
                 and not payload.get("incomplete") and not payload.get("error"))
    if completed.returncode or not valid:
        raise RuntimeError(f"{step['tool']} : {str(payload.get('error') or completed.stderr or 'verification non confirmee')[:2000]}")


def _run_steps(mode: str, job) -> dict:
    log_dir = _schedule.folder(ROOT)
    stamp = dt.datetime.now().astimezone().isoformat()
    result: dict = {"mode": mode, "started": stamp, "ok": False, "steps": []}
    start = time.monotonic()
    try:
        for command in commands(mode, True):
            limit = 15 * 60 if mode == "hls" else 6 * 3600
            step = {"tool": Path(command[3]).name, "action": command[4:] if len(command) > 4 else [],
                    "ok": False, "timeout_seconds": limit}
            result["steps"].append(step)
            checkpoint = job.state.get("checkpoint", {})
            if (mode == "monthly" and step["tool"] == "cinevault_backup.py" and checkpoint.get("slot") == job.slot
                    and verified_monthly_checkpoint(checkpoint.get("backup", {}))):
                step.update(ok=True, exit_code=0, reused_verified_checkpoint=True, report=checkpoint["backup"])
                continue
            try:
                completed = subprocess.run(command, cwd=ROOT, capture_output=True, text=True,
                                           encoding="utf-8", errors="replace", timeout=limit,
                                           env={**os.environ, "PYTHONUTF8": "1"})
            except subprocess.TimeoutExpired:
                step["timed_out"] = True
                step["error"] = f"Delai maximal de {limit // 60} minutes atteint."
                raise
            step["exit_code"] = completed.returncode
            if completed.stderr:
                step["error"] = completed.stderr[-4000:]
            record_result(step, completed)
            step["ok"] = True
            if mode == "monthly" and step["tool"] == "cinevault_backup.py":
                job.checkpoint({"backup": step["report"]})
        result["ok"] = True
    except Exception as error:
        result["error"] = f"{type(error).__name__}: {error}"
    finally:
        result["seconds"] = round(time.monotonic() - start, 2)
        result["finished"] = dt.datetime.now().astimezone().isoformat()
        # Only the last report per task is retained; tool archives have their own inventories.
        target = log_dir / f"{mode}-last.json"
        _schedule.atomic_json(target, result)
    return result


def run(mode: str, apply: bool, *, force=False, now=None) -> int:
    if not apply:
        print(json.dumps({"mode": mode, "apply": False, "commands": commands(mode, False)}, ensure_ascii=False))
        return 0
    try:
        result = _schedule.run_job(ROOT, mode, lambda job: _run_steps(mode, job), force=force, now=now)
    except Exception as error:
        result = {"ok": False, "mode": mode, "error": f"{type(error).__name__}: {error}"}
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0 if result["ok"] else 1


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("weekly", "monthly", "hls"))
    parser.add_argument("--apply", action="store_true")
    parser.add_argument("--force", action="store_true", help="Relance explicite meme si la periode est deja terminee")
    args = parser.parse_args()
    sys.exit(run(args.mode, args.apply, force=args.force))

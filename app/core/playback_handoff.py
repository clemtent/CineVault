"""Two-phase handoff of a catalog video between devices on one account."""

import math
import re
import secrets
import time

from flask import jsonify, request


_WINDOW = 35
_SUBTITLE_KEYS = re.compile(r"(?:file:[^\x00\r\n]{1,1024}|stream:[0-9]{1,4}|ai:[a-z]{2,8})\Z")


def _number(value, maximum):
    return type(value) in (float, int) and 0 <= value <= maximum and math.isfinite(value)


def _state(payload):
    if not isinstance(payload, dict):
        return None
    file = payload.get("file_path")
    kind = payload.get("kind")
    position = payload.get("position")
    duration = payload.get("duration", 0)
    playing = payload.get("playing")
    audio = payload.get("audio")
    subtitle = payload.get("subtitle")
    if (kind not in ("movie", "episode") or not isinstance(file, str) or not 0 < len(file) <= 1024
            or not _number(position, 172800) or not _number(duration, 172800) or type(playing) is not bool
            or (audio is not None and (type(audio) is not int or not 0 <= audio < 512))
            or (subtitle is not None and (not isinstance(subtitle, str) or not _SUBTITLE_KEYS.fullmatch(subtitle)))
            or (duration and position > duration + 2)):
        return None
    return {"kind": kind, "file_path": file, "position": min(position, duration or position),
            "duration": duration, "playing": playing, "audio": audio, "subtitle": subtitle}


def register_playback_handoff(app, get_user, resolve, devices, lock, online):
    pending = {}

    def cleanup(now):
        for key in [key for key, item in pending.items() if now >= item["deadline"] + _WINDOW]:
            del pending[key]

    def terminal(item, action, target):
        target["q"].put({"action": action, "ticket": item["ticket"]})

    @app.post("/api/devices/<target_id>/handoff")
    def create_playback_handoff(target_id):
        user = get_user()
        if not user:
            return jsonify(error="auth"), 401
        payload = request.get_json(silent=True)
        if not isinstance(payload, dict):
            return jsonify(error="invalid_session"), 400
        source_id = payload.get("source")
        state = _state(payload.get("state"))
        if not state or not isinstance(source_id, str) or source_id == target_id:
            return jsonify(error="invalid_session"), 400
        media = resolve(user, state["kind"], state.pop("file_path"))
        if not media:
            return jsonify(error="media_unavailable"), 403
        owner = user["id"]
        with lock:
            now = time.monotonic()
            cleanup(now)
            source, target = devices.get(source_id), devices.get(target_id)
            if not source or not target:
                return jsonify(error="device_unavailable"), 404
            if source.get("user_id") != owner or target.get("user_id") != owner:
                return jsonify(error="device_unavailable"), 403
            if not source.get("handoff") or not target.get("handoff") or not online(source) or not online(target):
                return jsonify(error="device_unavailable"), 409
            if len(pending) >= 512 or any(
                item["deadline"] > now and item["status"] in ("pending", "ready")
                and (item["source"] == source_id or item["target"] == target_id)
                for item in pending.values()
            ):
                return jsonify(error="transfer_busy"), 409
            ticket = secrets.token_urlsafe(20)
            item = {"ticket": ticket, "owner": owner, "source": source_id, "target": target_id,
                    "deadline": now + _WINDOW, "status": "pending", "target_queue": target["q"]}
            pending[ticket] = item
            target["q"].put({"action": "handoff_prepare", "ticket": ticket, "session": state,
                             "media": media, "ttl": _WINDOW})
        return jsonify(ticket=ticket, ttl=_WINDOW), 201

    @app.route("/api/devices/handoffs/<ticket>", methods=["GET", "POST"])
    def playback_handoff_status(ticket):
        user = get_user()
        if not user:
            return jsonify(error="auth"), 401
        data = request.get_json(silent=True) if request.method == "POST" else None
        with lock:
            now = time.monotonic()
            cleanup(now)
            item = pending.get(ticket)
            if not item or item["owner"] != user["id"]:
                return jsonify(error="transfer_not_found"), 404
            if item["deadline"] <= now and item["status"] in ("pending", "ready"):
                item["status"] = "expired"
            if request.method == "GET":
                return jsonify(status=item["status"])
            if not isinstance(data, dict):
                return jsonify(error="invalid_transition"), 400
            stage = data.get("stage")
            device = data.get("device")
            target = devices.get(item["target"])
            target_connected = (target and target.get("user_id") == item["owner"]
                                and target.get("handoff") and target["q"] is item["target_queue"]
                                and online(target))
            status = item["status"]
            if stage == "ready" and device == item["target"] and status in ("pending", "ready") and target_connected:
                item["status"] = "ready"
            elif stage == "reject" and device == item["target"] and status in ("pending", "ready"):
                item["status"] = "rejected"
            elif stage == "commit" and device == item["source"] and status == "ready" and target_connected:
                terminal(item, "handoff_commit", target)
                item["status"] = "committed"
            elif stage == "commit" and device == item["source"] and status == "committed":
                pass  # Retry after loss of a successful response.
            elif stage == "cancel" and device == item["source"] and status in ("pending", "ready"):
                if target_connected:
                    terminal(item, "handoff_cancel", target)
                item["status"] = "cancelled"
            else:
                return jsonify(status=status, error="invalid_transition"), 409
            return jsonify(status=item["status"])

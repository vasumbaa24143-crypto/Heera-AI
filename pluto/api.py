"""Pluto - HTTP API for the iOS app. Same flow as the Telegram bot (core.py), over JSON.

The app is a second window onto the same assistant: it reads and writes the same
database, so items, chat history, summary and facts are shared with Telegram.

    python api.py               # API + background jobs (use when the Telegram bot is NOT running)
    python api.py --offline     # API with the built-in rule-based assistant, own database, no keys
    PLUTO_API_TOKEN=... python bot.py   # the bot also serves this API (its own jobs keep running)

Security:
- Every /api/ route except /api/health needs `Authorization: Bearer <PLUTO_API_TOKEN>`.
  With no token (or one shorter than TOKEN_MIN characters) the API refuses to start: fail closed.
- It listens on 127.0.0.1 unless PLUTO_API_HOST says otherwise. Reach it from the phone over
  HTTPS (`tailscale serve`, or a host like Railway); never expose plain HTTP to the internet.
- Errors are answered in Pluto's own words; exception text (which can hold keys) is never sent.

Like bot.py this file only translates. Behaviour lives in core.py.
"""
import argparse
import asyncio
import hmac
import json
import logging
import os
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

import envfile

envfile.load()

import core  # noqa: E402
import db  # noqa: E402
import sheets  # noqa: E402
import stt  # noqa: E402

log = logging.getLogger("pluto.api")

API_VERSION = 1
TOKEN_MIN = 24
DEFAULT_PORT = 8787
MAX_JSON = 64 * 1024              # a chat message or command
MAX_AUDIO = 25 * 1024 * 1024      # Groq's upload limit
MESSAGES_PAGE = 200
ITEMS_OPEN = 300
ITEMS_CLOSED = 50
JOBS_EVERY_SECONDS = 60
SHEET_EVERY_SECONDS = 300

# /api/command names -> what they run. Each takes (uid, arg, llm) and returns a core.Reply.
COMMANDS = {
    "list": lambda uid, arg, llm: core.cmd_list(uid),
    "done": lambda uid, arg, llm: core.cmd_done(uid, arg),
    "snooze": lambda uid, arg, llm: core.cmd_snooze(uid, arg),
    "delete": lambda uid, arg, llm: core.cmd_delete(uid, arg),
    "forget": lambda uid, arg, llm: core.cmd_forget(uid),
    "model": lambda uid, arg, llm: core.cmd_model(uid, llm, arg),
    "digest": lambda uid, arg, llm: core.cmd_digest(uid, arg),
    "summary": lambda uid, arg, llm: core.cmd_summary(uid),
    "facts": lambda uid, arg, llm: core.cmd_facts(uid, arg),
    "topic": lambda uid, arg, llm: core.cmd_topic(uid, arg),
    "sheet": lambda uid, arg, llm: _cmd_sheet(uid, arg),
    "help": lambda uid, arg, llm: core.Reply(core.START_TEXT),
}


class ApiError(Exception):
    def __init__(self, status, message):
        super().__init__(message)
        self.status, self.message = status, message


# ---------- config ----------

def token() -> str:
    return (os.getenv("PLUTO_API_TOKEN") or "").strip()


def problem() -> str:
    """Why the API can't start, or "" when it can."""
    t = token()
    if not t:
        return "PLUTO_API_TOKEN is not set"
    if len(t) < TOKEN_MIN:
        return f"PLUTO_API_TOKEN must be at least {TOKEN_MIN} characters"
    return ""


def app_user_id() -> int:
    """Whose data the app shows: the Telegram user's, so both share one memory. Without
    Telegram, PLUTO_APP_USER_ID, else 1 (the simulator's default user)."""
    for name in ("ALLOWED_USER_ID", "PLUTO_APP_USER_ID"):
        v = (os.getenv(name) or "").strip()
        if v.isdigit():
            return int(v)
    return 1


def authorised(header) -> bool:
    expected = token()
    if not expected or len(expected) < TOKEN_MIN or not header:
        return False
    scheme, _, given = header.partition(" ")
    if scheme.lower() != "bearer":
        return False
    return hmac.compare_digest(given.strip().encode(), expected.encode())


# ---------- shapes ----------

def reply_json(r: core.Reply) -> dict:
    rows = r.buttons if r.buttons and isinstance(r.buttons[0], list) else ([r.buttons] if r.buttons else [])
    return {"text": r.text,
            "buttons": [[{"label": label, "data": data} for label, data in row] for row in rows if row]}


def _iso(s):
    return s or None  # stored as "YYYY-MM-DDTHH:MM:SSZ" already


def message_json(r) -> dict:
    return {"id": r["id"], "role": r["role"], "text": r["text"], "at": _iso(r["created_at"])}


def item_json(r, now) -> dict:
    keys = r.keys()
    return {
        "id": r["id"],
        "kind": r["kind"],
        "priority": r["priority"],
        "status": r["status"],
        "title": r["title"],
        "topic": r["topic"] if "topic" in keys else None,
        "original_text": r["original_text"],
        "created_at": _iso(r["created_at"]),
        "due_at": _iso(r["due_at"]),
        "closed_at": _iso(r["closed_at"]) if "closed_at" in keys else None,
        "bucket": core.bucket(r["due_at"], now) if r["status"] == "open" else r["status"],
        "line": core.item_line(r),
    }


# ---------- actions (plain functions, so tests call them without HTTP) ----------

def status(uid, llm) -> dict:
    enabled, when = core.digest_settings(uid)
    describe = getattr(llm, "describe", None)
    return {
        "api_version": API_VERSION,
        "name": "Heeralal",
        "timezone": core.TZ.key,
        "ai": describe() if describe else "offline assistant",
        "voice": stt.providers(),
        "digest": {"enabled": enabled, "time": when},
        "sheet": sheets.problem() or "ok",
        "quiet_hours": [core.QUIET_START, core.QUIET_END],
        "commands": sorted(COMMANDS),
    }


def messages(uid, after=0, limit=MESSAGES_PAGE) -> dict:
    limit = max(1, min(int(limit), 500))
    rows = db.messages_after(uid, after, limit) if after else db.recent_messages(uid, limit)
    return {"messages": [message_json(r) for r in rows]}


def items(uid, now=None) -> dict:
    now = now or db.now_utc()
    rows = db.context_items(uid, open_limit=ITEMS_OPEN, closed_limit=ITEMS_CLOSED)
    out = [item_json(r, now) for r in rows]
    return {"open": [i for i in out if i["status"] == "open"],
            "closed": sorted((i for i in out if i["status"] != "open"),
                             key=lambda i: i["closed_at"] or "", reverse=True),
            "now": db.to_str(now)}


def _since(uid, before_id):
    return [message_json(r) for r in db.messages_after(uid, before_id, MESSAGES_PAGE)]


def _last_id(uid) -> int:
    rows = db.recent_messages(uid, 1)
    return rows[-1]["id"] if rows else 0


def chat(uid, text, llm, replying_to=None) -> dict:
    if not isinstance(text, str) or not text.strip():
        raise ApiError(400, "Say something first.")
    before = _last_id(uid)
    replies = core.chat(uid, text, llm, replying_to=replying_to or None)
    return {"replies": [reply_json(r) for r in replies], "messages": _since(uid, before)}


def voice(uid, audio: bytes, mime, llm, transcribe=None, replying_to=None) -> dict:
    """Transcribe a voice note, then answer it like typed text (what bot.hear does)."""
    transcribe = transcribe or stt.transcribe
    if not audio:
        raise ApiError(400, "That voice note was empty.")
    mime = (mime or "audio/wav").split(";")[0].strip().lower()
    ext = {"audio/wav": "wav", "audio/x-wav": "wav", "audio/wave": "wav", "audio/mp4": "m4a",
           "audio/m4a": "m4a", "audio/x-m4a": "m4a", "audio/aac": "aac", "audio/ogg": "ogg",
           "audio/mpeg": "mp3"}.get(mime)
    if ext is None:
        raise ApiError(415, "I can take WAV, M4A, AAC, OGG or MP3 voice notes.")
    try:
        text = asyncio.run(transcribe(audio, filename=f"voice.{ext}", mime=mime))
    except stt.TranscriptionFailed:
        if not stt.providers():
            core.log_issue(uid, "error", "(voice note)", "I can't listen to voice notes: no "
                           "transcription key is set up.")
            raise ApiError(503, f"I can't listen to voice notes yet: add one of {stt.KEY_NAMES} "
                                "to pluto.env and restart me. Meanwhile, please type it.")
        core.log_issue(uid, "error", "(voice note)", "I couldn't turn a voice note into text: "
                       "every transcription service failed.")
        raise ApiError(502, "I couldn't make out that voice note just now. Try again, or type it.")
    text = (text or "").strip()
    if not text:
        return {"heard": "", "replies": [reply_json(core.Reply("I heard silence. Try again?"))],
                "messages": []}
    out = chat(uid, text, llm, replying_to=replying_to)
    out["heard"] = text
    return out


def press(uid, data, llm) -> dict:
    if not isinstance(data, str) or not data:
        raise ApiError(400, "Which button?")
    before = _last_id(uid)
    reply = core.button(uid, data, llm=llm)
    if reply is None:
        raise ApiError(404, "That button doesn't do anything any more.")
    return {"replies": [reply_json(reply)], "messages": _since(uid, before)}


def _cmd_sheet(uid, arg):
    if (arg or "").strip() == "now" and not sheets.problem():
        try:
            core.sync_sheet(uid, sheets.push, True)
        except Exception as e:
            log.warning("sheet sync failed (%s)", type(e).__name__)
    return core.cmd_sheet(uid, sheets.problem(), sheets.url(), sheets.service_account_email())


def command(uid, name, arg, llm) -> dict:
    run = COMMANDS.get((name or "").strip().lower().lstrip("/"))
    if run is None:
        raise ApiError(404, f"I don't know the command “{name}”.")
    arg = arg.strip() if isinstance(arg, str) and arg.strip() else None
    return {"replies": [reply_json(run(uid, arg, llm))]}


# ---------- background jobs (only when the Telegram bot isn't running them) ----------

def run_jobs_once(uid, llm, now=None, sheet_due=True) -> dict:
    """What bot.py's job queue does, but nudges and digests go into the chat log, where the
    app picks them up (and shows a notification) on its next sync."""
    now = now or db.now_utc()
    sent = {"nudges": 0, "digest": 0}
    for u, item_id, reply in core.due_nudges(now):
        core.record_nudge(u, item_id, reply, now)
        sent["nudges"] += 1
    for u, reply, to_mark in core.due_digests([uid], now):
        if reply is not None:
            db.add_message(u, "pluto", reply.text, now=now)
            sent["digest"] += 1
        core.digest_done(u, to_mark, now)
    for job in (core.update_summary, core.update_facts, core.update_topics):
        try:
            job(uid, llm)
        except Exception:
            log.exception("%s failed", job.__name__)
    if sheet_due and not sheets.problem():
        try:
            core.sync_sheet(uid, sheets.push)
        except Exception as e:
            log.warning("sheet sync failed (%s)", type(e).__name__)
    return sent


def jobs_loop(uid, llm, stop: threading.Event) -> None:
    last_sheet = 0.0
    while not stop.is_set():
        sheet_due = time.monotonic() - last_sheet >= SHEET_EVERY_SECONDS
        try:
            run_jobs_once(uid, llm, sheet_due=sheet_due)
        except Exception:
            log.exception("background jobs failed")
        if sheet_due:
            last_sheet = time.monotonic()
        stop.wait(JOBS_EVERY_SECONDS)


# ---------- HTTP ----------

def make_handler(llm, uid):
    class Handler(BaseHTTPRequestHandler):
        server_version = "Pluto"
        sys_version = ""

        def log_message(self, fmt, *args):  # no query strings or headers in the log
            log.info("%s %s -> %s", self.command, urlparse(self.path).path, args[1] if len(args) > 1 else "")

        def _send(self, status, body, ctype="application/json; charset=utf-8", extra=None):
            data = body if isinstance(body, bytes) else json.dumps(body, ensure_ascii=False).encode()
            self.send_response(status)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            for k, v in (extra or {}).items():
                self.send_header(k, v)
            self.end_headers()
            self.wfile.write(data)

        def _body(self, limit) -> bytes:
            try:
                n = int(self.headers.get("Content-Length") or 0)
            except ValueError:
                raise ApiError(400, "Bad Content-Length.")
            if n > limit:
                raise ApiError(413, "That's too big for me.")
            return self.rfile.read(n) if n else b""

        def _json(self) -> dict:
            raw = self._body(MAX_JSON)
            try:
                data = json.loads(raw or b"{}")
            except ValueError:
                raise ApiError(400, "That wasn't JSON.")
            if not isinstance(data, dict):
                raise ApiError(400, "Send a JSON object.")
            return data

        def _route(self, method):
            url = urlparse(self.path)
            path = url.path.rstrip("/") or "/"
            if method == "GET" and path == "/api/health":
                return 200, {"ok": True, "api_version": API_VERSION}
            if not path.startswith("/api/"):
                raise ApiError(404, "Not here.")
            if not authorised(self.headers.get("Authorization")):
                raise ApiError(401, "Wrong or missing token.")
            q = {k: v[-1] for k, v in parse_qs(url.query).items()}
            if method == "GET":
                if path == "/api/status":
                    return 200, status(uid, llm)
                if path == "/api/messages":
                    try:
                        after, limit = int(q.get("after", 0)), int(q.get("limit", MESSAGES_PAGE))
                    except ValueError:
                        raise ApiError(400, "after and limit must be numbers.")
                    return 200, messages(uid, after, limit)
                if path == "/api/items":
                    return 200, items(uid)
                if path == "/api/export":
                    return 200, core.export_json(uid).encode()
            if method == "POST":
                if path == "/api/chat":
                    d = self._json()
                    return 200, chat(uid, d.get("text"), llm, d.get("replying_to"))
                if path == "/api/voice":
                    audio = self._body(MAX_AUDIO)
                    quoted = self.headers.get("X-Replying-To-B64")
                    if quoted:
                        import base64
                        try:
                            quoted = base64.b64decode(quoted).decode("utf-8", "replace")
                        except ValueError:
                            quoted = None
                    return 200, voice(uid, audio, self.headers.get("Content-Type"), llm,
                                      replying_to=quoted)
                if path == "/api/button":
                    return 200, press(uid, self._json().get("data"), llm)
                if path == "/api/command":
                    d = self._json()
                    return 200, command(uid, d.get("name"), d.get("arg"), llm)
            raise ApiError(404, "Not here.")

        def _handle(self, method):
            try:
                status_code, body = self._route(method)
                if isinstance(body, bytes):
                    self._send(status_code, body, extra={
                        "Content-Disposition": 'attachment; filename="pluto-export.json"'})
                else:
                    self._send(status_code, body)
            except ApiError as e:
                self._send(e.status, {"error": e.message})
            except Exception:
                log.exception("API request failed")
                try:
                    self._send(500, {"error": "Something went wrong on my side. Try again."})
                except Exception:
                    pass

        def do_GET(self):
            self._handle("GET")

        def do_POST(self):
            self._handle("POST")

    return Handler


def host_port():
    host = (os.getenv("PLUTO_API_HOST") or "127.0.0.1").strip()
    raw = os.getenv("PLUTO_API_PORT") or os.getenv("PORT") or str(DEFAULT_PORT)
    return host, int(raw)


def make_server(llm, uid=None, host=None, port=None) -> ThreadingHTTPServer:
    why = problem()
    if why:
        raise SystemExit(f"API not started: {why}. Make one with: "
                         "python3 -c \"import secrets; print(secrets.token_urlsafe(32))\"")
    h, p = host_port()
    srv = ThreadingHTTPServer((host or h, p if port is None else port),
                              make_handler(llm, app_user_id() if uid is None else uid))
    srv.daemon_threads = True
    return srv


def serve_in_thread(llm) -> ThreadingHTTPServer:
    """Used by bot.py: serve the API next to the Telegram bot (whose jobs keep running)."""
    srv = make_server(llm)
    threading.Thread(target=srv.serve_forever, name="pluto-api", daemon=True).start()
    log.info("iOS app API on %s:%s", *srv.server_address[:2])
    return srv


def main(argv=None) -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(name)s %(message)s")
    logging.getLogger("httpx").setLevel(logging.WARNING)
    p = argparse.ArgumentParser(description="Serve Pluto's API for the iOS app.")
    p.add_argument("--offline", action="store_true", help="built-in rule-based assistant, no keys")
    p.add_argument("--db", default=None, help="database file (default PLUTO_DB, or api-offline.db "
                                              "with --offline)")
    p.add_argument("--no-jobs", action="store_true",
                   help="don't run reminders/digest/summary jobs (the Telegram bot runs them)")
    args = p.parse_args(argv)
    if args.offline:
        import offline as llm
        db.DB_PATH = args.db or "api-offline.db"
    else:
        import llm
        if not llm.providers():
            sys.exit(f"No AI key in pluto.env ({llm.KEY_NAMES}). Or run: python api.py --offline")
        if args.db:
            db.DB_PATH = args.db
    db.init()
    srv = make_server(llm)
    stop = threading.Event()
    if not args.no_jobs:
        threading.Thread(target=jobs_loop, args=(app_user_id(), llm, stop), name="pluto-jobs",
                         daemon=True).start()
    log.info("Pluto API on http://%s:%s (database %s)", *srv.server_address[:2], db.DB_PATH)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        stop.set()


if __name__ == "__main__":
    main()

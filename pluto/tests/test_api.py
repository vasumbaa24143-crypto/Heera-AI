"""The iOS app's HTTP API (api.py): auth fails closed, same flow as Telegram, no leaks."""
import json
import threading
import urllib.error
import urllib.request
from datetime import timedelta

import pytest

import api
import bot
import core
import db
import stt
from conftest import NOW, FakeLLM, says

UID = 111
TOKEN = "test-token-not-a-real-one-0123456789"
H = timedelta(hours=1)


@pytest.fixture(autouse=True)
def env(monkeypatch):
    monkeypatch.setenv("PLUTO_API_TOKEN", TOKEN)
    monkeypatch.setenv("ALLOWED_USER_ID", str(UID))
    monkeypatch.delenv("PLUTO_API_HOST", raising=False)
    monkeypatch.delenv("PLUTO_API_PORT", raising=False)
    monkeypatch.delenv("PORT", raising=False)


@pytest.fixture
def server():
    llm = FakeLLM(says("Noted 📝", save=[("note", "Rahul birthday 5 March", None)]))
    srv = api.make_server(llm, uid=UID, host="127.0.0.1", port=0)
    t = threading.Thread(target=srv.serve_forever, daemon=True)
    t.start()
    yield f"http://127.0.0.1:{srv.server_address[1]}", llm
    srv.shutdown()
    srv.server_close()


def call(base, method, path, body=None, token=TOKEN, headers=None, raw=None):
    data = raw if raw is not None else (json.dumps(body).encode() if body is not None else None)
    req = urllib.request.Request(base + path, data=data, method=method)
    if token:
        req.add_header("Authorization", f"Bearer {token}")
    if body is not None:
        req.add_header("Content-Type", "application/json")
    for k, v in (headers or {}).items():
        req.add_header(k, v)
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()


# ---------- auth ----------

def test_refuses_to_start_without_a_long_token(monkeypatch):
    monkeypatch.delenv("PLUTO_API_TOKEN")
    with pytest.raises(SystemExit):
        api.make_server(FakeLLM(), uid=UID, port=0)
    monkeypatch.setenv("PLUTO_API_TOKEN", "short")
    with pytest.raises(SystemExit):
        api.make_server(FakeLLM(), uid=UID, port=0)


def test_authorised_needs_the_exact_bearer_token(monkeypatch):
    assert api.authorised(f"Bearer {TOKEN}")
    assert not api.authorised(f"Bearer {TOKEN}x")
    assert not api.authorised(TOKEN)
    assert not api.authorised(None)
    monkeypatch.setenv("PLUTO_API_TOKEN", "")
    assert not api.authorised("Bearer ")  # fail closed with no token set


def test_every_route_but_health_needs_the_token(server):
    base, _ = server
    assert call(base, "GET", "/api/health", token=None)[0] == 200
    for method, path in [("GET", "/api/status"), ("GET", "/api/items"), ("GET", "/api/messages"),
                         ("GET", "/api/export"), ("POST", "/api/chat")]:
        status, body = call(base, method, path, body={} if method == "POST" else None, token="nope")
        assert status == 401, path
        assert json.loads(body) == {"error": "Wrong or missing token."}


def test_app_uses_the_telegram_users_memory(monkeypatch):
    assert api.app_user_id() == UID
    monkeypatch.delenv("ALLOWED_USER_ID")
    monkeypatch.setenv("PLUTO_APP_USER_ID", "42")
    assert api.app_user_id() == 42
    monkeypatch.delenv("PLUTO_APP_USER_ID")
    assert api.app_user_id() == 1


# ---------- chat, items, messages ----------

def test_chat_saves_like_telegram_and_returns_new_messages(server):
    base, llm = server
    status, body = call(base, "POST", "/api/chat", {"text": "Rahul ka birthday 5 March ko hai"})
    assert status == 200
    out = json.loads(body)
    assert out["replies"][0]["text"] == "Noted 📝"
    assert [m["role"] for m in out["messages"]] == ["user", "pluto"]
    assert out["messages"][0]["text"] == "Rahul ka birthday 5 March ko hai"  # kept as said
    item = db.list_open(UID)[0]
    assert item["original_text"] == "Rahul ka birthday 5 March ko hai"

    items = json.loads(call(base, "GET", "/api/items")[1])
    assert [i["title"] for i in items["open"]] == ["Rahul birthday 5 March"]
    assert items["open"][0]["bucket"] == "no date"

    first = out["messages"][0]["id"]
    msgs = json.loads(call(base, "GET", f"/api/messages?after={first}")[1])["messages"]
    assert [m["role"] for m in msgs] == ["pluto"]


def test_replying_to_reaches_the_assistant_but_is_not_stored(server):
    base, llm = server
    call(base, "POST", "/api/chat", {"text": "done", "replying_to": "⏰ Reminder: call bank (#3)"})
    assert "[Replying to: ⏰ Reminder: call bank (#3)]" in llm.calls[-1]["message"]
    assert db.recent_messages(UID, 5)[0]["text"] == "done"


def test_empty_and_bad_requests_get_plain_errors(server):
    base, _ = server
    assert call(base, "POST", "/api/chat", {"text": "  "})[0] == 400
    assert call(base, "POST", "/api/chat", raw=b"not json",
                headers={"Content-Type": "application/json"})[0] == 400
    assert call(base, "GET", "/api/messages?after=x")[0] == 400
    assert call(base, "GET", "/api/nothing")[0] == 404


def test_items_carry_due_times_for_local_reminders():
    db.add_item(UID, "task", "call bank", "remind me to call bank", db.to_str(NOW + 2 * H), now=NOW)
    db.add_item(UID, "task", "old", "old", None, now=NOW)
    db.set_status(UID, 2, "done", now=NOW)
    out = api.items(UID, now=NOW)
    assert out["open"][0]["due_at"] == db.to_str(NOW + 2 * H)
    assert out["open"][0]["bucket"] == "today"
    assert [i["status"] for i in out["closed"]] == ["done"]
    assert db.list_open(222) == [] and api.items(222, now=NOW)["open"] == []  # only this user's


def test_buttons_and_commands_run_core(server):
    base, _ = server
    i = db.add_item(UID, "task", "pay rent", "pay rent", db.to_str(NOW + H), now=NOW)
    status, body = call(base, "POST", "/api/button", {"data": f"done:{i}"})
    assert status == 200 and json.loads(body)["replies"][0]["text"] == f"Done #{i} ✅"
    assert db.get_item(UID, i)["status"] == "done"
    assert call(base, "POST", "/api/button", {"data": "zzz:1"})[0] == 404

    out = json.loads(call(base, "POST", "/api/command", {"name": "model"})[1])
    labels = [b["label"] for row in out["replies"][0]["buttons"] for b in row]
    assert any("Gemini" in lbl for lbl in labels)
    out = json.loads(call(base, "POST", "/api/command", {"name": "/digest", "arg": "07:45"})[1])
    assert "07:45" in out["replies"][0]["text"]
    assert call(base, "POST", "/api/command", {"name": "rm -rf"})[0] == 404


def test_delete_and_forget_work_from_the_app(server):
    base, _ = server
    i = db.add_item(UID, "note", "secret plan", "secret plan", None, now=NOW)
    call(base, "POST", "/api/command", {"name": "delete", "arg": str(i)})
    assert db.get_item(UID, i) is None
    db.add_message(UID, "user", "hello")
    call(base, "POST", "/api/command", {"name": "forget"})
    assert json.loads(call(base, "GET", "/api/messages")[1])["messages"] == []


def test_export_is_a_json_download(server):
    base, _ = server
    db.add_item(UID, "note", "x", "x", None, now=NOW)
    status, body = call(base, "GET", "/api/export")
    assert status == 200 and set(json.loads(body)) >= {"items", "messages", "facts"}


def test_status_never_shows_keys(server, monkeypatch):
    base, _ = server
    body = call(base, "GET", "/api/status")[1].decode()
    assert TOKEN not in body
    assert json.loads(body)["timezone"] == core.TZ.key


def test_a_crash_is_answered_without_its_text(server, monkeypatch):
    base, _ = server

    def boom(*a, **k):
        raise RuntimeError("key=SECRET-SHOULD-NOT-LEAK")

    monkeypatch.setattr(core, "cmd_list", boom)
    status, body = call(base, "POST", "/api/command", {"name": "list"})
    assert status == 500 and b"SECRET" not in body


# ---------- voice ----------

def fake_stt(text=None, fail=False):
    seen = {}

    async def transcribe(audio, filename, mime):
        seen.update(audio=audio, filename=filename, mime=mime)
        if fail:
            raise stt.TranscriptionFailed("all down")
        return text

    return transcribe, seen


def test_voice_is_transcribed_then_answered(monkeypatch):
    llm = FakeLLM(says("Noted"))
    transcribe, seen = fake_stt("kal Goa jaana hai")
    out = api.voice(UID, b"RIFF....", "audio/wav", llm, transcribe=transcribe)
    assert out["heard"] == "kal Goa jaana hai"
    assert seen["filename"] == "voice.wav" and seen["mime"] == "audio/wav"
    assert db.recent_messages(UID, 5)[0]["text"] == "kal Goa jaana hai"


def test_voice_failures_are_logged_and_explained(monkeypatch):
    monkeypatch.setattr(stt, "providers", lambda: ["groq"])
    transcribe, _ = fake_stt(fail=True)
    with pytest.raises(api.ApiError) as e:
        api.voice(UID, b"x", "audio/wav", FakeLLM(), transcribe=transcribe)
    assert e.value.status == 502
    assert db.recent_issues(UID)[0]["request"] == "(voice note)"
    with pytest.raises(api.ApiError) as e:
        api.voice(UID, b"x", "video/mp4", FakeLLM(), transcribe=transcribe)
    assert e.value.status == 415


def test_silence_saves_nothing():
    transcribe, _ = fake_stt("  ")
    out = api.voice(UID, b"x", "audio/wav", FakeLLM(), transcribe=transcribe)
    assert out["heard"] == "" and db.recent_messages(UID, 5) == []


def test_voice_route_takes_raw_audio(server, monkeypatch):
    base, _ = server
    transcribe, seen = fake_stt("hello there")
    monkeypatch.setattr(stt, "transcribe", transcribe)
    status, body = call(base, "POST", "/api/voice", raw=b"RIFFDATA",
                        headers={"Content-Type": "audio/wav"})
    assert status == 200 and json.loads(body)["heard"] == "hello there"
    assert seen["audio"] == b"RIFFDATA"


# ---------- background jobs (standalone, no Telegram) ----------

def test_jobs_put_reminders_and_digest_into_the_chat():
    db.set_setting(UID, "digest_enabled", "off")
    i = db.add_item(UID, "task", "call bank", "remind me to call bank", db.to_str(NOW - timedelta(minutes=1)),
                    now=NOW - H)
    sent = api.run_jobs_once(UID, FakeLLM(), now=NOW, sheet_due=False)
    assert sent["nudges"] == 1
    last = db.recent_messages(UID, 1)[0]
    assert last["role"] == "pluto" and f"(#{i})" in last["text"]
    assert api.run_jobs_once(UID, FakeLLM(), now=NOW, sheet_due=False)["nudges"] == 0  # once


# ---------- bot integration ----------

def test_bot_reports_the_api_and_starts_it_only_with_a_token(monkeypatch):
    assert "iOS app API: ✓ ready" in bot.key_report()
    monkeypatch.delenv("PLUTO_API_TOKEN")
    assert "iOS app API: – off" in bot.key_report()
    assert bot.maybe_serve_api() is None
    monkeypatch.setenv("PLUTO_API_TOKEN", "short")
    assert "✗ PLUTO_API_TOKEN must be" in bot.key_report()
    assert bot.maybe_serve_api() is None  # a bad token never stops the Telegram bot

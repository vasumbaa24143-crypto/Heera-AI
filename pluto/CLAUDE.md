# Pluto — notes for Claude

Pluto is a Telegram personal assistant with a memory. The user chats with it like a
smart assistant (text or voice, in English, Hindi or Hinglish). It quietly notes useful
information, adds to-dos and reminders when asked, answers "what's on my plate
today / this week / this month / overall" and "what have we discussed about X", and
nudges until things are done. Read README.md for setup and behaviour.

## Product rules (do not break these)

1. **Never overwrite the original message.** `items.original_text` and `messages.text`
   are written once, on insert, and never updated. Titles, kinds, priorities and due
   dates are derived data; the user's own words are the source of truth. If a message
   is split into several items, each keeps the whole message; if an item came from a
   follow-up ("remind me to call Rahul" → "kal 5 baje"), it keeps both messages.
2. **Never invent a memory.** Answers come only from the user's saved items, their
   conversation with Pluto and a Google Sheet they sent a link to. If nothing matches,
   say so plainly. The assistant must never
   invent a deadline or a priority the user did not give or clearly imply. In code, a
   reply that cites an item id the user does not have is withheld (`core.chat`).
3. **Ask before any outside action.** Pluto only ever messages its own user. It must not
   contact other people, post, buy, or call outside services beyond the AI providers
   (Gemini, Groq, Z AI, NVIDIA), transcription (Sarvam), the Google Sheet dashboard the user set
   up themselves (Google Sheets API) and reading a Google Sheet the user sent a link to (read
   only, see `sheet_reader.py`) without the user saying yes first. The same goes for
   anyone working on this repo: ask before pushing, deploying, creating repos, or
   sending anything to an external service.
4. **Keys only in `pluto.env`.** API keys and tokens live in `pluto.env` (local; `.env`
   is read only if it is missing; see `envfile.py`) or the host's environment variables
   (Railway). Never hard-code them, log them, put them in tests, or commit `pluto.env`
   or `.env`. `.env.example` lists the names with empty values; add any new
   key there and to `bot.KEY_REPORT` (a test checks they match).
5. **If labelling fails, save it as a plain note.** Any error or malformed output from
   the assistant means: store the message as a `note` with the original text and tell
   the user (they can /delete it). A thought is never dropped.
6. **Information is saved automatically; actions only when asked.** Facts, details and
   ideas the user shares are noted without asking. Tasks, promises and reminders are
   created only when the user asks ("remind me", "todo", "add task", …), so their
   category and priority are right. If the user only mentions something they need to
   do, Pluto offers ("Add it as a to-do?") instead of adding it. Small talk and
   questions are never saved. Priority (high/normal/low) comes only from the user's
   own words ("urgent", "zaroori", "no rush").

Also built in: only `ALLOWED_USER_ID` may use the bot (fail closed if unset); the
assistant can mark only the user's own open items done; `/delete` removes an item,
its nudge history and the chat messages it came from, for good; `/forget` clears the
chat history; `/model` picks which AI provider goes first (saved per user, others
stay as backup); `/export` returns items and conversation. A reminder's first alert
always goes out at the time the user set (checked every minute), even at night and
past the cap; repeat nudges and idea nudges wait out quiet hours (22:00–08:00) and are
capped at 5 per user per 24 hours. The morning digest (`core.due_digests`, `/digest`) is
built from data with no AI call. It's sent at most once per local day, from the user's
digest time until 4 h later, and skipped when there's nothing overdue, nothing due today
and no idea to revisit. With the digest on, stale ideas appear only there, not as
separate nudges. Digest items are marked shown with `db.touch_nudged`, which doesn't
use the daily cap. Rolling summary (`core.update_summary`, `bot.summary_job`, `/summary`):
messages older than the last `HISTORY_TURNS` (30) are folded, at least 20 at a time and at most 100, into one
derived summary per user (`summaries` table, ≤15 lines / 1,500 chars). It's sent to the AI as
background with every message. It never replaces `messages.text`; `/forget` deletes it;
deleting an item whose words came from chat deletes it so it's rebuilt without them;
on failure the old one stays and retries wait 10 min. Profile facts (`core.update_facts`,
`llm.consolidate`, `bot.facts_job`, `/facts`): once per local day after 03:30, only when there's
a new summary or new notes (else no AI call). The model proposes add/update/retire; core accepts
only this user's active fact ids, cleans text (≤200 chars), skips duplicates, caps at 60.
Automation never edits or deletes a fact: updates add a row and mark the old one `superseded`,
retires mark it `retired`; "ephemeral" facts retire after 30 days. Only the user hard-deletes
(`/facts delete`, `/facts clear`, `/forget`; `/delete <item>` drops facts sharing its key words).
On failure nothing changes and it retries after 30 min.
Topics (`items.topic`, `core.update_topics`, `llm.label_topics`, `bot.topics_job`, `/topic`): a derived
life-area label per item. The assistant proposes one on save (`save[].topic`); the job labels items with
none, 40 per AI call, accepting only ids from that batch (skipped ones get "Other"); retries after 10 min.
`clean_topic`/`known_topic` tidy it and reuse the user's existing spelling. Never touches `original_text`.
Error log (`issues` table, `core.log_issue`, sheet tab "Error log"): failures (no AI answered, voice not heard,
sheet read refused, a withheld reply, the sheet sync failing once per outage) and requests Pluto can't do (the
assistant's `cant` line). `detail` is Pluto's own plain words, never an exception's text (it can hold a link or a
key). It quotes the user, so `/forget` clears it, `/delete` drops entries for the item's words, and `/export`
includes it; the newest 500 are kept. Repeats (`core.similar_today`): before saving, an item with mostly the
same words (≥80% of the shorter title's search terms) saved earlier the same local day, of the same sort (to-do
vs note/idea), is held and Pluto asks "Save it again?" (`rep:add`/`rep:skip` buttons, `pending_repeat` setting).
The question lasts one message: a "yes" (or a repeat of the same ask) that proposes it again saves it, keeping
the first ask's words and time.

Reading a Google Sheet (`sheet_reader.py`) is optional and stays off until
`GOOGLE_SERVICE_ACCOUNT_FILE` is set. The assistant may ask to read a sheet (`read`), but core
opens it only if the user sent that link (in this message, or in an earlier message of theirs that
the assistant was shown); what it reads is data, is never saved, and nothing is ever written back
(the sign-in asks Google for read-only access). What to save or mark done comes only from the
first answer, which never saw the sheet (the answer that did only supplies the words), so a
hostile sheet can't make Pluto save, finish or open anything. The Google key file is a secret like
the other keys: keep it outside the repo.

## Layout

- `core.py` — the whole flow (`chat`, commands, buttons, time buckets, nudge
  selection, morning digest). Transport-agnostic and synchronous. Put new behaviour here. The model
  proposes (`reply`, `save`, `done`, `reschedule`, `read`, `cant`); core checks and applies (only the
  user's own open items can be marked done or moved; a moved item's reminders start afresh).
- `bot.py` — Telegram adapter only. `simulate.py` — terminal adapter, same flow.
  `api.py` — HTTP/JSON adapter for the iOS app (`../ios/`), same flow and same database (the app
  shows the Telegram user's memory). Bearer `PLUTO_API_TOKEN` (≥24 chars) on every route but
  `/api/health`; no token, no API (fail closed). Listens on 127.0.0.1 unless `PLUTO_API_HOST`;
  error bodies are Pluto's own words, never exception text. `bot.py` serves it in a thread when the
  token is set (its jobs keep running); `python api.py` alone also runs the jobs, writing nudges and
  the digest into the chat for the app to pick up. The app keeps no copy of the conversation.
  `watchdog.py` — exits the bot after 5 minutes without any answer from Telegram's
  long poll, so the supervisor (launchd, Railway) restarts it.
- `db.py` — SQLite. Every time-dependent function takes an optional `now`. Full-text
  search: external-content FTS5 indexes `items_fts` and `messages_fts`, kept in step by
  triggers (so `/delete` and `/forget` also clear search), `unicode61` without Porter
  stemming (Hinglish), `search_terms()` drops English/Hinglish filler words, and every word is
  quoted so user text can't break FTS5 syntax. If FTS5 is missing (`db.HAS_FTS = False`),
  search falls back to `LIKE`. `core.chat` sends open items + recent closed + search hits
  (items and older messages) instead of the whole history.
- `sheet_reader.py` — reads a Google Sheet the user links (read-only). Every Google call goes
  through `_get` and `_token`, so tests replace them.
- `llm.py` — the assistant (`respond`) and its system prompt. Tries Gemini → Groq →
  Z AI → NVIDIA Nemotron until one returns valid JSON (`PLUTO_PROVIDERS` sets the order); if all fail,
  core saves the raw note (rule 5).
  `offline.py` — rule-based stand-in for `simulate.py --offline`. Any object with
  `respond(message, history, items, now_local, prefer=None, related=())` works as the assistant.
- `stt.py` — voice-to-text: Groq Whisper → Gemini → Sarvam, whichever keys exist.
- `sheets.py` — one-way Google Sheet dashboard, two ways: an Apps Script web app the user
  deploys in their sheet (`apps_script/Code.gs`, secret word required, only Pluto's five tabs)
  or a service account (google-auth, already installed by google-genai). `core.sheet_tables()`
  builds the rows and `core.sheet_styles()` a role per row (`SHEET_ROLES`: header, alert, group, …) plus
  column widths; `apps_script/Code.gs` maps roles to colours (an old script ignores them).
  `core.sync_sheet()` writes only when the content changed. No formula
  injection from chat text: the API path writes `RAW`, the Apps Script path prefixes risky
  cells with `'` (in Python and again in the script). Keys and the script secret live only in
  `.env`; `.gitignore` also blocks common key file names. `python bot.py --dashboard-json`
  prints the same tabs as JSON for updating a sheet through Claude (README, option C).
- `mac/` — run as a macOS background app: `pluto.sh` (install/status/logs/restart/stop/uninstall,
  bash 3.2 compatible) registers a launchd agent written by `make_plist.py` (RunAtLoad,
  KeepAlive, optional `caffeinate -i`). It never reads `.env`; it only sets it to mode 600.
- `export_training.py` — exports the stored chat as JSONL, reading `messages` read-only, so
  `/delete` and `/forget` stay "for good". Do not add a second copy of conversations that
  outlives them.
- `tests/` — pytest with a fake assistant and fake Telegram objects; no network needed.

## Working on it

```bash
source .venv/bin/activate
pip install -r requirements-dev.txt
pytest                         # must pass before every commit
python simulate.py --offline   # try the flow in the terminal, no keys needed
python bot.py --check          # which keys are set in pluto.env (never prints values)
```

- Every rule above has a test; add one when you add behaviour.
- Tests must not touch the network or real keys. Use `FakeLLM`/`says` and the fakes in
  `tests/test_bot.py`; `tests/conftest.py` clears the Google settings and blocks Google
  sign-in, and `tests/test_sheet_reader.py` has a `FakeGoogle`.
- Python 3.11+ (google-genai requires it).

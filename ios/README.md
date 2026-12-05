# Heera for iPhone

A native SwiftUI app for Heeralal (Pluto). It talks to the same Python backend as the Telegram
bot, through a small HTTP API (`pluto/api.py`), so your items, chat, summary, facts and topics are
shared: anything you tell Heera on Telegram shows up in the app, and the other way round.

## What's in the app

| Telegram today | In the app |
|---|---|
| Chat by text in English, Hindi or Hinglish | **Chat** tab, same assistant and rules (`core.chat`) |
| Voice notes (Groq → Gemini → Sarvam) | 🎙 button records a voice note; the server transcribes it and answers |
| Reply to a message (incl. a voice note) | Hold a bubble → **Reply** |
| Inline buttons (Done, +1 day, Drop, Save again / Skip, model picker) | Buttons under bubbles; reminders and nudges from history get Done / +1 day / Drop too |
| Reminders at their time, follow-up nudges, morning digest | Reminders are scheduled **on the phone** as notifications at their due time, with Done / +1 day actions. Nudges and the digest appear in the chat and as notifications when the app syncs |
| `/list` | **Plate** tab: open items grouped Overdue / Today / Tomorrow / This week …, search, swipe to Done / +1 day / Drop / Delete, and a Done list |
| `/done` `/snooze` `/delete` | Swipe actions, item page, or type the command in Chat |
| `/topic` | **Memory › Topics**, and "Move to this topic" on an item |
| `/summary` `/facts` (`delete N`, `clear`) | **Memory** tab |
| `/digest` (on/off, time, now) | **Settings › Morning digest** |
| `/model` | **Settings › Which AI thinks first** |
| `/sheet` (`now`) | **Settings › Google Sheet** |
| `/export` | **Settings › Export everything**, then share the JSON |
| `/forget` | **Settings › Forget our chat history** |
| Reading a Google Sheet you link | Works in Chat exactly as on Telegram (the server reads it) |

Any `/command` typed in the chat also works, as on Telegram.

The phone keeps no copy of your conversation: it's fetched from the server each time, so
`/delete` and `/forget` stay "for good". The API token lives in the iOS Keychain.

## How reminders reach you

- **A reminder you set rings at its time** from the phone itself (local notification), even with
  no signal, and even if your Mac is asleep. The app re-schedules them whenever it syncs.
- **Follow-up nudges and the morning digest** are written into the chat by the server. The app
  shows them as notifications when it opens, and when iOS lets it refresh in the background
  (iOS decides how often: from about every 15 minutes to a few hours).
- If the Telegram bot is also running, it keeps sending these to Telegram too.

Instant push for nudges (APNs) is a later step; it needs an Apple push key on the server.

## 1. Run the backend for the app

On the Mac where Heera already runs (in `~/Heera-AI/pluto`):

1. Make a token and put it in `pluto.env`:
   ```bash
   python3 -c "import secrets; print(secrets.token_urlsafe(32))"
   # pluto.env
   PLUTO_API_TOKEN=<that value>
   ```
2. Restart Heera: `./mac/pluto.sh restart`. The bot now also serves the app's API on
   `127.0.0.1:8787`. `python bot.py --check` shows `iOS app API: ✓ ready`.
3. Let your iPhone reach it **privately over HTTPS** with [Tailscale](https://tailscale.com)
   (free for personal use):
   - Install Tailscale on the Mac and the iPhone and sign in to both with the same account.
   - On the Mac: `tailscale serve --bg 8787`. It prints an address like
     `https://your-mac.tailXXXX.ts.net`. That's the **server address** for the app.

   Only your own devices can open that address, and every request still needs the token.

Without Telegram, run `python api.py` instead of the bot: it serves the API and runs the reminder,
digest, summary, facts, topics and sheet jobs itself. `python api.py --offline` runs a demo with the
built-in rule-based assistant and its own database, no keys needed.

**Always-on (optional):** on Railway, add a web process `web: python api.py` with
`PLUTO_API_HOST=0.0.0.0` (Railway sets `PORT`), the same variables as the bot, and a volume for
`PLUTO_DB`. Use the Railway HTTPS domain as the server address. Run only one of the bot or
`api.py` jobs per database, so nudges aren't recorded twice (the bot with `PLUTO_API_TOKEN` set
serves the API itself).

## 2. Build and install from Xcode

You need a Mac with **Xcode 15 or newer** (iOS 17 SDK).

1. Open `ios/Heera.xcodeproj`.
2. Select the **Heera** target → **Signing & Capabilities**:
   - **Team:** pick your Apple Developer team.
   - **Bundle Identifier:** change `com.heeralal.heera` to one you own, e.g. `com.<yourname>.heera`.
   - Add the **Background Modes** capability if Xcode asks (Background fetch is already in Info.plist).
3. Plug in your iPhone (Developer Mode on), pick it as the run destination, press **Run**.
4. In the app: enter the server address and the token → **Connect** → allow notifications and,
   when you first record, the microphone.

## 3. TestFlight

Needs a paid **Apple Developer Program** membership (US$99/year).

1. In [App Store Connect](https://appstoreconnect.apple.com) → **Apps** → **+ New App**:
   platform iOS, name "Heera" (or any free name), the bundle id from step 2, SKU e.g. `heera-ios`.
2. In Xcode: set the run destination to **Any iOS Device (arm64)** → **Product › Archive**.
3. In the Organizer window: **Distribute App** → **App Store Connect** → **Upload**. Let Xcode
   manage signing.
4. After processing (10–30 minutes), App Store Connect → your app → **TestFlight**:
   - **Internal testing:** add yourself (and up to 100 team members). No review needed.
   - **External testers** need a short Beta App Review. Give the reviewer a demo server
     (`python api.py --offline` behind `tailscale funnel` or Railway) and a token in the
     review notes, since the app needs a server to sign in to.
5. Install **TestFlight** on the iPhone and accept the invite.

For each new build, bump **Build** (`CURRENT_PROJECT_VERSION`) in the target's General tab, then
archive and upload again. The app declares no non-exempt encryption (it only uses HTTPS), so
uploads skip the export-compliance question.

## Project layout

```
ios/
  Heera.xcodeproj         Xcode project (one app target, no dependencies)
  Heera/
    HeeraApp.swift        app entry, background refresh, notification actions
    RootView.swift        tabs + Connect screen
    ChatView.swift        chat, voice notes, reply-to, command menu
    ItemsView.swift       "On your plate": grouped items, swipe actions, item page
    MemoryView.swift      summary, profile facts, topics
    SettingsView.swift    digest, AI choice, notifications, Google Sheet, export, forget, server
    AppModel.swift        state and actions (server is the source of truth)
    APIClient.swift       calls to pluto/api.py
    Models.swift          JSON shapes, derived buttons for reminders in history
    Notifications.swift   local reminders, message notifications, background sync
    VoiceRecorder.swift   16 kHz mono WAV recording
    Settings.swift        server address (UserDefaults) and token (Keychain)
```

CI (`.github/workflows/ios.yml`) runs the backend tests and builds the app for the iOS Simulator
without signing on every pull request.

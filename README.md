# MyTimer - the break that waits

MyTimer is a lightweight Windows tray companion for people who work through long screen sessions. It gives a five-minute offline reset without a dashboard, a harsh alarm, or a reminder that ignores Windows Presentation Mode.

## Run it

Windows 10 or Windows 11 only.

1. Keep `Start MyTimer.vbs` and `MyTimer.ps1` in the same folder.
2. Double-click `Start MyTimer.vbs`.
3. Find the small MyTimer icon near the Windows clock. It may be inside the `^` hidden-icons menu.
4. Left-click the icon for the current countdown. Right-click the tray icon for Settings or Exit.

No installation, account, or internet connection is needed.

## What it does

- Uses a 45-minute rhythm by default. The user can choose a value from 30 to 60 minutes in five-minute steps; the choice is saved locally.
- Shows a compact countdown bubble instead of a large dashboard.
- Gives a short heads-up ten minutes before a reset, then a final countdown during the last 15 seconds.
- Lets the user choose `Not now - 10 min` for a short deferral, or pause MyTimer from its controls for an open-ended pause.
- Starts a five-minute dimmed, screen-free reset automatically when it is not delayed.
- Offers a single friendly offline prompt: for example, water, a stretch, looking away from the screen, or taking a few steps.
- Uses local time for more suitable prompt choices and avoids repeating recent prompts in the same session.
- Respects Windows presentation and full-screen signals. If Windows reports that it should stay quiet, an overdue reset is held and scheduled again after the quiet state ends.
- Keeps the dimmed reset active if the computer remains idle at the end of it, then starts a new rhythm only when the user returns.
- Can start when the user signs in to Windows.

## Privacy and local data

MyTimer does not send data anywhere. It does not use an account, calendar, contacts, microphone, camera, or network connection.

The selected break rhythm is stored locally at:

`%LOCALAPPDATA%\MyTimer\settings.json`

## Demo

1. Open the compact bubble and choose the down chevron to expand the controls.
2. Select `Run 15-sec demo`.
3. Watch the short countdown.
4. Do nothing and the dimmed reset starts automatically.
5. Choose `End break`, or wait for the demo reset to finish.

## Technology

The current app is a native Windows PowerShell/WPF tray application. `MyTimer.ps1` contains the application; `Start MyTimer.vbs` is only a tiny launcher that starts it without showing a PowerShell console window. The app uses `NotifyIcon` for the system tray, WPF for the bubbles and dimmed reset, Windows notification state for presentation awareness, and the Windows last-input API for the idle/return behavior.

It was designed and implemented with Codex and GPT-5.6 for OpenAI Build Week.

## Known limits

Windows does not expose every meeting or screen-sharing state to all desktop apps. MyTimer relies on Windows Presentation Mode and full-screen notification states, plus an explicit user-controlled Pause option. It does not claim to detect every Teams, Zoom, microphone, calendar, or screen-share situation.

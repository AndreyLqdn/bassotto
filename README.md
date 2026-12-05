# Bassotto

A bassotto who lives on your Mac. He rests on your Dock near the Trash (or wherever you drag
him), taps his paws as you type, keeps your focus sessions, reminds you to drink and rest,
gets sleepy at bedtime, and carries messages, photos and voice notes from your person.

> Made for two people. Early, but in daily use.

## What he does

- **Lives on the Dock.** Blinks, wags, taps a paw for every key you press, yawns when it's late,
  sleeps when you're away. Coats, sizes and a few things to wear.
- **Focus.** Double-click him for a Pomodoro; a glass pill under him shows the time and your one
  thing. Click the pill for the timer, your one thing, your thoughts and Focus mode.
- **Your day.** One Thing (one important task a day, with a journal), quick thoughts on ⌃⌥Space,
  water / stretch / 20-20-20 reminders, meeting heads-ups, morning weather, an end-of-day summary.
- **Two of you.** Pair two Macs with a code: messages, hearts, photos he holds in his mouth,
  files, voice messages, and the distance between you.
- **Polite.** Quiet during calls and in Focus mode, hidden from screen sharing, respects Reduce Motion.

## Install

Paste this into Terminal (macOS 14+, Apple Silicon):

```sh
curl -fsSL https://raw.githubusercontent.com/AndreyLqdn/bassotto/main/install.sh | bash
```

It downloads the latest release, puts Bassotto in `/Applications` and launches him.
Uninstall with the same command plus `-s -- --uninstall`.

Prefer to download by hand? Grab `Bassotto.zip` from [Releases](https://github.com/AndreyLqdn/bassotto/releases).
Builds aren't notarized yet, so the first time right-click the app → **Open**.

## Principles

- **Native only.** Swift, SwiftUI, AppKit and Apple frameworks. No third-party dependencies.
- **Light.** Illustrated sprites (outline + recolourable fill) on Core Animation. About 0% CPU at rest.
- **Private.** Stats, notes and settings stay on your Mac. Messages are end-to-end encrypted
  (ChaChaPoly, a key that exists only on the two paired Macs) and relayed through
  [ntfy.sh](https://ntfy.sh), which only ever sees ciphertext, timing and sizes.
- **No Xcode required.** Builds with the Command Line Tools and Swift Package Manager.

## Build

Requirements: an Apple Silicon Mac, macOS 14+, and recent Command Line Tools (`xcode-select --install`).

```sh
make run     # build, install to /Applications and launch
make dmg     # build a drag-to-Applications disk image: build/Bassotto.dmg
make build   # build only, into build/Bassotto.app
make clean
```

The app is signed with your Apple Development certificate if you have one, otherwise ad-hoc.
It isn't notarized: the first time it opens on another Mac, allow it in
**System Settings → Privacy & Security → Open Anyway**.

## Make it personal

Copy `Personal.example.json` to `Personal/Personal.json` and fill it in (names, the day you got
together, a birthday, notes he delivers on given days). The `Personal/` folder is gitignored and
only bundled into your own builds.

## Layout

```
Sources/Bassotto/
  Stage/        his spot on the Dock, behaviour, companion (rhythm), status popover
  Dog/          SpriteDog: poses, moods, coats, accessories, glass pill and bubbles
  Model/        settings, focus timer, typing stats, daily moments, personal content
  Rhythm/       calls (mic/camera), care reminders, bedtime, calendar
  OneThing/     one thing, thoughts, journal, quick capture, global shortcut
  Messages/     pairing, encrypted messenger (outbox, receipts), chat, voice notes, location
  Dashboard/    native dashboard window (SwiftUI + Charts)
  HUD/          top-right banners
  UI/           quick menu
  Onboarding/   first-launch welcome
  Audio/        synthesized sounds
  Services/     weather (Open-Meteo)
  System/       launch at login, Trash watcher
Support/Sprites/  pose sprites (<pose>-line.png + <pose>-fill.png) and accessories
scripts/          bundle.sh (build + sign), make-dmg.sh
```

## License

MIT. See [LICENSE](LICENSE).

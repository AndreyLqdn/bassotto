# Bassotto

A dachshund who lives on your Mac. He rests on your Dock near the Trash (or wherever you drag
him), blinks and wags while you work, runs your focus sessions, counts your typing, and falls
asleep when you step away.

> Early work in progress.

## Principles

- **Native only.** Swift, SwiftUI and AppKit, plus Apple frameworks. No third-party dependencies.
- **Light.** Hand-illustrated sprites (outline + recolourable fill) shown with Core Animation. About 0% CPU.
- **Private.** Everything he notices stays on your Mac.
- **No Xcode required.** Builds with the Command Line Tools and Swift Package Manager.

## Build

Requirements: macOS 14+ and the Command Line Tools (`xcode-select --install`).

```sh
make run     # build, install to /Applications, register the widget, launch
make build   # build only, into build/Bassotto.app
make clean
```

Add the widget: right-click the desktop → **Edit Widgets** → search "Bassotto".

## Make it personal

Copy `Personal.example.json` to `Personal/Personal.json` and fill it in.
The `Personal/` folder is gitignored, so your content is never committed.

## Layout

```
Sources/Bassotto/        menu bar app
  Stage/                 his spot on the Dock and his behaviour
  Dog/                   SpriteDog (illustrated poses, coat colours, focus bar, bubble)
  Model/                 settings, focus timer, typing stats (all local)
  Dashboard/             native dashboard window (SwiftUI + Charts)
  System/                launch at login
Sources/BassottoWidget/  WidgetKit extension
Support/                 Info.plists and entitlements
Support/Sprites/         pose sprites: <pose>-line.png + <pose>-fill.png
scripts/bundle.sh        builds, bundles and signs the .app (Apple Development cert if present, else ad-hoc)
```

## License

MIT. See [LICENSE](LICENSE).

# CookAssist — hands-free cooking for people who stutter (EECS 495 prototype)

## Web version (quickest demo)
```
cd CookAssist/web && python3 -m http.server 8495
```
Open http://localhost:8495 in **Safari** (uses Apple's speech) or Chrome. Tap the mic, allow access, talk at your own pace, then say "done" or pause.
No mic? Tap **?** → **Play a full demo**.

- **Cook** — big step text, live captions, timers, spoken replies, "Did you mean…?" choices, "I meant …" corrections
- **Recipe** — pick or paste a recipe; get easier-to-say command suggestions based on your hard sounds
- **Settings** — finish word / pause / adaptive extra time, spoken replies, My words (shortcuts + mishearing fixes), hard sounds, recent mix-ups

## iPhone app (SwiftUI)
Open `CookAssist.xcodeproj` in Xcode 16+, set your signing Team, run on an iPhone. Uses Apple's Speech framework.

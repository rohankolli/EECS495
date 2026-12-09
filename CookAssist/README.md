# CookAssist — hands-free cooking for people who stutter (EECS 495 prototype)

## iPhone app (SwiftUI)
Open `CookAssist.xcodeproj` in Xcode 16+, set your signing Team, and run on an iPhone. Uses Apple's Speech framework. First launch requires a short speech-profile, privacy, permission, and practice setup; reset it from Profile.

Kitchen is the default native destination. No recipe is selected until the user imports one. Profile contains the done-word listening control, difficult sounds, permanent shortcuts, confirmed learning examples, and local model reset controls. Recipe-specific voice suggestions are optional and remain active only for the selected recipe; they do not become permanent Profile shortcuts automatically. Microphone and speech recognition access are required for the hands-free native app; the optional personalization service can be unavailable without blocking core commands.

### Optional local personalization service

The native app can talk to the text-only FastAPI/PyTorch service in `personalization_service/`. Its character-level ranker is trained only from confirmed corrections and user-supplied profile features; it has no baked-in speech profile.

```sh
cd personalization_service
python3 -m venv .venv && . .venv/bin/activate
pip install -r requirements.txt
uvicorn app:app --host 127.0.0.1 --port 8000
```

It exposes `/health`, `/v1/interpret`, `/v1/feedback`, and `/v1/recommendations`. Only transcript corrections, profile features, command candidates, and recipe context are sent; raw audio is never persisted or uploaded. The deterministic Swift command engine remains the final action authority.

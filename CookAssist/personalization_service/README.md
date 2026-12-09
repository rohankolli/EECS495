# CookAssist personalization service

This is an optional local FastAPI service. It accepts transcript text, speech-profile features, deterministic command candidates, and recipe context. It never accepts or stores raw audio.

```sh
cd personalization_service
python3 -m venv .venv
. .venv/bin/activate
pip install -r requirements.txt
uvicorn app:app --host 0.0.0.0 --port 8000
```

Endpoints:

- `GET /health`
- `POST /v1/interpret`
- `POST /v1/feedback`
- `POST /v1/recommendations`
- `POST /v1/reset`

Training examples are stored under `COOKASSIST_DATA_DIR` (default `~/.cookassist`) as text-only JSON. After at least three confirmed corrections spanning at least two intents, the service trains a small character-level GRU candidate ranker in PyTorch and stores its weights locally. Before that—or if the service is unavailable—the deterministic iPhone command engine remains in use.

Recipe recommendations are profile-driven. `/v1/recommendations` returns an empty list until the user has entered at least one difficult sound. When a profile exists, each proposed alias must reduce the difficult-sound score of the underlying timer or food-safety command; recipe facts alone never create generic shortcuts.

Use `http://127.0.0.1:8000` from the iOS Simulator. For a physical iPhone, enter `http://<your-computer-LAN-IP>:8000` in Profile → Local personalization service URL.

Quick smoke test:

```sh
curl http://127.0.0.1:8000/health
curl -X POST http://127.0.0.1:8000/v1/feedback \
  -H 'Content-Type: application/json' \
  -d '{"transcript":"set a tymer","correction":"set a timer","intent":"Set timer","context":"smoke test","speechProfile":{"learningEnabled":true}}'
```

Submit three confirmed corrections, then call `/health` again; `personalized` should become `true`.

"""CookAssist's optional, self-hosted text personalization service.

Only transcript text, corrections, profile features, and recipe context enter this
process. Raw microphone buffers are intentionally not part of any request schema.
The deterministic iPhone CommandEngine remains the execution authority.
"""

from __future__ import annotations

import difflib
import json
import os
import re
import threading
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from fastapi import FastAPI
from pydantic import BaseModel, Field

try:  # The service can still provide a deterministic fallback if torch is absent.
    import torch
    from torch import nn
except ImportError:  # pragma: no cover - exercised only in minimal installs
    torch = None
    nn = None


MODEL_VERSION = "cookassist-char-ranker-4"
MIN_PERSONALIZED_EXAMPLES = 3
DATA_DIR = Path(os.environ.get("COOKASSIST_DATA_DIR", str(Path.home() / ".cookassist")))
EXAMPLES_FILE = DATA_DIR / "training_examples.json"
MODEL_FILE = DATA_DIR / "model.json"
MODEL_WEIGHTS_FILE = DATA_DIR / "ranker.pt"
_lock = threading.Lock()
_ranker_cache: Any = None
_ranker_example_count = 0


class SpeechProfile(BaseModel):
    # The client supplies the user's chosen word after onboarding. Empty means
    # no user-specific completion word has been configured yet.
    doneWord: str = ""
    difficultSounds: list[str] = Field(default_factory=list)
    shortcuts: list[dict[str, Any]] = Field(default_factory=list)
    substitutions: list[dict[str, Any]] = Field(default_factory=list)
    preferredUnit: str = "US customary"
    learningEnabled: bool = True


class RecipeContext(BaseModel):
    title: str = ""
    steps: list[str] = Field(default_factory=list)
    ingredients: list[str] = Field(default_factory=list)
    activeTimers: list[dict[str, Any]] = Field(default_factory=list)
    events: list[dict[str, Any]] = Field(default_factory=list)


class Candidate(BaseModel):
    label: str
    confidence: float = 0.0
    requiresConfirmation: bool = False


class InterpretRequest(BaseModel):
    transcript: str
    speechProfile: SpeechProfile = Field(default_factory=SpeechProfile)
    recipeContext: RecipeContext = Field(default_factory=RecipeContext)
    candidates: list[Candidate] = Field(default_factory=list)


class InterpretResponse(BaseModel):
    correctedText: str
    candidates: list[Candidate]
    confidence: float
    requiresConfirmation: bool
    modelVersion: str


class FeedbackRequest(BaseModel):
    transcript: str
    correction: str
    intent: str
    context: str = ""
    speechProfile: SpeechProfile = Field(default_factory=SpeechProfile)


class FeedbackResponse(BaseModel):
    stored: bool
    exampleCount: int
    modelVersion: str


class RecommendationRequest(BaseModel):
    recipe: RecipeContext
    difficultSounds: list[str] = Field(default_factory=list)
    activeShortcuts: list[dict[str, Any]] = Field(default_factory=list)
    substitutions: list[dict[str, Any]] = Field(default_factory=list)
    preferredUnit: str = "US customary"


class Recommendation(BaseModel):
    phrase: str
    expansion: str
    reason: str
    confidence: float
    conflict: str | None = None


class RecommendationResponse(BaseModel):
    recommendations: list[Recommendation]
    modelVersion: str


class HealthResponse(BaseModel):
    status: str
    modelVersion: str
    examples: int
    personalized: bool


class ResetResponse(BaseModel):
    deleted: int


class CharacterEncoder(nn.Module if nn else object):
    """Small character encoder used by the ranking head once examples exist."""

    def __init__(self, vocab_size: int = 128, embedding_size: int = 24, hidden_size: int = 48):
        if nn:
            super().__init__()
            self.embedding = nn.Embedding(vocab_size, embedding_size)
            self.gru = nn.GRU(embedding_size, hidden_size, batch_first=True)
            self.output_size = hidden_size

    def forward(self, values):  # pragma: no cover - model is exercised when torch is installed
        embedded = self.embedding(values)
        _, hidden = self.gru(embedded)
        return hidden[-1]


class PersonalizedRanker(nn.Module if nn else object):
    """Character-level encoder plus a candidate-ranking head."""

    def __init__(self):
        if nn:
            super().__init__()
            self.encoder = CharacterEncoder()
            self.head = nn.Sequential(nn.Linear(self.encoder.output_size, 32), nn.ReLU(), nn.Linear(32, 1))

    def forward(self, encoded_text):  # pragma: no cover
        return self.head(self.encoder(encoded_text)).squeeze(-1)


app = FastAPI(title="CookAssist Personalization", version=MODEL_VERSION)


def _ensure_store() -> None:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    if not EXAMPLES_FILE.exists():
        EXAMPLES_FILE.write_text("[]", encoding="utf-8")
    if not MODEL_FILE.exists():
        MODEL_FILE.write_text(json.dumps({"version": MODEL_VERSION}), encoding="utf-8")


def _encode_pair(transcript: str, candidate: str):
    """Encode a transcript/candidate pair without any user-specific vocabulary."""
    if torch is None:
        return None
    joined = f"{_normalize(transcript)}\x1f{_normalize(candidate)}"
    values = [min(ord(char), 127) for char in joined[:192]]
    values += [0] * (192 - len(values))
    return torch.tensor(values, dtype=torch.long)


def _train_ranker(examples: list[dict[str, Any]]):
    """Train only from explicit transcript corrections supplied by the user."""
    global _ranker_cache, _ranker_example_count
    if torch is None or nn is None or len(examples) < MIN_PERSONALIZED_EXAMPLES:
        return None

    intents = list(dict.fromkeys(
        str(example.get("intent", "")).strip()
        for example in examples
        if str(example.get("intent", "")).strip()
    ))
    if len(intents) < 2:
        return None

    model = PersonalizedRanker()
    optimizer = torch.optim.Adam(model.parameters(), lr=0.003)
    loss_fn = nn.BCEWithLogitsLoss()
    model.train()

    for _ in range(18):
        for example in examples:
            transcript = str(example.get("transcript", ""))
            positive = str(example.get("intent", "")).strip()
            if not transcript or not positive:
                continue
            negatives = [intent for intent in intents if intent != positive][:2]
            pairs = [(positive, 1.0)] + [(negative, 0.0) for negative in negatives]
            for candidate, target in pairs:
                encoded = _encode_pair(transcript, candidate).unsqueeze(0)
                prediction = model(encoded)
                loss = loss_fn(prediction, torch.tensor([target], dtype=torch.float32))
                optimizer.zero_grad()
                loss.backward()
                optimizer.step()

    model.eval()
    _ensure_store()
    torch.save({"state_dict": model.state_dict(), "exampleCount": len(examples)}, MODEL_WEIGHTS_FILE)
    MODEL_FILE.write_text(json.dumps({
        "version": MODEL_VERSION,
        "exampleCount": len(examples),
        "type": "character-gru-candidate-ranker",
    }), encoding="utf-8")
    _ranker_cache = model
    _ranker_example_count = len(examples)
    return model


def _get_ranker(examples: list[dict[str, Any]]):
    """Load the user-specific ranker, training it when new examples arrive."""
    global _ranker_cache, _ranker_example_count
    if torch is None or nn is None or len(examples) < MIN_PERSONALIZED_EXAMPLES:
        return None
    if _ranker_cache is not None and _ranker_example_count == len(examples):
        return _ranker_cache

    _ensure_store()
    try:
        metadata = json.loads(MODEL_FILE.read_text(encoding="utf-8"))
        if (MODEL_WEIGHTS_FILE.exists()
                and metadata.get("version") == MODEL_VERSION
                and metadata.get("exampleCount") == len(examples)):
            model = PersonalizedRanker()
            saved = torch.load(MODEL_WEIGHTS_FILE, map_location="cpu")
            model.load_state_dict(saved["state_dict"])
            model.eval()
            _ranker_cache = model
            _ranker_example_count = len(examples)
            return model
    except (OSError, KeyError, RuntimeError, TypeError, ValueError, json.JSONDecodeError):
        pass
    return _train_ranker(examples)


def _read_examples() -> list[dict[str, Any]]:
    _ensure_store()
    try:
        return json.loads(EXAMPLES_FILE.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return []


def _normalize(text: str) -> str:
    text = text.lower().replace("°", " degrees ")
    text = re.sub(r"[^a-z0-9'\-\.]+", " ", text)
    tokens: list[str] = []
    fillers = {"um", "uh", "uhh", "umm", "er", "erm", "ah", "hmm"}
    for token in text.split():
        token = token.split("-")[-1]
        token = re.sub(r"(.)\1{2,}", r"\1\1", token)
        if token not in fillers and (not tokens or tokens[-1] != token):
            tokens.append(token)
    return " ".join(tokens)


def _substitute(text: str, profile: SpeechProfile) -> str:
    """Apply intentional user aliases before ranking command candidates.

    These mappings mean "I choose to say X when I mean Y". They are distinct
    from transcript corrections, which are stored as training examples by the
    feedback endpoint and are never inferred into this list.
    """
    prepared = f" {_normalize(text)} "
    # Prefer longer aliases when phrases overlap, so a user-defined phrase is
    # treated as one deliberate replacement rather than several word edits.
    substitutions = sorted(profile.substitutions, key=lambda item: len(str(item.get("heard", ""))), reverse=True)
    for substitution in substitutions:
        heard = _normalize(str(substitution.get("heard", "")))
        meant = _normalize(str(substitution.get("meant", "")))
        if heard and meant:
            prepared = prepared.replace(f" {heard} ", f" {meant} ")
    return prepared.strip()


def _similarity(left: str, right: str) -> float:
    return difflib.SequenceMatcher(None, left, right).ratio()


def _difficulty_penalty(text: str, difficult_sounds: list[str]) -> float:
    """Turn the user's difficult sounds into a ranking feature, not just UI metadata."""
    normalized = _normalize(text)
    sounds = [sound.lower().strip() for sound in difficult_sounds if sound.strip()]
    matches = sum(normalized.count(sound) for sound in sounds)
    return min(0.24, matches * 0.08)


def _matched_difficult_sounds(text: str, difficult_sounds: list[str]) -> list[str]:
    normalized = _normalize(text)
    return [sound.lower().strip() for sound in difficult_sounds
            if sound.strip() and sound.lower().strip() in normalized]


def _word_correction(transcript: str, correction: str) -> dict[str, str] | None:
    """Extract an explicit one-word correction from two complete commands."""
    old_words = _normalize(transcript).split()
    new_words = _normalize(correction).split()
    if not old_words or not new_words:
        return None

    prefix = 0
    while prefix < len(old_words) and prefix < len(new_words) and old_words[prefix] == new_words[prefix]:
        prefix += 1
    old_end = len(old_words)
    new_end = len(new_words)
    while old_end > prefix and new_end > prefix and old_words[old_end - 1] == new_words[new_end - 1]:
        old_end -= 1
        new_end -= 1

    old = old_words[prefix:old_end]
    new = new_words[prefix:new_end]
    if len(new) != 1:
        return None
    if len(old) == 1 and old[0] != new[0]:
        return {"from": old[0], "to": new[0]}
    # A confirmed stutter correction can look like
    # "chick chicken" -> "chicken". Store the fragment mapping too.
    for source in old:
        if source != new[0] and new[0].startswith(source):
            return {"from": source, "to": new[0]}
    return None


def _apply_learned_word_corrections(text: str, examples: list[dict[str, Any]]) -> str:
    """Apply only explicit one-word corrections learned from prior feedback."""
    words = _normalize(text).split()
    if not words:
        return ""
    for example in reversed(examples):
        mapping = example.get("wordCorrection")
        if not isinstance(mapping, dict):
            continue
        source = _normalize(str(mapping.get("from", "")))
        target = _normalize(str(mapping.get("to", "")))
        if source and target and source in words:
            words[words.index(source)] = target
    return " ".join(words)


def _rank_candidates(request: InterpretRequest, examples: list[dict[str, Any]], ranker=None) -> list[Candidate]:
    ranked: list[Candidate] = []
    for candidate in request.candidates:
        score = max(0.0, min(1.0, candidate.confidence))
        if ranker is not None and torch is not None:
            encoded = _encode_pair(request.transcript, candidate.label).unsqueeze(0)
            with torch.no_grad():
                learned_score = float(torch.sigmoid(ranker(encoded)).item())
            # Keep the deterministic candidate confidence authoritative while
            # allowing the user's examples to change the ranking.
            score = (score * 0.65) + (learned_score * 0.35)
        score -= _difficulty_penalty(candidate.label, request.speechProfile.difficultSounds)
        for example in examples:
            if _similarity(_normalize(request.transcript), _normalize(str(example.get("transcript", "")))) >= 0.62:
                if str(example.get("intent", "")).lower() in candidate.label.lower():
                    score = min(0.99, score + 0.18)
                if _similarity(_normalize(str(example.get("correction", ""))), _normalize(request.transcript)) >= 0.7:
                    score = min(0.99, score + 0.08)
        ranked.append(candidate.model_copy(update={
            "confidence": round(score, 3),
            "requiresConfirmation": score < 0.82,
        }))
    return sorted(ranked, key=lambda item: item.confidence, reverse=True)[:3]


@app.get("/health", response_model=HealthResponse)
def health() -> HealthResponse:
    stored_examples = _read_examples()
    examples = len(stored_examples)
    ranker = _get_ranker(stored_examples)
    return HealthResponse(status="ok", modelVersion=MODEL_VERSION, examples=examples,
                          personalized=ranker is not None)


@app.post("/v1/interpret", response_model=InterpretResponse)
def interpret(request: InterpretRequest) -> InterpretResponse:
    examples = _read_examples()
    ranker = _get_ranker(examples)
    corrected = _substitute(request.transcript, request.speechProfile)
    corrected = _apply_learned_word_corrections(corrected, examples)
    for example in examples:
        if _similarity(_normalize(request.transcript), _normalize(str(example.get("transcript", "")))) >= 0.86:
            corrected = _normalize(str(example.get("correction", corrected)))
            break
    candidates = _rank_candidates(request, examples, ranker) if ranker is not None else request.candidates
    confidence = candidates[0].confidence if candidates else 0.0
    requires_confirmation = confidence < 0.82 or (any(char.isdigit() for char in corrected) and confidence < 0.95)
    return InterpretResponse(correctedText=corrected, candidates=candidates, confidence=confidence,
                             requiresConfirmation=requires_confirmation, modelVersion=MODEL_VERSION)


@app.post("/v1/feedback", response_model=FeedbackResponse)
def feedback(request: FeedbackRequest) -> FeedbackResponse:
    if not request.speechProfile.learningEnabled:
        return FeedbackResponse(stored=False, exampleCount=len(_read_examples()), modelVersion=MODEL_VERSION)
    example = {
        "transcript": request.transcript,
        "correction": request.correction,
        "intent": request.intent,
        "context": request.context,
        "difficultSounds": request.speechProfile.difficultSounds,
        "wordCorrection": _word_correction(request.transcript, request.correction),
        "timestamp": datetime.now(timezone.utc).isoformat(),
        "modelVersion": MODEL_VERSION,
    }
    with _lock:
        examples = _read_examples()
        examples.append(example)
        _ensure_store()
        EXAMPLES_FILE.write_text(json.dumps(examples, indent=2), encoding="utf-8")
    _get_ranker(examples)
    return FeedbackResponse(stored=True, exampleCount=len(examples), modelVersion=MODEL_VERSION)


@app.post("/v1/reset", response_model=ResetResponse)
def reset() -> ResetResponse:
    global _ranker_cache, _ranker_example_count
    with _lock:
        examples = _read_examples()
        _ensure_store()
        EXAMPLES_FILE.write_text("[]", encoding="utf-8")
        if MODEL_WEIGHTS_FILE.exists():
            MODEL_WEIGHTS_FILE.unlink()
        MODEL_FILE.write_text(json.dumps({"version": MODEL_VERSION}), encoding="utf-8")
    _ranker_cache = None
    _ranker_example_count = 0
    return ResetResponse(deleted=len(examples))


@app.post("/v1/recommendations", response_model=RecommendationResponse)
def recommendations(request: RecommendationRequest) -> RecommendationResponse:
    existing = {str(item.get("phrase", "")).lower() for item in request.activeShortcuts}
    existing.update(str(item.get("heard", "")).lower() for item in request.substitutions)
    suggestions: list[Recommendation] = []
    text = " ".join(request.recipe.ingredients + request.recipe.steps).lower()

    # Do not invent aliases before the user has described an actual speech
    # difficulty. Recipe facts alone are not evidence that a shortcut is useful.
    if not any(str(sound).strip() for sound in request.difficultSounds):
        return RecommendationResponse(recommendations=[], modelVersion=MODEL_VERSION)

    def choose_phrase(options: list[str], target: str) -> str | None:
        target_penalty = _difficulty_penalty(target, request.difficultSounds)
        eligible = [option for option in options
                    if option.lower() not in existing
                    and _difficulty_penalty(option, request.difficultSounds) < target_penalty]
        return min(eligible, key=lambda option: (len(_matched_difficult_sounds(option, request.difficultSounds)), len(option))) if eligible else None

    def difficulty_note(phrase: str) -> str:
        matched = _matched_difficult_sounds(phrase, request.difficultSounds)
        return " It avoids the sound(s) you marked as difficult: " + ", ".join(matched) + "." if matched else " It avoids the difficult sounds in your speech profile."

    for protein in ("chicken", "beef", "pork", "fish", "salmon", "egg"):
        if protein in text:
            target = f"what temperature for {protein}"
            phrase = choose_phrase(["heat check", "doneness", "ready check", "safe heat"], target)
            if phrase:
                suggestions.append(Recommendation(phrase=phrase, expansion=target,
                                                  reason=f"The recipe mentions {protein}; this keeps the visual safety question.{difficulty_note(phrase)}",
                                                  confidence=0.86, conflict=None))
            break
    for index, step in enumerate(request.recipe.steps, start=1):
        match = re.search(r"\b(\d+)\s*(minutes?|mins?|hours?|seconds?)\b", step, re.I)
        if match:
            target = f"set timer {match.group(1)} {match.group(2)}"
            phrase = choose_phrase([f"start alarm {index}", f"begin alarm {index}", f"ring {index}", f"bell {index}"], target)
            if phrase:
                suggestions.append(Recommendation(phrase=phrase, expansion=target,
                                                  reason=f"Your profile marks a sound in this timer command as difficult; this phrase preserves the step-{index} timer action.{difficulty_note(phrase)}",
                                                  confidence=0.8, conflict=None))
    return RecommendationResponse(recommendations=suggestions[:8], modelVersion=MODEL_VERSION)

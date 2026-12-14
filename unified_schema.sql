-- Two Cuts: unified schema (DRAFT v0.1)
-- Merges: repo MVP spec (users, voice_memos), Drive Integrated Design Doc
-- (VAD, Plutchik, LIWC, Burns distortions, narrative_arc_evolution),
-- and the pitch deck / Specific Aims (safety review, consent, Growth Vectors).
-- Target: PostgreSQL 14+.

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- ---------- Enums ----------
CREATE TYPE plutchik_primary AS ENUM
  ('joy','trust','fear','surprise','sadness','disgust','anger','anticipation');
CREATE TYPE narrative_function AS ENUM
  ('scene','emotion_dump','meaning_making','decision_point','integration_reflection','planning_future');
CREATE TYPE cognitive_state AS ENUM
  ('overloaded','scattered','ruminating','calm','focused','numb','shutdown');
CREATE TYPE embodiment_state AS ENUM
  ('hypercognitive_disembodied','head_heavy_body_ignored','partially_embodied','grounded','somatically_overwhelmed');
CREATE TYPE time_reference AS ENUM ('past','present','future','mixed');
CREATE TYPE meta_theme AS ENUM ('trauma','conflict','hope','shame','absurdity');
CREATE TYPE burns_distortion AS ENUM (
  'all_or_nothing','overgeneralization','mental_filter','disqualifying_positive',
  'jumping_to_conclusions','magnification_minimization','emotional_reasoning',
  'should_statements','labeling','personalization');
CREATE TYPE arc_archetype AS ENUM
  ('victim_survivor_thriver','tragedy_rebirth_hero','stasis_call_return');
CREATE TYPE risk_status AS ENUM ('open','under_review','cleared','escalated');
CREATE TYPE study_arm AS ENUM ('two_cuts','structured_journaling');

-- ---------- Users and consent ----------
CREATE TABLE users (
  user_id      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_name    TEXT NOT NULL,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE consents (                      -- consent-managed data use
  consent_id   UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id      UUID NOT NULL REFERENCES users ON DELETE CASCADE,
  scope        TEXT NOT NULL,                -- e.g. 'analysis','research','clinician_review'
  granted      BOOLEAN NOT NULL,
  recorded_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE study_enrollment (              -- Phase I RCT (N=120)
  user_id         UUID PRIMARY KEY REFERENCES users ON DELETE CASCADE,
  arm             study_arm NOT NULL,
  baseline_phq9   SMALLINT CHECK (baseline_phq9 BETWEEN 10 AND 14),  -- mild only
  enrolled_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE phq9_assessments (
  assessment_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id       UUID NOT NULL REFERENCES users ON DELETE CASCADE,
  week          SMALLINT NOT NULL CHECK (week BETWEEN 0 AND 12),
  score         SMALLINT NOT NULL CHECK (score BETWEEN 0 AND 27),
  UNIQUE (user_id, week)
);

-- ---------- Voice memos (raw layer = "Cut One") ----------
CREATE TABLE voice_memos (
  voice_memo_id      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id            UUID NOT NULL REFERENCES users ON DELETE CASCADE,
  recorded_at        TIMESTAMPTZ NOT NULL,
  audio_url          TEXT,
  transcription_text TEXT,
  created_at         TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX ON voice_memos (user_id, recorded_at);

-- ---------- Analysis layers (one row per memo per model run) ----------
-- Every layer carries model_version + confidence so results stay auditable.
CREATE TABLE emotion_analysis (               -- Layer 1 (VAD) + Layer 2 (Plutchik)
  analysis_id        UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  voice_memo_id      UUID NOT NULL REFERENCES voice_memos ON DELETE CASCADE,
  model_version      TEXT NOT NULL,
  valence            REAL CHECK (valence   BETWEEN 0 AND 1),
  arousal            REAL CHECK (arousal   BETWEEN 0 AND 1),
  dominance          REAL CHECK (dominance BETWEEN 0 AND 1),
  plutchik_primary   plutchik_primary,
  plutchik_secondary plutchik_primary,
  fine_label         TEXT,                   -- e.g. 'anxiety','frustration' (see emotion_lexicon)
  emotion_intensity  REAL CHECK (emotion_intensity BETWEEN 0 AND 1),
  confidence         REAL CHECK (confidence BETWEEN 0 AND 1),
  raw_sentiment      JSONB,
  created_at         TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Maps finer labels used in the sample data onto the 8 Plutchik primaries.
CREATE TABLE emotion_lexicon (
  fine_label TEXT PRIMARY KEY,
  parent     plutchik_primary NOT NULL,
  note       TEXT
);
INSERT INTO emotion_lexicon VALUES
  ('anxiety','fear','low-to-mid intensity fear with anticipation'),
  ('frustration','anger','low-intensity anger');

CREATE TABLE narrative_analysis (             -- structure and state tags from the MVP spec
  analysis_id        UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  voice_memo_id      UUID NOT NULL REFERENCES voice_memos ON DELETE CASCADE,
  model_version      TEXT NOT NULL,
  narrative_function narrative_function,
  cognitive_state    cognitive_state,
  embodiment_state   embodiment_state,
  time_reference     time_reference,
  flavor_tags        TEXT[] NOT NULL DEFAULT '{}',      -- 'SEE:window','FEEL:ground','HEAR:music'
  meta_themes        meta_theme[] NOT NULL DEFAULT '{}',
  reframe_opportunity_score REAL CHECK (reframe_opportunity_score BETWEEN 0 AND 1),
  created_at         TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE liwc_metrics (                   -- linguistic biomarkers
  voice_memo_id        UUID PRIMARY KEY REFERENCES voice_memos ON DELETE CASCADE,
  liwc_version         TEXT NOT NULL,         -- 'LIWC-22' or 'LIWC2007'
  word_count           INTEGER,
  first_person_singular REAL,                 -- I/me/my
  first_person_plural   REAL,                 -- we/us
  focus_past           REAL,
  focus_present        REAL,
  focus_future         REAL,
  temporal_orientation REAL GENERATED ALWAYS AS (focus_future - focus_past) STORED,
  insight              REAL,
  cause                REAL,
  absolutist           REAL,
  pos_emotion          REAL,
  neg_emotion          REAL
);

CREATE TABLE distortion_detections (          -- Burns' 10; flag only if confidence >= 0.75
  detection_id   UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  voice_memo_id  UUID NOT NULL REFERENCES voice_memos ON DELETE CASCADE,
  distortion     burns_distortion NOT NULL,
  evidence       TEXT[] NOT NULL DEFAULT '{}',  -- quoted phrases from the transcript
  confidence     REAL NOT NULL CHECK (confidence BETWEEN 0 AND 1),
  severity       TEXT CHECK (severity IN ('low','medium','high')),
  model_version  TEXT NOT NULL,
  flagged        BOOLEAN GENERATED ALWAYS AS (confidence >= 0.75) STORED
);

-- ---------- Layer 3: longitudinal transformation (core IP) ----------
CREATE TABLE narrative_arc_evolution (
  arc_id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id              UUID NOT NULL REFERENCES users ON DELETE CASCADE,
  window_start         DATE NOT NULL,
  window_end           DATE NOT NULL,
  archetype            arc_archetype,
  arc_stability_score  REAL CHECK (arc_stability_score BETWEEN 0 AND 1),
  agency_score         REAL,                  -- agency-verb share
  distortion_rate      REAL,                  -- flagged distortions per memo
  temporal_orientation REAL,
  callback_density     REAL,
  transition_markers   JSONB,                 -- agency verbs up, absolutes down, future tense up
  UNIQUE (user_id, window_start, window_end)
);

CREATE TABLE motifs (                         -- recurring objects/themes for callbacks
  motif_id  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id   UUID NOT NULL REFERENCES users ON DELETE CASCADE,
  label     TEXT NOT NULL,
  UNIQUE (user_id, label)
);
CREATE TABLE motif_occurrences (
  motif_id      UUID REFERENCES motifs ON DELETE CASCADE,
  voice_memo_id UUID REFERENCES voice_memos ON DELETE CASCADE,
  PRIMARY KEY (motif_id, voice_memo_id)
);

-- ---------- Reframe artifacts ("Cut Two") ----------
-- Structural views over the user's OWN memos. No generated advice text.
CREATE TABLE reframe_artifacts (
  artifact_id   UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id       UUID NOT NULL REFERENCES users ON DELETE CASCADE,
  kind          TEXT NOT NULL CHECK (kind IN ('callback','contrast','cluster','timeline')),
  memo_ids      UUID[] NOT NULL,              -- ordered
  trigger_arousal REAL,                       -- must exceed 0.6 to surface
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ---------- Safety ----------
CREATE TABLE risk_flags (
  flag_id        UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  voice_memo_id  UUID NOT NULL REFERENCES voice_memos ON DELETE CASCADE,
  reason         TEXT NOT NULL,
  score          REAL,
  status         risk_status NOT NULL DEFAULT 'open',
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE clinician_reviews (              -- weekly licensed-clinician review
  review_id    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  flag_id      UUID NOT NULL REFERENCES risk_flags ON DELETE CASCADE,
  reviewer_id  TEXT NOT NULL,
  outcome      risk_status NOT NULL,
  escalation_log TEXT,                         -- explicit escalation logging
  reviewed_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ---------- Validation ----------
CREATE TABLE expert_ratings (                 -- therapist review of 100 pairs, target agreement > 0.85
  rating_id      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  detection_id   UUID REFERENCES distortion_detections ON DELETE CASCADE,
  rater_id       TEXT NOT NULL,
  distortion_correct BOOLEAN,
  style_appropriate  SMALLINT CHECK (style_appropriate BETWEEN 1 AND 5),
  fidelity           SMALLINT CHECK (fidelity BETWEEN 1 AND 5)
);

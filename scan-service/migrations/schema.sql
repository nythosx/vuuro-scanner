CREATE TABLE IF NOT EXISTS scan_sessions (
    id TEXT PRIMARY KEY,
    property_id TEXT NOT NULL,
    unit_id TEXT NOT NULL,
    organisation_id TEXT NOT NULL,
    purpose TEXT NOT NULL,
    created_at TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'created',
    -- Privacy/ACL (hard constraint #3). access_token is the credential every
    -- read/write to this session must present — knowing `id` (which can leak
    -- via URLs/logs) is deliberately not sufficient on its own, so there is
    -- no "anyone with the link" default. occupied/consent_obtained enforce
    -- that an occupied unit cannot be captured without recorded consent.
    access_token TEXT NOT NULL,
    occupied INTEGER NOT NULL DEFAULT 0,
    consent_obtained INTEGER NOT NULL DEFAULT 0,
    -- Enterprise hardening: token lifecycle (docs/adr/0003 flagged "no token
    -- rotation/expiry" as a known limit). expires_at is set at creation from
    -- either a caller-supplied access_token_ttl_seconds or a 90-day default,
    -- and refreshed on every POST .../rotate-token call.
    expires_at TEXT NOT NULL DEFAULT '',
    access_token_hash TEXT NOT NULL DEFAULT '',
    deletion_requested_at TEXT NOT NULL DEFAULT '',
    default_floor TEXT NOT NULL DEFAULT ''
);

-- Idempotency for POST .../capture (enterprise reliability hardening): a
-- mobile client retrying an upload after a dropped response on flaky
-- on-site connectivity must not append the same room twice. One row per
-- (session, key) pair; a repeat key within the same session replays the
-- stored response instead of re-running the adapter.
CREATE TABLE IF NOT EXISTS idempotency_keys (
    scan_session_id TEXT NOT NULL,
    idempotency_key TEXT NOT NULL,
    response_json TEXT NOT NULL,
    created_at TEXT NOT NULL,
    -- Adjacent-case fix: a key reused with a genuinely different request body
    -- (client bug, or two distinct rooms captured under the same key) used to
    -- silently replay the FIRST cached response instead of processing the new
    -- one — the fix that prevents double-append on a true retry was silently
    -- dropping real capture data on a key collision. sha256 of the fields
    -- that define "the same request", set once at claim time and compared on
    -- every subsequent lookup under this key.
    request_fingerprint TEXT NOT NULL DEFAULT '',
    PRIMARY KEY (scan_session_id, idempotency_key)
);

-- Fixed-window rate limiting (enterprise hardening): scan-service/README.md
-- "Known limits" flagged unlimited session creation as accepted-for-now risk
-- for a local-dev-only window. bucket is caller-IP + route, so different
-- routes/callers get independent windows.
CREATE TABLE IF NOT EXISTS rate_limit_events (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    bucket TEXT NOT NULL,
    occurred_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_rate_limit_events_bucket ON rate_limit_events(bucket, occurred_at);

-- One row per session. Phase 1 is single-room; Phase 2 (multi-room stitching)
-- is expected to still key on scan_session_id, not add a new identity axis.
CREATE TABLE IF NOT EXISTS floor_plans (
    scan_session_id TEXT PRIMARY KEY REFERENCES scan_sessions(id),
    capture_provider TEXT NOT NULL,
    captured_at TEXT NOT NULL,
    measurement_basis TEXT NOT NULL,
    contract_json TEXT NOT NULL
);

-- Audited access (hard constraint #3): every attempt to read or write a
-- session is recorded, including denied ones — an audit trail that only
-- logs successes would miss exactly the attempts worth auditing.
CREATE TABLE IF NOT EXISTS access_log (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    scan_session_id TEXT NOT NULL,
    action TEXT NOT NULL,
    outcome TEXT NOT NULL,
    occurred_at TEXT NOT NULL
);
-- access_log is the busiest table in the service — every authorizeSession()
-- call writes a row here, granted or denied, and (unlike rate_limit_events)
-- it's never pruned or capped by design, since it's the audit trail. Without
-- this index, GET .../access-log's WHERE scan_session_id = :id was a full
-- table scan across every session's rows, not just the requested session's —
-- confirmed live via EXPLAIN QUERY PLAN (SCAN access_log before, SEARCH
-- access_log USING INDEX ... after). Composite on (scan_session_id, id) to
-- also satisfy the query's ORDER BY id ASC directly from the index.
CREATE INDEX IF NOT EXISTS idx_access_log_session ON access_log(scan_session_id, id);

-- Admin imports: bundles imported from other Scan Service instances.
-- Each row is one .vuuroscan bundle the admin has uploaded, kept alongside
-- native sessions in this same database. De-duplication is deliberately
-- not enforced: re-importing the same bundle creates a new row, and the
-- admin panel shows every import so duplicates are visible and can be
-- cleaned up explicitly.
CREATE TABLE IF NOT EXISTS imported_scans (
    import_id TEXT PRIMARY KEY,
    format TEXT NOT NULL,
    exported_at TEXT NOT NULL,
    imported_at TEXT NOT NULL,
    scan_service_base_url TEXT,
    session_id TEXT NOT NULL,
    property_id TEXT NOT NULL,
    unit_id TEXT NOT NULL,
    organisation_id TEXT NOT NULL,
    purpose TEXT NOT NULL,
    signature_status TEXT NOT NULL,
    signature_algorithm TEXT,
    payload_json TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_imported_scans_filters ON imported_scans(property_id, unit_id, organisation_id);
CREATE INDEX IF NOT EXISTS idx_imported_scans_imported_at ON imported_scans(imported_at DESC);
CREATE TABLE IF NOT EXISTS app_settings (
    setting_key TEXT PRIMARY KEY,
    value_json TEXT NOT NULL,
    updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS app_settings_log (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    changed_at TEXT NOT NULL,
    actor TEXT NOT NULL,
    before_json TEXT NOT NULL,
    after_json TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS admin_log (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    action TEXT NOT NULL,
    scan_session_id TEXT NOT NULL,
    property_id TEXT NOT NULL,
    unit_id TEXT NOT NULL,
    organisation_id TEXT NOT NULL,
    client_ip TEXT NOT NULL,
    occurred_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS photo_360 (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    session_id TEXT NOT NULL,
    room_id TEXT NOT NULL,
    url TEXT NOT NULL,
    position_x REAL NOT NULL,
    position_z REAL NOT NULL,
    heading_deg REAL NOT NULL,
    zoom REAL NOT NULL DEFAULT 1.0,
    pitch_deg REAL NOT NULL DEFAULT 0.0,
    stand_id TEXT NOT NULL DEFAULT '',
    camera_transform TEXT NOT NULL DEFAULT '',
    intrinsics TEXT NOT NULL DEFAULT '',
    depth_url TEXT NOT NULL DEFAULT '',
    depth_width INTEGER NOT NULL DEFAULT 0,
    depth_height INTEGER NOT NULL DEFAULT 0,
    depth_intrinsics TEXT NOT NULL DEFAULT '',
    captured_at TEXT NOT NULL,
    idempotency_key TEXT NOT NULL,
    created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_photo_360_idempotency
    ON photo_360 (session_id, idempotency_key);

CREATE INDEX IF NOT EXISTS idx_photo_360_session
    ON photo_360 (session_id);

CREATE INDEX IF NOT EXISTS idx_photo_360_room
    ON photo_360 (session_id, room_id);

CREATE TABLE IF NOT EXISTS tour_asset (
    session_id TEXT PRIMARY KEY,
    glb_path TEXT,
    glb_generated_at TEXT,
    viewer_ready INTEGER NOT NULL DEFAULT 0,
    updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);

CREATE TABLE IF NOT EXISTS client_events (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    scan_session_id TEXT NOT NULL,
    kind TEXT NOT NULL,
    payload_json TEXT NOT NULL,
    occurred_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_client_events_session ON client_events (scan_session_id, id);

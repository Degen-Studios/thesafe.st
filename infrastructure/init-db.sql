-- infrastructure/init-db.sql
-- TheSafe.st v1 backend schema (PostgreSQL 16).
-- Idempotent DDL only: database and user are provisioned by the container or hosting platform.

CREATE TABLE IF NOT EXISTS protocol_deployments (
    chain_id           BIGINT       PRIMARY KEY,
    chain_name         TEXT         NOT NULL,
    token_factory      VARCHAR(42)  NOT NULL,
    sibling_registry   VARCHAR(42)  NOT NULL,
    safe_super_hook    VARCHAR(42)  NOT NULL,
    platform_treasury  VARCHAR(42)  NOT NULL,
    pool_manager       VARCHAR(42)  NOT NULL,
    position_manager   VARCHAR(42)  NOT NULL,
    v2_factory         VARCHAR(42)  NOT NULL,
    v2_router          VARCHAR(42)  NOT NULL,
    weth               VARCHAR(42)  NOT NULL,
    deployed_at_block  BIGINT       NOT NULL,
    last_indexed_block BIGINT       NOT NULL,
    updated_at         TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS launches (
    chain_id               BIGINT         NOT NULL,
    launch_id              VARCHAR(66)    NOT NULL,
    token                  VARCHAR(42)    NOT NULL,
    name                   TEXT           NOT NULL,
    symbol                 TEXT           NOT NULL,
    curve                  VARCHAR(42)    NOT NULL,
    lp_adapter             VARCHAR(42)    NOT NULL,
    fdc                    VARCHAR(42)    NOT NULL,
    treasury               VARCHAR(42)    NOT NULL,
    boost_vault            VARCHAR(42)    NOT NULL,
    governor               VARCHAR(42)    NOT NULL,
    deployer               VARCHAR(42)    NOT NULL,
    venue                  SMALLINT       NOT NULL,
    preset                 SMALLINT       NOT NULL,
    lockup_period          BIGINT         NOT NULL,
    buy_creator_fee_bps    SMALLINT       NOT NULL,
    sell_creator_fee_bps   SMALLINT       NOT NULL,
    graduated              BOOLEAN        NOT NULL DEFAULT FALSE,
    graduated_at           BIGINT,
    v4_pool_id             VARCHAR(66),
    v2_pair                VARCHAR(42),
    eth_raised             NUMERIC(78, 0) NOT NULL DEFAULT 0,
    volume_eth             NUMERIC(78, 0) NOT NULL DEFAULT 0,
    trade_count            BIGINT         NOT NULL DEFAULT 0,
    deployed_block         BIGINT         NOT NULL,
    deployed_timestamp     BIGINT         NOT NULL,
    PRIMARY KEY (chain_id, launch_id),
    UNIQUE (chain_id, token),
    CONSTRAINT launches_venue_check CHECK (venue IN (0, 1)),
    CONSTRAINT launches_preset_check CHECK (preset IN (0, 1, 2))
);

CREATE INDEX IF NOT EXISTS idx_launches_chain_graduated_volume
    ON launches (chain_id, graduated, volume_eth DESC);

CREATE INDEX IF NOT EXISTS idx_launches_deployer
    ON launches (chain_id, deployer);

CREATE INDEX IF NOT EXISTS idx_launches_deployed_block
    ON launches (chain_id, deployed_block DESC);

CREATE TABLE IF NOT EXISTS external_siblings (
    chain_id          BIGINT      NOT NULL,
    launch_id         VARCHAR(66) NOT NULL,
    external_chain_id BIGINT      NOT NULL,
    external_mint     VARCHAR(66) NOT NULL,
    tx_hash           VARCHAR(66) NOT NULL,
    block_number      BIGINT      NOT NULL,
    PRIMARY KEY (chain_id, launch_id, external_chain_id)
);

CREATE INDEX IF NOT EXISTS idx_external_siblings_external
    ON external_siblings (external_chain_id, external_mint);

CREATE TABLE IF NOT EXISTS trades (
    id              BIGSERIAL      PRIMARY KEY,
    chain_id        BIGINT         NOT NULL,
    token           VARCHAR(42)    NOT NULL,
    side            VARCHAR(8)     NOT NULL,
    trader          VARCHAR(42)    NOT NULL,
    eth_amount      NUMERIC(78, 0) NOT NULL,
    token_amount    NUMERIC(78, 0) NOT NULL,
    impact_bps      BIGINT         NOT NULL,
    tx_hash         VARCHAR(66)    NOT NULL,
    log_index       BIGINT         NOT NULL,
    block_number    BIGINT         NOT NULL,
    block_timestamp BIGINT         NOT NULL,
    UNIQUE (chain_id, tx_hash, log_index),
    CONSTRAINT trades_side_check CHECK (side IN ('buy', 'sell'))
);

CREATE INDEX IF NOT EXISTS idx_trades_chain_token_block
    ON trades (chain_id, token, block_number DESC);

CREATE INDEX IF NOT EXISTS idx_trades_trader
    ON trades (chain_id, trader, block_number DESC);

CREATE TABLE IF NOT EXISTS liquidity_events (
    id              BIGSERIAL     PRIMARY KEY,
    chain_id        BIGINT        NOT NULL,
    token           VARCHAR(42)   NOT NULL,
    source          VARCHAR(32)   NOT NULL,
    event_type      VARCHAR(40)   NOT NULL,
    payload         JSONB         NOT NULL,
    tx_hash         VARCHAR(66)   NOT NULL,
    log_index       BIGINT        NOT NULL,
    block_number    BIGINT        NOT NULL,
    block_timestamp BIGINT        NOT NULL,
    UNIQUE (chain_id, tx_hash, log_index)
);

CREATE INDEX IF NOT EXISTS idx_liquidity_events_chain_token_block
    ON liquidity_events (chain_id, token, block_number DESC);

CREATE INDEX IF NOT EXISTS idx_liquidity_events_type
    ON liquidity_events (chain_id, event_type, block_number DESC);

CREATE TABLE IF NOT EXISTS boost_events (
    id                BIGSERIAL      PRIMARY KEY,
    chain_id          BIGINT         NOT NULL,
    token             VARCHAR(42)    NOT NULL,
    event_type        VARCHAR(40)    NOT NULL,
    actor             VARCHAR(42),
    epoch_or_quarter  BIGINT,
    amount            NUMERIC(78, 0),
    payload           JSONB          NOT NULL,
    tx_hash           VARCHAR(66)    NOT NULL,
    log_index         BIGINT         NOT NULL,
    block_number      BIGINT         NOT NULL,
    block_timestamp   BIGINT         NOT NULL,
    UNIQUE (chain_id, tx_hash, log_index)
);

CREATE INDEX IF NOT EXISTS idx_boost_events_chain_token_block
    ON boost_events (chain_id, token, block_number DESC);

CREATE INDEX IF NOT EXISTS idx_boost_events_actor
    ON boost_events (chain_id, actor, block_number DESC)
    WHERE actor IS NOT NULL;

CREATE TABLE IF NOT EXISTS governance_events (
    id              BIGSERIAL     PRIMARY KEY,
    chain_id        BIGINT        NOT NULL,
    token           VARCHAR(42)   NOT NULL,
    event_type      VARCHAR(40)   NOT NULL,
    proposal_id     BIGINT,
    actor           VARCHAR(42),
    payload         JSONB         NOT NULL,
    tx_hash         VARCHAR(66)   NOT NULL,
    log_index       BIGINT        NOT NULL,
    block_number    BIGINT        NOT NULL,
    block_timestamp BIGINT        NOT NULL,
    UNIQUE (chain_id, tx_hash, log_index)
);

CREATE INDEX IF NOT EXISTS idx_governance_events_chain_token_block
    ON governance_events (chain_id, token, block_number DESC);

CREATE INDEX IF NOT EXISTS idx_governance_events_proposal
    ON governance_events (chain_id, proposal_id)
    WHERE proposal_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS creator_updates (
    chain_id          BIGINT      NOT NULL,
    token             VARCHAR(42) NOT NULL,
    quarter_index     BIGINT      NOT NULL,
    update_hash       VARCHAR(66) NOT NULL,
    author            VARCHAR(42) NOT NULL,
    title             TEXT        NOT NULL,
    body              TEXT        NOT NULL,
    channel_platform  VARCHAR(24),
    channel_url       TEXT,
    handle_commitment VARCHAR(66),
    privacy_mode      BOOLEAN     NOT NULL DEFAULT FALSE,
    canonical_json    TEXT        NOT NULL,
    signature         TEXT        NOT NULL,
    tx_hash           VARCHAR(66),
    published_at_unix BIGINT      NOT NULL,
    created_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (chain_id, token, update_hash)
);

CREATE INDEX IF NOT EXISTS idx_creator_updates_chain_token_time
    ON creator_updates (chain_id, token, published_at_unix DESC);

CREATE TABLE IF NOT EXISTS token_metadata (
    chain_id       BIGINT       NOT NULL,
    token          VARCHAR(42)  NOT NULL,
    uploader       VARCHAR(42)  NOT NULL,
    logo_png       BYTEA,
    logo_sha256    VARCHAR(64),
    website        TEXT,
    x_url          TEXT,
    telegram_url   TEXT,
    discord_url    TEXT,
    farcaster_url  TEXT,
    github_url     TEXT,
    description    TEXT,
    signature      TEXT         NOT NULL,
    published      BOOLEAN      NOT NULL DEFAULT FALSE,
    updated_at     TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    PRIMARY KEY (chain_id, token)
);
CREATE INDEX IF NOT EXISTS idx_token_metadata_published
    ON token_metadata (published, chain_id)
    WHERE published = TRUE;

CREATE TABLE IF NOT EXISTS tokenlist_state (
    id            SMALLINT     PRIMARY KEY CHECK (id = 1),
    major         INT          NOT NULL DEFAULT 1,
    minor         INT          NOT NULL DEFAULT 0,
    patch         INT          NOT NULL DEFAULT 0,
    etag          VARCHAR(80)  NOT NULL,
    payload_json  TEXT         NOT NULL,
    updated_at    TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS unlock_alert_subscriptions (
    chain_id          BIGINT         NOT NULL,
    token             VARCHAR(42)    NOT NULL,
    wallet            VARCHAR(42)    NOT NULL,
    opted_in          BOOLEAN        NOT NULL DEFAULT TRUE,
    last_notified_wei NUMERIC(78, 0) NOT NULL DEFAULT 0,
    last_notified_at  TIMESTAMPTZ,
    signature         TEXT           NOT NULL,
    updated_at        TIMESTAMPTZ    NOT NULL DEFAULT NOW(),
    PRIMARY KEY (chain_id, token, wallet)
);

CREATE INDEX IF NOT EXISTS idx_unlock_alerts_active
    ON unlock_alert_subscriptions (opted_in, chain_id)
    WHERE opted_in = TRUE;

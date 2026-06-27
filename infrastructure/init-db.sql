-- Create databases and users
CREATE USER safest_user WITH PASSWORD 'safest_password';
CREATE DATABASE safest_db;
GRANT ALL PRIVILEGES ON DATABASE safest_db TO safest_user;

\c safest_db;

-- Track every token launched via the Factory
CREATE TABLE tokens (
    address CHAR(42) PRIMARY KEY,
    symbol VARCHAR(10) NOT NULL,
    name VARCHAR(100) NOT NULL,
    creator_address CHAR(42) NOT NULL,
    deployment_block BIGINT NOT NULL,
    deployment_timestamp BIGINT NOT NULL,
    lockup_period BIGINT NOT NULL,
    initial_supply NUMERIC(78, 0) NOT NULL,
    chain_id BIGINT NOT NULL
);

-- Replicate the on-chain "Purchase Lots" for instant dashboard calculation
CREATE TABLE purchase_lots (
    id SERIAL PRIMARY KEY,
    token_address CHAR(42) NOT NULL REFERENCES tokens(address) ON DELETE CASCADE,
    owner_address CHAR(42) NOT NULL,
    amount NUMERIC(78, 0) NOT NULL, -- Handles full uint256 precision safely
    release_timestamp BIGINT NOT NULL,
    window_end_timestamp BIGINT NOT NULL,
    status VARCHAR(20) NOT NULL DEFAULT 'LOCKED' -- 'LOCKED', 'OPEN', 'MISSED'
);

-- Cache metrics
CREATE TABLE metrics (
    token_address CHAR(42) PRIMARY KEY REFERENCES tokens(address) ON DELETE CASCADE,
    total_burned NUMERIC(78, 0) NOT NULL DEFAULT 0,
    creator_fees_paid NUMERIC(78, 0) NOT NULL DEFAULT 0
);

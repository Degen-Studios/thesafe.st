## 4. Local Infrastructure Configuration

### 4.1 SQL Database Schema (`infrastructure/init-db.sql`)

```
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
```

### 4.2 Docker Compose Stack (`docker-compose.yml`)

```
version: '3.8'

services:
  postgres:
    image: postgres:16
    container_name: safest_postgres
    restart: always
    environment:
      POSTGRES_USER: safest_user
      POSTGRES_PASSWORD: safest_password
      POSTGRES_DB: safest_db
    ports:
      - "5432:5432"
    volumes:
      - ./infrastructure/pg_data:/var/lib/postgresql/data
      - ./infrastructure/init-db.sql:/docker-entrypoint-initdb.d/init-db.sql
    healthcheck:
      test: [ "CMD-SHELL", "pg_isready -U safest_user" ]
      interval: 5s
      timeout: 5s
      retries: 5

  valkey:
    image: valkey/valkey:7.2
    container_name: safest_valkey
    restart: always
    ports:
      - "6379:6379"

  api:
    build:
      context: .
      dockerfile: infrastructure/Dockerfile.api
    container_name: safest_api
    restart: always
    environment:
      DATABASE_URL: postgres://safest_user:safest_password@postgres:5432/safest_db
      VALKEY_HOST: valkey
      BASE_RPC_URL: http://your-base-rpc-url
    ports:
      - "8080:8080"
    depends_on:
      postgres:
        condition: service_healthy
      valkey:
        condition: service_started
```

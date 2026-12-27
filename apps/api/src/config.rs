// apps/api/src/config.rs
use std::collections::HashMap;
use std::env;
use std::fs;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

/// Parsed chain infrastructure configuration inside packages/contracts/deployments/<chain_id>.json.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ChainConfigSection {
    pub opening_per_block_cap_bps: u16,
    pub pool_manager: String,
    pub position_manager: String,
    pub v2_factory: String,
    pub v2_router: String,
    pub weth: String,
}

/// Parsed deployment manifest produced by DeployProtocol.s.sol.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ChainManifest {
    pub arachnid_create2: String,
    pub bootstrapper: String,
    pub chain_config: ChainConfigSection,
    pub chain_id: u64,
    pub contracts: HashMap<String, String>,
    pub deployed_at_block: u64,
    pub platform_treasury: String,
    pub salts: HashMap<String, String>,
}

impl ChainManifest {
    pub fn load(path: &Path) -> Result<Self, ConfigError> {
        let raw = fs::read_to_string(path)
            .map_err(|e| ConfigError::Io(format!("failed to read {}: {e}", path.display())))?;
        serde_json::from_str(&raw)
            .map_err(|e| ConfigError::Parse(format!("invalid manifest {}: {e}", path.display())))
    }

    pub fn contract(&self, name: &str) -> Option<&str> {
        self.contracts.get(name).map(String::as_str)
    }

    pub fn required_contract(&self, name: &str) -> Result<&str, ConfigError> {
        self.contract(name)
            .ok_or_else(|| ConfigError::Parse(format!("manifest {} missing contract {name}", self.chain_id)))
    }
}

/// Static per-chain metadata for admitted TheSafe.st v1 chains.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ChainMeta {
    pub chain_id: u64,
    pub name: &'static str,
    pub explorer_url: &'static str,
    pub rpc_env_var: &'static str,
    pub default_rpc_url: &'static str,
}

pub const CHAINS: &[ChainMeta] = &[
    ChainMeta {
        chain_id: 8453,
        name: "Base",
        explorer_url: "https://basescan.org",
        rpc_env_var: "BASE_MAINNET_RPC_URL",
        default_rpc_url: "https://mainnet.base.org",
    },
    ChainMeta {
        chain_id: 84532,
        name: "Base Sepolia",
        explorer_url: "https://sepolia.basescan.org",
        rpc_env_var: "BASE_SEPOLIA_RPC_URL",
        default_rpc_url: "https://sepolia.base.org",
    },
    ChainMeta {
        chain_id: 4663,
        name: "Robinhood Chain",
        explorer_url: "https://robinhoodchain.blockscout.com",
        rpc_env_var: "ROBINHOOD_RPC_URL",
        default_rpc_url: "https://rpc.mainnet.chain.robinhood.com",
    },
    ChainMeta {
        chain_id: 31337,
        name: "Anvil Local",
        explorer_url: "",
        rpc_env_var: "ANVIL_RPC_URL",
        default_rpc_url: "http://127.0.0.1:8545",
    },
];

pub fn chain_meta(chain_id: u64) -> Option<ChainMeta> {
    CHAINS.iter().copied().find(|m| m.chain_id == chain_id)
}

pub fn chain_name(chain_id: u64) -> &'static str {
    chain_meta(chain_id).map_or("Unknown", |m| m.name)
}

impl ChainMeta {
    /// Resolves RPC URL: environment override first, then public fallback if defined.
    pub fn rpc_url(&self) -> Option<String> {
        if let Some(val) = env::var(self.rpc_env_var)
            .ok()
            .filter(|v| !v.trim().is_empty())
        {
            return Some(val);
        }
        if self.default_rpc_url.is_empty() {
            return None;
        }
        Some(self.default_rpc_url.to_string())
    }
}

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum ConfigError {
    #[error("io: {0}")]
    Io(String),
    #[error("parse: {0}")]
    Parse(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AppConfig {
    pub database_url: String,
    pub valkey_url: String,
    pub host: String,
    pub port: u16,
    pub poll_interval_ms: u64,
    pub log_chunk_size: u64,
    pub finality_confirmations: u64,
    pub cors_origin: String,
    pub indexer_enabled: bool,
    pub deployments_dir: PathBuf,
    pub rpc_cache_ttl_ms: u64,
    pub rate_limit_per_min: u32,
    pub rate_limit_burst: u32,
    pub sse_max_connections: usize,
    pub sse_max_per_ip: usize,
    pub indexer_stale_seconds: u64,
    pub public_api_base_url: String,
    pub unlock_alerts_enabled: bool,
    pub unlock_alert_poll_seconds: u64,
    pub xmtp_sender_address: Option<String>,
    pub xmtp_bridge_url: Option<String>,
    pub xmtp_bridge_secret: Option<String>,
    pub xmtp_cli_bin: Option<String>,
}

impl AppConfig {
    pub fn from_env() -> Self {
        Self {
            database_url: env_or(
                "DATABASE_URL",
                "postgres://safest_user:safest_password@127.0.0.1:5432/safest_db",
            ),
            valkey_url: env_or("VALKEY_URL", "redis://127.0.0.1:6379"),
            host: env_or("HOST", "0.0.0.0"),
            port: env_or("PORT", "8080").parse().unwrap_or(8080),
            poll_interval_ms: env_or("POLL_INTERVAL_MS", "4000").parse().unwrap_or(4000),
            log_chunk_size: env_or("LOG_CHUNK_SIZE", "180").parse().unwrap_or(180),
            finality_confirmations: env_or("FINALITY_CONFIRMATIONS", "2")
                .parse()
                .unwrap_or(2),
            cors_origin: env_or("CORS_ORIGIN", "*"),
            indexer_enabled: env_or("INDEXER_ENABLED", "true")
                .eq_ignore_ascii_case("true"),
            deployments_dir: resolve_deployments_dir(),
            rpc_cache_ttl_ms: env_or("RPC_CACHE_TTL_MS", "5000")
                .parse()
                .unwrap_or(5000),
            rate_limit_per_min: env_or("RATE_LIMIT_PER_MIN", "120")
                .parse()
                .unwrap_or(120),
            rate_limit_burst: env_or("RATE_LIMIT_BURST", "30").parse().unwrap_or(30),
            sse_max_connections: env_or("SSE_MAX_CONNECTIONS", "256")
                .parse()
                .unwrap_or(256),
            sse_max_per_ip: env_or("SSE_MAX_PER_IP", "8").parse().unwrap_or(8),
            indexer_stale_seconds: env_or("INDEXER_STALE_SECONDS", "120")
                .parse()
                .unwrap_or(120),
            public_api_base_url: env_or("PUBLIC_API_BASE_URL", "https://api.thesafe.st"),
            unlock_alerts_enabled: env_or("UNLOCK_ALERTS_ENABLED", "true")
                .eq_ignore_ascii_case("true"),
            unlock_alert_poll_seconds: env_or("UNLOCK_ALERT_POLL_SECONDS", "60")
                .parse()
                .unwrap_or(60),
            xmtp_sender_address: env_optional("XMTP_SENDER_ADDRESS"),
            xmtp_bridge_url: env_optional("XMTP_BRIDGE_URL"),
            xmtp_bridge_secret: env_optional("XMTP_BRIDGE_SECRET"),
            xmtp_cli_bin: env_optional("XMTP_CLI_BIN"),
        }
    }

    /// Loads every <chain_id>.json manifest found in the deployments directory.
    pub fn load_manifests(&self) -> Result<HashMap<u64, ChainManifest>, ConfigError> {
        let dir = &self.deployments_dir;
        if !dir.is_dir() {
            return Err(ConfigError::Io(format!(
                "deployments directory not found: {}",
                dir.display()
            )));
        }
        let mut out = HashMap::new();
        for entry in
            fs::read_dir(dir).map_err(|e| ConfigError::Io(format!("read_dir failed: {e}")))?
        {
            let path = entry.map_err(|e| ConfigError::Io(format!("read_dir entry: {e}")))?;
            let is_json = path
                .path()
                .extension()
                .and_then(|ext| ext.to_str())
                .is_some_and(|ext| ext.eq_ignore_ascii_case("json"));
            if !is_json {
                continue;
            }
            let manifest = ChainManifest::load(&path.path())?;
            out.insert(manifest.chain_id, manifest);
        }
        Ok(out)
    }
}

fn env_or(key: &str, default: &str) -> String {
    env::var(key)
        .ok()
        .filter(|v| !v.trim().is_empty())
        .unwrap_or_else(|| default.to_string())
}

/// Reads an optional env var: unset or empty/whitespace-only becomes None.
fn env_optional(key: &str) -> Option<String> {
    env::var(key)
        .ok()
        .map(|v| v.trim().to_string())
        .filter(|v| !v.is_empty())
}

fn resolve_deployments_dir() -> PathBuf {
    if let Some(dir) = env::var("DEPLOYMENTS_DIR")
        .ok()
        .filter(|v| !v.trim().is_empty())
    {
        return PathBuf::from(dir);
    }
    for candidate in [
        "packages/contracts/deployments",
        "../../packages/contracts/deployments",
    ] {
        let path = Path::new(candidate);
        if path.is_dir() {
            return path.to_path_buf();
        }
    }
    PathBuf::from("packages/contracts/deployments")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn loads_checked_in_base_sepolia_manifest() {
        let manifest_path = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../packages/contracts/deployments/84532.json");
        let manifest = ChainManifest::load(&manifest_path).expect("checked-in 84532.json parses");
        assert_eq!(manifest.chain_id, 84532);
        assert_eq!(manifest.deployed_at_block, 76_494_946);
        assert_eq!(manifest.chain_config.opening_per_block_cap_bps, 50);
        assert_eq!(
            manifest.contract("tokenFactory"),
            Some("0x5a01D9602F6387f870D19af430e1CB9faA013048")
        );
        assert_eq!(
            manifest.contract("siblingRegistry"),
            Some("0xcDf4EA2c5e1dE034c07c2A0af60c7411F4c79151")
        );
        assert_eq!(
            manifest.contract("safeSuperHook"),
            Some("0x87Aa018D5D7abABcA7A98334E58A72c7c54b70cC")
        );
    }

    #[test]
    fn loads_checked_in_mainnet_manifests_with_create2_parity() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../packages/contracts/deployments");
        let base = ChainManifest::load(&dir.join("8453.json")).expect("8453.json parses");
        let rh = ChainManifest::load(&dir.join("4663.json")).expect("4663.json parses");

        assert_eq!(base.chain_id, 8453);
        assert_eq!(rh.chain_id, 4663);
        assert_eq!(base.chain_config.opening_per_block_cap_bps, 50);
        assert_eq!(rh.chain_config.opening_per_block_cap_bps, 15);
        assert_eq!(rh.deployed_at_block, 147_374_779);
        assert_eq!(base.contracts, rh.contracts);
        assert_eq!(base.salts, rh.salts);
        assert_eq!(
            base.contract("tokenFactory"),
            Some("0x26bcc26C65E62Abade2b582d6DC03DF43e096Ea1")
        );
        assert_eq!(
            base.contract("siblingRegistry"),
            Some("0x936EF18c1B983689503d39d009CBD50F2b040c8a")
        );
        assert_eq!(
            base.contract("safeSuperHook"),
            Some("0x1c4eCED9f651b6EDe96553FdD08685e71d6E30CC")
        );
    }

    #[test]
    fn manifest_rejects_bad_json() {
        let err = serde_json::from_str::<ChainManifest>("{\"chainId\": 84532}")
            .expect_err("missing fields should fail");
        assert!(err.to_string().contains("missing field"));
    }

    #[test]
    fn chain_metadata_mapping() {
        assert_eq!(chain_name(8453), "Base");
        assert_eq!(chain_name(84532), "Base Sepolia");
        assert_eq!(chain_name(4663), "Robinhood Chain");
        assert_eq!(chain_name(31337), "Anvil Local");
        assert_eq!(chain_name(999999), "Unknown");

        let meta = chain_meta(84532).expect("84532 known");
        assert_eq!(meta.rpc_env_var, "BASE_SEPOLIA_RPC_URL");
        assert_eq!(meta.default_rpc_url, "https://sepolia.base.org");
        assert_eq!(meta.explorer_url, "https://sepolia.basescan.org");

        let rh = chain_meta(4663).expect("4663 known");
        assert_eq!(rh.rpc_env_var, "ROBINHOOD_RPC_URL");
        assert_eq!(rh.default_rpc_url, "https://rpc.mainnet.chain.robinhood.com");
        assert_eq!(rh.explorer_url, "https://robinhoodchain.blockscout.com");
    }
}

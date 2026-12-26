// apps/api/src/routes/verify_spec.rs
//! OpenAPI 3.1 machine-readable specification for the public on-chain /api/v1/verify endpoints.

use axum::Json;
use axum::http::{HeaderValue, header};
use axum::response::IntoResponse;

const SPEC_CACHE_HEADER: &str = "public, max-age=300";

/// GET /api/v1/verify/openapi.json
pub async fn verify_openapi_spec() -> impl IntoResponse {
    let spec = serde_json::json!({
        "openapi": "3.1.0",
        "info": {
            "title": "TheSafe.st Public On-Chain Token Verifier API",
            "version": env!("CARGO_PKG_VERSION"),
            "description": "Unauthenticated, read-only EVM verification endpoints reading exclusively from live RPC state via Multicall3 (zero off-chain database reads). Implements SafeSuperToken Whitepaper section 8.7 for external scanners, wallets, and aggregators.",
            "contact": {
                "name": "TheSafe.st Protocol",
                "url": "https://thesafe.st/verify"
            }
        },
        "servers": [
            {
                "url": "https://api.thesafe.st",
                "description": "Production / Public Staging API"
            }
        ],
        "paths": {
            "/api/v1/verify/{chain_id}/{address}": {
                "get": {
                    "operationId": "verifyTokenOnChain",
                    "summary": "Verify a token contract directly against SiblingRegistry on one EVM chain",
                    "description": "Queries SiblingRegistry.getLaunchByToken, TokenFactory.hook, SafeSuperToken immutables, BondingCurve, LP adapter seal status, AutonomousTreasury, and CTOGovernor in two atomic Multicall3 RPC round-trips. Returns HTTP 200 with verified: false for unofficial or pre-launch chains.",
                    "parameters": [
                        {
                            "name": "chain_id",
                            "in": "path",
                            "required": true,
                            "schema": { "type": "integer", "example": 84532 },
                            "description": "EVM chain ID (84532 Base Sepolia, 8453 Base Mainnet, 4663 Robinhood Chain)"
                        },
                        {
                            "name": "address",
                            "in": "path",
                            "required": true,
                            "schema": { "type": "string", "pattern": "^0x[a-fA-F0-9]{40}$" },
                            "description": "EVM token contract address to verify"
                        }
                    ],
                    "responses": {
                        "200": {
                            "description": "On-chain verification verdict (verified_sibling, unofficial, chain_not_deployed, or rpc_unavailable)",
                            "headers": {
                                "Access-Control-Allow-Origin": { "schema": { "type": "string", "const": "*" } },
                                "Cache-Control": { "schema": { "type": "string", "const": "public, max-age=15" } }
                            },
                            "content": {
                                "application/json": {
                                    "schema": { "$ref": "#/components/schemas/ChainVerifyResponse" }
                                }
                            }
                        },
                        "400": {
                            "description": "Invalid EVM address format"
                        }
                    }
                }
            },
            "/api/v1/verify/{address}": {
                "get": {
                    "operationId": "verifyTokenAcrossChains",
                    "summary": "Scan all configured EVM networks in parallel for official siblings of an address",
                    "parameters": [
                        {
                            "name": "address",
                            "in": "path",
                            "required": true,
                            "schema": { "type": "string", "pattern": "^0x[a-fA-F0-9]{40}$" }
                        }
                    ],
                    "responses": {
                        "200": {
                            "description": "Cross-chain verification summary across every configured EVM network",
                            "content": {
                                "application/json": {
                                    "schema": { "$ref": "#/components/schemas/CrossChainVerifyResponse" }
                                }
                            }
                        },
                        "400": { "description": "Invalid EVM address format" }
                    }
                }
            }
        },
        "components": {
            "schemas": {
                "ChainVerifyResponse": {
                    "type": "object",
                    "required": ["verified", "classification", "source", "chainId", "chainName", "address", "verifiedAtUnix", "siblings", "message", "compliance"],
                    "properties": {
                        "verified": { "type": "boolean" },
                        "classification": { "type": "string", "enum": ["verified_sibling", "unofficial", "chain_not_deployed", "rpc_unavailable"] },
                        "source": { "type": "string", "const": "on_chain_rpc_only" },
                        "chainId": { "type": "integer" },
                        "chainName": { "type": "string" },
                        "explorerUrl": { "type": "string" },
                        "address": { "type": "string" },
                        "blockNumber": { "type": "integer" },
                        "chainTimestamp": { "type": "integer" },
                        "verifiedAtUnix": { "type": "integer" },
                        "message": { "type": "string" },
                        "compliance": { "type": "string" }
                    }
                },
                "CrossChainVerifyResponse": {
                    "type": "object",
                    "required": ["address", "verifiedOnAnyChain", "verifiedChains", "source", "verifiedAtUnix", "compliance", "results"],
                    "properties": {
                        "address": { "type": "string" },
                        "verifiedOnAnyChain": { "type": "boolean" },
                        "verifiedChains": { "type": "array", "items": { "type": "integer" } },
                        "source": { "type": "string", "const": "on_chain_rpc_only" },
                        "verifiedAtUnix": { "type": "integer" },
                        "compliance": { "type": "string" },
                        "results": { "type": "array", "items": { "$ref": "#/components/schemas/ChainVerifyResponse" } }
                    }
                }
            }
        }
    });

    (
        [(
            header::CACHE_CONTROL,
            HeaderValue::from_static(SPEC_CACHE_HEADER),
        )],
        Json(spec),
    )
}

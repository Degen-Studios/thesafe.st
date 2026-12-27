#!/usr/bin/env bash
# packages/contracts/scripts/export-abis.sh
# Extracts canonical ABI-only JSON files from compiled Foundry artifacts into packages/contracts/abi/.
# Both apps/api (Alloy sol!) and apps/web (Viem) consume these files directly without running forge build.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONTRACTS_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
OUT_DIR="${CONTRACTS_DIR}/out"
ABI_DIR="${CONTRACTS_DIR}/abi"

mkdir -p "${ABI_DIR}"

CONTRACTS=(
  "TokenFactory.sol:TokenFactory"
  "SiblingRegistry.sol:SiblingRegistry"
  "SafeSuperToken.sol:SafeSuperToken"
  "BondingCurve.sol:BondingCurve"
  "SafeSuperHook.sol:SafeSuperHook"
  "UniswapV4Adapter.sol:UniswapV4Adapter"
  "UniswapV2Adapter.sol:UniswapV2Adapter"
  "FeeDisbursementContract.sol:FeeDisbursementContract"
  "AutonomousTreasury.sol:AutonomousTreasury"
  "BoostVault.sol:BoostVault"
  "CTOGovernor.sol:CTOGovernor"
  "BurnToClaimMigration.sol:BurnToClaimMigration"
)

python3 - "${OUT_DIR}" "${ABI_DIR}" "${CONTRACTS[@]}" <<'PY'
import json
import os
import sys

out_dir = sys.argv[1]
abi_dir = sys.argv[2]
specs = sys.argv[3:]

for spec in specs:
    sol_file, name = spec.split(":", 1)
    src_path = os.path.join(out_dir, sol_file, f"{name}.json")
    if not os.path.isfile(src_path):
        raise SystemExit(f"Missing artifact: {src_path} (run `forge build` first)")
    with open(src_path, "r", encoding="utf-8") as fh:
        artifact = json.load(fh)
    abi = artifact.get("abi")
    if not isinstance(abi, list):
        raise SystemExit(f"Artifact missing abi array: {src_path}")
    dst_path = os.path.join(abi_dir, f"{name}.json")
    with open(dst_path, "w", encoding="utf-8") as fh:
        json.dump(abi, fh, indent=2, sort_keys=True)
        fh.write("\n")
    print(f"Exported {name}.json ({len(abi)} entries)")
PY

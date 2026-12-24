#!/usr/bin/env sh
# packages/contracts/scripts/install-deps.sh
# Installs exact pinned Foundry dependencies into packages/contracts/lib/ for fresh clones and CI.
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
CONTRACTS_DIR=$(CDPATH= cd -- "${SCRIPT_DIR}/.." && pwd)
LIB_DIR="${CONTRACTS_DIR}/lib"

FORGE_STD_REV="429be6ed31a005436cf769b5919680a53d3cefac"
OZ_REV="69c8def5f222ff96f2b5beff05dfba996368aa79"
V4_PERIPHERY_REV="1e1d8e9a8cc18ff82c88754e02f7740e83f11b73"

mkdir -p "${LIB_DIR}"

clone_pinned() {
  dir="$1"
  url="$2"
  rev="$3"
  if [ -d "${dir}/.git" ] && [ "$(git -C "${dir}" rev-parse HEAD 2>/dev/null || true)" = "${rev}" ]; then
    echo "Already pinned: ${dir} @ ${rev}"
    return 0
  fi
  rm -rf "${dir}"
  git init -q "${dir}"
  git -C "${dir}" remote add origin "${url}"
  git -C "${dir}" fetch --depth 1 origin "${rev}"
  git -C "${dir}" checkout -q FETCH_HEAD
}

clone_pinned "${LIB_DIR}/forge-std" "https://github.com/foundry-rs/forge-std.git" "${FORGE_STD_REV}"
clone_pinned "${LIB_DIR}/openzeppelin-contracts" "https://github.com/OpenZeppelin/openzeppelin-contracts.git" "${OZ_REV}"
clone_pinned "${LIB_DIR}/v4-periphery" "https://github.com/Uniswap/v4-periphery.git" "${V4_PERIPHERY_REV}"

# Initialize only the v4-periphery submodules needed for compilation and tests.
git -C "${LIB_DIR}/v4-periphery" submodule update --init --depth 1 lib/v4-core lib/permit2 lib/solady
git -C "${LIB_DIR}/v4-periphery/lib/v4-core" submodule update --init --depth 1 lib/solmate

echo "Foundry dependencies installed and verified."

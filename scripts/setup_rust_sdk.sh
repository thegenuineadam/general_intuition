#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

SDK_REPO="https://github.com/get-wrecked/london-hackathon-2026-12.git"
if [[ ! -f gi-sdk/sdk/crates/policy_sdk/Cargo.toml ]]; then
  if [[ -e gi-sdk ]]; then
    echo "gi-sdk exists but does not contain sdk/crates/policy_sdk. Remove it or move it, then retry." >&2
    exit 1
  fi
  git clone --depth 1 "$SDK_REPO" gi-sdk
fi

if [[ ! -f gi-sdk/sdk/crates/policy_sdk/Cargo.toml ]]; then
  echo "The GI policy SDK was not found at gi-sdk/sdk/crates/policy_sdk." >&2
  exit 1
fi

cargo build --release --manifest-path rust_bridge/Cargo.toml
echo "Built rust_bridge/target/release/gi-rust-bridge"

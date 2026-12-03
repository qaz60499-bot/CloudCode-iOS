#!/usr/bin/env bash
# Compatibility name: all delivered IPAs must now be credential-free.
set -euo pipefail
bash scripts/verify_ipa.sh "${1:?IPA path required}"
python3 scripts/ipa_delivery.py inspect "$1"

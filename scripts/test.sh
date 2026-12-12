#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 scripts/gen_strings.py
swift test 2>&1 | tail -40

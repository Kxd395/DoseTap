#!/usr/bin/env bash
set -euo pipefail
exec python3 -B "$(dirname "$0")/readiness_audit.py" check "$@"

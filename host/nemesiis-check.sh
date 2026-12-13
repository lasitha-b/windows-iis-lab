#!/usr/bin/env bash
# nemesiis-check.sh - WinLab host-side check for CVE-2026-142748 (NemesIIS).
#
# Runs the public PoC (dinosn/CVE-2026-142748) against the lab target and
# classifies the outcome. It never changes Defender, IIS, the VM or the PoC.
#
# Usage: host/nemesiis-check.sh [TARGET] [POC_DIR] [LOG_DIR]
#   TARGET   default http://10.78.0.11:8080
#   POC_DIR  default $NEMESIIS_POC_DIR or /tmp/nemesiis-poc.wtmF0R/poc
#   LOG_DIR  default <project>/reports/nemesiis
#
# Exit codes:
#   0  VULNERABLE   marker or header came back
#   1  NOT CONFIRMED (unknown / target unreachable)
#   2  setup error (poc.py missing)
#   3  BLOCKED      page compiled but injected code did not run (Defender
#                   Exploit:Script/IISNemes.A!gen, or app compiles C#/debug)
#   4  PATCHED      build rejected the request shape (fixed System.Web.dll)

set -uo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
root=$(dirname "$script_dir")

target=${1:-http://10.78.0.11:8080}
poc_dir=${2:-${NEMESIIS_POC_DIR:-/tmp/nemesiis-poc.wtmF0R/poc}}
log_dir=${3:-$root/reports/nemesiis}

if [[ ! -f "$poc_dir/poc.py" ]]; then
    echo "error: $poc_dir/poc.py not found." >&2
    echo "       clone it with: git clone --depth 1 https://github.com/dinosn/CVE-2026-142748 $poc_dir" >&2
    exit 2
fi

mkdir -p "$log_dir"
log="$log_dir/check-$(date -u +%Y%m%dT%H%M%SZ).log"

set +e
python3 -I "$poc_dir/poc.py" --target "$target" 2>&1 | tee "$log"
poc_rc=${PIPESTATUS[0]}
set -e

echo
echo "log: $log"

if grep -q 'result=VULNERABLE' "$log"; then
    echo "SIGNAL: VULNERABLE - $(grep -m1 'result=VULNERABLE' "$log")"
    exit 0
fi

if grep -q 'long enough for a compilation' "$log"; then
    echo "SIGNAL: BLOCKED - the page compiled but the injected VB.NET did not run."
    echo "        On WinLab the cause is Defender (Exploit:Script/IISNemes.A!gen)"
    echo "        blocking App_Web_*.vb in the ASP.NET temp directory. Check with"
    echo "        host/nemesiis-defender-report.ps1 inside the guest."
    exit 3
fi

if grep -q '400 on two names in a row' "$log"; then
    echo "SIGNAL: PATCHED - the build rejects this request shape (fixed System.Web.dll)."
    exit 4
fi

echo "SIGNAL: NOT CONFIRMED - PoC exit $poc_rc; inspect the log above."
exit 1

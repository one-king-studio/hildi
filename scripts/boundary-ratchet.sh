#!/usr/bin/env bash
# The TUI/domain boundary ratchet.
#
# WHY THIS EXISTS. After the modal-host work (Step 1 of docs/design/modularity.md)
# HildiHarnessApp is ~5,170 lines, and most of that is legitimately TUI: 146 calls
# into the panel, 51 into the app, 24 into the driver. The file is large because a
# TUI is large, not because responsibilities are tangled.
#
# What IS wrong is narrower: a presentation file names domain types
# (TProviderRow, TAgentRow, TStoreError, TSessionViewRow) and calls the store
# directly. That is a BOUNDARY problem, and a boundary is fixed by a gate rather
# than by relocating files - because without a gate the next feature reaches for
# Store.SaveAgent again and any service written for it rots into a pass-through.
#
# WHY A RATCHET AND NOT AN ASSERTION. "Zero store calls today" would fail
# immediately and be disabled, which is worse than no gate at all. So this records
# the CURRENT count and fails only when it GROWS. Lower the ceiling as work lands;
# never raise it.
#
#   scripts/boundary-ratchet.sh           check against the ceilings
#   scripts/boundary-ratchet.sh --report  print the counts and the ceilings
#   scripts/boundary-ratchet.sh --lower   print the counts ready to paste as ceilings
#
# Exit 0 green, 1 on a ceiling exceeded.

set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

# src/app, not src root: the root split (4e0f56b) moved this unit and the
# ratchet kept reporting ok (0/4, 0/1, 0/6) while grepping a file that no longer
# existed. A gate that measures nothing reports green forever - the same failure
# the ratchet exists to prevent, one level up.
APP=src/app/HildiHarnessApp.pas

if [ ! -f "$APP" ]; then
  echo "boundary-ratchet: $APP does not exist - the ratchet is measuring nothing" >&2
  exit 1
fi

# Ceilings. Measured at 8090dcc. LOWER THESE as services absorb the calls
# (card #40); never raise one to make the gate pass - a raise is the exact drift
# this file exists to prevent.
CEIL_STORE_CALLS=4
CEIL_STORE_METHODS=1
# Measured, not guessed: TAgentRow(+Array), TProviderRow(+Array),
# TSessionViewRowArray, TStoreError. An earlier draft set this to 4 from memory
# and the report immediately caught it - which is the ratchet doing its job on
# its first run.
CEIL_DOMAIN_TYPES=6

count_store_calls() { grep -oE 'Store\.[A-Za-z]+' "$APP" | wc -l | tr -d ' '; }
count_store_methods() { grep -oE 'Store\.[A-Za-z]+' "$APP" | sort -u | wc -l | tr -d ' '; }
count_domain_types() {
  # A domain ROW type named in the presentation file. Not the store itself: the
  # app legitimately owns the handle; it is the row types that leak the schema.
  grep -oE '\bT(Provider|Agent|SessionView|MessageRecord|Checkpoint)[A-Za-z]*Row[A-Za-z]*\b|\bTStoreError\b' "$APP" \
    | sort -u | wc -l | tr -d ' '
}

CALLS=$(count_store_calls)
METHODS=$(count_store_methods)
TYPES=$(count_domain_types)

case "${1:-}" in
  --report)
    printf 'store calls    %3d  (ceiling %d)\n' "$CALLS"   "$CEIL_STORE_CALLS"
    printf 'store methods  %3d  (ceiling %d)\n' "$METHODS" "$CEIL_STORE_METHODS"
    printf 'domain types   %3d  (ceiling %d)\n' "$TYPES"   "$CEIL_DOMAIN_TYPES"
    exit 0
    ;;
  --lower)
    echo "CEIL_STORE_CALLS=$CALLS"
    echo "CEIL_STORE_METHODS=$METHODS"
    echo "CEIL_DOMAIN_TYPES=$TYPES"
    exit 0
    ;;
esac

FAILED=0
check() {  # name actual ceiling
  if [ "$2" -gt "$3" ]; then
    echo "boundary-ratchet: $1 GREW: $2 exceeds the ceiling of $3" >&2
    echo "  A presentation file is reaching further into the domain." >&2
    echo "  Put the new access behind a service (card #40), or justify raising" >&2
    echo "  the ceiling in the commit message - a silent raise is the drift." >&2
    FAILED=1
  fi
}

check 'direct store calls'    "$CALLS"   "$CEIL_STORE_CALLS"
check 'distinct store calls'  "$METHODS" "$CEIL_STORE_METHODS"
check 'domain row types'      "$TYPES"   "$CEIL_DOMAIN_TYPES"

if [ "$FAILED" -eq 0 ]; then
  echo "boundary-ratchet: ok (calls $CALLS/$CEIL_STORE_CALLS, methods $METHODS/$CEIL_STORE_METHODS, types $TYPES/$CEIL_DOMAIN_TYPES)"
fi
exit "$FAILED"

#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -d "$SCRIPT_DIR/../src/aosp/.repo" ]]; then
    ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
elif [[ -d "$SCRIPT_DIR/../../src/aosp/.repo" ]]; then
    ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
else
    echo "ERROR: cannot locate the Droidless AOSP checkout" >&2
    exit 2
fi
AOSP="$ROOT/src/aosp"
[[ -f "$ROOT/env.sh" ]] && source "$ROOT/env.sh"
BASE="${1:-aosp/android15-release}"
[[ -d "$AOSP/.repo" ]] || { echo "ERROR: no repo checkout at $AOSP" >&2; exit 2; }
printf 'Droidless AOSP rebase audit\nbase: %s\ncheckout: %s\n\n' "$BASE" "$AOSP"
projects=(frameworks/base device/droidless device/google/cuttlefish device/generic/goldfish build/make)
found=0
failed=0
for rel in "${projects[@]}"; do
    path="$AOSP/$rel"
    [[ -d "$path" ]] || continue
    git -C "$path" rev-parse --is-inside-work-tree >/dev/null 2>&1 || continue
    if git -C "$path" rev-parse --verify "$BASE^{commit}" >/dev/null 2>&1; then
        ahead=$(git -C "$path" rev-list --count "$BASE..HEAD")
        base_ref="$BASE"
    else
        ahead=UNAVAILABLE
        base_ref="missing:$BASE"
        failed=1
    fi
    dirty=$(git -C "$path" status --porcelain=v1)
    [[ "$ahead" != 0 || -n "$dirty" ]] || continue
    found=1
    printf 'PROJECT %s\nbase=%s\nbranch=%s\ncommits_above_base=%s\n' \
        "$rel" "$base_ref" "$(git -C "$path" branch --show-current)" "$ahead"
    if [[ "$ahead" != UNAVAILABLE ]]; then
        git -C "$path" diff --shortstat "$BASE...HEAD" || true
        git -C "$path" diff --name-status "$BASE...HEAD" || true
    fi
    if [[ -n "$dirty" ]]; then
        printf 'worktree=DIRTY\n'
        git -C "$path" status --short
        failed=1
    else
        printf 'worktree=CLEAN\n'
    fi
    printf '\n'
done
if [[ "$found" == 0 ]]; then
    echo 'No selected projects are ahead of the requested base or locally modified.'
fi
if [[ "$failed" == 0 ]]; then
    echo 'AUDIT_STATUS=clean'
else
    echo 'AUDIT_STATUS=review-required'
fi
exit "$failed"

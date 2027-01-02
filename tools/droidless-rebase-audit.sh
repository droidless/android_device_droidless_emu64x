#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${DROIDLESS_ROOT:-}"
if [[ -z "$ROOT" ]]; then
    for candidate in "$SCRIPT_DIR" "$SCRIPT_DIR/.." "$SCRIPT_DIR/../.." "$SCRIPT_DIR/../../.." "$SCRIPT_DIR/../../../.."; do
        if [[ -d "$candidate/src/aosp/.repo" ]]; then ROOT="$(cd "$candidate" && pwd)"; break; fi
    done
fi
[[ -n "$ROOT" && -d "$ROOT/src/aosp/.repo" ]] || { echo 'ERROR: cannot locate the Droidless AOSP checkout' >&2; exit 2; }
AOSP="$ROOT/src/aosp"
BASE="${1:-aosp/android15-release}"
projects=(
    frameworks/base
    external/scudo
    build/make
    system/core
    device/google/cuttlefish
    device/generic/goldfish
    packages/apps/Nfc
    packages/apps/Settings
    packages/modules/AdServices
    packages/modules/DeviceLock
    packages/modules/HealthFitness
    packages/modules/OnDevicePersonalization
    packages/modules/RemoteKeyProvisioning
    packages/modules/Virtualization
    packages/modules/Wifi
)
printf 'Droidless AOSP rebase audit\nbase: %s\ncheckout: %s\nprojects: %s\n\n' "$BASE" "$AOSP" "${#projects[@]}"
failed=0
for rel in "${projects[@]}"; do
    path="$AOSP/$rel"
    if [[ ! -d "$path" ]] || ! git -C "$path" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        printf 'PROJECT %s\nworktree=MISSING\n\n' "$rel"
        failed=1
        continue
    fi
    branch=$(git -C "$path" branch --show-current)
    dirty=$(git -C "$path" status --porcelain=v1)
    if ! git -C "$path" rev-parse --verify "$BASE^{commit}" >/dev/null 2>&1; then
        printf 'PROJECT %s\nbase=UNAVAILABLE\nbranch=%s\n' "$rel" "$branch"
        failed=1
        continue
    fi
    ahead=$(git -C "$path" rev-list --count "$BASE..HEAD")
    behind=$(git -C "$path" rev-list --count "HEAD..$BASE")
    printf 'PROJECT %s\nbase=%s\nbranch=%s\ncommits_above_base=%s\ncommits_behind_base=%s\n' \
        "$rel" "$BASE" "$branch" "$ahead" "$behind"
    git -C "$path" diff --check "$BASE..HEAD" || failed=1
    if [[ "$branch" != droidless-15 || "$ahead" == 0 || "$behind" != 0 ]]; then
        printf 'history=NOT_UPGRADE_CLEAN\n'
        failed=1
    else
        printf 'history=UPGRADE_CLEAN\n'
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
if [[ "$failed" == 0 ]]; then echo 'AUDIT_STATUS=clean'; else echo 'AUDIT_STATUS=review-required'; fi
exit "$failed"

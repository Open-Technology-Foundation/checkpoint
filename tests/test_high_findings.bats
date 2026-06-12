#!/usr/bin/env bats

# test_high_findings.bats - Regression tests for the 7 High-severity findings
# from the v1.7.3 critical review. Each test reproduces a specific defect and
# must fail against the unpatched script (RED) before the fix lands (GREEN).
#
# Findings covered:
#   1. Arithmetic command injection via malicious lock PID file
#   2. Quiet mode (-q) silently bypasses the restore overwrite confirmation
#   3. Checkpoint-ID path traversal escapes the backup directory
#   4. Selective restore (--files) drops files in subdirectories
#   5. Timestamp collision turns the "atomic" rename into a nested move
#   6. Lock read crashes the script when the timestamp file is missing
#   7. find | sort -r | head SIGPIPE aborts restore on many checkpoints

setup() {
  TEST_DIR="$( cd "$( dirname "$BATS_TEST_FILENAME" )" >/dev/null 2>&1 && pwd )"
  PROJECT_ROOT="$( cd "$TEST_DIR/.." >/dev/null 2>&1 && pwd )"
  CHECKPOINT="$PROJECT_ROOT/checkpoint"

  export TEST_TEMP_DIR
  TEST_TEMP_DIR="$(mktemp -d)"
  export TEST_SOURCE_DIR="$TEST_TEMP_DIR/source"
  export TEST_BACKUP_DIR="$TEST_TEMP_DIR/backups"

  mkdir -p "$TEST_SOURCE_DIR"
  mkdir -p "$TEST_BACKUP_DIR"

  echo "test file 1 content" > "$TEST_SOURCE_DIR/file1.txt"
  echo "test file 2 content" > "$TEST_SOURCE_DIR/file2.txt"
  mkdir -p "$TEST_SOURCE_DIR/subdir"
  echo "subdir file content" > "$TEST_SOURCE_DIR/subdir/file3.txt"

  export TIMESTAMP_PATTERN='20[0-9][0-9][0-1][0-9][0-3][0-9]_[0-2][0-9][0-5][0-9][0-5][0-9]*'

  # Ensure interactive-confirmation paths are not auto-skipped by inherited env
  unset CHECKPOINT_AUTO_CONFIRM
}

teardown() {
  [[ -d $TEST_TEMP_DIR ]] && rm -rf "$TEST_TEMP_DIR"
}

count_backups() {
  find "$TEST_BACKUP_DIR" -maxdepth 1 -type d -name "$TIMESTAMP_PATTERN" | wc -l
}

# Finding 1 ---------------------------------------------------------------
@test "HIGH#1: malicious lock PID file does not trigger command injection" {
  mkdir -p "$TEST_BACKUP_DIR/.checkpoint.lock"
  local marker="$TEST_TEMP_DIR/PWNED"
  # If file contents are arithmetic-evaluated, the command substitution in the
  # array subscript executes and creates the marker file.
  # shellcheck disable=SC2016  # literal $(...) payload is intentional
  printf 'EXCLUDE_PATTERNS[$(touch %s)]\n' "$marker" \
    > "$TEST_BACKUP_DIR/.checkpoint.lock/pid"
  date -u +%s > "$TEST_BACKUP_DIR/.checkpoint.lock/timestamp"

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" --lock-timeout 0 -q "$TEST_SOURCE_DIR"

  [ ! -e "$marker" ]
}

# Finding 2 ---------------------------------------------------------------
@test "HIGH#2: quiet mode still honors restore overwrite confirmation" {
  command -v script >/dev/null || skip "util-linux 'script' needed for pty test"

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local id="${output##*/}"

  local restore_dir="$TEST_TEMP_DIR/restore"
  mkdir -p "$restore_dir"
  printf 'MINE\n' > "$restore_dir/file1.txt"

  # Answer 'n' to the prompt via a pseudo-tty so the interactive path runs.
  run bash -c "printf 'n\n' | script -qec \"$CHECKPOINT -d $TEST_BACKUP_DIR -q --restore --from $id --to $restore_dir\" /dev/null"

  # Restore must have been cancelled: the user's file is untouched.
  run cat "$restore_dir/file1.txt"
  [ "$output" = "MINE" ]
}

# Finding 3 ---------------------------------------------------------------
@test "HIGH#3: restore --from rejects path traversal outside backup dir" {
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]

  printf 'secret\n' > "$TEST_TEMP_DIR/OUTSIDE_SECRET.txt"
  local restore_dir="$TEST_TEMP_DIR/restore"
  mkdir -p "$restore_dir"

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" --restore --from '..' --to "$restore_dir" -q

  [ "$status" -ne 0 ]
  [ ! -e "$restore_dir/OUTSIDE_SECRET.txt" ]
}

# Finding 4 ---------------------------------------------------------------
@test "HIGH#4: selective restore --files restores files in subdirectories" {
  mkdir -p "$TEST_SOURCE_DIR/docs"
  printf 'doc content\n' > "$TEST_SOURCE_DIR/docs/readme.md"

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local id="${output##*/}"

  local restore_dir="$TEST_TEMP_DIR/restore"
  mkdir -p "$restore_dir"

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" --restore --from "$id" \
    --to "$restore_dir" --files 'docs/*.md' -q

  [ "$status" -eq 0 ]
  [ -f "$restore_dir/docs/readme.md" ]
}

# Finding 5 ---------------------------------------------------------------
@test "HIGH#5: timestamp collision creates a distinct checkpoint, never nesting" {
  # Align early in a second to maximize the same-second collision window.
  while (( 10#$(date +%N) > 200000000 )); do :; done
  local ts; ts=$(date +'%Y%m%d_%H%M%S')

  mkdir -p "$TEST_BACKUP_DIR/$ts"
  printf 'OLD\n' > "$TEST_BACKUP_DIR/$ts/old_marker.txt"

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  local new_path="$output"   # save before later run calls clobber $output

  # If the clock rolled, names wouldn't collide — inconclusive.
  [[ "${new_path##*/}" == "$ts"* ]] || skip "second rolled over; collision not exercised"

  [ "$status" -eq 0 ]
  # Existing checkpoint untouched; no temp dir nested inside it.
  [ -f "$TEST_BACKUP_DIR/$ts/old_marker.txt" ]
  run bash -c "find '$TEST_BACKUP_DIR/$ts' -mindepth 1 -name '.tmp.*' | grep -q ."
  [ "$status" -ne 0 ]
  # New data landed in a DISTINCT directory (the printed path), not the old one.
  [ "$new_path" != "$TEST_BACKUP_DIR/$ts" ]
  [ -f "$new_path/file1.txt" ]
}

# Finding 6 ---------------------------------------------------------------
@test "HIGH#6: lock with missing timestamp file does not crash" {
  mkdir -p "$TEST_BACKUP_DIR/.checkpoint.lock"
  # A reliably-dead PID (spawned and reaped) so the lock is stale.
  sh -c 'exit 0' &
  local dpid=$!
  wait "$dpid" 2>/dev/null || true
  printf '%s\n' "$dpid" > "$TEST_BACKUP_DIR/.checkpoint.lock/pid"
  # Intentionally no timestamp file.

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"

  [ "$status" -eq 0 ]
  [ "$(count_backups)" -eq 1 ]
}

# Finding 7 ---------------------------------------------------------------
@test "HIGH#7: restore selects newest checkpoint without SIGPIPE on many checkpoints" {
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]

  # Flood with long-named pattern-matching dirs so find|sort output exceeds the
  # pipe buffer and head closes it early, making sort die on SIGPIPE.
  local pad; pad=$(printf 'A%.0s' {1..200})
  local i
  for ((i=1; i<=700; i++)); do
    mkdir "$TEST_BACKUP_DIR/20200101_000000_$(printf '%03d' "$i")_${pad}"
  done

  local restore_dir="$TEST_TEMP_DIR/restore"
  mkdir -p "$restore_dir"

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" --restore --to "$restore_dir" -q

  [ "$status" -eq 0 ]
  # Newest real checkpoint (2026-dated) must have been chosen and restored.
  [ -f "$restore_dir/file1.txt" ]
}

# Finding 8 (H4) ----------------------------------------------------------
# release_lock must never delete a lock it cannot prove it owns. A lock with no
# pid file is, by definition, unprovable ownership: reclaiming orphans is
# acquire_lock's job (it applies the grace window). The unpatched no-pid branch
# rm -rf'd the directory and returned 0.
@test "HIGH#8: release_lock with no pid file returns 1 and leaves the dir intact" {
  eval "$(awk '/^release_lock\(\) \{$/,/^}$/' "$CHECKPOINT")"
  # shellcheck disable=SC2329  # invoked indirectly by the eval'd release_lock
  _validate_lock_path() { :; }
  # shellcheck disable=SC2329
  info() { :; }

  local -- lockdir="$TEST_BACKUP_DIR/.checkpoint.lock"
  mkdir -p "$lockdir"   # deliberately no pid file

  local -i rc=0
  release_lock "$TEST_BACKUP_DIR" || rc=$?

  [ "$rc" -eq 1 ]
  [ -d "$lockdir" ]
}

# Finding 9 (H2/H3) -------------------------------------------------------
# A lock directory that exists but has no pid file may be a peer mid-creation
# (the mkdir→populate gap), not an orphan. acquire_lock must grant a bounded
# grace window before reclaiming, so a concurrent creator's lock is not blown
# away. The unpatched code rm -rf'd a pid-less lock on sight.
@test "HIGH#9: acquire_lock grants a grace window to a pid-less lock before reclaiming" {
  eval "$(awk '/^acquire_lock\(\) \{$/,/^}$/' "$CHECKPOINT")"
  info() { :; }
  error() { :; }
  _validate_lock_path() { :; }
  _reclaim_stale_lock() { rm -rf "$1"; }
  die() { return "${1:-1}"; }

  local -- lockdir="$TEST_BACKUP_DIR/.checkpoint.lock"
  local -- graced="$TEST_TEMP_DIR/graced"
  # shellcheck disable=SC2034  # consumed by the eval'd acquire_lock
  local -i LOCK_TIMEOUT=1 FORCE_UNLOCK=0 LOCK_GRACE_PERIOD=5

  mkdir -p "$lockdir"   # pid-less: a peer just mkdir'd, not yet populated

  # The grace sleep simulates the peer finishing creation with a LIVE pid.
  sleep() {
    touch "$graced"
    printf '%s\n' "$$" > "$lockdir/pid"
    date -u +%s > "$lockdir/timestamp"
    command sleep 0.1
  }

  local -i rc=0
  acquire_lock "$TEST_BACKUP_DIR" || rc=$?

  # Grace must have fired (peer's populate observed) and the populated lock
  # respected rather than clobbered.
  [ -f "$graced" ]
  [ "$rc" -ne 0 ]
  [ -f "$lockdir/pid" ]
}

# Finding 10 (H1) ---------------------------------------------------------
# Fail-safe restore: in a non-interactive context (no controlling TTY) and with
# no explicit CHECKPOINT_AUTO_CONFIRM opt-in, restore into a non-empty target
# must REFUSE rather than silently overwrite the user's files. The unpatched
# gate auto-confirmed whenever stdin was not a TTY.
@test "HIGH#10: non-interactive restore into a non-empty target refuses without CHECKPOINT_AUTO_CONFIRM" {
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local id="${output##*/}"

  local restore_dir="$TEST_TEMP_DIR/restore"
  mkdir -p "$restore_dir"
  printf 'MINE\n' > "$restore_dir/file1.txt"

  unset CHECKPOINT_AUTO_CONFIRM   # no explicit automation opt-in
  # bats provides no controlling TTY on stdin, so this is the non-interactive path.
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q --restore --from "$id" --to "$restore_dir"

  [ "$status" -ne 0 ]
  run cat "$restore_dir/file1.txt"
  [ "$output" = "MINE" ]
}

#fin

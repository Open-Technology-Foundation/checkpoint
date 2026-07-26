#!/usr/bin/env bats

# test_linkdest.bats - Regression tests for the --link-dest backup fast path.
#
# Background: checkpoint originally performed a full rsync copy and THEN ran
# hardlink(1) over the new tree and its predecessor to deduplicate. That is
# three passes over the data (du precheck, full copy, content-hash walk) and
# measured 22.9s on a 5.9GB/34k-file source -- past the 30s budget of the
# PreToolUse hook that invokes it. rsync --link-dest does the same job in one
# pass at transfer time (0.45s on the same input).
#
# These tests pin the observable contract of that fast path:
#   LINK#1  unchanged files share an inode with the previous checkpoint
#   LINK#2  changed files get a fresh inode and the NEW content
#   LINK#3  the first checkpoint (no predecessor) still works
#   LINK#4  --no-hardlink yields fully independent copies
#   LINK#5  _backup_rsync_opts emits --link-dest only when given a reference
#   LINK#6  --hardlink no longer requires the hardlink(1) binary
#   LINK#7  a link-dest checkpoint is byte-identical to the source

setup() {
  TEST_DIR="$( cd "$( dirname "$BATS_TEST_FILENAME" )" >/dev/null 2>&1 && pwd )"
  PROJECT_ROOT="$( cd "$TEST_DIR/.." >/dev/null 2>&1 && pwd )"
  CHECKPOINT="$PROJECT_ROOT/checkpoint"

  export TEST_TEMP_DIR
  TEST_TEMP_DIR="$(mktemp -d)"
  export TEST_SOURCE_DIR="$TEST_TEMP_DIR/source"
  export TEST_BACKUP_DIR="$TEST_TEMP_DIR/backups"

  mkdir -p "$TEST_SOURCE_DIR/sub" "$TEST_BACKUP_DIR"
  echo 'stable content' > "$TEST_SOURCE_DIR/stable.txt"
  echo 'volatile v1'    > "$TEST_SOURCE_DIR/volatile.txt"
  echo 'nested'         > "$TEST_SOURCE_DIR/sub/nested.txt"

  export TIMESTAMP_PATTERN='20[0-9][0-9][0-1][0-9][0-3][0-9]_[0-2][0-9][0-5][0-9][0-5][0-9]*'
  unset CHECKPOINT_AUTO_CONFIRM
}

teardown() {
  [[ -d $TEST_TEMP_DIR ]] && rm -rf "$TEST_TEMP_DIR"
}

# Emit the checkpoint directories, oldest first.
list_checkpoints() {
  find "$TEST_BACKUP_DIR" -maxdepth 1 -type d -name "$TIMESTAMP_PATTERN" | sort
}

# LINK#1 --------------------------------------------------------------------
@test "LINK#1: unchanged files share an inode with the previous checkpoint" {
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  sleep 1   # distinct second-granularity timestamp
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]

  local -a cps=()
  mapfile -t cps < <(list_checkpoints)
  [ "${#cps[@]}" -eq 2 ]

  local first second
  first=$(stat -c %i "${cps[0]}/stable.txt")
  second=$(stat -c %i "${cps[1]}/stable.txt")
  [ "$first" = "$second" ]

  # Nested files must link too, not just top-level ones.
  first=$(stat -c %i "${cps[0]}/sub/nested.txt")
  second=$(stat -c %i "${cps[1]}/sub/nested.txt")
  [ "$first" = "$second" ]
}

# LINK#2 --------------------------------------------------------------------
@test "LINK#2: a changed file gets a fresh inode and the new content" {
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  sleep 1
  echo 'volatile v2' > "$TEST_SOURCE_DIR/volatile.txt"
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]

  local -a cps=()
  mapfile -t cps < <(list_checkpoints)

  local first second
  first=$(stat -c %i "${cps[0]}/volatile.txt")
  second=$(stat -c %i "${cps[1]}/volatile.txt")
  [ "$first" != "$second" ]

  # Crucially: the OLD checkpoint must not have been mutated in place.
  [ "$(cat "${cps[0]}/volatile.txt")" = 'volatile v1' ]
  [ "$(cat "${cps[1]}/volatile.txt")" = 'volatile v2' ]
}

# LINK#3 --------------------------------------------------------------------
@test "LINK#3: the first checkpoint succeeds with no predecessor to link against" {
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]

  local -a cps=()
  mapfile -t cps < <(list_checkpoints)
  [ "${#cps[@]}" -eq 1 ]
  [ "$(cat "${cps[0]}/stable.txt")" = 'stable content' ]
  # A lone checkpoint's files are ordinary single-linked files.
  [ "$(stat -c %h "${cps[0]}/stable.txt")" -eq 1 ]
}

# LINK#4 --------------------------------------------------------------------
@test "LINK#4: --no-hardlink produces fully independent copies" {
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q --no-hardlink "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  sleep 1
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q --no-hardlink "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]

  local -a cps=()
  mapfile -t cps < <(list_checkpoints)
  [ "${#cps[@]}" -eq 2 ]

  local first second
  first=$(stat -c %i "${cps[0]}/stable.txt")
  second=$(stat -c %i "${cps[1]}/stable.txt")
  [ "$first" != "$second" ]
}

# LINK#5 --------------------------------------------------------------------
@test "LINK#5: _backup_rsync_opts emits --link-dest only when given a reference" {
  eval "$(awk '/^_backup_rsync_opts\(\) \{$/,/^}$/' "$CHECKPOINT")"

  local -a opts=()
  # shellcheck disable=SC2034  # consumed by the eval'd _backup_rsync_opts
  local -i VERBOSE=0 CROSS_MOUNTS=0
  _backup_rsync_opts opts
  run grep -qx -- '--link-dest=/some/ref' <<< "$(printf '%s\n' "${opts[@]}")"
  [ "$status" -ne 0 ]

  local -a opts2=()
  _backup_rsync_opts opts2 '/some/ref'
  printf '%s\n' "${opts2[@]}" | grep -qx -- '--link-dest=/some/ref'

  # An empty reference must not produce a degenerate --link-dest=
  local -a opts3=()
  _backup_rsync_opts opts3 ''
  run grep -q -- '--link-dest' <<< "$(printf '%s\n' "${opts3[@]}")"
  [ "$status" -ne 0 ]
}

# LINK#6 --------------------------------------------------------------------
# --hardlink used to die 18 unless the hardlink(1) binary was on PATH. With
# --link-dest the binary is irrelevant, so the flag must work without it.
@test "LINK#6: --hardlink does not require the hardlink(1) binary" {
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q --hardlink "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  [[ ! "$output" =~ "not installed" ]]
}

# LINK#7 --------------------------------------------------------------------
@test "LINK#7: a link-dest checkpoint is byte-identical to the source" {
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  sleep 1
  echo 'volatile v2' > "$TEST_SOURCE_DIR/volatile.txt"
  echo 'brand new'   > "$TEST_SOURCE_DIR/added.txt"
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]

  local -a cps=()
  mapfile -t cps < <(list_checkpoints)
  local newest="${cps[-1]}"

  # Every source file must be present with identical content in the newest
  # checkpoint. diff -r catches missing, extra and differing files at once.
  run diff -r "$TEST_SOURCE_DIR" "$newest"
  [ "$status" -eq 0 ]
}

# LINK#8 --------------------------------------------------------------------
# Pruning deletes checkpoints that newer ones were hardlinked against. Hard
# links are independent of the directory entries that reference them, so the
# survivors must keep their content and simply lose a link. This matters
# because callers are expected to run with --keep, which prunes on every
# backup -- if pruning could hollow out a link target, retention would
# silently destroy the very snapshots it retains.
@test "LINK#8: pruning a link-dest predecessor leaves survivors intact" {
  echo 'v1' > "$TEST_SOURCE_DIR/volatile.txt"
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  sleep 1
  echo 'v2' > "$TEST_SOURCE_DIR/volatile.txt"
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  sleep 1
  echo 'v3' > "$TEST_SOURCE_DIR/volatile.txt"
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]

  # stable.txt is shared by all three checkpoints.
  local newest
  newest=$(list_checkpoints | tail -1)
  [ "$(stat -c %h "$newest/stable.txt")" -eq 3 ]

  run "$CHECKPOINT" --prune-only --keep 1 -q -d "$TEST_BACKUP_DIR"
  [ "$status" -eq 0 ]

  local -a cps=()
  mapfile -t cps < <(list_checkpoints)
  [ "${#cps[@]}" -eq 1 ]

  local survivor="${cps[0]}"
  [ "$(cat "$survivor/volatile.txt")" = 'v3' ]
  [ "$(cat "$survivor/stable.txt")" = 'stable content' ]
  # The shared file lost its siblings but kept its content.
  [ "$(stat -c %h "$survivor/stable.txt")" -eq 1 ]
  run diff -r "$TEST_SOURCE_DIR" "$survivor"
  [ "$status" -eq 0 ]
}

#fin

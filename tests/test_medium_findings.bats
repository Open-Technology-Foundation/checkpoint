#!/usr/bin/env bats

# test_medium_findings.bats - Regression tests for the Medium-severity findings
# from the v1.7.3 critical review that were not already closed by the High fixes.
#
# Covered:
#   M1. Empty/zero PID file defeats stale-lock recovery (kill -0 0 is "alive")
#   M2. --prune-only and --restore run with no lock (race concurrent backups)
#   M3. Restore overwrite-confirmation skipped for dotfile-only targets
#   M4. Manpage version does not match the script version
#   M5. Manpage DESCRIPTION wrongly claims .gudang is the default storage
#   M6. --stats file count mis-parsed when rsync comma-groups the number
#   M7. --compare-with --files used find -path substring matching

setup() {
  TEST_DIR="$( cd "$( dirname "$BATS_TEST_FILENAME" )" >/dev/null 2>&1 && pwd )"
  PROJECT_ROOT="$( cd "$TEST_DIR/.." >/dev/null 2>&1 && pwd )"
  CHECKPOINT="$PROJECT_ROOT/checkpoint"
  MANPAGE="$PROJECT_ROOT/checkpoint.1"

  export TEST_TEMP_DIR
  TEST_TEMP_DIR="$(mktemp -d)"
  export TEST_SOURCE_DIR="$TEST_TEMP_DIR/source"
  export TEST_BACKUP_DIR="$TEST_TEMP_DIR/backups"

  mkdir -p "$TEST_SOURCE_DIR" "$TEST_BACKUP_DIR"
  echo "test file 1 content" > "$TEST_SOURCE_DIR/file1.txt"
  echo "test file 2 content" > "$TEST_SOURCE_DIR/file2.txt"

  export TIMESTAMP_PATTERN='20[0-9][0-9][0-1][0-9][0-3][0-9]_[0-2][0-9][0-5][0-9][0-5][0-9]*'
  unset CHECKPOINT_AUTO_CONFIRM
}

teardown() {
  [[ -d $TEST_TEMP_DIR ]] && rm -rf "$TEST_TEMP_DIR"
}

count_backups() {
  find "$TEST_BACKUP_DIR" -maxdepth 1 -type d -name "$TIMESTAMP_PATTERN" | wc -l
}

# M1 ----------------------------------------------------------------------
@test "MED#1: lock with empty PID file is reclaimed, not treated as alive" {
  mkdir -p "$TEST_BACKUP_DIR/.checkpoint.lock"
  printf '' > "$TEST_BACKUP_DIR/.checkpoint.lock/pid"           # empty PID
  date -u +%s > "$TEST_BACKUP_DIR/.checkpoint.lock/timestamp"   # recent

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" --lock-timeout 2 -q "$TEST_SOURCE_DIR"

  [ "$status" -eq 0 ]
  [ "$(count_backups)" -eq 1 ]
}

# M2 ----------------------------------------------------------------------
@test "MED#2a: prune-only respects an existing lock" {
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]

  mkdir -p "$TEST_BACKUP_DIR/.checkpoint.lock"
  printf '%s\n' "$$" > "$TEST_BACKUP_DIR/.checkpoint.lock/pid"  # live PID (bats)
  date -u +%s > "$TEST_BACKUP_DIR/.checkpoint.lock/timestamp"

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" --prune-only --keep 1 --lock-timeout 1 -q

  [ "$status" -ne 0 ]
}

@test "MED#2b: restore respects an existing lock" {
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local id="${output##*/}"

  local restore_dir="$TEST_TEMP_DIR/restore"
  mkdir -p "$restore_dir"
  mkdir -p "$TEST_BACKUP_DIR/.checkpoint.lock"
  printf '%s\n' "$$" > "$TEST_BACKUP_DIR/.checkpoint.lock/pid"
  date -u +%s > "$TEST_BACKUP_DIR/.checkpoint.lock/timestamp"

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" --restore --from "$id" \
    --to "$restore_dir" --lock-timeout 1 -q

  [ "$status" -ne 0 ]
}

# M3 ----------------------------------------------------------------------
@test "MED#3: restore confirmation fires for a dotfile-only target" {
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local id="${output##*/}"

  local restore_dir="$TEST_TEMP_DIR/restore"
  mkdir -p "$restore_dir"
  printf 'SECRET\n' > "$restore_dir/.env"   # only a hidden file present

  # With an explicit CHECKPOINT_AUTO_CONFIRM opt-in the restore proceeds non-
  # interactively, but the emptiness gate must still be REACHED (the warning
  # proves a dotfile-only target is correctly treated as non-empty).
  export CHECKPOINT_AUTO_CONFIRM=1
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" --restore --from "$id" \
    --to "$restore_dir" -v

  [ "$status" -eq 0 ]
  [[ "$output" =~ "is not empty" ]]
}

# M4 ----------------------------------------------------------------------
@test "MED#4: manpage version matches the script version" {
  local v
  v=$(grep -oP '^declare -r VERSION=\K[0-9.]+' "$CHECKPOINT")
  [ -n "$v" ]
  grep -q "checkpoint $v" "$MANPAGE"
}

# M5 ----------------------------------------------------------------------
@test "MED#5: manpage DESCRIPTION does not claim .gudang default storage" {
  run grep -i 'stored in.*gudang' "$MANPAGE"
  [ "$status" -ne 0 ]
}

# M5 lock (audit finding M5) ----------------------------------------------
# A pid is only meaningful on the host that created the lock. A foreign-host
# lock whose pid happens to be dead on THIS host must not be reclaimed via
# kill -0 (cross-host pid reuse); it must fall to the age path and, while
# fresh, be respected. The unpatched code never read the hostname file and
# wrongly reclaimed the foreign lock.
@test "MED#6: foreign-host lock with a locally-dead PID is respected, not reclaimed" {
  mkdir -p "$TEST_BACKUP_DIR/.checkpoint.lock"
  printf '%s\n' 'some-other-host-xyz' > "$TEST_BACKUP_DIR/.checkpoint.lock/hostname"

  # A reliably-dead local PID (spawned and reaped).
  sh -c 'exit 0' &
  local dpid=$!
  wait "$dpid" 2>/dev/null || true
  printf '%s\n' "$dpid" > "$TEST_BACKUP_DIR/.checkpoint.lock/pid"
  date -u +%s > "$TEST_BACKUP_DIR/.checkpoint.lock/timestamp"   # fresh

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" --lock-timeout 1 -q "$TEST_SOURCE_DIR"

  [ "$status" -ne 0 ]                           # could not acquire the foreign lock
  [ -d "$TEST_BACKUP_DIR/.checkpoint.lock" ]    # foreign lock survived
  [ "$(count_backups)" -eq 0 ]                  # no backup created
}

# M3 ----------------------------------------------------------------------
# The --diff preview must enumerate exactly the files a selective restore would
# transfer. The unpatched preview used find -path "*PATTERN*", so '*.js' also
# matched app.json and notes.js.bak (paths containing ".js"), which rsync's
# anchored '*.js' include would never restore. Preview must equal restore.
@test "MED#7: --diff --files '*.js' previews exactly what restore would restore" {
  printf 'a\n' > "$TEST_SOURCE_DIR/app.js"
  printf 'b\n' > "$TEST_SOURCE_DIR/app.json"
  printf 'c\n' > "$TEST_SOURCE_DIR/notes.js.bak"

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local id="${output##*/}"

  # Diverge all three in the target so any *listed* file would show a diff.
  local restore_dir="$TEST_TEMP_DIR/restore"
  mkdir -p "$restore_dir"
  printf 'A\n' > "$restore_dir/app.js"
  printf 'B\n' > "$restore_dir/app.json"
  printf 'C\n' > "$restore_dir/notes.js.bak"

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" --restore --diff --from "$id" \
    --to "$restore_dir" --files '*.js'
  [ "$status" -eq 0 ]

  local out="$output"
  grep -q 'app\.js' <<< "$out"          # the matching file IS previewed
  run grep -q 'json' <<< "$out"         # app.json must NOT be previewed
  [ "$status" -ne 0 ]
  run grep -q '\.bak' <<< "$out"        # notes.js.bak must NOT be previewed
  [ "$status" -ne 0 ]
}

# M2 ----------------------------------------------------------------------
# Backups must not silently descend into mounted filesystems by default. The
# rsync option set for a backup must carry -x (--one-file-system) unless the
# user opts back in with --cross-mounts. Exercises the REAL opt builder.
@test "MED#8: backup rsync opts carry --one-file-system by default, dropped under --cross-mounts" {
  eval "$(awk '/^_backup_rsync_opts\(\) \{$/,/^}$/' "$CHECKPOINT")"

  local -a opts=()
  # shellcheck disable=SC2034  # consumed by the eval'd _backup_rsync_opts
  local -i VERBOSE=0 CROSS_MOUNTS=0
  _backup_rsync_opts opts
  printf '%s\n' "${opts[@]}" | grep -qx -- '-x'

  local -a opts2=()
  # shellcheck disable=SC2034  # reassigned for the eval'd _backup_rsync_opts
  CROSS_MOUNTS=1
  _backup_rsync_opts opts2
  run grep -qx -- '-x' <<< "$(printf '%s\n' "${opts2[@]}")"
  [ "$status" -ne 0 ]
}

# M1 ----------------------------------------------------------------------
# A bundled short option whose lead takes an argument must treat the remainder
# AS that argument, e.g. -k5 -> -k 5. The unpatched splitter prepended a dash
# (-k -5), so -k5 was rejected as an invalid number.
@test "MED#9: bundled short option with attached argument parses (-k5, -smysuffix, -qk5)" {
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q -k5 "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q -smysuffix "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  [[ "${output##*/}" == *_mysuffix ]]

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -qk5 "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
}

# M4 ----------------------------------------------------------------------
# noarg must validate PRESENCE only. The unpatched blanket dash-ban rejected
# legitimate option values that begin with a dash (e.g. an exclude pattern
# '-foo', or a suffix '-tag').
@test "MED#10: option arguments beginning with a dash are accepted (presence-only noarg)" {
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q --exclude '-foo' "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q -s '-tag' "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  # The suffix sanitizer permits '-', so '-tag' becomes the '_-tag' suffix; the
  # finding is that the dash-leading value is ACCEPTED (not rejected by noarg).
  [[ "${output##*/}" == *_-tag ]]
}

# M6 ----------------------------------------------------------------------
# rsync --stats comma-groups its counts ("1,500") regardless of LC_ALL. The
# unpatched parser took the LAST run of digits (grep -oE '[0-9]+' | tail -n1),
# so a 1500-file restore reported 500. At exactly 1000 files the parse yielded
# 0, which additionally tripped the "no files matched" warning on a restore
# that had in fact moved every file.
@test "MED#11: restore file count is correct above the comma-grouping threshold" {
  local -i n=1200
  local -i i
  for ((i=0; i<n; i+=1)); do printf 'x\n' > "$TEST_SOURCE_DIR/gen$i.dat"; done

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local id="${output##*/}"

  local restore_dir="$TEST_TEMP_DIR/restore-count"
  mkdir -p "$restore_dir"

  CHECKPOINT_AUTO_CONFIRM=1 run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" --restore \
    --from "$id" --to "$restore_dir" -v
  [ "$status" -eq 0 ]

  # The reported count must be the real transferred total, not a comma fragment.
  local reported
  reported=$(grep -oE 'Restoration completed successfully \([0-9]+ files\)' <<< "$output" \
    | grep -oE '[0-9]+')
  [ -n "$reported" ]
  # n data files + file1.txt + file2.txt
  [ "$reported" -eq $((n + 2)) ]

  # And a full restore must never emit the selective-pattern warning.
  run grep -q 'No files matched' <<< "$output"
  [ "$status" -ne 0 ]
}

# M7 ----------------------------------------------------------------------
# --compare-with --files enumerated with find -path "*PATTERN*", which matches
# substrings of the WHOLE path: '*.js' wrongly selected app.json and
# notes.js.bak. compare_files was fixed to use rsync's filter engine (MED#7);
# compare_checkpoints kept the old behaviour, so the two viewers disagreed.
@test "MED#12: --compare-with --files '*.js' selects the same set as --diff --files" {
  printf 'a1\n' > "$TEST_SOURCE_DIR/app.js"
  printf 'b1\n' > "$TEST_SOURCE_DIR/app.json"
  printf 'c1\n' > "$TEST_SOURCE_DIR/notes.js.bak"
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local id1="${output##*/}"

  # Diverge all three so any *selected* file would be reported as differing.
  sleep 1
  printf 'a2\n' > "$TEST_SOURCE_DIR/app.js"
  printf 'b2\n' > "$TEST_SOURCE_DIR/app.json"
  printf 'c2\n' > "$TEST_SOURCE_DIR/notes.js.bak"
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local id2="${output##*/}"

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" --from "$id1" --compare-with "$id2" \
    --files '*.js' -v
  [ "$status" -eq 0 ]

  grep -q 'app\.js' <<< "$output"        # the matching file IS compared
  run grep -q 'json' <<< "$output"       # app.json must NOT be compared
  [ "$status" -ne 0 ]
  run grep -q '\.bak' <<< "$output"      # notes.js.bak must NOT be compared
  [ "$status" -ne 0 ]
}

#fin

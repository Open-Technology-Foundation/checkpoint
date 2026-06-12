#!/usr/bin/env bats

# test_low_findings.bats - Regression tests for the script-level Low-severity
# findings from the v1.7.5 critical review (shipped as v1.7.6).
#
# Each fixable finding gets a test written RED first (failing against the
# unpatched script for the right reason) and GREEN after its fix lands.
#
# Covered:
#   A. --hardlink auto-enables when the hardlink tool is present
#      A1 (RED): no flag -> unchanged file shares an inode across checkpoints
#      A2 (guard): --no-hardlink -> inodes differ (opt-out still works)
#   D. Honest restore file count + zero-match warning
#      D1 (RED): selective restore reports transferred count, not whole-target
#      D2 (RED): zero-match selective restore warns nothing matched
#   E. _should_skip glob bug: editor-backup files (*~) wrongly reported by diff
#   F. list-mode du is unguarded -> one unreadable checkpoint aborts --list
#   G. check_disk_space mis-measures available space on wrapped df device names
#      G1 (guard): succeeds on a normal directory
#      G2 (RED): parses available space despite a wrapped df device name
#
# BCS0202 (RED): _detect_diff_tool returns its result via local -n namerefs
#      instead of dynamic scoping (resolves the lone bcscheck core-tier finding).
# BCS0703 (RED): _msg takes the icon as its first argument and owns its stderr
#      redirect, replacing FUNCNAME introspection + per-caller >&2.
#
# B (diff/compare-as-viewers) and C (stale comment) are comment/doc-only and
# are covered by the existing exit-0 diff/compare tests and the MED#4 version
# parity test; they have no dedicated test here.

setup() {
  TEST_DIR="$( cd "$( dirname "$BATS_TEST_FILENAME" )" >/dev/null 2>&1 && pwd )"
  PROJECT_ROOT="$( cd "$TEST_DIR/.." >/dev/null 2>&1 && pwd )"
  CHECKPOINT="$PROJECT_ROOT/checkpoint"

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

# A1 ----------------------------------------------------------------------
@test "LOW#A1: hardlinking auto-enables when the tool is present" {
  command -v hardlink >/dev/null || skip "hardlink tool not installed"

  # File must exceed hardlink's --minimum-size 1K to be link-eligible.
  printf 'x%.0s' {1..2048} > "$TEST_SOURCE_DIR/bigfile.txt"

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local b1="$output"

  # A new file makes the second checkpoint a distinct incremental.
  echo "added later" > "$TEST_SOURCE_DIR/added.txt"

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local b2="$output"

  [ "$b1" != "$b2" ]
  # With no flag, the unchanged file must share an inode across checkpoints.
  [ "$(stat -c %i "$b1/bigfile.txt")" = "$(stat -c %i "$b2/bigfile.txt")" ]
}

# A2 ----------------------------------------------------------------------
@test "LOW#A2: --no-hardlink opts out of auto hardlinking" {
  command -v hardlink >/dev/null || skip "hardlink tool not installed"

  printf 'x%.0s' {1..2048} > "$TEST_SOURCE_DIR/bigfile.txt"

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" --no-hardlink -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local b1="$output"

  echo "added later" > "$TEST_SOURCE_DIR/added.txt"

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" --no-hardlink -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local b2="$output"

  [ "$b1" != "$b2" ]
  # --no-hardlink must keep the copies independent (distinct inodes).
  [ "$(stat -c %i "$b1/bigfile.txt")" != "$(stat -c %i "$b2/bigfile.txt")" ]
}

# D1 ----------------------------------------------------------------------
@test "LOW#D1: selective restore reports transferred count, not whole-target" {
  mkdir -p "$TEST_SOURCE_DIR/docs"
  printf 'aaaa\n' > "$TEST_SOURCE_DIR/docs/a.md"
  printf 'bbbb\n' > "$TEST_SOURCE_DIR/docs/b.md"

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local id="${output##*/}"

  local restore_dir="$TEST_TEMP_DIR/restore"
  mkdir -p "$restore_dir"
  # Pre-existing unrelated files would inflate a naive whole-target count.
  printf 'x\n' > "$restore_dir/unrelated1.txt"
  printf 'y\n' > "$restore_dir/unrelated2.txt"
  printf 'z\n' > "$restore_dir/unrelated3.txt"

  # Non-empty target + non-interactive => must opt in explicitly (H1 fail-safe).
  export CHECKPOINT_AUTO_CONFIRM=1
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" --restore --from "$id" \
    --to "$restore_dir" --files 'docs/*.md' -v

  [ "$status" -eq 0 ]
  # Exactly 2 files were transferred; the report must say 2, not 5.
  [[ "$output" == *"(2 files)"* ]]
}

# D2 ----------------------------------------------------------------------
@test "LOW#D2: zero-match selective restore warns that nothing matched" {
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local id="${output##*/}"

  local restore_dir="$TEST_TEMP_DIR/restore"
  mkdir -p "$restore_dir"

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" --restore --from "$id" \
    --to "$restore_dir" --files '*.nonexistent_ext' -v

  [ "$status" -eq 0 ]
  [[ "$output" == *"No files matched"* ]]
}

# E -----------------------------------------------------------------------
@test "LOW#E: editor-backup file (*~) is skipped in diff, not flagged source-only" {
  printf 'real\n' > "$TEST_SOURCE_DIR/notes.txt"

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local id="${output##*/}"

  # Editor backup created after the checkpoint; excluded from backups, so a
  # naive compare wrongly flags it as "only in source".
  printf 'editor backup\n' > "$TEST_SOURCE_DIR/notes.txt~"

  # Pass the source dir explicitly so the diff target is TEST_SOURCE_DIR
  # (otherwise SOURCE_DIR/RESTORE_TARGET default to the caller's PWD).
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" --restore --from "$id" --diff -v "$TEST_SOURCE_DIR"

  [ "$status" -eq 0 ]
  [[ ! "$output" == *"notes.txt~"* ]]
}

# F -----------------------------------------------------------------------
@test "LOW#F: --list survives an unreadable checkpoint and still exits 0" {
  [[ $EUID -eq 0 ]] && skip "chmod 000 does not restrict root"

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  echo "extra" > "$TEST_SOURCE_DIR/file_extra.txt"
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]

  # Make the oldest checkpoint unreadable so du fails on it mid-loop.
  local victim
  victim=$(find "$TEST_BACKUP_DIR" -maxdepth 1 -type d -name "$TIMESTAMP_PATTERN" | sort | head -n1)
  [ -n "$victim" ]
  chmod 000 "$victim"

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" --list
  local rc=$status
  chmod 755 "$victim"   # restore so teardown can clean up

  [ "$rc" -eq 0 ]
}

# G1 ----------------------------------------------------------------------
@test "LOW#G1: check_disk_space succeeds on a normal directory" {
  # Exercise the REAL function extracted from the script (not a copy).
  SOURCE_DIR="$TEST_SOURCE_DIR"
  eval "$(awk '/^check_disk_space\(\) \{$/,/^}$/' "$CHECKPOINT")"

  local rc=0
  check_disk_space "$TEST_BACKUP_DIR" || rc=$?
  [ "$rc" -eq 0 ]
}

# G2 ----------------------------------------------------------------------
@test "LOW#G2: check_disk_space parses available space despite a wrapped df line" {
  # shellcheck disable=SC2034  # consumed by the eval'd check_disk_space
  SOURCE_DIR="$TEST_SOURCE_DIR"

  # Mock df: a long device name wraps under -k (legacy) but stays single-line
  # under -P (POSIX). Mock du: report a tiny source size so space is ample.
  df() {
    if [[ "$*" == *-P* ]]; then
      printf '%s\n' 'Filesystem 1024-blocks Used Available Capacity Mounted'
      printf '%s\n' '/dev/mapper/very-long-logical-volume-name 104857600 4096 99999999 1% /'
    else
      printf '%s\n' 'Filesystem 1K-blocks Used Available Use% Mounted'
      printf '%s\n' '/dev/mapper/very-long-logical-volume-name-that-wraps'
      printf '%s\n' '            104857600 4096 99999999 1% /'
    fi
  }
  du() { printf '100\tx\n'; }

  eval "$(awk '/^check_disk_space\(\) \{$/,/^}$/' "$CHECKPOINT")"

  local rc=0
  check_disk_space "$TEST_BACKUP_DIR" || rc=$?
  [ "$rc" -eq 0 ]
}

# BCS0202 -----------------------------------------------------------------
@test "BCS0202: _detect_diff_tool writes through namerefs to caller-named vars" {
  # Extract the real function and call it with CUSTOM target names. The old
  # dynamic-scoping version ignored its arguments and wrote to fixed names
  # (diff_tool/diff_opts/diff_name), so custom-named targets stayed empty.
  eval "$(awk '/^_detect_diff_tool\(\) \{$/,/^}$/' "$CHECKPOINT")"

  local -- dt_tool='' dt_disp=''
  local -a dt_opts=()
  _detect_diff_tool dt_tool dt_opts dt_disp

  # The nameref contract populates the caller-named targets (tool/name are
  # always set to the same value, opts is non-empty); environment-independent.
  [ -n "$dt_tool" ]
  [ -n "$dt_disp" ]
  [ "${#dt_opts[@]}" -gt 0 ]
  [ "$dt_tool" = "$dt_disp" ]
}

# BCS0703 -----------------------------------------------------------------
@test "BCS0703: _msg renders the icon passed as its first argument" {
  # shellcheck disable=SC2034  # consumed by the eval'd _msg
  SCRIPT_NAME=checkpoint
  eval "$(awk '/^_msg\(\) \{$/,/^}$/' "$CHECKPOINT")"

  # New contract: arg 1 is the icon, the message follows on the SAME line.
  # The old FUNCNAME-introspection version ignored arg 1 and printed each
  # argument on its own line (icon resolved from the caller name instead).
  local out
  out=$(_msg '[I]' 'hello world' 2>&1)
  [ "$out" = "checkpoint: [I] hello world" ]
}

# H (L6) ------------------------------------------------------------------
# A diff-only restore (--restore --diff) is read-only: it must NOT serialize
# behind the backup/prune lock. The unpatched restore path acquired the lock
# unconditionally, so a held lock would block a harmless preview.
@test "LOW#H: --restore --diff runs read-only and acquires no lock" {
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local id="${output##*/}"

  # Hold a live lock (this bats process) so any acquisition would block.
  mkdir -p "$TEST_BACKUP_DIR/.checkpoint.lock"
  printf '%s\n' "$$" > "$TEST_BACKUP_DIR/.checkpoint.lock/pid"
  printf '%s\n' "${HOSTNAME:-}" > "$TEST_BACKUP_DIR/.checkpoint.lock/hostname"
  date -u +%s > "$TEST_BACKUP_DIR/.checkpoint.lock/timestamp"

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" --restore --diff --from "$id" \
    --to "$TEST_SOURCE_DIR" --lock-timeout 1 -q

  [ "$status" -eq 0 ]
}

# I (L5) ------------------------------------------------------------------
# An ambiguous --from prefix that matches more than one checkpoint must be
# rejected, not silently resolved to the newest match (which can restore the
# wrong snapshot). The unpatched partial-match branch took matches[0].
@test "LOW#I: ambiguous --from prefix is rejected, not silently resolved to newest" {
  mkdir -p "$TEST_BACKUP_DIR/20260101_120000" "$TEST_BACKUP_DIR/20260101_130000"
  printf 'old\n' > "$TEST_BACKUP_DIR/20260101_120000/file1.txt"
  printf 'new\n' > "$TEST_BACKUP_DIR/20260101_130000/file1.txt"

  local restore_dir="$TEST_TEMP_DIR/restore"
  mkdir -p "$restore_dir"

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" --restore --from 20260101 \
    --to "$restore_dir" -q

  [ "$status" -ne 0 ]                       # ambiguous id rejected
  [ ! -f "$restore_dir/file1.txt" ]         # nothing restored
}

# J (L1) ------------------------------------------------------------------
# check_dir_access' parent walk must self-terminate. For a relative path with
# no '/', the unpatched ${parent_dir%/*} strip never changes the value, so the
# walk spins forever. Bound it with timeout: an infinite loop => exit 124.
@test "LOW#J: check_dir_access terminates on a relative non-existent path" {
  local body
  body=$(awk '/^check_dir_access\(\) \{$/,/^}$/' "$CHECKPOINT")
  run timeout 5 bash -c "
$body
check_dir_access does-not-exist-xyz
"
  [ "$status" -ne 124 ]   # 124 == timeout killed an infinite loop
}

# K (L2) ------------------------------------------------------------------
# _should_skip directory patterns must be anchored. The unpatched substring
# test did not match a top-level 'tmp/' (rel path has no leading slash), so
# excluded dirs at the root were wrongly diffed.
@test "LOW#K: _should_skip anchors directory patterns" {
  # shellcheck disable=SC2034  # consumed by the eval'd _should_skip
  local -a SKIP_PATTERNS=('/.gudang/' '/tmp/' '/.temp/' '/temp/' '*~' '~*')
  eval "$(awk '/^_should_skip\(\) \{$/,/^}$/' "$CHECKPOINT")"

  run _should_skip 'tmp/cache.db'
  [ "$status" -eq 0 ]           # top-level tmp/ IS skipped

  run _should_skip 'contemp/keep.txt'
  [ "$status" -ne 0 ]           # 'contemp/' must NOT be a false positive
}

# L (L3) ------------------------------------------------------------------
# A pattern-mode checkpoint comparison without --detailed must show only the
# summary, never a full content diff. The unpatched pattern branch always
# dumped the diff body (the all-files branch already gated on --detailed).
@test "LOW#L: compare-with --files without --detailed shows no content diff" {
  printf 'v1\n' > "$TEST_SOURCE_DIR/app.js"
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local id1="${output##*/}"

  sleep 1   # ensure a distinct second-granularity timestamp
  printf 'v2-different\n' > "$TEST_SOURCE_DIR/app.js"
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local id2="${output##*/}"

  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" --from "$id1" \
    --compare-with "$id2" --files '*.js'
  [ "$status" -eq 0 ]
  run grep -q 'v2-different' <<< "$output"     # no content diff body without --detailed
  [ "$status" -ne 0 ]
}

# M (L19) -----------------------------------------------------------------
# Coverage guard: the M1 splitter change must not break flag-only bundles or a
# trailing arg-taking option in a bundle.
@test "LOW#M: bundled short flags parse (-qv, -nq, -vd DIR)" {
  run "$CHECKPOINT" -qv -d "$TEST_BACKUP_DIR" "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]

  run "$CHECKPOINT" -nq -d "$TEST_BACKUP_DIR" "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]

  run "$CHECKPOINT" -vd "$TEST_BACKUP_DIR" "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
}

#fin

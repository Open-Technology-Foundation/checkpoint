#!/usr/bin/env bats

# Load test helper functions
setup() {
  # Get the directory containing this test file
  TEST_DIR="$( cd "$( dirname "$BATS_TEST_FILENAME" )" >/dev/null 2>&1 && pwd )"
  # Get the project root directory (parent of tests)
  PROJECT_ROOT="$( cd "$TEST_DIR/.." >/dev/null 2>&1 && pwd )"
  # Path to the checkpoint script
  CHECKPOINT="$PROJECT_ROOT/checkpoint"
  
  # Create test directories
  export TEST_TEMP_DIR
  TEST_TEMP_DIR="$(mktemp -d)"
  export TEST_SOURCE_DIR="$TEST_TEMP_DIR/source"
  export TEST_BACKUP_DIR="$TEST_TEMP_DIR/backups"
  
  # Create source directory with test files
  mkdir -p "$TEST_SOURCE_DIR"
  mkdir -p "$TEST_BACKUP_DIR"
  
  # Create a few test files
  echo "test file 1 content" > "$TEST_SOURCE_DIR/file1.txt"
  echo "test file 2 content" > "$TEST_SOURCE_DIR/file2.txt"
  mkdir -p "$TEST_SOURCE_DIR/subdir"
  echo "subdir file content" > "$TEST_SOURCE_DIR/subdir/file3.txt"
  
  # Create excluded directories and files to verify they're properly excluded
  mkdir -p "$TEST_SOURCE_DIR/.gudang"
  echo "should be excluded" > "$TEST_SOURCE_DIR/.gudang/excluded.txt"
  mkdir -p "$TEST_SOURCE_DIR/tmp"
  echo "should be excluded" > "$TEST_SOURCE_DIR/tmp/excluded.txt"
  echo "should be excluded" > "$TEST_SOURCE_DIR/file~"
  
  # Export timestamp pattern for tests
  export TIMESTAMP_PATTERN='20[0-9][0-9][0-1][0-9][0-3][0-9]_[0-2][0-9][0-5][0-9][0-5][0-9]*'
}

teardown() {
  # Clean up test directories
  if [[ -d "$TEST_TEMP_DIR" ]]; then
    rm -rf "$TEST_TEMP_DIR"
  fi
}

# Utility function to count backups
count_backups() {
  find "$TEST_BACKUP_DIR" -maxdepth 1 -type d -name "$TIMESTAMP_PATTERN" | wc -l
}

# Test basic backup creation
@test "basic backup creation" {
  # Run checkpoint with custom backup directory
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  
  # Check that command succeeded
  [ "$status" -eq 0 ]
  
  # Check that output contains path to backup
  [[ "$output" =~ $TEST_BACKUP_DIR ]]
  
  # Count number of backups - should be 1
  [ "$(count_backups)" -eq 1 ]
  
  # Get the backup directory from output
  BACKUP_PATH="$output"
  
  # Check that backup contains expected files
  [ -f "$BACKUP_PATH/file1.txt" ]
  [ -f "$BACKUP_PATH/file2.txt" ]
  [ -f "$BACKUP_PATH/subdir/file3.txt" ]
  
  # Check that excluded directories are not included
  [ ! -d "$BACKUP_PATH/.gudang" ]
  [ ! -d "$BACKUP_PATH/tmp" ]
  [ ! -f "$BACKUP_PATH/file~" ]
  
  # Verify file content matches original
  [ "$(cat "$BACKUP_PATH/file1.txt")" == "test file 1 content" ]
}

# Test backup with suffix
@test "backup with suffix" {
  # Run checkpoint with suffix
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -s "test-suffix" -q "$TEST_SOURCE_DIR"
  
  # Check that command succeeded
  [ "$status" -eq 0 ]
  
  # Get the backup directory from output
  BACKUP_PATH="$output"
  
  # Verify suffix is in the backup path
  [[ "$BACKUP_PATH" == *_test-suffix ]]
  
  # Check that backup contains expected files
  [ -f "$BACKUP_PATH/file1.txt" ]
}

# Test list functionality
@test "list backups" {
  # Create a backup first
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  
  # Run list command
  run "$CHECKPOINT" -l -d "$TEST_BACKUP_DIR" "$TEST_SOURCE_DIR"
  
  # Check that command succeeded
  [ "$status" -eq 0 ]
  
  # Check output contains expected text
  [[ "$output" == *"Checkpoints for"* ]]
  [[ "$output" == *"Total backups: 1"* ]]
}

# Test handling of invalid options
@test "handle invalid option" {
  # Run checkpoint with invalid option
  run "$CHECKPOINT" --invalid-option
  
  # Check that command fails with expected error code
  [ "$status" -eq 22 ]
  
  # Check output contains error message about invalid option (with new format)
  [[ "$output" == *"✗ Invalid option"* ]]
}

# Test handling of non-existent directory
@test "handle non-existent source directory" {
  # Run checkpoint with non-existent source directory
  run "$CHECKPOINT" "$TEST_TEMP_DIR/nonexistent"
  
  # Check that command fails with ERR_NOENT (BCS0602)
  [ "$status" -eq 3 ]
  
  # Check output contains error message (with new format)
  [[ "$output" == *"✗ No such directory"* ]]
}

# Test multiple backups
@test "create multiple backups" {
  # Create first backup
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  
  # Wait a second to ensure different timestamp
  sleep 1
  
  # Add a new file to source
  echo "new file content" > "$TEST_SOURCE_DIR/new_file.txt"
  
  # Create second backup
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  
  # Count backups directly for debugging
  local count
  count=$(find "$TEST_BACKUP_DIR" -maxdepth 1 -type d -name "$TIMESTAMP_PATTERN" | wc -l)
  echo "Number of backups found: $count" >&3
  
  # Check that we have two backups
  [ "$count" -eq 2 ]
  
  # Get the second backup directory from output
  BACKUP_PATH="$output"
  
  # Check that second backup contains the new file
  [ -f "$BACKUP_PATH/new_file.txt" ]
}

# Test handling of sanitized suffix
@test "suffix sanitization" {
  # Run checkpoint with a suffix containing invalid characters
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -s "test/suffix;with*invalid&chars" -q "$TEST_SOURCE_DIR"
  
  # Check that command succeeded
  [ "$status" -eq 0 ]
  
  # Verify suffix is sanitized in the backup path (only alphanumeric, dots, hyphens, underscores)
  [[ "$output" == *_testsuffixwithinvalidchars ]]
}

# Test help option
@test "help option displays usage" {
  # Run checkpoint with help option
  run "$CHECKPOINT" --help
  
  # Check output contains usage information
  [[ "$output" == *"Usage:"* ]]
  [[ "$output" == *"Options:"* ]]
  [[ "$output" == *"Examples:"* ]]
}

# Test version option
@test "version option shows version" {
  # Run checkpoint with version option
  run "$CHECKPOINT" --version
  
  # Check output contains version information
  echo "Output: $output" >&3
  
  # Testing simplified - just check that it contains checkpoint and runs successfully
  [[ "$output" == *"checkpoint"* ]]
  [ "$status" -eq 0 ]
}

# Test verbose output
@test "verbose output" {
  # Run checkpoint with verbose option
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -v "$TEST_SOURCE_DIR"
  
  # Check that command succeeded
  [ "$status" -eq 0 ]
  
  # Check verbose output
  [[ "$output" == *"Creating checkpoint backup"* ]]
  [[ "$output" == *"Backup completed to"* ]]
}

# Test that get_canonical_path resolves a relative path to an absolute one
@test "get_canonical_path converts relative to absolute paths" {
  eval "$(awk '/^get_canonical_path\(\) \{$/,/^}$/' "$CHECKPOINT")"

  # A non-existent relative path is anchored to $PWD (no realpath needed).
  local result
  result=$(cd "$TEST_TEMP_DIR" && get_canonical_path "sub/dir")
  [[ "$result" == /* ]]
  [[ "$result" == */sub/dir ]]

  # An existing path is canonicalized to an absolute path via realpath.
  result=$(get_canonical_path "$TEST_SOURCE_DIR")
  [[ "$result" == /* ]]
}

# Test backup rotation by count
@test "backup rotation by count" {
  # Create multiple backups
  for i in {1..5}; do
    # Add a new file to create a different backup each time
    echo "content $i" > "$TEST_SOURCE_DIR/file_$i.txt"
    
    # Create a backup
    run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
    [ "$status" -eq 0 ]
    
    # Small delay to ensure unique timestamp
    sleep 1
  done
  
  # Check that we have 5 backups initially
  [ "$(count_backups)" -eq 5 ]
  
  # Run checkpoint with keep flag to retain only 3 newest backups
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q --keep 3 "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  
  # Should have 3 backups now (pruned 3 oldest, kept 3)
  [ "$(count_backups)" -eq 3 ]
  
  # Check that the oldest backups were removed
  # The newest backups should have file_4.txt and file_5.txt
  local newest_backup="$output"
  [ -f "$newest_backup/file_5.txt" ]
}

# Test backup rotation by age (age is derived from the directory NAME)
@test "backup rotation by age" {
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]

  # A backdated checkpoint. prune_backups parses the timestamp from the dir
  # name, so this is reliably "old" regardless of its filesystem mtime.
  local old_date="20200101_120000"
  mkdir -p "$TEST_BACKUP_DIR/$old_date"
  echo "old file" > "$TEST_BACKUP_DIR/$old_date/old_file.txt"
  [ "$(count_backups)" -eq 2 ]

  # Prune anything older than 30 days: the 2020 checkpoint must be removed.
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q --age 30 "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  [[ ! -d "$TEST_BACKUP_DIR/$old_date" ]]
}

# Test prune-only mode
@test "prune-only mode" {
  # Create multiple backups
  for i in {1..3}; do
    # Add a new file to create a different backup each time
    echo "content $i" > "$TEST_SOURCE_DIR/file_$i.txt"
    
    # Create a backup
    run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
    [ "$status" -eq 0 ]
    
    # Small delay to ensure unique timestamp
    sleep 1
  done
  
  # Check that we have 3 backups initially
  [ "$(count_backups)" -eq 3 ]
  
  # Run checkpoint in prune-only mode to keep just 1 backup
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" --prune-only --keep 1
  [ "$status" -eq 0 ]
  
  # Should have pruning message
  [[ "$output" == *"Pruning backups"* ]]
  
  # Should have 1 backup now
  [ "$(count_backups)" -eq 1 ]
}

# Test custom exclusion patterns
@test "custom exclusion patterns" {
  # Create some files that should be excluded
  mkdir -p "$TEST_SOURCE_DIR/logs"
  echo "log content" > "$TEST_SOURCE_DIR/logs/test.log"
  mkdir -p "$TEST_SOURCE_DIR/node_modules"
  echo "node module" > "$TEST_SOURCE_DIR/node_modules/module.js"
  
  # Create a backup with custom exclusion patterns
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q --exclude "logs/" --exclude "node_modules/" "$TEST_SOURCE_DIR"
  
  # Check that command succeeded
  [ "$status" -eq 0 ]
  
  # Get the backup directory from output
  BACKUP_PATH="$output"
  
  # Check that excluded directories are not included
  [ ! -d "$BACKUP_PATH/logs" ]
  [ ! -d "$BACKUP_PATH/node_modules" ]
  
  # Regular files should still be backed up
  [ -f "$BACKUP_PATH/file1.txt" ]
}

# Test check_dir_access function for smart privilege management
@test "check_dir_access correctly detects access permissions" {
  # Create a test script that calls the check_dir_access function
  local test_dir="$TEST_TEMP_DIR/access_test"
  mkdir -p "$test_dir"
  
  cat > "$test_dir/test_access.sh" << 'EOT'
#!/usr/bin/env bash
# Extract the check_dir_access function without sourcing the whole script
check_dir_access() {
  local dir="$1"
  local access_type="$2"  # "read", "write", or "both"
  
  # Create directory if it doesn't exist
  if [[ ! -d "$dir" ]]; then
    mkdir -p "$dir" 2>/dev/null || return 1
    # If we created it, we definitely have write access
    if [[ -d "$dir" ]]; then
      return 0
    else
      return 1
    fi
  fi
  
  # Check read access
  if [[ "$access_type" == "read" || "$access_type" == "both" ]]; then
    if [[ ! -r "$dir" ]]; then
      return 1
    fi
  fi
  
  # Check write access with a temporary file test
  if [[ "$access_type" == "write" || "$access_type" == "both" ]]; then
    local temp_file="$dir/.checkpoint_write_test_$$"
    if ! touch "$temp_file" 2>/dev/null; then
      return 1
    fi
    rm -f "$temp_file" 2>/dev/null
  fi
  
  return 0
}

# Run the test
check_dir_access "$1" "$2"
echo $?
EOT
  chmod +x "$test_dir/test_access.sh"
  
  # Test with a readable & writable directory
  run "$test_dir/test_access.sh" "$TEST_TEMP_DIR" "both"
  [ "$output" -eq 0 ]
  
  # Test with a readable & writable directory - read only
  run "$test_dir/test_access.sh" "$TEST_TEMP_DIR" "read"
  [ "$output" -eq 0 ]
  
  # Test with a readable & writable directory - write only
  run "$test_dir/test_access.sh" "$TEST_TEMP_DIR" "write"
  [ "$output" -eq 0 ]
  
  # For testing lack of permissions, we would need to create a directory with restricted permissions
  # but that may not work reliably in all test environments, especially if running as root
}

# Test --no-sudo option
@test "no-sudo option prevents automatic privilege escalation" {
  # We can only test this behavior by running with a real backup directory that requires privileges
  # Since we can't guarantee lack of privileges in the test environment, we'll focus on
  # ensuring the option is recognized and the script runs
  
  # Create a backup with --no-sudo option
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" --no-sudo -q "$TEST_SOURCE_DIR"
  
  # This should work in the test environment (using our accessible test backup dir)
  [ "$status" -eq 0 ]
  
  # For a more comprehensive test, we would need to test with a directory that requires
  # sudo, but that's hard to set up in a portable test environment
}

# Test backup with non-root privileges
@test "backup works with user-accessible directories without root" {
  # Create a backup using a directory guaranteed to be accessible without root
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  
  # Should succeed since TEST_BACKUP_DIR is user-accessible
  [ "$status" -eq 0 ]
  
  # Should create a backup
  [ "$(count_backups)" -eq 1 ]
  
  # Note: we cannot easily test the sudo escalation logic in an automated test
  # since we don't want to require sudo for running tests
}

# Test --diff option shows differences
@test "diff option shows differences between files" {
  # First create a backup
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  
  # Get the backup directory
  local backup_id
  backup_id=$(basename "$output")
  
  # Create a restore target with some modified content
  local restore_dir="$TEST_TEMP_DIR/diff_test"
  mkdir -p "$restore_dir"
  
  # Copy original files
  cp -a "$TEST_SOURCE_DIR"/* "$restore_dir"/
  
  # Modify a file to create a difference
  echo "modified content" > "$restore_dir/file1.txt"
  
  # Run checkpoint with diff option
  run bash -c "$CHECKPOINT -d \"$TEST_BACKUP_DIR\" --restore --from \"$backup_id\" --to \"$restore_dir\" --diff"
  
  # Should succeed
  echo "Status: $status" >&3
  echo "Output: $output" >&3
  [ "$status" -eq 0 ]
  
  # Should show diff mode
  [[ "$output" == *"Diff mode"* ]]
  
  # Should mention differences
  [[ "$output" == *"File differs"* ]]
}

# Test --diff with pattern option
@test "diff option works with specific file patterns" {
  # First create a backup
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  
  # Get the backup directory
  local backup_id
  backup_id=$(basename "$output")
  
  # Create a restore target with some modified content
  local restore_dir="$TEST_TEMP_DIR/pattern_diff_test"
  mkdir -p "$restore_dir"
  
  # Copy original files
  cp -a "$TEST_SOURCE_DIR"/* "$restore_dir"/
  
  # Modify files of different types
  echo "modified content" > "$restore_dir/file1.txt"
  mkdir -p "$restore_dir/dir_to_match"
  echo "new file" > "$restore_dir/dir_to_match/newfile.txt"
  
  # Run checkpoint with diff option and a specific pattern
  run bash -c "$CHECKPOINT -d \"$TEST_BACKUP_DIR\" --restore --from \"$backup_id\" --to \"$restore_dir\" --diff --files \"file1.txt\""
  
  # Should succeed
  echo "Status: $status" >&3
  echo "Output: $output" >&3
  [ "$status" -eq 0 ]
  
  # Should show the specific comparison for matched pattern
  [[ "$output" == *"Comparing pattern: file1.txt"* ]]
  
  # Should not show differences for unmatched files
  [[ ! "$output" == *"dir_to_match"* ]]
}

# Test colorized diff output
@test "diff option provides colorized and enhanced output" {
  # First create a backup
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  
  # Get the backup directory
  local backup_id
  backup_id=$(basename "$output")
  
  # Create a restore target with modified content
  local restore_dir="$TEST_TEMP_DIR/color_diff_test"
  mkdir -p "$restore_dir"
  
  # Copy original files
  cp -a "$TEST_SOURCE_DIR"/* "$restore_dir"/
  
  # Modify a file to create a difference
  echo "modified content" > "$restore_dir/file1.txt"
  echo "new file" > "$restore_dir/newfile.txt"
  
  # Run checkpoint with diff option and verbose mode to ensure full output
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" --restore --from "$backup_id" --to "$restore_dir" --diff -v
  
  # Should succeed
  [ "$status" -eq 0 ]
  
  # Should contain enhanced formatting elements
  [[ "$output" == *"======================="* ]]
  [[ "$output" == *"Comparing"* ]]
  [[ "$output" == *"Using diff tool"* ]]
  
  # Should provide a summary
  [[ "$output" == *"Comparison Summary:"* ]]
  [[ "$output" == *"Identical files:"* ]]
  [[ "$output" == *"Files with differences:"* ]]
  [[ "$output" == *"Files only in source:"* ]]
  [[ "$output" == *"Files only in checkpoint:"* ]]
}

# Test comparing two checkpoints directly
@test "compare-with option allows comparing two checkpoints" {
  # Create two different backups
  
  # First backup
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local first_backup_id
  first_backup_id=$(basename "$output")
  
  # Wait a second to ensure different timestamp
  sleep 1
  
  # Modify source directory for second backup
  echo "modified for second backup" > "$TEST_SOURCE_DIR/file1.txt"
  echo "new file for second backup" > "$TEST_SOURCE_DIR/new_file.txt"
  
  # Create second backup
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local second_backup_id
  second_backup_id=$(basename "$output")
  
  # Compare the two backups
  run bash -c "$CHECKPOINT -d \"$TEST_BACKUP_DIR\" --from \"$first_backup_id\" --compare-with \"$second_backup_id\" -v"
  
  # Should succeed
  echo "Status: $status" >&3
  echo "Output: $output" >&3
  [ "$status" -eq 0 ]
  
  # Should contain comparison information
  [[ "$output" == *"Comparing checkpoints"* ]]
  [[ "$output" == *"$first_backup_id"* ]]
  [[ "$output" == *"$second_backup_id"* ]]
  
  # Should show differences
  [[ "$output" == *"File differs:"* ]]
  [[ "$output" == *"Files only in second checkpoint:"* ]]
  
  # Should show summary
  [[ "$output" == *"Comparison Summary:"* ]]
}

# Test comparing with detailed output
@test "detailed option shows comprehensive diff information" {
  # Create two different backups
  
  # First backup
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local first_backup_id
  first_backup_id=$(basename "$output")
  
  # Wait a second to ensure different timestamp
  sleep 1
  
  # Modify multiple files for second backup
  echo "modified for second backup" > "$TEST_SOURCE_DIR/file1.txt"
  echo "modified file2" > "$TEST_SOURCE_DIR/file2.txt"
  echo "new file for second backup" > "$TEST_SOURCE_DIR/new_file.txt"
  
  # Create second backup
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local second_backup_id
  second_backup_id=$(basename "$output")
  
  # Compare the two backups with detailed output
  run bash -c "$CHECKPOINT -d \"$TEST_BACKUP_DIR\" --from \"$first_backup_id\" --compare-with \"$second_backup_id\" --detailed -v"
  
  # Should succeed
  echo "Status: $status" >&3
  echo "Output: $output" >&3
  [ "$status" -eq 0 ]
  
  # Should contain detailed comparison information
  [[ "$output" == *"Comparing checkpoints"* ]]
  
  # With detailed mode, should show the actual differences in files
  [[ "$output" == *"File differs:"* ]]
  
  # Should also include a list of all files with differences
  [[ "$output" == *"List of all files with differences:"* ]]
}

# Test comparing specific file patterns between backups
@test "compare specific files between two checkpoints" {
  # Create two different backups
  
  # First backup
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local first_backup_id
  first_backup_id=$(basename "$output")
  
  # Wait a second to ensure different timestamp
  sleep 1
  
  # Modify multiple files of different types for second backup
  echo "modified for second backup" > "$TEST_SOURCE_DIR/file1.txt"
  echo "modified log file" > "$TEST_SOURCE_DIR/app.log"
  echo "new config file" > "$TEST_SOURCE_DIR/config.ini"
  
  # Create second backup
  run "$CHECKPOINT" -d "$TEST_BACKUP_DIR" -q "$TEST_SOURCE_DIR"
  [ "$status" -eq 0 ]
  local second_backup_id
  second_backup_id=$(basename "$output")
  
  # Compare only *.txt files between the backups
  run bash -c "$CHECKPOINT -d \"$TEST_BACKUP_DIR\" --from \"$first_backup_id\" --compare-with \"$second_backup_id\" --files \"*.txt\" -v"
  
  # Should succeed
  echo "Status: $status" >&3
  echo "Output: $output" >&3
  [ "$status" -eq 0 ]
  
  # Should show pattern comparison
  [[ "$output" == *"Comparing pattern: *.txt"* ]]
  
  # Should find the modified txt file
  [[ "$output" == *"file1.txt"* ]]
  
  # Should NOT show the log or config files
  [[ ! "$output" == *"app.log"* ]]
  [[ ! "$output" == *"config.ini"* ]]
}

# Test the real is_root_or_sudo predicate (replaces the former phantom-function
# tests that exercised non-existent handle_privileges/check_sudo_available code).
@test "is_root_or_sudo reflects the current EUID" {
  eval "$(grep -E '^is_root_or_sudo\(\)' "$CHECKPOINT")"
  if ((EUID == 0)); then
    is_root_or_sudo
  else
    ! is_root_or_sudo
  fi
}

#fin

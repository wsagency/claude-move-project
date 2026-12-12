#!/usr/bin/env bash
#
# test.sh - Test suite for clamp
#
# Usage: ./test.sh [test_name]
#   Run all tests: ./test.sh
#   Run single test: ./test.sh test_basic_move
#

set -euo pipefail

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# Mirror Claude Code's history-folder encoding: every non-alphanumeric char -> "-"
encode_path() {
    if [[ "$PATH_ENCODING" == windows ]]; then
        clamp_helper encode_path "$1"
    else
        local path="$1"
        echo "${path//[^ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789]/-}"
    fi
}

# Test directory setup
TEST_DIR=""
MOCK_CLAUDE_DIR=""
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$SCRIPT_DIR/clamp"
ORIGINAL_HOME="$HOME"
MSYS_HOST=false
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) MSYS_HOST=true ;;
esac

# Keep clamp's globals and EXIT trap out of the test runner.
clamp_helper() (
    local encoding="$PATH_ENCODING"
    unset -f to_history_form from_history_form get_absolute_path is_absolute_path encode_path
    source "$SCRIPT"
    PATH_ENCODING="$encoding"
    "$@"
)

to_history_form() { clamp_helper to_history_form "$@"; }
from_history_form() { clamp_helper from_history_form "$@"; }
get_absolute_path() { clamp_helper get_absolute_path "$@"; }
is_absolute_path() { clamp_helper is_absolute_path "$@"; }

# Test counters
TESTS_PASSED=0
TESTS_FAILED=0
TESTS_SKIPPED=0

log_test() {
    echo -e "${BLUE}[TEST]${NC} $1"
}

log_pass() {
    echo -e "${GREEN}[PASS]${NC} $1"
    ((TESTS_PASSED++)) || true
}

log_fail() {
    echo -e "${RED}[FAIL]${NC} $1"
    ((TESTS_FAILED++)) || true
}

log_skip() {
    echo -e "${YELLOW}[SKIP]${NC} $1"
    ((TESTS_SKIPPED++)) || true
}

# Setup test environment
setup_test_env() {
    PATH_ENCODING=posix
    if [[ "$MSYS_HOST" == true ]]; then
        # The Git Bash /tmp alias is unsuitable for Windows path fixtures.
        TEST_DIR=$(TMPDIR="$ORIGINAL_HOME" mktemp -d -t clamp-test.XXXXXX) || return 1
        TEST_DIR=$(cd "$TEST_DIR" && pwd) || return 1
    else
        TEST_DIR=$(mktemp -d) || return 1
    fi
    MOCK_CLAUDE_DIR="$TEST_DIR/.claude"
    mkdir -p "$MOCK_CLAUDE_DIR/projects" || return 1
    touch "$MOCK_CLAUDE_DIR/history.jsonl" || return 1

    # Export for the script to use; never let a real CLAUDE_CONFIG_DIR leak into tests
    export HOME="$TEST_DIR"
    unset CLAUDE_CONFIG_DIR
}

# Cleanup test environment
cleanup_test_env() {
    # Return to original directory first (in case test changed cwd)
    cd "$SCRIPT_DIR" 2>/dev/null || true
    if [[ -n "$TEST_DIR" && -d "$TEST_DIR" ]]; then
        rm -rf "$TEST_DIR"
    fi
}

# Create a mock project with history
create_mock_project() {
    local project_path="$1"
    local project_name="${2:-test-project}"

    mkdir -p "$project_path"
    mkdir -p "$project_path/.claude"
    echo "# Test Project" > "$project_path/README.md"
    echo "test content" > "$project_path/.claude/settings.json"

    # Create encoded history folder
    local abs_path
    abs_path=$(cd "$project_path" && pwd)
    local encoded
    encoded=$(encode_path "$abs_path")

    mkdir -p "$MOCK_CLAUDE_DIR/projects/$encoded"
    echo '{"type":"session","data":"test"}' > "$MOCK_CLAUDE_DIR/projects/$encoded/session1.jsonl"

    # Add entry to history.jsonl
    echo "{\"project\":\"$abs_path\",\"session\":\"session1\"}" >> "$MOCK_CLAUDE_DIR/history.jsonl"
}

# Create a history folder with a session file that records its cwd,
# plus a matching history.jsonl entry (mirrors real Claude Code data)
create_mock_history_folder() {
    local encoded="$1"
    local cwd="$2"

    mkdir -p "$MOCK_CLAUDE_DIR/projects/$encoded"
    echo "{\"type\":\"session\",\"cwd\":\"$cwd\",\"data\":\"test\"}" > "$MOCK_CLAUDE_DIR/projects/$encoded/session1.jsonl"
    echo "{\"project\":\"$cwd\",\"session\":\"session1\"}" >> "$MOCK_CLAUDE_DIR/history.jsonl"
}

create_mock_windows_project() {
    local project_path="$1"
    mkdir -p "$project_path/.claude"
    echo "# Test Project" > "$project_path/README.md"
    echo "test content" > "$project_path/.claude/settings.json"

    local PATH_ENCODING=windows
    local win_abs win_encoded win_hist
    win_abs=$(get_absolute_path "$project_path") || return 1
    win_encoded=$(encode_path "$win_abs") || return 1
    win_hist=$(to_history_form "$win_abs") || return 1
    create_mock_history_folder "$win_encoded" "$win_hist"
}

# Assert file exists
assert_exists() {
    local path="$1"
    local msg="${2:-File should exist: $path}"
    if [[ -e "$path" ]]; then
        return 0
    else
        echo "  Assertion failed: $msg"
        return 1
    fi
}

# Assert file does not exist
assert_not_exists() {
    local path="$1"
    local msg="${2:-File should not exist: $path}"
    if [[ ! -e "$path" ]]; then
        return 0
    else
        echo "  Assertion failed: $msg"
        return 1
    fi
}

# Assert directory exists
assert_dir_exists() {
    local path="$1"
    local msg="${2:-Directory should exist: $path}"
    if [[ -d "$path" ]]; then
        return 0
    else
        echo "  Assertion failed: $msg"
        return 1
    fi
}

# Assert file contains string
assert_contains() {
    local file="$1"
    local pattern="$2"
    local msg="${3:-File should contain: $pattern}"
    if grep -qF -- "$pattern" "$file" 2>/dev/null; then
        return 0
    else
        echo "  Assertion failed: $msg"
        return 1
    fi
}

# Assert file does not contain string
assert_not_contains() {
    local file="$1"
    local pattern="$2"
    local msg="${3:-File should not contain: $pattern}"
    if ! grep -qF -- "$pattern" "$file" 2>/dev/null; then
        return 0
    else
        echo "  Assertion failed: $msg"
        return 1
    fi
}

assert_eq() {
    local actual="$1"
    local expected="$2"
    local msg="${3:-Expected [$expected] but got [$actual]}"
    if [[ "$actual" == "$expected" ]]; then
        return 0
    else
        echo "  Assertion failed: $msg"
        return 1
    fi
}

# Assert command fails
assert_fails() {
    local msg="$1"
    shift
    if ! "$@" >/dev/null 2>&1; then
        return 0
    else
        echo "  Assertion failed: $msg"
        return 1
    fi
}

# MSYS can emulate ln -s with a copy when native symlinks are unavailable.
make_test_symlink() {
    if ln -s "$1" "$2" && [[ -L "$2" ]]; then
        return 0
    fi
    if [[ "$MSYS_HOST" == true ]]; then
        log_skip "Native symlinks are unavailable on this Windows host"
        return 77
    fi
    echo "  Could not create a symlink at $2"
    return 1
}

# Run a single test with setup/teardown.
run_test() {
    local test_name="$1" skipped_before="$TESTS_SKIPPED" result=0
    log_test "Running: $test_name"

    if setup_test_env; then
        "$test_name" || result=$?
    else
        result=1
    fi

    case "$result" in
        0) [[ "$TESTS_SKIPPED" -ne "$skipped_before" ]] || log_pass "$test_name" ;;
        77) result=0 ;;
        *) log_fail "$test_name" ;;
    esac

    cleanup_test_env
    return "$result"
}

# ============================================================================
# TEST CASES
# ============================================================================

test_basic_move() {
    # Create source project
    create_mock_project "$TEST_DIR/source-project"
    local source_abs="$TEST_DIR/source-project"
    local dest_abs="$TEST_DIR/dest-project"

    # Run migration
    "$SCRIPT" "$source_abs" "$dest_abs" -f

    # Verify project moved
    assert_not_exists "$source_abs" "Source should be gone" || return 1
    assert_dir_exists "$dest_abs" "Destination should exist" || return 1
    assert_exists "$dest_abs/README.md" "README should be moved" || return 1
    assert_exists "$dest_abs/.claude/settings.json" "Settings should be moved" || return 1

    # Verify history folder renamed
    local old_encoded
    old_encoded="$(encode_path "$source_abs")"
    local new_encoded
    new_encoded="$(encode_path "$dest_abs")"
    assert_not_exists "$MOCK_CLAUDE_DIR/projects/$old_encoded" "Old history folder should be gone" || return 1
    assert_dir_exists "$MOCK_CLAUDE_DIR/projects/$new_encoded" "New history folder should exist" || return 1

    # Verify history.jsonl updated
    assert_not_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$source_abs" "Old path should not be in history" || return 1
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$dest_abs" "New path should be in history" || return 1
}

test_relative_source() {
    # Create source project
    mkdir -p "$TEST_DIR/workspace"
    create_mock_project "$TEST_DIR/workspace/my-app"

    # Run from workspace with relative source
    (
        cd "$TEST_DIR/workspace"
        "$SCRIPT" "./my-app" "$TEST_DIR/moved-app" -f
    )

    assert_not_exists "$TEST_DIR/workspace/my-app" "Source should be gone" || return 1
    assert_dir_exists "$TEST_DIR/moved-app" "Destination should exist" || return 1
}

test_relative_dest() {
    # Create source project
    mkdir -p "$TEST_DIR/workspace"
    create_mock_project "$TEST_DIR/workspace/project"
    mkdir -p "$TEST_DIR/workspace/subdir"

    # Run with relative destination
    (
        cd "$TEST_DIR/workspace"
        "$SCRIPT" "$TEST_DIR/workspace/project" "./subdir/renamed" -f
    )

    assert_not_exists "$TEST_DIR/workspace/project" "Source should be gone" || return 1
    assert_dir_exists "$TEST_DIR/workspace/subdir/renamed" "Destination should exist" || return 1
}

test_dest_is_directory() {
    # Create source project
    create_mock_project "$TEST_DIR/my-project"

    # Create destination directory (should move INTO it)
    mkdir -p "$TEST_DIR/target-dir"

    "$SCRIPT" "$TEST_DIR/my-project" "$TEST_DIR/target-dir" -f

    # Should be moved INTO target-dir, not replace it
    assert_not_exists "$TEST_DIR/my-project" "Source should be gone" || return 1
    assert_dir_exists "$TEST_DIR/target-dir/my-project" "Should be moved into target dir" || return 1
    assert_exists "$TEST_DIR/target-dir/my-project/README.md" "Files should be in new location" || return 1
}

test_special_chars_brackets() {
    # Create project with brackets in name
    create_mock_project "$TEST_DIR/project [test]"
    local source_abs="$TEST_DIR/project [test]"
    local dest_abs="$TEST_DIR/renamed [test]"

    "$SCRIPT" "$source_abs" "$dest_abs" -f

    assert_not_exists "$source_abs" "Source should be gone" || return 1
    assert_dir_exists "$dest_abs" "Destination should exist" || return 1

    # Verify history was updated correctly
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$dest_abs" "New path should be in history" || return 1
}

test_special_chars_spaces() {
    # Create project with spaces in name
    create_mock_project "$TEST_DIR/my project name"
    local source_abs="$TEST_DIR/my project name"
    local dest_abs="$TEST_DIR/new project name"

    "$SCRIPT" "$source_abs" "$dest_abs" -f

    assert_not_exists "$source_abs" "Source should be gone" || return 1
    assert_dir_exists "$dest_abs" "Destination should exist" || return 1
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$dest_abs" "New path should be in history" || return 1
}

test_special_chars_dots() {
    # Create project with dots in name
    create_mock_project "$TEST_DIR/my.project.v1.0"
    local source_abs="$TEST_DIR/my.project.v1.0"
    local dest_abs="$TEST_DIR/my.project.v2.0"

    "$SCRIPT" "$source_abs" "$dest_abs" -f

    assert_not_exists "$source_abs" "Source should be gone" || return 1
    assert_dir_exists "$dest_abs" "Destination should exist" || return 1
}

test_special_chars_underscore() {
    # Claude Code encodes "_" as "-" in the history folder name, so the folder
    # for /tmp/my_project is "-tmp-my-project". Moving must find and rename it.
    create_mock_project "$TEST_DIR/my_project"
    local source_abs="$TEST_DIR/my_project"
    local dest_abs="$TEST_DIR/renamed_project"

    "$SCRIPT" "$source_abs" "$dest_abs" -f

    assert_not_exists "$source_abs" "Source should be gone" || return 1
    assert_dir_exists "$dest_abs" "Destination should exist" || return 1

    local old_encoded new_encoded
    old_encoded=$(encode_path "$source_abs")
    new_encoded=$(encode_path "$dest_abs")
    assert_not_exists "$MOCK_CLAUDE_DIR/projects/$old_encoded" "Old history folder should be gone" || return 1
    assert_dir_exists "$MOCK_CLAUDE_DIR/projects/$new_encoded" "New history folder should exist" || return 1
    assert_exists "$MOCK_CLAUDE_DIR/projects/$new_encoded/session1.jsonl" "Session should be migrated" || return 1
}

test_symlink_source() {
    # Create actual project
    create_mock_project "$TEST_DIR/real-project"

    # Create symlink to it
    make_test_symlink "$TEST_DIR/real-project" "$TEST_DIR/link-project" || return $?

    # Move the symlink (should warn but proceed)
    local output
    output=$("$SCRIPT" "$TEST_DIR/link-project" "$TEST_DIR/moved-link" -f 2>&1)

    if ! echo "$output" | grep -q "symlink"; then
        echo "  Should warn about symlink"
        echo "  Output was: $output"
        return 1
    fi

    # The symlink should have been moved, not the target
    assert_not_exists "$TEST_DIR/link-project" "Symlink source should be gone" || return 1
    assert_dir_exists "$TEST_DIR/real-project" "Original project should still exist" || return 1
}

test_dry_run() {
    # Create source project
    create_mock_project "$TEST_DIR/dry-project"
    local source_abs="$TEST_DIR/dry-project"
    local dest_abs="$TEST_DIR/dry-dest"

    # Run with --dry-run
    "$SCRIPT" "$source_abs" "$dest_abs" --dry-run

    # Nothing should have changed
    assert_dir_exists "$source_abs" "Source should still exist" || return 1
    assert_not_exists "$dest_abs" "Destination should not exist" || return 1

    # History should be unchanged
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$source_abs" "History should still have old path" || return 1
}

test_nonexistent_source() {
    # Try to move nonexistent source
    assert_fails "Should fail with nonexistent source" \
        "$SCRIPT" "$TEST_DIR/does-not-exist" "$TEST_DIR/dest" -f
}

test_dest_exists() {
    # Create source and destination
    create_mock_project "$TEST_DIR/source"
    mkdir -p "$TEST_DIR/dest-exists"
    touch "$TEST_DIR/dest-exists/file.txt"

    # Try to move to existing destination (not a directory case - exact path exists)
    # First, move source into dest-exists (mv-like behavior)
    "$SCRIPT" "$TEST_DIR/source" "$TEST_DIR/dest-exists" -f

    # Should succeed by moving INTO the directory
    assert_dir_exists "$TEST_DIR/dest-exists/source" "Should move into existing dir" || return 1
}

test_dest_file_exists() {
    # Create source
    create_mock_project "$TEST_DIR/source"

    # Create a file (not directory) at destination path
    touch "$TEST_DIR/dest-file"

    # Should fail - destination exists but is a file
    # Note: This might need to be handled differently depending on implementation
    assert_fails "Should fail when destination is a file" \
        "$SCRIPT" "$TEST_DIR/source" "$TEST_DIR/dest-file" -f
}

test_missing_parent() {
    # Create source project
    create_mock_project "$TEST_DIR/source"

    # Try to move to location where parent doesn't exist
    assert_fails "Should fail when parent doesn't exist" \
        "$SCRIPT" "$TEST_DIR/source" "$TEST_DIR/nonexistent/subdir/dest" -f
}

test_no_history() {
    # Create project without history
    mkdir -p "$TEST_DIR/no-history-project"
    echo "# Test" > "$TEST_DIR/no-history-project/README.md"

    # Should still move the project folder (with warning)
    local output
    output=$("$SCRIPT" "$TEST_DIR/no-history-project" "$TEST_DIR/moved-no-history" -f 2>&1)

    if ! echo "$output" | grep -q "No Claude history"; then
        echo "  Should warn about missing history"
        echo "  Output was: $output"
        return 1
    fi

    assert_not_exists "$TEST_DIR/no-history-project" "Source should be gone" || return 1
    assert_dir_exists "$TEST_DIR/moved-no-history" "Destination should exist" || return 1
}

test_verbose_output() {
    # Create source project
    create_mock_project "$TEST_DIR/verbose-test"

    # Run with verbose flag
    local output
    output=$("$SCRIPT" "$TEST_DIR/verbose-test" "$TEST_DIR/verbose-dest" -f -v 2>&1)

    # Check for verbose output
    if echo "$output" | grep -q "\[VERBOSE\]"; then
        return 0
    else
        echo "  Verbose output not found"
        return 1
    fi
}

test_backup_created() {
    # Create source project
    create_mock_project "$TEST_DIR/backup-test"

    # Run migration
    "$SCRIPT" "$TEST_DIR/backup-test" "$TEST_DIR/backup-dest" -f

    # Check backup was created
    local backup_count
    backup_count=$(ls "$MOCK_CLAUDE_DIR"/history.jsonl.backup.* 2>/dev/null | wc -l | tr -d ' ')
    if [[ "$backup_count" -ge 1 ]]; then
        return 0
    else
        echo "  Backup file not found"
        return 1
    fi
}

test_no_backup_flag() {
    # Create source project
    create_mock_project "$TEST_DIR/no-backup-test"

    # Run migration with --no-backup
    "$SCRIPT" "$TEST_DIR/no-backup-test" "$TEST_DIR/no-backup-dest" -f --no-backup

    # Check no backup was created
    local backup_count
    backup_count=$(ls "$MOCK_CLAUDE_DIR"/history.jsonl.backup.* 2>/dev/null | wc -l | tr -d ' ')
    if [[ "$backup_count" -eq 0 ]]; then
        return 0
    else
        echo "  Backup file should not exist"
        return 1
    fi
}

test_same_source_dest() {
    # Create source project
    create_mock_project "$TEST_DIR/same-project"

    # Try to move to same location
    assert_fails "Should fail when source and dest are same" \
        "$SCRIPT" "$TEST_DIR/same-project" "$TEST_DIR/same-project" -f
}

# ============================================================================
# NEW FEATURE TESTS (v1.2.0)
# ============================================================================

test_list_basic() {
    # Create two projects
    create_mock_project "$TEST_DIR/project-a"
    create_mock_project "$TEST_DIR/project-b"

    # Run --list
    local output
    output=$("$SCRIPT" --list 2>&1)

    # Should show both projects
    if echo "$output" | grep -q "project-a" && echo "$output" | grep -q "project-b"; then
        return 0
    else
        echo "  Expected both projects in output"
        echo "  Output: $output"
        return 1
    fi
}

test_list_json() {
    # Create a project
    create_mock_project "$TEST_DIR/json-project"

    # Run --list --json
    local output
    output=$("$SCRIPT" --list --json 2>&1)

    # Should be valid JSON-ish (starts with [)
    if echo "$output" | grep -q '^\['; then
        return 0
    else
        echo "  Expected JSON output starting with ["
        echo "  Output: $output"
        return 1
    fi
}

test_list_empty() {
    # No projects created — empty env
    local output
    output=$("$SCRIPT" --list 2>&1)

    if echo "$output" | grep -q "No Claude projects found"; then
        return 0
    else
        echo "  Expected 'No Claude projects found' message"
        echo "  Output: $output"
        return 1
    fi
}

test_list_broken_project() {
    # Create project then delete the folder (simulate manual rm)
    create_mock_project "$TEST_DIR/broken-project"
    local abs_path
    abs_path=$(cd "$TEST_DIR/broken-project" && pwd)
    rm -rf "$TEST_DIR/broken-project"

    local output
    output=$("$SCRIPT" --list 2>&1)

    # Should show as broken/missing
    if echo "$output" | grep -q "missing"; then
        return 0
    else
        echo "  Expected 'missing' marker for broken project"
        echo "  Output: $output"
        return 1
    fi
}

test_here_mode() {
    # Create source project
    create_mock_project "$TEST_DIR/source-for-here"
    local source_abs="$TEST_DIR/source-for-here"

    # Create target dir and run --here from it
    mkdir -p "$TEST_DIR/target-dir"
    (
        cd "$TEST_DIR/target-dir"
        "$SCRIPT" --here "$source_abs" -f
    )

    assert_not_exists "$source_abs" "Source should be gone" || return 1
    assert_dir_exists "$TEST_DIR/target-dir/source-for-here" "Project should be in target dir" || return 1
    assert_exists "$TEST_DIR/target-dir/source-for-here/README.md" "Files should be moved" || return 1
}

test_parents_flag() {
    # Create source project
    create_mock_project "$TEST_DIR/parents-source"
    local source_abs="$TEST_DIR/parents-source"

    # Move to deeply nested non-existent path with -p
    "$SCRIPT" "$source_abs" "$TEST_DIR/deep/nested/new/location" -f -p

    assert_not_exists "$source_abs" "Source should be gone" || return 1
    assert_dir_exists "$TEST_DIR/deep/nested/new/location" "Nested destination should exist" || return 1
    assert_exists "$TEST_DIR/deep/nested/new/location/README.md" "Files should be moved" || return 1
}

test_parents_flag_not_set() {
    # Create source project
    create_mock_project "$TEST_DIR/no-parents-source"

    # Move to non-existent nested path WITHOUT -p should fail
    assert_fails "Should fail without -p flag" \
        "$SCRIPT" "$TEST_DIR/no-parents-source" "$TEST_DIR/nonexistent/deep/path" -f
}

test_verify_healthy() {
    # Create a healthy project
    create_mock_project "$TEST_DIR/healthy-project"

    local output
    output=$("$SCRIPT" --verify 2>&1)

    if echo "$output" | grep -q "All checks passed"; then
        return 0
    else
        echo "  Expected all checks to pass"
        echo "  Output: $output"
        return 1
    fi
}

test_verify_broken() {
    # Create project then delete it
    create_mock_project "$TEST_DIR/verify-broken"
    rm -rf "$TEST_DIR/verify-broken"

    local output
    output=$("$SCRIPT" --verify 2>&1)

    if echo "$output" | grep -q "broken history reference"; then
        return 0
    else
        echo "  Expected broken history reference"
        echo "  Output: $output"
        return 1
    fi
}

test_info_basic() {
    # Create a project
    create_mock_project "$TEST_DIR/info-project"

    local output
    output=$("$SCRIPT" --info "$TEST_DIR/info-project" 2>&1)

    # Should show path and session info
    if echo "$output" | grep -q "info-project" && echo "$output" | grep -q "Sessions:"; then
        return 0
    else
        echo "  Expected project info with sessions"
        echo "  Output: $output"
        return 1
    fi
}

test_fix_explicit() {
    # Create project, simulate manual mv
    create_mock_project "$TEST_DIR/fix-before"
    local old_abs
    old_abs=$(cd "$TEST_DIR/fix-before" && pwd)

    # Manual mv (breaking history)
    mv "$TEST_DIR/fix-before" "$TEST_DIR/fix-after"

    # Run fix with --from/--to
    "$SCRIPT" --fix --from "$old_abs" --to "$TEST_DIR/fix-after" -f

    # Verify history.jsonl was updated
    local new_abs
    new_abs=$(cd "$TEST_DIR/fix-after" && pwd)
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$new_abs" "History should point to new path" || return 1
    assert_not_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$old_abs" "History should not contain old path" || return 1

    # Verify session folder was renamed
    local old_encoded
    old_encoded="$(encode_path "$old_abs")"
    local new_encoded
    new_encoded="$(encode_path "$new_abs")"
    assert_not_exists "$MOCK_CLAUDE_DIR/projects/$old_encoded" "Old session folder should be gone" || return 1
    assert_dir_exists "$MOCK_CLAUDE_DIR/projects/$new_encoded" "New session folder should exist" || return 1
}

test_fix_auto_detect() {
    # Create project with a known name, simulate manual mv
    create_mock_project "$TEST_DIR/auto-project"
    local old_abs
    old_abs=$(cd "$TEST_DIR/auto-project" && pwd)

    # Manual mv to a different location
    mkdir -p "$TEST_DIR/new-home"
    mv "$TEST_DIR/auto-project" "$TEST_DIR/new-home/auto-project"

    local new_abs
    new_abs=$(cd "$TEST_DIR/new-home/auto-project" && pwd)

    # Run fix with just the new path — should auto-detect old
    "$SCRIPT" --fix "$new_abs" -f

    # Verify history was updated
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$new_abs" "History should point to new path" || return 1
    assert_not_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$old_abs" "History should not contain old path" || return 1
}

test_fix_nothing_broken() {
    # Create healthy project
    create_mock_project "$TEST_DIR/all-good"

    local output
    output=$("$SCRIPT" --fix -f 2>&1)

    if echo "$output" | grep -q "No broken references found"; then
        return 0
    else
        echo "  Expected 'No broken references found'"
        echo "  Output: $output"
        return 1
    fi
}

# ============================================================================
# PRUNE TESTS
# ============================================================================

test_prune_orphaned() {
    # Create a real project (so history has entries)
    create_mock_project "$TEST_DIR/real-project"

    # Create an orphaned session folder (not referenced in history.jsonl)
    mkdir -p "$MOCK_CLAUDE_DIR/projects/-orphaned-session-folder"
    echo '{"type":"session","data":"orphaned"}' > "$MOCK_CLAUDE_DIR/projects/-orphaned-session-folder/session1.jsonl"

    # Run prune
    local output
    output=$("$SCRIPT" --prune -f 2>&1)

    # Orphaned folder should be removed
    assert_not_exists "$MOCK_CLAUDE_DIR/projects/-orphaned-session-folder" "Orphaned session should be removed" || return 1

    # Real project session folder should still exist
    local real_abs
    real_abs=$(cd "$TEST_DIR/real-project" && pwd)
    local real_encoded
    real_encoded="$(encode_path "$real_abs")"
    assert_dir_exists "$MOCK_CLAUDE_DIR/projects/$real_encoded" "Real project session should remain" || return 1

    # Output should mention pruning
    if echo "$output" | grep -q "Pruned"; then
        return 0
    else
        echo "  Expected 'Pruned' in output"
        echo "  Output: $output"
        return 1
    fi
}

test_prune_nothing() {
    # Create a healthy project (no orphans)
    create_mock_project "$TEST_DIR/healthy-project"

    local output
    output=$("$SCRIPT" --prune 2>&1)

    if echo "$output" | grep -q "No orphaned session folders found"; then
        return 0
    else
        echo "  Expected 'No orphaned session folders found'"
        echo "  Output: $output"
        return 1
    fi
}

test_prune_dry_run() {
    # Create a real project
    create_mock_project "$TEST_DIR/real-project"

    # Create an orphaned session folder
    mkdir -p "$MOCK_CLAUDE_DIR/projects/-orphaned-dry-run"
    echo '{"type":"session"}' > "$MOCK_CLAUDE_DIR/projects/-orphaned-dry-run/session1.jsonl"

    # Run prune with --dry-run
    local output
    output=$("$SCRIPT" --prune --dry-run 2>&1)

    # Orphaned folder should still exist
    assert_dir_exists "$MOCK_CLAUDE_DIR/projects/-orphaned-dry-run" "Orphaned session should NOT be removed in dry-run" || return 1

    # Output should indicate dry-run
    if echo "$output" | grep -q "Would remove"; then
        return 0
    else
        echo "  Expected 'Would remove' in output"
        echo "  Output: $output"
        return 1
    fi
}

# ============================================================================
# CASE-SENSITIVITY TESTS
# ============================================================================

test_case_insensitive_path() {
    # Skip on case-sensitive filesystems
    local testdir="$TEST_DIR/CaSeTest"
    mkdir -p "$testdir"
    if ! ls "$TEST_DIR/casetest" &>/dev/null 2>&1; then
        log_skip "Filesystem is case-sensitive, skipping"
        return 0
    fi
    rm -rf "$testdir"

    # Create project with lowercase path
    mkdir -p "$TEST_DIR/projects/myapp"
    create_mock_project "$TEST_DIR/projects/myapp"
    local source_abs
    source_abs=$(cd "$TEST_DIR/projects/myapp" && pwd)

    # Overwrite history.jsonl with canonical (lowercase) path
    # (simulating what Claude Code stores)
    echo "{\"project\":\"$source_abs\",\"session\":\"s1\"}" > "$MOCK_CLAUDE_DIR/history.jsonl"

    # Run clamp using UPPERCASE path (simulating user's shell casing)
    # On case-insensitive FS, this resolves to the same directory
    local upper_source="$TEST_DIR/PROJECTS/myapp"

    "$SCRIPT" "$upper_source" "$TEST_DIR/newloc/myapp" -f -p

    # Verify history was updated (the critical assertion)
    assert_not_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$source_abs" \
        "Old path should not be in history" || return 1
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$TEST_DIR/newloc/myapp" \
        "New path should be in history" || return 1
}

test_move_same_encoding() {
    # my_app and my-app encode to the same history folder name
    create_mock_project "$TEST_DIR/my_app"
    local source_abs="$TEST_DIR/my_app"
    local dest_abs="$TEST_DIR/my-app"
    local encoded
    encoded="$(encode_path "$source_abs")"

    "$SCRIPT" "$source_abs" "$dest_abs" -f

    assert_not_exists "$source_abs" "Source should be gone" || return 1
    assert_dir_exists "$dest_abs" "Destination should exist" || return 1
    assert_dir_exists "$MOCK_CLAUDE_DIR/projects/$encoded" "History folder should stay in place" || return 1
    assert_not_exists "$MOCK_CLAUDE_DIR/projects/$encoded/$encoded" "History folder must not be nested into itself" || return 1
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$dest_abs" "New path should be in history" || return 1
}

# ============================================================================
# CLAUDE_CONFIG_DIR TESTS
# ============================================================================

test_claude_config_dir_move() {
    # Set up a custom config dir (not under $HOME/.claude)
    local custom_config="$TEST_DIR/custom-config"
    mkdir -p "$custom_config/projects"
    touch "$custom_config/history.jsonl"

    # Remove the default $HOME/.claude so we can verify it's not used
    rm -rf "$MOCK_CLAUDE_DIR"

    # Create source project and its session data in custom config dir
    local source_abs="$TEST_DIR/source-project"
    mkdir -p "$source_abs/.claude"
    echo "# Test" > "$source_abs/README.md"

    local encoded
    encoded="$(encode_path "$source_abs")"
    mkdir -p "$custom_config/projects/$encoded"
    echo "{\"type\":\"session\",\"cwd\":\"$source_abs\"}" > "$custom_config/projects/$encoded/session1.jsonl"
    echo "{\"project\":\"$source_abs\",\"session\":\"session1\"}" >> "$custom_config/history.jsonl"

    local dest_abs="$TEST_DIR/dest-project"

    # Run with CLAUDE_CONFIG_DIR
    CLAUDE_CONFIG_DIR="$custom_config" "$SCRIPT" "$source_abs" "$dest_abs" -f

    # Verify project moved
    assert_not_exists "$source_abs" "Source should be gone" || return 1
    assert_dir_exists "$dest_abs" "Destination should exist" || return 1

    # Verify session folder renamed in custom config dir
    local new_encoded
    new_encoded="$(encode_path "$dest_abs")"
    assert_not_exists "$custom_config/projects/$encoded" "Old session folder should be gone" || return 1
    assert_dir_exists "$custom_config/projects/$new_encoded" "New session folder should exist in custom config" || return 1

    # Verify history.jsonl updated in custom config dir
    assert_not_contains "$custom_config/history.jsonl" "$source_abs" "Old path should not be in history" || return 1
    assert_contains "$custom_config/history.jsonl" "$dest_abs" "New path should be in history" || return 1


    # Verify default $HOME/.claude was NOT created
    assert_not_exists "$MOCK_CLAUDE_DIR" "Default ~/.claude should not be created" || return 1
}

test_claude_config_dir_list() {
    # Set up a custom config dir
    local custom_config="$TEST_DIR/custom-config"
    mkdir -p "$custom_config/projects"
    touch "$custom_config/history.jsonl"

    # Remove the default $HOME/.claude
    rm -rf "$MOCK_CLAUDE_DIR"

    # Create a project entry in custom config
    local project_abs="$TEST_DIR/listed-project"
    mkdir -p "$project_abs"
    echo "{\"project\":\"$project_abs\",\"session\":\"s1\"}" >> "$custom_config/history.jsonl"

    local output
    output=$(CLAUDE_CONFIG_DIR="$custom_config" "$SCRIPT" --list 2>&1)

    if echo "$output" | grep -q "listed-project"; then
        return 0
    else
        echo "  Expected project in --list output"
        echo "  Output: $output"
        return 1
    fi
}

test_claude_config_dir_fix() {
    # Set up a custom config dir
    local custom_config="$TEST_DIR/custom-config"
    mkdir -p "$custom_config/projects"
    touch "$custom_config/history.jsonl"

    # Remove the default $HOME/.claude
    rm -rf "$MOCK_CLAUDE_DIR"

    # Create project, simulate manual mv
    local old_abs="$TEST_DIR/fix-old"
    mkdir -p "$old_abs/.claude"
    echo "# Test" > "$old_abs/README.md"

    local old_encoded
    old_encoded="$(encode_path "$old_abs")"
    mkdir -p "$custom_config/projects/$old_encoded"
    echo "{\"type\":\"session\",\"cwd\":\"$old_abs\"}" > "$custom_config/projects/$old_encoded/session1.jsonl"
    echo "{\"project\":\"$old_abs\",\"session\":\"s1\"}" >> "$custom_config/history.jsonl"

    # Manual mv
    mv "$old_abs" "$TEST_DIR/fix-new"
    local new_abs="$TEST_DIR/fix-new"

    # Run fix with CLAUDE_CONFIG_DIR
    CLAUDE_CONFIG_DIR="$custom_config" "$SCRIPT" --fix --from "$old_abs" --to "$new_abs" -f

    # Verify session folder renamed
    local new_encoded
    new_encoded="$(encode_path "$new_abs")"
    assert_not_exists "$custom_config/projects/$old_encoded" "Old session folder should be gone" || return 1
    assert_dir_exists "$custom_config/projects/$new_encoded" "New session folder should exist" || return 1

    # Verify history updated
    assert_contains "$custom_config/history.jsonl" "$new_abs" "History should have new path" || return 1
    assert_not_contains "$custom_config/history.jsonl" "$old_abs" "History should not have old path" || return 1

}

# ============================================================================
# NESTED PROJECT HISTORY TESTS
# ============================================================================

test_move_nested_project_history() {
    # Parent project with a nested Claude project inside it
    create_mock_project "$TEST_DIR/parent"
    local source_abs="$TEST_DIR/parent"
    local dest_abs="$TEST_DIR/dest-project"

    mkdir -p "$source_abs/webapp"
    local child_encoded
    child_encoded="$(encode_path "$source_abs")-webapp"
    create_mock_history_folder "$child_encoded" "$source_abs/webapp"

    "$SCRIPT" "$source_abs" "$dest_abs" -f

    local new_child_encoded
    new_child_encoded="$(encode_path "$dest_abs")-webapp"
    assert_not_exists "$MOCK_CLAUDE_DIR/projects/$child_encoded" \
        "Old nested history folder should be gone" || return 1
    assert_dir_exists "$MOCK_CLAUDE_DIR/projects/$new_child_encoded" \
        "Nested history folder should be renamed" || return 1
    assert_exists "$MOCK_CLAUDE_DIR/projects/$new_child_encoded/session1.jsonl" \
        "Nested session file should survive the rename" || return 1
    assert_not_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$source_abs/webapp" \
        "Old nested path should not be in history" || return 1
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$dest_abs/webapp" \
        "New nested path should be in history" || return 1
}

test_move_nested_worktree_history() {
    create_mock_project "$TEST_DIR/parent"
    local source_abs="$TEST_DIR/parent"
    local dest_abs="$TEST_DIR/dest-project"

    # Claude Code encodes /parent/.claude-worktrees/feature-x with the dot
    # collapsed to a dash, producing a double dash after the parent prefix
    local wt_encoded
    wt_encoded="$(encode_path "$source_abs")--claude-worktrees-feature-x"
    create_mock_history_folder "$wt_encoded" "$source_abs/.claude-worktrees/feature-x"

    "$SCRIPT" "$source_abs" "$dest_abs" -f

    local new_wt_encoded
    new_wt_encoded="$(encode_path "$dest_abs")--claude-worktrees-feature-x"
    assert_not_exists "$MOCK_CLAUDE_DIR/projects/$wt_encoded" \
        "Old worktree history folder should be gone" || return 1
    assert_dir_exists "$MOCK_CLAUDE_DIR/projects/$new_wt_encoded" \
        "Worktree history folder should be renamed" || return 1
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$dest_abs/.claude-worktrees/feature-x" \
        "Worktree history entry should point to new path" || return 1
}

test_move_skips_lookalike_sibling() {
    create_mock_project "$TEST_DIR/parent"
    local source_abs="$TEST_DIR/parent"
    local dest_abs="$TEST_DIR/dest-project"

    # Sibling project whose encoded name shares the parent's encoded prefix
    # (-...-parent-api starts with -...-parent-) but is not a child
    mkdir -p "$TEST_DIR/parent-api"
    local sibling_encoded
    sibling_encoded="$(encode_path "$TEST_DIR")-parent-api"
    create_mock_history_folder "$sibling_encoded" "$TEST_DIR/parent-api"

    "$SCRIPT" "$source_abs" "$dest_abs" -f

    assert_dir_exists "$MOCK_CLAUDE_DIR/projects/$sibling_encoded" \
        "Sibling history folder should be untouched" || return 1
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$TEST_DIR/parent-api" \
        "Sibling history entry should be unchanged" || return 1
}

test_move_nested_dry_run() {
    create_mock_project "$TEST_DIR/parent"
    local source_abs="$TEST_DIR/parent"
    local dest_abs="$TEST_DIR/dest-project"

    mkdir -p "$source_abs/webapp"
    local child_encoded
    child_encoded="$(encode_path "$source_abs")-webapp"
    create_mock_history_folder "$child_encoded" "$source_abs/webapp"

    local output
    output=$("$SCRIPT" "$source_abs" "$dest_abs" --dry-run)

    if ! echo "$output" | grep -qF -- "$child_encoded"; then
        echo "  Assertion failed: dry-run preview should list the nested history folder"
        return 1
    fi
    assert_dir_exists "$MOCK_CLAUDE_DIR/projects/$child_encoded" \
        "Dry run must not rename the nested history folder" || return 1
    assert_dir_exists "$source_abs" "Dry run must not move the project" || return 1
}

test_fix_nested_project_history() {
    # Simulate a manual mv: project already at the new location,
    # history data still under the old encoded names
    local old_abs="$TEST_DIR/old-location"
    local new_abs="$TEST_DIR/new-location"
    mkdir -p "$new_abs/webapp"

    local old_encoded
    old_encoded="$(encode_path "$old_abs")"
    local old_child_encoded
    old_child_encoded="$(encode_path "$old_abs")-webapp"
    create_mock_history_folder "$old_encoded" "$old_abs"
    create_mock_history_folder "$old_child_encoded" "$old_abs/webapp"

    "$SCRIPT" --fix --from "$old_abs" --to "$new_abs" -f

    assert_dir_exists "$MOCK_CLAUDE_DIR/projects/$(encode_path "$new_abs")" \
        "Main history folder should be renamed" || return 1
    assert_not_exists "$MOCK_CLAUDE_DIR/projects/$old_child_encoded" \
        "Old nested history folder should be gone" || return 1
    assert_dir_exists "$MOCK_CLAUDE_DIR/projects/$(encode_path "$new_abs")-webapp" \
        "Nested history folder should be renamed by --fix" || return 1
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$new_abs/webapp" \
        "Nested history entry should point to new path" || return 1
    assert_not_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$old_abs/webapp" \
        "Old nested path should not remain in history" || return 1
}

test_move_nested_multi_cwd_history() {
    # Sessions resumed from different directories record several cwd values
    # in one file. The first cwd can be outside the nested project (e.g. the
    # parent root); the folder must still be recognized as nested.
    create_mock_project "$TEST_DIR/parent"
    local source_abs="$TEST_DIR/parent"
    local dest_abs="$TEST_DIR/dest-project"

    mkdir -p "$source_abs/webapp"
    local child_encoded
    child_encoded="$(encode_path "$source_abs")-webapp"
    mkdir -p "$MOCK_CLAUDE_DIR/projects/$child_encoded"
    {
        echo "{\"type\":\"session\",\"cwd\":\"$TEST_DIR\",\"data\":\"resumed elsewhere\"}"
        echo "{\"type\":\"session\",\"cwd\":\"$source_abs/webapp\",\"data\":\"test\"}"
    } > "$MOCK_CLAUDE_DIR/projects/$child_encoded/session1.jsonl"
    echo "{\"project\":\"$source_abs/webapp\",\"session\":\"session1\"}" >> "$MOCK_CLAUDE_DIR/history.jsonl"

    "$SCRIPT" "$source_abs" "$dest_abs" -f

    local new_child_encoded
    new_child_encoded="$(encode_path "$dest_abs")-webapp"
    assert_not_exists "$MOCK_CLAUDE_DIR/projects/$child_encoded" \
        "Old nested history folder should be gone" || return 1
    assert_dir_exists "$MOCK_CLAUDE_DIR/projects/$new_child_encoded" \
        "Nested folder with mixed cwd values should still be migrated" || return 1
}

test_move_merges_existing_history_folder() {
    # Destination history folder already exists (claude was opened at the
    # new location before running clamp). A plain mv would nest the old
    # folder inside it, hiding every session from --resume (issue #13).
    create_mock_project "$TEST_DIR/parent"
    local source_abs="$TEST_DIR/parent"
    local dest_abs="$TEST_DIR/dest-project"
    local old_encoded
    old_encoded="$(encode_path "$source_abs")"
    local new_encoded
    new_encoded="$(encode_path "$dest_abs")"

    mkdir -p "$MOCK_CLAUDE_DIR/projects/$new_encoded"
    echo '{"type":"session","data":"new"}' > "$MOCK_CLAUDE_DIR/projects/$new_encoded/session2.jsonl"

    "$SCRIPT" "$source_abs" "$dest_abs" -f

    assert_not_exists "$MOCK_CLAUDE_DIR/projects/$new_encoded/$old_encoded" \
        "Old history folder must not be nested inside the new one" || return 1
    assert_exists "$MOCK_CLAUDE_DIR/projects/$new_encoded/session1.jsonl" \
        "Old session should be merged into the existing folder" || return 1
    assert_exists "$MOCK_CLAUDE_DIR/projects/$new_encoded/session2.jsonl" \
        "Existing session should be preserved" || return 1
    assert_not_exists "$MOCK_CLAUDE_DIR/projects/$old_encoded" \
        "Old history folder should be gone after the merge" || return 1
}

test_fix_merges_existing_history_folder() {
    # Manual mv already happened and claude was opened at the new location,
    # so both old and new history folders exist (main and nested)
    local old_abs="$TEST_DIR/old-location"
    local new_abs="$TEST_DIR/new-location"
    mkdir -p "$new_abs/webapp"

    local old_encoded
    old_encoded="$(encode_path "$old_abs")"
    local new_encoded
    new_encoded="$(encode_path "$new_abs")"
    create_mock_history_folder "$old_encoded" "$old_abs"
    create_mock_history_folder "${old_encoded}-webapp" "$old_abs/webapp"

    mkdir -p "$MOCK_CLAUDE_DIR/projects/$new_encoded"
    echo '{"type":"session","data":"new"}' > "$MOCK_CLAUDE_DIR/projects/$new_encoded/session2.jsonl"
    mkdir -p "$MOCK_CLAUDE_DIR/projects/${new_encoded}-webapp"
    echo '{"type":"session","data":"new"}' > "$MOCK_CLAUDE_DIR/projects/${new_encoded}-webapp/session2.jsonl"

    "$SCRIPT" --fix --from "$old_abs" --to "$new_abs" -f

    assert_exists "$MOCK_CLAUDE_DIR/projects/$new_encoded/session1.jsonl" \
        "Old session should be merged into the existing folder" || return 1
    assert_exists "$MOCK_CLAUDE_DIR/projects/$new_encoded/session2.jsonl" \
        "Existing session should be preserved" || return 1
    assert_not_exists "$MOCK_CLAUDE_DIR/projects/$old_encoded" \
        "Old history folder should be gone after the merge" || return 1
    assert_exists "$MOCK_CLAUDE_DIR/projects/${new_encoded}-webapp/session1.jsonl" \
        "Old nested session should be merged into the existing folder" || return 1
    assert_not_exists "$MOCK_CLAUDE_DIR/projects/${old_encoded}-webapp" \
        "Old nested history folder should be gone after the merge" || return 1
}

# Print the permission string of a path (e.g. drwx------), portable across
# BSD and GNU ls; extended-attribute markers after the mode are cut off
path_mode() {
    ls -ld "$1" | cut -c1-10
}

# Print a projects tree as sorted "path mode checksum" lines (directories
# end in "/"), so a rollback can be compared byte for byte and mode for
# mode with the original state
snapshot_tree() {
    local root="$1"
    (
        cd "$root" || exit 1
        find . -print | LC_ALL=C sort | while IFS= read -r p; do
            if [[ -f "$p" ]]; then
                printf '%s %s %s\n' "$p" "$(path_mode "$p")" "$(cksum < "$p")"
            else
                printf '%s/ %s\n' "$p" "$(path_mode "$p")"
            fi
        done
    )
}

# Write a session file that records the given cwd into a history folder
add_session() {
    local encoded="$1"
    local cwd="$2"
    local file="$3"
    mkdir -p "$MOCK_CLAUDE_DIR/projects/$encoded"
    echo "{\"type\":\"session\",\"cwd\":\"$(json_esc "$cwd")\",\"data\":\"$file\"}" > "$MOCK_CLAUDE_DIR/projects/$encoded/$file"
}

# Serialize a string as the inside of a JSON string literal (\ and ")
json_esc() {
    printf '%s\n' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

# Add a project entry to history.jsonl
index_project() {
    echo "{\"project\":\"$(json_esc "$1")\",\"session\":\"s\"}" >> "$MOCK_CLAUDE_DIR/history.jsonl"
}

# Assert that no staging or conflict folder is left in the projects dir
assert_no_staging_left() {
    local leftover
    leftover=$(find "$MOCK_CLAUDE_DIR/projects" -maxdepth 1 -name '.clamp-*' -print)
    if [[ -n "$leftover" ]]; then
        echo "  Assertion failed: staging folders left behind: $leftover"
        return 1
    fi
}

test_python() {
    if [[ "$MSYS_HOST" == true ]]; then
        command -v python
    else
        command -v python3
    fi
}

# Assert that every line of a file is valid JSON (skipped without Python).
assert_valid_jsonl() {
    local file="$1"
    local python
    python=$(test_python) || return 0
    if ! PYTHONUTF8=1 "$python" -c 'import json,sys
for line in sys.stdin:
    json.loads(line)' < "$file"; then
        echo "  Assertion failed: $file is not valid JSONL"
        sed 's/^/    /' "$file"
        return 1
    fi
}

# Put a sed wrapper first in PATH that fails on in-place edits (-i) and
# passes everything else to the real sed. clamp edits history.jsonl with
# sed -i as its last step, so this forces a failure after every folder has
# been renamed or merged. Unlike chmod 444 it also fails when run as root.
make_failing_sed() {
    local bin="$TEST_DIR/failbin"
    local fail_file="${1:-}" needle="${2:-}" transcript="${3:-}"
    local real_sed
    real_sed=$(command -v sed)
    mkdir -p "$bin"
    cat > "$bin/sed" <<WRAPPER
#!/bin/sh
for last do :; done
for arg in "\$@"; do
    if [ "\$arg" = "-i" ] && { [ -z '$fail_file' ] || [ "\$last" = '$fail_file' ]; }; then
        if [ -n '$transcript' ] && grep -qF -- '$needle' '$transcript'; then
            echo "sed: transcript rewritten before forced index failure" >&2
            printf '%s\n' 'partial index write' > "\$last"
        fi
        echo "sed: forced failure for rollback test" >&2
        exit 1
    fi
done
exec "$real_sed" "\$@"
WRAPPER
    chmod +x "$bin/sed"
    printf '%s\n' "$bin"
}

# Assert two snapshots are identical, printing the difference otherwise
assert_same_snapshot() {
    local before="$1"
    local after="$2"
    local msg="$3"
    if [[ "$before" == "$after" ]]; then
        return 0
    fi
    echo "  Assertion failed: $msg"
    diff <(printf '%s\n' "$before") <(printf '%s\n' "$after") | sed 's/^/    /'
    return 1
}

test_move_twice_keeps_nested_history() {
    # Move the nested folder twice and verify the index follows both moves.
    create_mock_project "$TEST_DIR/a"
    mkdir -p "$TEST_DIR/a/sub"
    local a_enc b_enc c_enc
    a_enc="$(encode_path "$TEST_DIR/a")"
    b_enc="$(encode_path "$TEST_DIR/b")"
    c_enc="$(encode_path "$TEST_DIR/c")"
    create_mock_history_folder "${a_enc}-sub" "$TEST_DIR/a/sub"

    "$SCRIPT" "$TEST_DIR/a" "$TEST_DIR/b" -f
    assert_dir_exists "$MOCK_CLAUDE_DIR/projects/${b_enc}-sub" \
        "First move should rename the nested folder" || return 1

    "$SCRIPT" "$TEST_DIR/b" "$TEST_DIR/c" -f

    assert_not_exists "$MOCK_CLAUDE_DIR/projects/${b_enc}-sub" \
        "Nested folder must not be stranded by the second move" || return 1
    assert_exists "$MOCK_CLAUDE_DIR/projects/${c_enc}-sub/session1.jsonl" \
        "Nested session should follow the second move" || return 1
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "\"project\":\"$TEST_DIR/c/sub\"" \
        "Nested history entry should point to the final path" || return 1
}

test_fix_nested_with_stale_cwd() {
    # State after a move /a -> /b with an older clamp followed by a manual
    # mv /b -> /c: folders are named after /b, cwd values still say /a
    local a_abs="$TEST_DIR/a" b_abs="$TEST_DIR/b" c_abs="$TEST_DIR/c"
    mkdir -p "$c_abs/sub"
    local b_enc c_enc
    b_enc="$(encode_path "$b_abs")"
    c_enc="$(encode_path "$c_abs")"
    mkdir -p "$MOCK_CLAUDE_DIR/projects/$b_enc" "$MOCK_CLAUDE_DIR/projects/${b_enc}-sub"
    echo "{\"type\":\"session\",\"cwd\":\"$a_abs\"}" > "$MOCK_CLAUDE_DIR/projects/$b_enc/session1.jsonl"
    echo "{\"type\":\"session\",\"cwd\":\"$a_abs/sub\"}" > "$MOCK_CLAUDE_DIR/projects/${b_enc}-sub/session1.jsonl"
    {
        echo "{\"project\":\"$b_abs\",\"session\":\"session1\"}"
        echo "{\"project\":\"$b_abs/sub\",\"session\":\"session1\"}"
    } >> "$MOCK_CLAUDE_DIR/history.jsonl"

    "$SCRIPT" --fix --from "$b_abs" --to "$c_abs" -f

    assert_not_exists "$MOCK_CLAUDE_DIR/projects/${b_enc}-sub" \
        "Nested folder with a stale cwd must not be stranded" || return 1
    assert_exists "$MOCK_CLAUDE_DIR/projects/${c_enc}-sub/session1.jsonl" \
        "Nested folder should be renamed by --fix" || return 1
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "\"project\":\"$c_abs/sub\"" \
        "Nested history entry should point to the new path" || return 1
}

test_move_prefix_extending_name() {
    # /w/proj -> /w/proj-v2: the new root name starts with "<old root>-",
    # so it must never be treated as a nested folder of the old root
    create_mock_project "$TEST_DIR/proj"
    local source_abs="$TEST_DIR/proj"
    local dest_abs="$TEST_DIR/proj-v2"
    local old_enc new_enc
    old_enc="$(encode_path "$source_abs")"
    new_enc="$(encode_path "$dest_abs")"
    mkdir -p "$source_abs/sub" "$source_abs/v2"
    # Root session resumed from subdirectories (multi-cwd)
    {
        echo "{\"type\":\"session\",\"cwd\":\"$source_abs\"}"
        echo "{\"type\":\"session\",\"cwd\":\"$source_abs/sub\"}"
        echo "{\"type\":\"session\",\"cwd\":\"$source_abs/v2\"}"
    } > "$MOCK_CLAUDE_DIR/projects/$old_enc/session1.jsonl"
    create_mock_history_folder "${old_enc}-sub" "$source_abs/sub"

    "$SCRIPT" "$source_abs" "$dest_abs" -f

    assert_exists "$MOCK_CLAUDE_DIR/projects/$new_enc/session1.jsonl" \
        "Root history folder should be at the new name" || return 1
    assert_not_exists "$MOCK_CLAUDE_DIR/projects/${new_enc}-v2" \
        "Root history folder must not be renamed a second time" || return 1
    assert_exists "$MOCK_CLAUDE_DIR/projects/${new_enc}-sub/session1.jsonl" \
        "Nested history folder should be renamed" || return 1
    assert_not_exists "$MOCK_CLAUDE_DIR/projects/$old_enc" \
        "Old root history folder should be gone" || return 1
}

test_move_same_encoding_with_nested() {
    # my_app and my-app share an encoding, so root and nested folders
    # already have the right names and must not be merged into themselves
    create_mock_project "$TEST_DIR/my_app"
    local source_abs="$TEST_DIR/my_app"
    local dest_abs="$TEST_DIR/my-app"
    local enc
    enc="$(encode_path "$source_abs")"
    mkdir -p "$source_abs/sub"
    create_mock_history_folder "${enc}-sub" "$source_abs/sub"

    local output
    output=$("$SCRIPT" "$source_abs" "$dest_abs" -f 2>&1)

    assert_exists "$MOCK_CLAUDE_DIR/projects/$enc/session1.jsonl" \
        "Root session should stay in place" || return 1
    assert_exists "$MOCK_CLAUDE_DIR/projects/${enc}-sub/session1.jsonl" \
        "Nested session should stay in place" || return 1
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "\"project\":\"$dest_abs/sub\"" \
        "Nested history entry should point to the new path" || return 1
    if echo "$output" | grep -qi "merging"; then
        echo "  Assertion failed: a folder must not be merged into itself"
        echo "$output" | sed 's/^/    /'
        return 1
    fi
}

test_fix_same_encoding_with_nested() {
    local old_abs="$TEST_DIR/my_app"
    local new_abs="$TEST_DIR/my-app"
    local enc
    enc="$(encode_path "$old_abs")"
    mkdir -p "$new_abs/sub"
    create_mock_history_folder "$enc" "$old_abs"
    create_mock_history_folder "${enc}-sub" "$old_abs/sub"

    local output
    output=$("$SCRIPT" --fix --from "$old_abs" --to "$new_abs" -f 2>&1)

    assert_exists "$MOCK_CLAUDE_DIR/projects/$enc/session1.jsonl" \
        "Root session should stay in place" || return 1
    assert_exists "$MOCK_CLAUDE_DIR/projects/${enc}-sub/session1.jsonl" \
        "Nested session should stay in place" || return 1
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "\"project\":\"$new_abs/sub\"" \
        "Nested history entry should point to the new path" || return 1
    if echo "$output" | grep -qi "merging"; then
        echo "  Assertion failed: a folder must not be merged into itself"
        echo "$output" | sed 's/^/    /'
        return 1
    fi
}

test_move_skips_sibling_with_stray_cwd() {
    # A look-alike sibling with one stray cwd inside the source must not be
    # captured: the cwd has to encode to the folder's own name
    create_mock_project "$TEST_DIR/proj"
    local source_abs="$TEST_DIR/proj"
    local dest_abs="$TEST_DIR/other"
    local sibling_enc
    sibling_enc="$(encode_path "$TEST_DIR/proj-api")"
    mkdir -p "$TEST_DIR/proj-api" "$source_abs/sub"
    mkdir -p "$MOCK_CLAUDE_DIR/projects/$sibling_enc"
    {
        echo "{\"type\":\"session\",\"cwd\":\"$TEST_DIR/proj-api\"}"
        echo "{\"type\":\"session\",\"cwd\":\"$source_abs/sub\"}"
    } > "$MOCK_CLAUDE_DIR/projects/$sibling_enc/session1.jsonl"
    echo "{\"project\":\"$TEST_DIR/proj-api\",\"session\":\"session1\"}" >> "$MOCK_CLAUDE_DIR/history.jsonl"

    "$SCRIPT" "$source_abs" "$dest_abs" -f

    assert_exists "$MOCK_CLAUDE_DIR/projects/$sibling_enc/session1.jsonl" \
        "Sibling history folder should be untouched" || return 1
    assert_not_exists "$MOCK_CLAUDE_DIR/projects/$(encode_path "$dest_abs")-api" \
        "Sibling must not be renamed with the moved project" || return 1
}

test_move_merges_colliding_memory_dir() {
    # Both folders have memory/: its contents must be merged too, otherwise
    # the old memory stays in an orphaned folder that --prune may delete
    create_mock_project "$TEST_DIR/proj"
    local source_abs="$TEST_DIR/proj"
    local dest_abs="$TEST_DIR/dest"
    local old_enc new_enc
    old_enc="$(encode_path "$source_abs")"
    new_enc="$(encode_path "$dest_abs")"
    mkdir -p "$MOCK_CLAUDE_DIR/projects/$old_enc/memory/topics"
    echo "old note" > "$MOCK_CLAUDE_DIR/projects/$old_enc/memory/old-note.md"
    echo "old topic" > "$MOCK_CLAUDE_DIR/projects/$old_enc/memory/topics/a.md"
    mkdir -p "$MOCK_CLAUDE_DIR/projects/$new_enc/memory"
    echo '{"type":"session","data":"new"}' > "$MOCK_CLAUDE_DIR/projects/$new_enc/session2.jsonl"
    echo "new note" > "$MOCK_CLAUDE_DIR/projects/$new_enc/memory/new-note.md"

    "$SCRIPT" "$source_abs" "$dest_abs" -f

    local dst="$MOCK_CLAUDE_DIR/projects/$new_enc"
    assert_exists "$dst/session1.jsonl" "Old session should be merged" || return 1
    assert_exists "$dst/memory/old-note.md" "Old memory file should be merged into memory/" || return 1
    assert_exists "$dst/memory/topics/a.md" "Old memory subfolder should be merged" || return 1
    assert_exists "$dst/memory/new-note.md" "Existing memory file should be kept" || return 1
    assert_not_exists "$MOCK_CLAUDE_DIR/projects/$old_enc" \
        "Old history folder should be gone once fully merged" || return 1
}

test_move_rollback_restores_memory_merge() {
    create_mock_project "$TEST_DIR/proj"
    local source_abs="$TEST_DIR/proj"
    local dest_abs="$TEST_DIR/dest"
    local old_enc new_enc
    old_enc="$(encode_path "$source_abs")"
    new_enc="$(encode_path "$dest_abs")"
    mkdir -p "$MOCK_CLAUDE_DIR/projects/$old_enc/memory/topics" "$MOCK_CLAUDE_DIR/projects/$old_enc/memory/empty"
    echo "old index" > "$MOCK_CLAUDE_DIR/projects/$old_enc/memory/MEMORY.md"
    echo "old note" > "$MOCK_CLAUDE_DIR/projects/$old_enc/memory/old-note.md"
    echo "old topic" > "$MOCK_CLAUDE_DIR/projects/$old_enc/memory/topics/a.md"
    # memory/empty exists on both sides: the emptied source copy is removed
    # by the merge and must be recreated by the rollback
    mkdir -p "$MOCK_CLAUDE_DIR/projects/$new_enc/memory/topics" "$MOCK_CLAUDE_DIR/projects/$new_enc/memory/empty"
    echo '{"type":"session","data":"new"}' > "$MOCK_CLAUDE_DIR/projects/$new_enc/session2.jsonl"
    echo "new index" > "$MOCK_CLAUDE_DIR/projects/$new_enc/memory/MEMORY.md"
    echo "new topic" > "$MOCK_CLAUDE_DIR/projects/$new_enc/memory/topics/b.md"
    mkdir -p "$source_abs/sub"
    create_mock_history_folder "${old_enc}-sub" "$source_abs/sub"

    local before history_before failbin
    before=$(snapshot_tree "$MOCK_CLAUDE_DIR/projects")
    history_before=$(cksum < "$MOCK_CLAUDE_DIR/history.jsonl")
    failbin=$(make_failing_sed)

    if PATH="$failbin:$PATH" "$SCRIPT" "$source_abs" "$dest_abs" -f; then
        echo "  Assertion failed: move should fail when history.jsonl cannot be updated"
        return 1
    fi

    assert_same_snapshot "$before" "$(snapshot_tree "$MOCK_CLAUDE_DIR/projects")" \
        "Rollback should restore every history folder byte for byte" || return 1
    if [[ "$history_before" != "$(cksum < "$MOCK_CLAUDE_DIR/history.jsonl")" ]]; then
        echo "  Assertion failed: history.jsonl should be restored"
        return 1
    fi
    assert_dir_exists "$source_abs" "Project folder should be moved back" || return 1
    assert_not_exists "$dest_abs" "Destination should be gone after rollback" || return 1
}

test_fix_rollback_restores_merge_and_nested() {
    # A failure while updating history.jsonl must undo the main merge
    # (including memory/), nested renames and nested merges
    local old_abs="$TEST_DIR/old-location"
    local new_abs="$TEST_DIR/new-location"
    local old_enc new_enc
    old_enc="$(encode_path "$old_abs")"
    new_enc="$(encode_path "$new_abs")"
    mkdir -p "$new_abs/webapp" "$new_abs/tools"
    create_mock_history_folder "$old_enc" "$old_abs"
    mkdir -p "$MOCK_CLAUDE_DIR/projects/$old_enc/memory"
    echo "old index" > "$MOCK_CLAUDE_DIR/projects/$old_enc/memory/MEMORY.md"
    echo "old note" > "$MOCK_CLAUDE_DIR/projects/$old_enc/memory/old-note.md"
    create_mock_history_folder "${old_enc}-webapp" "$old_abs/webapp"
    create_mock_history_folder "${old_enc}-tools" "$old_abs/tools"
    mkdir -p "$MOCK_CLAUDE_DIR/projects/$new_enc/memory" "$MOCK_CLAUDE_DIR/projects/${new_enc}-tools"
    echo '{"type":"session","data":"new"}' > "$MOCK_CLAUDE_DIR/projects/$new_enc/session2.jsonl"
    echo "new index" > "$MOCK_CLAUDE_DIR/projects/$new_enc/memory/MEMORY.md"
    echo '{"type":"session","data":"new"}' > "$MOCK_CLAUDE_DIR/projects/${new_enc}-tools/session2.jsonl"

    local before history_before failbin
    before=$(snapshot_tree "$MOCK_CLAUDE_DIR/projects")
    history_before=$(cksum < "$MOCK_CLAUDE_DIR/history.jsonl")
    failbin=$(make_failing_sed)

    if PATH="$failbin:$PATH" "$SCRIPT" --fix --from "$old_abs" --to "$new_abs" -f; then
        echo "  Assertion failed: fix should fail when history.jsonl cannot be updated"
        return 1
    fi

    assert_same_snapshot "$before" "$(snapshot_tree "$MOCK_CLAUDE_DIR/projects")" \
        "Rollback should restore every history folder byte for byte" || return 1
    if [[ "$history_before" != "$(cksum < "$MOCK_CLAUDE_DIR/history.jsonl")" ]]; then
        echo "  Assertion failed: history.jsonl should be restored"
        return 1
    fi
    assert_dir_exists "$new_abs" "Fix rollback must not touch the project folder" || return 1
}

test_fix_rollback_restores_rename() {
    local old_abs="$TEST_DIR/old-location"
    local new_abs="$TEST_DIR/new-location"
    local old_enc
    old_enc="$(encode_path "$old_abs")"
    mkdir -p "$new_abs/webapp"
    create_mock_history_folder "$old_enc" "$old_abs"
    create_mock_history_folder "${old_enc}-webapp" "$old_abs/webapp"

    local before history_before failbin
    before=$(snapshot_tree "$MOCK_CLAUDE_DIR/projects")
    history_before=$(cksum < "$MOCK_CLAUDE_DIR/history.jsonl")
    failbin=$(make_failing_sed)

    if PATH="$failbin:$PATH" "$SCRIPT" --fix --from "$old_abs" --to "$new_abs" -f; then
        echo "  Assertion failed: fix should fail when history.jsonl cannot be updated"
        return 1
    fi

    assert_same_snapshot "$before" "$(snapshot_tree "$MOCK_CLAUDE_DIR/projects")" \
        "Rollback should rename the history folders back" || return 1
    if [[ "$history_before" != "$(cksum < "$MOCK_CLAUDE_DIR/history.jsonl")" ]]; then
        echo "  Assertion failed: history.jsonl should be restored"
        return 1
    fi
}

# ============================================================================
# OVERLAPPING HISTORY FOLDERS, ROLLBACK JOURNAL, ESCAPING, GUARDS
# ============================================================================

# /w/proj with sessions in /w/proj and /w/proj/sub. Moving it to /w/proj-sub
# makes the new root name equal the old child's name.
setup_root_overlaps_child() {
    local proj="$TEST_DIR/proj"
    mkdir -p "$proj/sub"
    add_session "$(encode_path "$proj")" "$proj" root.jsonl
    add_session "$(encode_path "$proj/sub")" "$proj/sub" sub.jsonl
    index_project "$proj"
    index_project "$proj/sub"
}

assert_root_overlaps_child_migrated() {
    local new="$TEST_DIR/proj-sub"
    local p="$MOCK_CLAUDE_DIR/projects"
    assert_exists "$p/$(encode_path "$new")/root.jsonl" "Root session should be at the new root" || return 1
    assert_not_exists "$p/$(encode_path "$new")/sub.jsonl" "Child session must not be mixed into the new root" || return 1
    assert_exists "$p/$(encode_path "$new/sub")/sub.jsonl" "Child session should be at the new child folder" || return 1
    assert_not_exists "$p/$(encode_path "$new/sub")/root.jsonl" "Root session must not be in the child folder" || return 1
    assert_not_exists "$p/$(encode_path "$TEST_DIR/proj")" "Old root folder should be gone" || return 1
    assert_no_staging_left || return 1
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "\"project\":\"$new\"," || return 1
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "\"project\":\"$new/sub\"," || return 1
}

test_move_root_overlaps_child() {
    setup_root_overlaps_child
    local before output
    before=$(snapshot_tree "$MOCK_CLAUDE_DIR/projects")

    # The preview must show a rename, not a merge into the child's folder
    output=$("$SCRIPT" "$TEST_DIR/proj" "$TEST_DIR/proj-sub" --dry-run 2>&1)
    if echo "$output" | grep -q "will be merged"; then
        echo "  Assertion failed: preview must not report a merge into a moving folder"
        echo "$output" | sed 's/^/    /'
        return 1
    fi
    if ! echo "$output" | grep -qF -- "$(encode_path "$TEST_DIR/proj-sub/sub")/"; then
        echo "  Assertion failed: preview should list the child's new folder"
        echo "$output" | sed 's/^/    /'
        return 1
    fi
    assert_same_snapshot "$before" "$(snapshot_tree "$MOCK_CLAUDE_DIR/projects")" \
        "Dry run must not change history folders" || return 1

    "$SCRIPT" "$TEST_DIR/proj" "$TEST_DIR/proj-sub" -f
    assert_root_overlaps_child_migrated
}

test_fix_root_overlaps_child() {
    setup_root_overlaps_child
    mv "$TEST_DIR/proj" "$TEST_DIR/proj-sub"
    "$SCRIPT" --fix --from "$TEST_DIR/proj" --to "$TEST_DIR/proj-sub" -f
    assert_root_overlaps_child_migrated
}

# /w/proj with nested projects /w/proj/sub and /w/proj/v2/sub. Moving it to
# /w/proj-v2 makes the first child's new name equal the second child's old one.
setup_child_overlaps_child() {
    local proj="$TEST_DIR/proj"
    mkdir -p "$proj/sub" "$proj/v2/sub"
    add_session "$(encode_path "$proj")" "$proj" root.jsonl
    add_session "$(encode_path "$proj/sub")" "$proj/sub" sub.jsonl
    add_session "$(encode_path "$proj/v2/sub")" "$proj/v2/sub" v2sub.jsonl
    index_project "$proj"
    index_project "$proj/sub"
    index_project "$proj/v2/sub"
}

assert_child_overlaps_child_migrated() {
    local new="${1:-$TEST_DIR/proj-v2}"
    local p="$MOCK_CLAUDE_DIR/projects"
    assert_exists "$p/$(encode_path "$new")/root.jsonl" "Root session should be at the new root" || return 1
    assert_exists "$p/$(encode_path "$new/sub")/sub.jsonl" "proj/sub session should follow its project" || return 1
    assert_not_exists "$p/$(encode_path "$new/sub")/v2sub.jsonl" "proj/v2/sub session must not be mixed into proj-v2/sub" || return 1
    assert_exists "$p/$(encode_path "$new/v2/sub")/v2sub.jsonl" "proj/v2/sub session should follow its project" || return 1
    assert_not_exists "$p/$(encode_path "$new/v2/sub")/sub.jsonl" "proj/sub session must not be in proj-v2/v2/sub" || return 1
    assert_not_exists "$p/$(encode_path "$TEST_DIR/proj/sub")" "Old proj/sub folder should be gone" || return 1
    assert_no_staging_left || return 1
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "\"project\":\"$new/sub\"," || return 1
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "\"project\":\"$new/v2/sub\"," || return 1
}

test_move_child_overlaps_child() {
    setup_child_overlaps_child
    "$SCRIPT" "$TEST_DIR/proj" "$TEST_DIR/proj-v2" -f
    assert_child_overlaps_child_migrated
}

test_fix_child_overlaps_child() {
    setup_child_overlaps_child
    mv "$TEST_DIR/proj" "$TEST_DIR/proj-v2"
    "$SCRIPT" --fix --from "$TEST_DIR/proj" --to "$TEST_DIR/proj-v2" -f
    assert_child_overlaps_child_migrated
}

test_fix_rollback_overlapping_children() {
    setup_child_overlaps_child
    mv "$TEST_DIR/proj" "$TEST_DIR/proj-v2"
    local before history_before failbin output
    before=$(snapshot_tree "$MOCK_CLAUDE_DIR/projects")
    history_before=$(cksum < "$MOCK_CLAUDE_DIR/history.jsonl")
    failbin=$(make_failing_sed)

    if output=$(PATH="$failbin:$PATH" "$SCRIPT" --fix --from "$TEST_DIR/proj" --to "$TEST_DIR/proj-v2" -f 2>&1); then
        echo "  Assertion failed: fix should fail when history.jsonl cannot be updated"
        return 1
    fi

    assert_same_snapshot "$before" "$(snapshot_tree "$MOCK_CLAUDE_DIR/projects")" \
        "Rollback should restore overlapping folders byte for byte" || return 1
    if [[ "$history_before" != "$(cksum < "$MOCK_CLAUDE_DIR/history.jsonl")" ]]; then
        echo "  Assertion failed: history.jsonl should be restored"
        return 1
    fi
    if ! echo "$output" | grep -q "Rollback complete"; then
        echo "  Assertion failed: a clean rollback should report completion"
        echo "$output" | sed 's/^/    /'
        return 1
    fi
}

test_fix_rollback_preserves_dir_mode() {
    # A private empty directory emptied by the merge must come back with its
    # own mode, not with a fresh directory's default (umask 022 -> 0755)
    local old_abs="$TEST_DIR/old-location"
    local new_abs="$TEST_DIR/new-location"
    local old_enc new_enc
    old_enc="$(encode_path "$old_abs")"
    new_enc="$(encode_path "$new_abs")"
    mkdir -p "$new_abs"
    create_mock_history_folder "$old_enc" "$old_abs"
    mkdir -p "$MOCK_CLAUDE_DIR/projects/$old_enc/memory/empty" "$MOCK_CLAUDE_DIR/projects/$new_enc/memory/empty"
    local private_dir="$MOCK_CLAUDE_DIR/projects/$old_enc/memory/empty"
    if [[ "$MSYS_HOST" != true ]]; then
        chmod 700 "$private_dir" || return 1
    fi
    local expected_mode
    expected_mode=$(path_mode "$private_dir")
    echo '{"type":"session","data":"new"}' > "$MOCK_CLAUDE_DIR/projects/$new_enc/session2.jsonl"

    local before failbin
    before=$(snapshot_tree "$MOCK_CLAUDE_DIR/projects")
    failbin=$(make_failing_sed)

    if (umask 022; PATH="$failbin:$PATH" "$SCRIPT" --fix --from "$old_abs" --to "$new_abs" -f); then
        echo "  Assertion failed: fix should fail when history.jsonl cannot be updated"
        return 1
    fi

    assert_eq "$(path_mode "$private_dir")" "$expected_mode" "memory/empty should keep its original mode" || return 1
    assert_same_snapshot "$before" "$(snapshot_tree "$MOCK_CLAUDE_DIR/projects")" \
        "Rollback should restore paths, bytes and modes" || return 1
}

test_fix_rollback_reports_incomplete() {
    # When an undo step cannot be performed the rollback must say so instead
    # of claiming success. The sed wrapper deletes a merged session first.
    local old_abs="$TEST_DIR/old-location"
    local new_abs="$TEST_DIR/new-location"
    local old_enc new_enc
    old_enc="$(encode_path "$old_abs")"
    new_enc="$(encode_path "$new_abs")"
    mkdir -p "$new_abs"
    create_mock_history_folder "$old_enc" "$old_abs"
    printf '%s\n' '{"data":"untouched"}' > "$MOCK_CLAUDE_DIR/projects/$old_enc/session1.jsonl"
    mkdir -p "$MOCK_CLAUDE_DIR/projects/$new_enc"
    echo '{"type":"session","data":"new"}' > "$MOCK_CLAUDE_DIR/projects/$new_enc/session2.jsonl"

    local bin="$TEST_DIR/failbin" real_sed output
    real_sed=$(command -v sed)
    mkdir -p "$bin"
    cat > "$bin/sed" <<WRAPPER
#!/bin/sh
for last do :; done
for arg in "\$@"; do
    if [ "\$arg" = "-i" ] && [ "\$last" = "$MOCK_CLAUDE_DIR/history.jsonl" ]; then
        rm -f "$MOCK_CLAUDE_DIR/projects/$new_enc/session1.jsonl"
        exit 1
    fi
done
exec "$real_sed" "\$@"
WRAPPER
    chmod +x "$bin/sed"

    if output=$(PATH="$bin:$PATH" "$SCRIPT" --fix --from "$old_abs" --to "$new_abs" -f 2>&1); then
        echo "  Assertion failed: fix should fail when history.jsonl cannot be updated"
        return 1
    fi
    if ! echo "$output" | grep -q "Rollback incomplete (1 error(s))"; then
        echo "  Assertion failed: rollback should report one error"
        echo "$output" | sed 's/^/    /'
        return 1
    fi
    if echo "$output" | grep -q "Rollback complete"; then
        echo "  Assertion failed: rollback must not claim completion"
        return 1
    fi
}

# Destination with characters that are special in a sed replacement
AMP_DEST_NAME='destination & work|v2'
if [[ "$MSYS_HOST" == true ]]; then
    AMP_DEST_NAME='destination & work [v2]'
fi

assert_ampersand_history() {
    local old="$1"
    local new="$2"
    local expected
    expected=$(printf '%s\n%s' \
        "{\"project\":\"$new\",\"session\":\"s\"}" \
        "{\"project\":\"$new/sub\",\"session\":\"s\"}")
    if [[ "$(cat "$MOCK_CLAUDE_DIR/history.jsonl")" != "$expected" ]]; then
        echo "  Assertion failed: history.jsonl should hold exactly the new paths"
        diff <(printf '%s\n' "$expected") "$MOCK_CLAUDE_DIR/history.jsonl" | sed 's/^/    /'
        return 1
    fi
    assert_not_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$old" || return 1
    assert_valid_jsonl "$MOCK_CLAUDE_DIR/history.jsonl" || return 1
    assert_exists "$MOCK_CLAUDE_DIR/projects/$(encode_path "$new/sub")/sub.jsonl" \
        "Nested session should follow the project" || return 1
}

setup_ampersand_source() {
    local src="$TEST_DIR/source"
    mkdir -p "$src/sub"
    add_session "$(encode_path "$src")" "$src" root.jsonl
    add_session "$(encode_path "$src/sub")" "$src/sub" sub.jsonl
    index_project "$src"
    index_project "$src/sub"
}

test_move_ampersand_destination() {
    setup_ampersand_source
    "$SCRIPT" "$TEST_DIR/source" "$TEST_DIR/$AMP_DEST_NAME" -f
    assert_ampersand_history "$TEST_DIR/source" "$TEST_DIR/$AMP_DEST_NAME"
}

test_fix_ampersand_destination() {
    setup_ampersand_source
    mv "$TEST_DIR/source" "$TEST_DIR/$AMP_DEST_NAME"
    "$SCRIPT" --fix --from "$TEST_DIR/source" --to "$TEST_DIR/$AMP_DEST_NAME" -f
    assert_ampersand_history "$TEST_DIR/source" "$TEST_DIR/$AMP_DEST_NAME"
}

test_move_skips_competing_outside_owner() {
    # proj-api and proj/api share an encoding. The folder's sessions record
    # both, but history.jsonl and the disk say it belongs to the sibling.
    create_mock_project "$TEST_DIR/proj"
    mkdir -p "$TEST_DIR/proj/api" "$TEST_DIR/proj-api"
    local shared_enc
    shared_enc="$(encode_path "$TEST_DIR/proj-api")"
    mkdir -p "$MOCK_CLAUDE_DIR/projects/$shared_enc"
    {
        echo "{\"type\":\"session\",\"cwd\":\"$TEST_DIR/proj-api\"}"
        echo "{\"type\":\"session\",\"cwd\":\"$TEST_DIR/proj/api\"}"
    } > "$MOCK_CLAUDE_DIR/projects/$shared_enc/session1.jsonl"
    index_project "$TEST_DIR/proj-api"

    local output
    output=$("$SCRIPT" "$TEST_DIR/proj" "$TEST_DIR/other" -f 2>&1)

    assert_exists "$MOCK_CLAUDE_DIR/projects/$shared_enc/session1.jsonl" \
        "Folder shared with an outside project must stay in place" || return 1
    assert_not_exists "$MOCK_CLAUDE_DIR/projects/$(encode_path "$TEST_DIR/other/api")" \
        "Shared folder must not be renamed with the moved project" || return 1
    if ! echo "$output" | grep -F -- "[WARN]" | grep -qF -- "$shared_enc"; then
        echo "  Assertion failed: skipping the shared folder should be warned about"
        echo "$output" | sed 's/^/    /'
        return 1
    fi
}

test_move_twice_same_encoding_keeps_nested() {
    # my_app -> my-app renames nothing and leaves cwd at my_app/sub. That
    # stale cwd lies outside my-app and encodes to the nested folder's name,
    # but it is no live project, so the next move must still take the folder.
    create_mock_project "$TEST_DIR/my_app"
    mkdir -p "$TEST_DIR/my_app/sub"
    create_mock_history_folder "$(encode_path "$TEST_DIR/my_app")-sub" "$TEST_DIR/my_app/sub"

    "$SCRIPT" "$TEST_DIR/my_app" "$TEST_DIR/my-app" -f
    "$SCRIPT" "$TEST_DIR/my-app" "$TEST_DIR/final" -f

    assert_exists "$MOCK_CLAUDE_DIR/projects/$(encode_path "$TEST_DIR/final/sub")/session1.jsonl" \
        "Nested session should follow the second move" || return 1
}

# Point the new root history folder at a directory outside the projects dir
setup_symlinked_destination() {
    local old_abs="$1"
    local new_abs="$2"
    mkdir -p "$TEST_DIR/external"
    make_test_symlink "$TEST_DIR/external" "$MOCK_CLAUDE_DIR/projects/$(encode_path "$new_abs")"
}

assert_symlink_rejected() {
    local old_abs="$1"
    assert_exists "$MOCK_CLAUDE_DIR/projects/$(encode_path "$old_abs")/session1.jsonl" \
        "Source session must stay in place" || return 1
    if [[ -n "$(ls -A "$TEST_DIR/external")" ]]; then
        echo "  Assertion failed: nothing may be written through the symlink"
        ls -A "$TEST_DIR/external" | sed 's/^/    /'
        return 1
    fi
}

test_fix_rejects_symlinked_destination() {
    local old_abs="$TEST_DIR/old-location"
    local new_abs="$TEST_DIR/new-location"
    mkdir -p "$new_abs"
    create_mock_history_folder "$(encode_path "$old_abs")" "$old_abs"
    setup_symlinked_destination "$old_abs" "$new_abs" || return $?

    if "$SCRIPT" --fix --from "$old_abs" --to "$new_abs" -f; then
        echo "  Assertion failed: fix should refuse a symlinked history folder"
        return 1
    fi
    assert_symlink_rejected "$old_abs"
}

test_move_rejects_symlinked_destination() {
    create_mock_project "$TEST_DIR/proj"
    setup_symlinked_destination "$TEST_DIR/proj" "$TEST_DIR/dest" || return $?

    if "$SCRIPT" "$TEST_DIR/proj" "$TEST_DIR/dest" -f; then
        echo "  Assertion failed: move should refuse a symlinked history folder"
        return 1
    fi
    assert_symlink_rejected "$TEST_DIR/proj" || return 1
    assert_dir_exists "$TEST_DIR/proj" "Project must not be moved" || return 1
}

test_fix_auto_unique_backups() {
    # Two automatic fixes in the same second must not share a backup file:
    # the first backup has to keep the history from before the run
    mkdir -p "$TEST_DIR/found/alpha-proj" "$TEST_DIR/found/beta-proj"
    create_mock_history_folder "$(encode_path "$TEST_DIR/gone/alpha-proj")" "$TEST_DIR/gone/alpha-proj"
    create_mock_history_folder "$(encode_path "$TEST_DIR/gone/beta-proj")" "$TEST_DIR/gone/beta-proj"
    local history_before
    history_before=$(cksum < "$MOCK_CLAUDE_DIR/history.jsonl")

    local bin="$TEST_DIR/datebin" real_date
    real_date=$(command -v date)
    mkdir -p "$bin"
    cat > "$bin/date" <<WRAPPER
#!/bin/sh
if [ "\$1" = "+%Y%m%d-%H%M%S" ]; then
    echo "20260101-000000"
    exit 0
fi
exec "$real_date" "\$@"
WRAPPER
    chmod +x "$bin/date"

    PATH="$bin:$PATH" "$SCRIPT" --fix -f

    local backups
    backups=$(find "$MOCK_CLAUDE_DIR" -maxdepth 1 -name 'history.jsonl.backup.*' | wc -l | tr -d ' ')
    if [[ "$backups" != "2" ]]; then
        echo "  Assertion failed: expected 2 backups, found $backups"
        ls "$MOCK_CLAUDE_DIR" | sed 's/^/    /'
        return 1
    fi
    if [[ "$history_before" != "$(cksum < "$MOCK_CLAUDE_DIR/history.jsonl.backup.20260101-000000")" ]]; then
        echo "  Assertion failed: the first backup must hold the history from before the run"
        return 1
    fi
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$TEST_DIR/found/beta-proj" || return 1
}

# ============================================================================
# BACKSLASHES, CASE ALIASES, SHARED OWNERS, PARENTS, AUTO DRY RUN, NON-DIRS
# ============================================================================

# Names with a literal backslash (plus sed and glob specials). The JSON
# index stores each backslash doubled; the folder names encode it as "-".
BS_SRC_NAME='old & \q | [v2]'
BS_DEST_NAME='new & \q | [v3]'
BS_SUB='sub\1'

setup_backslash_source() {
    local src="$TEST_DIR/$BS_SRC_NAME"
    mkdir -p "$src/$BS_SUB"
    add_session "$(encode_path "$src")" "$src" root.jsonl
    add_session "$(encode_path "$src/$BS_SUB")" "$src/$BS_SUB" sub.jsonl
    index_project "$src"
    index_project "$src/$BS_SUB"
}

# Assert that a file holds one valid JSON document (skipped without Python).
assert_valid_json() {
    local file="$1"
    local python
    python=$(test_python) || return 0
    if ! PYTHONUTF8=1 "$python" -c 'import json,sys; json.load(sys.stdin)' < "$file"; then
        echo "  Assertion failed: $file is not valid JSON"
        sed 's/^/    /' "$file"
        return 1
    fi
}

assert_backslash_migrated() {
    local old="$TEST_DIR/$BS_SRC_NAME"
    local new="$TEST_DIR/$BS_DEST_NAME"
    local p="$MOCK_CLAUDE_DIR/projects"
    local expected
    expected=$(printf '%s\n%s' \
        "{\"project\":\"$(json_esc "$new")\",\"session\":\"s\"}" \
        "{\"project\":\"$(json_esc "$new/$BS_SUB")\",\"session\":\"s\"}")
    if [[ "$(cat "$MOCK_CLAUDE_DIR/history.jsonl")" != "$expected" ]]; then
        echo "  Assertion failed: history.jsonl should hold exactly the JSON-escaped new paths"
        diff <(printf '%s\n' "$expected") "$MOCK_CLAUDE_DIR/history.jsonl" | sed 's/^/    /'
        return 1
    fi
    assert_valid_jsonl "$MOCK_CLAUDE_DIR/history.jsonl" || return 1
    assert_exists "$p/$(encode_path "$new")/root.jsonl" "Root session should be at the new root" || return 1
    assert_exists "$p/$(encode_path "$new/$BS_SUB")/sub.jsonl" "Nested session should follow the project" || return 1
    assert_not_exists "$p/$(encode_path "$old")" "Old root folder should be gone" || return 1
    assert_not_exists "$p/$(encode_path "$old/$BS_SUB")" "Old nested folder should be gone" || return 1
    assert_no_staging_left || return 1

    "$SCRIPT" --list --json > "$TEST_DIR/list.json"
    assert_valid_json "$TEST_DIR/list.json" || return 1
}

# Assert that command output contains a fixed string
assert_output_has() {
    local output="$1"
    local needle="$2"
    local msg="$3"
    if ! printf '%s\n' "$output" | grep -qF -- "$needle"; then
        echo "  Assertion failed: $msg"
        printf '%s\n' "$output" | sed 's/^/    /'
        return 1
    fi
}

test_move_backslash_paths() {
    if [[ "$MSYS_HOST" == true ]]; then
        log_skip "Windows filenames cannot contain literal backslashes or pipes"
        return 0
    fi
    setup_backslash_source
    local output
    output=$("$SCRIPT" "$TEST_DIR/$BS_SRC_NAME" "$TEST_DIR/$BS_DEST_NAME" --dry-run 2>&1)
    assert_output_has "$output" "Entries to update: 1 reference(s)" \
        "Preview should count the JSON-escaped root entry" || return 1
    assert_output_has "$output" "Nested entries to update: 1 reference(s)" \
        "Preview should count the JSON-escaped nested entry" || return 1
    assert_output_has "$output" "$(encode_path "$TEST_DIR/$BS_DEST_NAME/$BS_SUB")/" \
        "Preview should list the nested folder" || return 1

    "$SCRIPT" "$TEST_DIR/$BS_SRC_NAME" "$TEST_DIR/$BS_DEST_NAME" -f
    assert_dir_exists "$TEST_DIR/$BS_DEST_NAME/$BS_SUB" "Project should be moved" || return 1
    assert_backslash_migrated
}

test_fix_backslash_paths() {
    if [[ "$MSYS_HOST" == true ]]; then
        log_skip "Windows filenames cannot contain literal backslashes or pipes"
        return 0
    fi
    setup_backslash_source
    mv "$TEST_DIR/$BS_SRC_NAME" "$TEST_DIR/$BS_DEST_NAME"
    local output
    output=$("$SCRIPT" --fix --from "$TEST_DIR/$BS_SRC_NAME" --to "$TEST_DIR/$BS_DEST_NAME" -f 2>&1)
    assert_output_has "$output" "Nested history entries to update: 1" \
        "Fix should count the JSON-escaped nested entry" || return 1
    assert_backslash_migrated
}

test_pack_unpack_backslash_paths() {
    if [[ "$MSYS_HOST" == true ]]; then
        log_skip "Windows filenames cannot contain literal backslashes or pipes"
        return 0
    fi
    local src="$TEST_DIR/$BS_SRC_NAME"
    local new="$TEST_DIR/$BS_DEST_NAME"
    mkdir -p "$src"
    add_session "$(encode_path "$src")" "$src" root.jsonl
    index_project "$src"

    "$SCRIPT" --pack "$src" "$TEST_DIR/bs.claudepack" -f
    : > "$MOCK_CLAUDE_DIR/history.jsonl"
    "$SCRIPT" --unpack "$TEST_DIR/bs.claudepack" "$new" -f

    local expected
    expected="{\"project\":\"$(json_esc "$new")\",\"session\":\"s\"}"
    if [[ "$(cat "$MOCK_CLAUDE_DIR/history.jsonl")" != "$expected" ]]; then
        echo "  Assertion failed: unpack should append the JSON-escaped new path"
        diff <(printf '%s\n' "$expected") "$MOCK_CLAUDE_DIR/history.jsonl" | sed 's/^/    /'
        return 1
    fi
    assert_valid_jsonl "$MOCK_CLAUDE_DIR/history.jsonl" || return 1
    assert_contains "$MOCK_CLAUDE_DIR/projects/$(encode_path "$new")/root.jsonl" \
        "\"cwd\":\"$(json_esc "$new")\"" "Session cwd should be rewritten to the new path" || return 1
    assert_valid_jsonl "$MOCK_CLAUDE_DIR/projects/$(encode_path "$new")/root.jsonl" || return 1
}

# Succeed on a case-insensitive filesystem (macOS APFS default)
fs_is_case_insensitive() {
    local probe="$TEST_DIR/CaSeProbe" result=1
    mkdir -p "$probe"
    if [[ -d "$TEST_DIR/caseprobe" ]]; then
        result=0
    fi
    rmdir "$probe"
    return $result
}

test_move_case_alias_child_overlaps_child() {
    # proj -> proj-V2: proj/sub moves to the name proj-V2/sub, which on a
    # case-insensitive filesystem is the folder of proj/v2/sub
    if ! fs_is_case_insensitive; then
        log_skip "Filesystem is case-sensitive, skipping"
        return 0
    fi
    setup_child_overlaps_child
    local before output
    before=$(snapshot_tree "$MOCK_CLAUDE_DIR")
    output=$("$SCRIPT" "$TEST_DIR/proj" "$TEST_DIR/proj-V2" --dry-run 2>&1)
    if printf '%s\n' "$output" | grep -q "will be merged"; then
        echo "  Assertion failed: preview must not report a merge into a moving folder"
        printf '%s\n' "$output" | sed 's/^/    /'
        return 1
    fi
    assert_output_has "$output" "temporary staging name" \
        "Preview should report staging for the aliased folder" || return 1
    assert_same_snapshot "$before" "$(snapshot_tree "$MOCK_CLAUDE_DIR")" \
        "Dry run must not change anything" || return 1

    "$SCRIPT" "$TEST_DIR/proj" "$TEST_DIR/proj-V2" -f
    assert_child_overlaps_child_migrated "$TEST_DIR/proj-V2"
}

test_fix_case_alias_child_overlaps_child() {
    if ! fs_is_case_insensitive; then
        log_skip "Filesystem is case-sensitive, skipping"
        return 0
    fi
    setup_child_overlaps_child
    mv "$TEST_DIR/proj" "$TEST_DIR/proj-V2"
    "$SCRIPT" --fix --from "$TEST_DIR/proj" --to "$TEST_DIR/proj-V2" -f
    assert_child_overlaps_child_migrated "$TEST_DIR/proj-V2"
}

# Run a command that must fail before any write: the whole Claude config
# dir and the given project paths must be unchanged afterwards
assert_refused_before_writes() {
    local msg="$1"
    shift
    local before after output
    before=$(snapshot_tree "$MOCK_CLAUDE_DIR"; snapshot_tree "$TEST_DIR/work")
    if output=$("$@" 2>&1); then
        echo "  Assertion failed: $msg (exit 0)"
        printf '%s\n' "$output" | sed 's/^/    /'
        return 1
    fi
    after=$(snapshot_tree "$MOCK_CLAUDE_DIR"; snapshot_tree "$TEST_DIR/work")
    assert_same_snapshot "$before" "$after" "$msg: nothing may change" || return 1
}

test_fix_refuses_new_root_session_in_shared_folder() {
    # After a manual mv proj -> proj-sub, Claude was opened in proj-sub: the
    # shared folder now holds the old proj/sub session and a genuine
    # proj-sub session that the index points to. Moving the folder to
    # proj-sub/sub would take the new root's session with it.
    local w="$TEST_DIR/work"
    mkdir -p "$w/proj/sub"
    add_session "$(encode_path "$w/proj")" "$w/proj" root.jsonl
    add_session "$(encode_path "$w/proj/sub")" "$w/proj/sub" sub.jsonl
    index_project "$w/proj"
    index_project "$w/proj/sub"
    mv "$w/proj" "$w/proj-sub"
    add_session "$(encode_path "$w/proj-sub")" "$w/proj-sub" newroot.jsonl
    index_project "$w/proj-sub"

    assert_refused_before_writes "fix must refuse a folder shared with the new root" \
        "$SCRIPT" --fix --from "$w/proj" --to "$w/proj-sub" -f
}

# proj-api (a live sibling) and proj/api share a folder, and the index
# lists both: rewriting proj/api in the index while leaving the folder
# behind would break it, so the whole migration is refused
setup_indexed_shared_child() {
    local w="$TEST_DIR/work"
    mkdir -p "$w/proj/api" "$w/proj-api"
    add_session "$(encode_path "$w/proj")" "$w/proj" root.jsonl
    add_session "$(encode_path "$w/proj-api")" "$w/proj-api" sibling.jsonl
    echo "{\"type\":\"session\",\"cwd\":\"$w/proj/api\"}" > "$MOCK_CLAUDE_DIR/projects/$(encode_path "$w/proj-api")/child.jsonl"
    index_project "$w/proj"
    index_project "$w/proj-api"
    index_project "$w/proj/api"
}

test_move_refuses_indexed_child_in_shared_folder() {
    setup_indexed_shared_child
    assert_refused_before_writes "move must refuse an indexed child in a shared folder" \
        "$SCRIPT" "$TEST_DIR/work/proj" "$TEST_DIR/work/other" -f
}

test_fix_refuses_indexed_child_in_shared_folder() {
    setup_indexed_shared_child
    mv "$TEST_DIR/work/proj" "$TEST_DIR/work/other"
    assert_refused_before_writes "fix must refuse an indexed child in a shared folder" \
        "$SCRIPT" --fix --from "$TEST_DIR/work/proj" --to "$TEST_DIR/work/other" -f
}

test_parents_not_created_when_plan_refused() {
    create_mock_project "$TEST_DIR/proj"
    local dest="$TEST_DIR/new-parent/deep/dest"
    setup_symlinked_destination "$TEST_DIR/proj" "$dest" || return $?

    if "$SCRIPT" -p "$TEST_DIR/proj" "$dest" -f; then
        echo "  Assertion failed: move should refuse a symlinked history folder"
        return 1
    fi
    assert_not_exists "$TEST_DIR/new-parent" "Parent directories must not be created before validation" || return 1
    assert_dir_exists "$TEST_DIR/proj" "Project must not be moved" || return 1
    assert_symlink_rejected "$TEST_DIR/proj"
}

test_fix_auto_dry_run_shows_nested_plan() {
    local old="$TEST_DIR/gone/proj"
    local new="$TEST_DIR/found/proj"
    mkdir -p "$new/sub"
    add_session "$(encode_path "$old")" "$old" root.jsonl
    add_session "$(encode_path "$old/sub")" "$old/sub" sub.jsonl
    add_session "$(encode_path "$new/sub")" "$new/sub" existing.jsonl
    index_project "$old"
    index_project "$old/sub"
    index_project "$new/sub"

    local before output
    before=$(snapshot_tree "$TEST_DIR")
    output=$("$SCRIPT" --fix --dry-run -f 2>&1)
    assert_output_has "$output" "$(encode_path "$old/sub")/" \
        "Automatic dry run should list the nested folder" || return 1
    assert_output_has "$output" "$(encode_path "$new/sub")/ (exists, contents will be merged)" \
        "Automatic dry run should show the nested merge" || return 1
    assert_same_snapshot "$before" "$(snapshot_tree "$TEST_DIR")" \
        "Automatic dry run must not change anything" || return 1
}

test_move_refuses_regular_file_history() {
    mkdir -p "$TEST_DIR/work/proj"
    echo "not a folder" > "$MOCK_CLAUDE_DIR/projects/$(encode_path "$TEST_DIR/work/proj")"
    index_project "$TEST_DIR/work/proj"
    assert_refused_before_writes "move must refuse a regular file at the old history path" \
        "$SCRIPT" "$TEST_DIR/work/proj" "$TEST_DIR/work/dest" -f
}

test_fix_refuses_regular_file_history() {
    mkdir -p "$TEST_DIR/work/dest"
    echo "not a folder" > "$MOCK_CLAUDE_DIR/projects/$(encode_path "$TEST_DIR/work/proj")"
    index_project "$TEST_DIR/work/proj"
    assert_refused_before_writes "fix must refuse a regular file at the old history path" \
        "$SCRIPT" --fix --from "$TEST_DIR/work/proj" --to "$TEST_DIR/work/dest" -f
}

run_case_aliased_dest_root_fixture() {
    local shared_folder_spelling="$1"
    local w="$TEST_DIR/work"
    mkdir -p "$w/proj/sub"
    add_session "$(encode_path "$w/proj")" "$w/proj" root.jsonl
    if [[ "$shared_folder_spelling" == "lower" ]]; then
        add_session "$(encode_path "$w/proj/sub")" "$w/proj/sub" sub.jsonl
        add_session "$(encode_path "$w/proj-Sub")" "$w/proj-Sub" newroot.jsonl
    else
        add_session "$(encode_path "$w/proj-Sub")" "$w/proj-Sub" newroot.jsonl
        add_session "$(encode_path "$w/proj/sub")" "$w/proj/sub" sub.jsonl
    fi
    index_project "$w/proj"
    index_project "$w/proj/sub"
    mv "$w/proj" "$w/proj-sub"
    index_project "$w/proj-Sub"

    assert_refused_before_writes "fix must refuse case-aliased destination root ($shared_folder_spelling)" \
        "$SCRIPT" --fix --from "$w/proj" --to "$w/proj-sub" -f
}

test_fix_refuses_case_aliased_destination_root() {
    if ! fs_is_case_insensitive; then
        log_skip "Filesystem is case-sensitive, skipping"
        return 0
    fi
    run_case_aliased_dest_root_fixture lower || return 1
    cleanup_test_env
    setup_test_env || return 1
    run_case_aliased_dest_root_fixture upper
}

test_move_parents_with_dotdot_after_missing_ancestor() {
    local w="$TEST_DIR/work"
    mkdir -p "$w/old/child" "$w/real-dest"
    add_session "$(encode_path "$w/old")" "$w/old" root.jsonl
    add_session "$(encode_path "$w/old/child")" "$w/old/child" child.jsonl
    index_project "$w/old"
    index_project "$w/old/child"

    "$SCRIPT" --parents -f "$w/old" "$w/missing/../new-parent/proj"

    local expected_dest="$w/new-parent/proj"
    assert_dir_exists "$expected_dest/child" "Project should be placed at normalized destination" || return 1
    assert_not_exists "$w/missing" "Unneeded missing ancestor must not be created" || return 1
    assert_exists "$MOCK_CLAUDE_DIR/projects/$(encode_path "$expected_dest")/root.jsonl" \
        "Root session should be in normalized encoded history folder" || return 1
    assert_exists "$MOCK_CLAUDE_DIR/projects/$(encode_path "$expected_dest/child")/child.jsonl" \
        "Nested session should be in normalized encoded history folder" || return 1
    assert_not_contains "$MOCK_CLAUDE_DIR/history.jsonl" "missing" || return 1
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "\"project\":\"$expected_dest\"" \
        "Index should record canonical destination path" || return 1
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "\"project\":\"$expected_dest/child\"" \
        "Index should record canonical nested path" || return 1
    assert_valid_jsonl "$MOCK_CLAUDE_DIR/history.jsonl" || return 1

    # Also verify symlink resolution past missing/../dest-link (same as dest-link/proj2)
    make_test_symlink "$w/real-dest" "$w/dest-link" || return $?
    "$SCRIPT" --parents -f "$expected_dest" "$w/missing2/../dest-link/proj2"
    local expected_link_dest
    expected_link_dest="$(cd "$w/dest-link" && pwd)/proj2"
    assert_dir_exists "$w/real-dest/proj2/child" "Project should follow symlinked parent after .." || return 1
    assert_not_exists "$w/missing2" "Unneeded missing ancestor before symlink must not be created" || return 1
    assert_exists "$MOCK_CLAUDE_DIR/projects/$(encode_path "$expected_link_dest")/root.jsonl" \
        "Root session should resolve through symlinked parent" || return 1
    assert_exists "$MOCK_CLAUDE_DIR/projects/$(encode_path "$expected_link_dest/child")/child.jsonl" \
        "Nested session should resolve through symlinked parent" || return 1
    assert_valid_jsonl "$MOCK_CLAUDE_DIR/history.jsonl" || return 1

    # Also verify missing/../ after an existing symlinked parent
    "$SCRIPT" --parents -f "$expected_link_dest" "$w/dest-link/missing3/../nested/proj3"
    local expected_sub_dest
    expected_sub_dest="$(cd "$w/dest-link" && pwd)/nested/proj3"
    assert_dir_exists "$w/real-dest/nested/proj3/child" "Project should resolve symlink/missing/../nested" || return 1
    assert_not_exists "$w/real-dest/missing3" "Unneeded missing dir under symlink must not be created" || return 1
    assert_exists "$MOCK_CLAUDE_DIR/projects/$(encode_path "$expected_sub_dest")/root.jsonl" \
        "Root session should follow symlink/missing/.." || return 1
    assert_exists "$MOCK_CLAUDE_DIR/projects/$(encode_path "$expected_sub_dest/child")/child.jsonl" \
        "Nested session should follow symlink/missing/.." || return 1
    assert_valid_jsonl "$MOCK_CLAUDE_DIR/history.jsonl"
}

test_move_same_encoding_refuses_file_at_root() {
    mkdir -p "$TEST_DIR/work/my_app"
    echo "not a folder" > "$MOCK_CLAUDE_DIR/projects/$(encode_path "$TEST_DIR/work/my_app")"
    index_project "$TEST_DIR/work/my_app"
    assert_refused_before_writes "same-encoding move must refuse a regular file at old history path" \
        "$SCRIPT" "$TEST_DIR/work/my_app" "$TEST_DIR/work/my-app" -f
}

test_fix_same_encoding_refuses_file_at_root() {
    mkdir -p "$TEST_DIR/work/my-app"
    echo "not a folder" > "$MOCK_CLAUDE_DIR/projects/$(encode_path "$TEST_DIR/work/my_app")"
    index_project "$TEST_DIR/work/my_app"
    assert_refused_before_writes "same-encoding fix must refuse a regular file at old history path" \
        "$SCRIPT" --fix --from "$TEST_DIR/work/my_app" --to "$TEST_DIR/work/my-app" -f
}

# WINDOWS PATH HANDLING - HELPER TESTS
# ============================================================================

test_encode_path_posix_basic() {
    PATH_ENCODING="posix"
    assert_eq "$(encode_path /home/me/foo)" "-home-me-foo"
}

test_encode_path_windows_git_bash_form() {
    PATH_ENCODING="windows"
    assert_eq "$(encode_path /d/projects/foo)" "D--projects-foo"
}

test_encode_path_windows_forward_slash() {
    PATH_ENCODING="windows"
    assert_eq "$(encode_path D:/projects/foo)" "D--projects-foo"
}

test_encode_path_windows_backslash() {
    PATH_ENCODING="windows"
    assert_eq "$(encode_path 'D:\projects\foo')" "D--projects-foo"
}

test_encode_path_windows_lowercase_drive() {
    PATH_ENCODING="windows"
    assert_eq "$(encode_path /c/users/me)" "C--users-me"
}

test_encode_path_windows_deep_multi_segment() {
    PATH_ENCODING="windows"
    assert_eq "$(encode_path /d/dev/example/some-deep-project)" \
        "D--dev-example-some-deep-project"
}

test_encode_path_hyphen_collision_documented() {
    # Lossy encoding: different paths can produce the same encoded form.
    PATH_ENCODING="windows"
    local a b
    a=$(encode_path 'D:/my-cool-project')
    b=$(encode_path 'D:/my/cool/project')
    assert_eq "$a" "$b" "Both paths should encode identically (documented collision)"
}

test_to_history_form_posix_identity() {
    PATH_ENCODING="posix"
    assert_eq "$(to_history_form /home/me/foo)" "/home/me/foo"
}

test_to_history_form_windows() {
    PATH_ENCODING="windows"
    assert_eq "$(to_history_form 'D:/projects/foo')" 'D:\\projects\\foo'
}

test_to_history_form_windows_byte_exact() {
    # Verify byte-for-byte that to_history_form produces 2 backslash bytes per separator.
    PATH_ENCODING="windows"
    local got_hex
    got_hex=$(printf '%s' "$(to_history_form 'D:/projects/foo')" | LC_ALL=C od -An -tx1 | tr -d ' \n')
    # Expected: D:\\projects\\foo as raw bytes — 5c5c per separator
    assert_eq "$got_hex" "443a5c5c70726f6a656374735c5c666f6f"
}

test_from_history_form_posix_identity() {
    PATH_ENCODING="posix"
    assert_eq "$(from_history_form /home/me/foo)" "/home/me/foo"
}

test_from_history_form_windows() {
    PATH_ENCODING="windows"
    assert_eq "$(from_history_form 'D:\\projects\\foo')" "D:/projects/foo"
}

test_from_history_form_windows_byte_exact() {
    PATH_ENCODING="windows"
    local got_hex
    got_hex=$(printf '%s' "$(from_history_form 'D:\\projects\\foo')" | LC_ALL=C od -An -tx1 | tr -d ' \n')
    # Expected: D:/projects/foo as raw bytes — 2f per separator
    assert_eq "$got_hex" "443a2f70726f6a656374732f666f6f"
}

test_to_from_roundtrip_basic() {
    PATH_ENCODING="windows"
    local sample="D:/projects/foo"
    assert_eq "$(from_history_form "$(to_history_form "$sample")")" "$sample"
}

test_to_from_roundtrip_non_ascii() {
    PATH_ENCODING="windows"
    local sample='D:/Документы/foo'
    assert_eq "$(from_history_form "$(to_history_form "$sample")")" "$sample"
}

test_to_from_roundtrip_with_spaces() {
    PATH_ENCODING="windows"
    local sample='D:/My Projects/cool app'
    assert_eq "$(from_history_form "$(to_history_form "$sample")")" "$sample"
}

test_to_from_roundtrip_with_parens() {
    PATH_ENCODING="windows"
    local sample='D:/foo (copy)/bar'
    assert_eq "$(from_history_form "$(to_history_form "$sample")")" "$sample"
}

test_is_absolute_path_posix_relative_rejected() {
    PATH_ENCODING="posix"
    if is_absolute_path "rel/path"; then
        echo "  rel/path should not be absolute"
        return 1
    fi
}

test_is_absolute_path_windows_forms_accepted() {
    PATH_ENCODING="windows"
    is_absolute_path "D:/foo"   || { echo "  D:/foo should be absolute"; return 1; }
    is_absolute_path 'D:\foo'   || { echo "  D:\\foo should be absolute"; return 1; }
    is_absolute_path "/d/foo"   || { echo "  /d/foo should be absolute"; return 1; }
}

test_encode_path_unc_documented() {
    # UNC handling is out of scope; encoded form indistinguishable.
    # Test pins this behavior as baseline for improvement.
    PATH_ENCODING="windows"
    local back fwd
    back=$(encode_path '\\server\share\foo')
    fwd=$(encode_path '//server/share/foo')
    assert_eq "$back" "--server-share-foo"
    assert_eq "$fwd"  "--server-share-foo"
}

# ============================================================================
# WINDOWS MODE - INTEGRATION TESTS
# ============================================================================

test_win_list_with_real_projects() {
    create_mock_windows_project "$TEST_DIR/proj-a"
    create_mock_windows_project "$TEST_DIR/proj-b"

    PATH_ENCODING="windows"
    local proj_a_win proj_b_win
    proj_a_win=$(get_absolute_path "$TEST_DIR/proj-a") || return 1
    proj_b_win=$(get_absolute_path "$TEST_DIR/proj-b") || return 1

    if [[ "$MSYS_HOST" == true && ! "$proj_a_win" =~ ^[ABCDEFGHIJKLMNOPQRSTUVWXYZ]:/ ]]; then
        echo "  Expected a native drive path, got $proj_a_win"
        return 1
    fi
    local output
    output=$("$SCRIPT" --encoding windows --list 2>&1) || return 1

    if ! echo "$output" | grep -qF -- "$proj_a_win"; then
        echo "  Expected proj-a in Windows form in output"
        echo "  Output: $output"
        return 1
    fi
    if ! echo "$output" | grep -qF -- "$proj_b_win"; then
        echo "  Expected proj-b in Windows form in output"
        echo "  Output: $output"
        return 1
    fi
    # User-facing output should be in filesystem form, not history form.
    if echo "$output" | grep -qE '\\\\'; then
        echo "  Output should not contain double-backslash JSON-escape form"
        echo "  Output: $output"
        return 1
    fi
}

test_win_verify_broken() {
    create_mock_windows_project "$TEST_DIR/broken-proj"

    PATH_ENCODING="windows"
    local proj_win
    proj_win=$(get_absolute_path "$TEST_DIR/broken-proj") || return 1

    rm -rf "$TEST_DIR/broken-proj"

    local output
    output=$("$SCRIPT" --encoding windows --verify 2>&1) || return 1

    if ! echo "$output" | grep -qF -- "$proj_win"; then
        echo "  Expected broken path (Windows form) in verify output"
        echo "  Output: $output"
        return 1
    fi
    if echo "$output" | grep -qE '\\\\'; then
        echo "  Output should not contain double-backslash JSON-escape form"
        echo "  Output: $output"
        return 1
    fi
}

test_win_move_basic() {
    create_mock_windows_project "$TEST_DIR/source-proj"

    PATH_ENCODING="windows"
    local source_win dest_win source_encoded dest_encoded
    source_win=$(get_absolute_path "$TEST_DIR/source-proj") || return 1
    dest_win=$(get_absolute_path "$TEST_DIR/dest-proj") || return 1
    source_encoded=$(encode_path "$source_win")
    dest_encoded=$(encode_path "$dest_win")

    "$SCRIPT" --encoding windows "$source_win" "$dest_win" -f || return 1

    assert_not_exists "$TEST_DIR/source-proj"           "Source folder should be gone" || return 1
    assert_dir_exists "$TEST_DIR/dest-proj"             "Destination folder should exist" || return 1
    assert_not_exists "$MOCK_CLAUDE_DIR/projects/$source_encoded" \
        "Old encoded session folder should be gone" || return 1
    assert_dir_exists "$MOCK_CLAUDE_DIR/projects/$dest_encoded" \
        "New encoded session folder should exist" || return 1

    local source_hist dest_hist
    source_hist=$(to_history_form "$source_win")
    dest_hist=$(to_history_form "$dest_win")
    assert_not_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$source_hist" \
        "History should not contain old path" || return 1
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$dest_hist" \
        "History should contain new path" || return 1

    # Session JSONL's embedded path reference should be updated too.
    local jsonl="$MOCK_CLAUDE_DIR/projects/$dest_encoded/session1.jsonl"
    assert_contains "$jsonl" "$dest_hist" \
        "Session JSONL should contain new path" || return 1
    assert_not_contains "$jsonl" "$source_hist" \
        "Session JSONL should not contain old path" || return 1
}

test_win_fix_explicit() {
    create_mock_windows_project "$TEST_DIR/old-loc"

    PATH_ENCODING="windows"
    local old_win
    old_win=$(get_absolute_path "$TEST_DIR/old-loc") || return 1

    # Move project outside of clamp (history.jsonl will reference missing path).
    mkdir -p "$TEST_DIR/new-loc"
    cp -R "$TEST_DIR/old-loc/." "$TEST_DIR/new-loc/"
    rm -rf "$TEST_DIR/old-loc"

    local new_win old_encoded new_encoded
    new_win=$(get_absolute_path "$TEST_DIR/new-loc") || return 1
    old_encoded=$(encode_path "$old_win")
    new_encoded=$(encode_path "$new_win")

    "$SCRIPT" --encoding windows --fix --from "$old_win" --to "$new_win" -f || return 1

    assert_not_exists "$MOCK_CLAUDE_DIR/projects/$old_encoded" || return 1
    assert_dir_exists "$MOCK_CLAUDE_DIR/projects/$new_encoded" || return 1

    local new_hist old_hist
    new_hist=$(to_history_form "$new_win")
    old_hist=$(to_history_form "$old_win")
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$new_hist" || return 1
    assert_not_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$old_hist" || return 1

    local jsonl="$MOCK_CLAUDE_DIR/projects/$new_encoded/session1.jsonl"
    assert_contains "$jsonl" "$new_hist" \
        "Session JSONL should contain new path" || return 1
}

test_win_fix_auto_find_no_posix_leak() {
    create_mock_windows_project "$TEST_DIR/auto-proj"

    PATH_ENCODING="windows"
    local old_win
    old_win=$(get_absolute_path "$TEST_DIR/auto-proj") || return 1

    # Manual mv to a location find can discover (under $HOME = $TEST_DIR)
    mkdir -p "$TEST_DIR/new-home"
    mv "$TEST_DIR/auto-proj" "$TEST_DIR/new-home/auto-proj"

    local new_win
    new_win=$(get_absolute_path "$TEST_DIR/new-home/auto-proj") || return 1

    "$SCRIPT" --encoding windows --fix -f || return 1

    local new_hist
    new_hist=$(to_history_form "$new_win")
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$new_hist" \
        "History should contain new Windows-form path after auto-fix" || return 1

    # Regression check: no POSIX-mounted /c/... leak in history.jsonl.
    if grep -qE '"project":"/[a-z]/' "$MOCK_CLAUDE_DIR/history.jsonl"; then
        echo "  history.jsonl contains a POSIX-mounted-form path"
        echo "  Indicates cd && pwd POSIX-form leak regression"
        cat "$MOCK_CLAUDE_DIR/history.jsonl"
        return 1
    fi
}

test_win_move_with_spaces() {
    create_mock_windows_project "$TEST_DIR/my proj"

    PATH_ENCODING="windows"
    local source_win dest_win dest_encoded
    source_win=$(get_absolute_path "$TEST_DIR/my proj") || return 1
    dest_win=$(get_absolute_path "$TEST_DIR/new proj") || return 1
    dest_encoded=$(encode_path "$dest_win")

    "$SCRIPT" --encoding windows "$source_win" "$dest_win" -f || return 1

    assert_not_exists "$TEST_DIR/my proj"           "Source with space should be gone" || return 1
    assert_dir_exists "$TEST_DIR/new proj"          "Destination with space should exist" || return 1
    assert_dir_exists "$MOCK_CLAUDE_DIR/projects/$dest_encoded" \
        "New encoded session folder should exist" || return 1

    local dest_hist
    dest_hist=$(to_history_form "$dest_win")
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$dest_hist" \
        "History should contain new Windows-form path (with spaces)" || return 1
}

test_encoding_flag_validation() {
    if ! "$SCRIPT" --encoding posix --list > /dev/null 2>&1; then
        echo "  --encoding posix should be accepted"
        return 1
    fi
    if ! "$SCRIPT" --encoding windows --list > /dev/null 2>&1; then
        echo "  --encoding windows should be accepted"
        return 1
    fi
    assert_fails "Invalid --encoding value should be rejected" \
        "$SCRIPT" --encoding invalid --list || return 1
    assert_fails "--encoding with no argument should be rejected" \
        "$SCRIPT" --encoding || return 1
}

test_windows_native_drive_and_ascii_encoding() {
    PATH_ENCODING=windows
    assert_eq "$(encode_path /d)" 'D--' || return 1
    assert_eq "$(encode_path 'd:/projects/foo')" 'D--projects-foo' || return 1
    assert_eq "$(encode_path 'c:\Users\angel\Claude Projects\foo')"         'C--Users-angel-Claude-Projects-foo' || return 1
    assert_eq "$(encode_path 'c:/foo_bar.v2')" 'C--foo-bar-v2'
}

test_posix_rejects_windows_absolute_paths() {
    PATH_ENCODING=posix
    # Return 1 when the helper itself is unavailable.
    local status=0
    is_absolute_path 'C:/app' || status=$?
    assert_eq "$status" 1 || return 1
    status=0
    is_absolute_path 'C:\app' || status=$?
    assert_eq "$status" 1
}

test_win_custom_config_dir() {
    local default_dir="$MOCK_CLAUDE_DIR"
    export CLAUDE_CONFIG_DIR="$TEST_DIR/custom config"
    MOCK_CLAUDE_DIR="$CLAUDE_CONFIG_DIR"
    create_mock_windows_project "$TEST_DIR/src" || return 1
    PATH_ENCODING=windows
    local dest dest_encoded
    dest=$(get_absolute_path "$TEST_DIR/dst") || return 1
    dest_encoded=$(encode_path "$dest") || return 1
    "$SCRIPT" --encoding windows "$TEST_DIR/src" "$dest" -f || return 1
    assert_exists "$CLAUDE_CONFIG_DIR/projects/$dest_encoded/session1.jsonl" || return 1
    assert_contains "$CLAUDE_CONFIG_DIR/history.jsonl" "$(to_history_form "$dest")" || return 1
    assert_eq "$(ls -A "$default_dir/projects")" "" || return 1
    assert_eq "$(cat "$default_dir/history.jsonl")" ""
}

test_win_move_nested_history() {
    create_mock_windows_project "$TEST_DIR/src" || return 1
    create_mock_windows_project "$TEST_DIR/src/sub" || return 1
    PATH_ENCODING=windows
    local dest old_nested new_nested new_hist output
    dest=$(get_absolute_path "$TEST_DIR/dest") || return 1
    old_nested=$(encode_path "$(get_absolute_path "$TEST_DIR/src/sub")")
    new_nested=$(encode_path "$dest/sub")
    new_hist=$(to_history_form "$dest/sub")
    output=$("$SCRIPT" --encoding windows "$TEST_DIR/src" "$dest" --dry-run) || return 1
    assert_output_has "$output" 'Nested entries to update: 1' 'Preview must count the nested Windows entry' || return 1
    "$SCRIPT" --encoding windows "$TEST_DIR/src" "$dest" -f || return 1
    assert_not_exists "$MOCK_CLAUDE_DIR/projects/$old_nested" || return 1
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "\"project\":\"$new_hist\"" || return 1
    assert_valid_jsonl "$MOCK_CLAUDE_DIR/history.jsonl" || return 1
    assert_contains "$MOCK_CLAUDE_DIR/projects/$new_nested/session1.jsonl" "\"cwd\":\"$new_hist\"" || return 1
    assert_valid_jsonl "$MOCK_CLAUDE_DIR/projects/$new_nested/session1.jsonl"
}

test_win_fix_nested_history() {
    create_mock_windows_project "$TEST_DIR/src" || return 1
    create_mock_windows_project "$TEST_DIR/src/sub" || return 1
    mv "$TEST_DIR/src" "$TEST_DIR/dest" || return 1
    PATH_ENCODING=windows
    local old dest output
    old=$(to_history_form "$(get_absolute_path "$TEST_DIR/src")")
    dest=$(get_absolute_path "$TEST_DIR/dest")
    output=$("$SCRIPT" --encoding windows --fix --from "$(printf '%s\n' "$old" | sed 's/\\\\/\\/g')" --to "$dest" -f) || return 1
    assert_output_has "$output" 'Nested history entries to update: 1' 'Fix must count Windows nested entries' || return 1
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$(to_history_form "$dest/sub")" || return 1
    assert_exists "$MOCK_CLAUDE_DIR/projects/$(encode_path "$dest/sub")/session1.jsonl"
}

test_move_reads_piped_confirmation() {
    create_mock_project "$TEST_DIR/src"
    echo y | "$SCRIPT" "$TEST_DIR/src" "$TEST_DIR/dst" || return 1
    assert_dir_exists "$TEST_DIR/dst"
}

test_fix_auto_reads_piped_answers() {
    create_mock_project "$TEST_DIR/old/a-project"
    create_mock_project "$TEST_DIR/old/b-project"
    mkdir -p "$TEST_DIR/new"
    mv "$TEST_DIR/old/a-project" "$TEST_DIR/old/b-project" "$TEST_DIR/new/"
    local output
    output=$(printf 'n\ny\n' | "$SCRIPT" --fix) || return 1
    assert_output_has "$output" 'Fixed 1 of 2 broken reference(s).' 'Each candidate must consume one answer' || return 1
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$TEST_DIR/old/a-project" || return 1
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "$TEST_DIR/new/b-project"
}

# Produce a transcript with lookalikes, escaped quotes, and a memory path.
transcript_fixture() {
    local path="$1" prior="$2" encoded="$3" prior_encoded="$4"
    printf '{"cwd":"%s","file_path":"%s/file","hyphen":"%s-other","long":"%slication","prefix":"/other%s","nonAsciiPrefix":"/mnt/café%s/x","tildePrefix":"/backup~%s/x","parenPrefix":"/Volumes/Backup (1)%s/x","memory":"/config/projects/%s/memory","encodedText":"%s","memorySibling":"/config/projects/%s-other/memory","quoted":"say \\"%s\\""}\n' \
        "$(json_esc "$path")" "$(json_esc "$path")" "$(json_esc "$prior")" "$(json_esc "$prior")" \
        "$(json_esc "$prior")" "$(json_esc "$prior")" "$(json_esc "$prior")" "$(json_esc "$prior")" \
        "$encoded" "$prior_encoded" "$prior_encoded" "$(json_esc "$path")"
}

run_anchored_transcript_test() {
    local operation="$1"
    local old="$TEST_DIR/app" new="$TEST_DIR/new & [v2]" old_encoded new_encoded old_session new_session output
    create_mock_project "$old"
    old_encoded=$(encode_path "$old")
    new_encoded=$(encode_path "$new")
    old_session="$MOCK_CLAUDE_DIR/projects/$old_encoded"
    new_session="$MOCK_CLAUDE_DIR/projects/$new_encoded"
    transcript_fixture "$old" "$old" "$old_encoded" "$old_encoded" > "$old_session/session1.jsonl"
    touch -t 200001010000 "$old_session/session1.jsonl"
    cp -p "$old_session/session1.jsonl" "$TEST_DIR/original.jsonl"
    printf '{"lookalike":"%s-other"}\n' "$old" > "$old_session/lookalike.jsonl"
    touch -t 200001010000 "$old_session/lookalike.jsonl"
    touch -t 200001020000 "$TEST_DIR/mtime-probe"

    local args
    case "$operation" in
        move) args=("$old" "$new") ;;
        fix)
            mv "$old" "$new" || return 1
            args=(--fix --from "$old" --to "$new")
            ;;
        unpack)
            "$SCRIPT" --pack "$old" "$TEST_DIR/app.claudepack" -f || return 1
            args=(--unpack "$TEST_DIR/app.claudepack" "$new")
            ;;
    esac
    output=$("$SCRIPT" "${args[@]}" --dry-run) || return 1
    cmp "$TEST_DIR/original.jsonl" "$old_session/session1.jsonl" || return 1
    "$SCRIPT" "${args[@]}" -f || return 1
    transcript_fixture "$new" "$old" "$new_encoded" "$old_encoded" > "$TEST_DIR/expected.jsonl"
    assert_valid_jsonl "$new_session/session1.jsonl" || return 1
    diff -u "$TEST_DIR/expected.jsonl" "$new_session/session1.jsonl" || return 1
    assert_output_has "$output" 'Session transcript paths will be updated' 'Dry run must mention transcript updates' || return 1
    if [[ "$operation" != unpack && "$new_session/lookalike.jsonl" -nt "$TEST_DIR/mtime-probe" ]]; then
        echo '  Assertion failed: a transcript without any matching path was edited'
        return 1
    fi
}

test_move_anchors_transcript_paths() { run_anchored_transcript_test move; }
test_fix_anchors_transcript_paths() { run_anchored_transcript_test fix; }
test_unpack_anchors_transcript_paths() { run_anchored_transcript_test unpack; }

test_move_rewrites_nested_transcripts() {
    local old="$TEST_DIR/app" new="$TEST_DIR/new" old_enc new_enc nested
    mkdir -p "$old/sub"
    old_enc=$(encode_path "$old/sub")
    new_enc=$(encode_path "$new/sub")
    # cwd-only nested folder, including its own encoded memory path.
    add_session "$old_enc" "$old/sub" nested.jsonl
    printf '{"memory":"/config/projects/%s/memory"}\n' "$old_enc" >> "$MOCK_CLAUDE_DIR/projects/$old_enc/nested.jsonl"
    "$SCRIPT" "$old" "$new" -f || return 1
    nested="$MOCK_CLAUDE_DIR/projects/$new_enc/nested.jsonl"
    assert_contains "$nested" "\"cwd\":\"$new/sub\"" || return 1
    assert_contains "$nested" "/projects/$new_enc/memory" || return 1
    assert_valid_jsonl "$nested" || return 1
    "$SCRIPT" "$new" "$TEST_DIR/final" -f || return 1
    nested="$MOCK_CLAUDE_DIR/projects/$(encode_path "$TEST_DIR/final/sub")/nested.jsonl"
    assert_contains "$nested" "\"cwd\":\"$TEST_DIR/final/sub\"" || return 1
    assert_valid_jsonl "$nested"
}

run_transcript_rollback_test() {
    local operation="$1"
    local old="$TEST_DIR/src" new="$TEST_DIR/dest" old_encoded new_encoded before before_project failbin output
    mkdir -p "$old/sub"
    old_encoded=$(encode_path "$old")
    new_encoded=$(encode_path "$new")
    add_session "$old_encoded" "$old" root.jsonl
    add_session "$(encode_path "$old/sub")" "$old/sub" nested.jsonl
    add_session "$new_encoded" "$old" existing.jsonl
    index_project "$old"
    index_project "$old/sub"

    local args project
    if [[ "$operation" == move ]]; then
        args=("$old" "$new")
        project="$old"
    else
        mv "$old" "$new"
        args=(--fix --from "$old" --to "$new")
        project="$new"
    fi
    before=$(snapshot_tree "$MOCK_CLAUDE_DIR/projects")
    before_project=$(snapshot_tree "$project")
    cp "$MOCK_CLAUDE_DIR/history.jsonl" "$TEST_DIR/index-before"
    failbin=$(make_failing_sed "$MOCK_CLAUDE_DIR/history.jsonl" \
        "\"cwd\":\"$new\"" "$MOCK_CLAUDE_DIR/projects/$new_encoded/root.jsonl")
    if output=$(PATH="$failbin:$PATH" "$SCRIPT" "${args[@]}" -f 2>&1); then
        echo '  Assertion failed: operation should fail after editing transcripts'
        return 1
    fi
    assert_output_has "$output" 'sed: transcript rewritten before forced index failure' \
        'Failure injection must observe the rewritten transcript' || return 1
    assert_output_has "$output" 'Rollback complete' 'Rollback must finish' || return 1
    assert_same_snapshot "$before" "$(snapshot_tree "$MOCK_CLAUDE_DIR/projects")" \
        "Transcript bytes, names and modes must be restored" || return 1
    assert_same_snapshot "$before_project" "$(snapshot_tree "$project")" \
        "Project must be restored to its original state" || return 1
    cmp "$TEST_DIR/index-before" "$MOCK_CLAUDE_DIR/history.jsonl" || return 1
    if [[ "$operation" == move ]]; then
        assert_not_exists "$new"
    fi
}

test_move_rolls_back_transcript_edits() { run_transcript_rollback_test move; }
test_fix_rolls_back_transcript_edits() { run_transcript_rollback_test fix; }

test_fix_reports_partial_transcript_restore() {
    local old="$TEST_DIR/src" new="$TEST_DIR/dest" old_encoded new_encoded failbin output real_cp
    mkdir -p "$new"
    old_encoded=$(encode_path "$old")
    new_encoded=$(encode_path "$new")
    add_session "$old_encoded" "$old" good.jsonl
    add_session "$old_encoded" "$old" blocked.jsonl
    index_project "$old"

    failbin=$(make_failing_sed "$MOCK_CLAUDE_DIR/history.jsonl")
    real_cp=$(command -v cp)
    cat > "$failbin/cp" <<WRAPPER
#!/bin/sh
case "\${2:-}" in
    */originals/*/blocked.jsonl) exit 1 ;;
esac
exec "$real_cp" "\$@"
WRAPPER
    chmod +x "$failbin/cp"

    if output=$(TMPDIR="$TEST_DIR" PATH="$failbin:$PATH" "$SCRIPT" --fix --from "$old" --to "$new" -f 2>&1); then
        echo '  Assertion failed: index update should fail'
        return 1
    fi
    assert_output_has "$output" 'Rollback: could not restore session transcript' \
        'Failed transcript restore must be reported' || return 1
    assert_output_has "$output" 'Rollback incomplete (1 error(s))' \
        'Failed transcript restore must be counted' || return 1
    assert_contains "$MOCK_CLAUDE_DIR/projects/$old_encoded/good.jsonl" "\"cwd\":\"$old\"" || return 1
    local backup_dir result=0
    backup_dir=$(printf '%s\n' "$output" | sed -n 's/^.*Kept transcript backups at: //p')
    assert_dir_exists "$backup_dir" || return 1
    assert_contains "$backup_dir/originals/$new_encoded/blocked.jsonl" "\"cwd\":\"$old\"" || result=1
    rm -rf "$backup_dir"
    return "$result"
}

test_win_here_with_backslash_argument() {
    create_mock_windows_project "$TEST_DIR/old/app" || return 1
    mkdir -p "$TEST_DIR/current"
    cd "$TEST_DIR/current" || return 1
    PATH_ENCODING=windows
    local source_native
    source_native=$(to_history_form "$(get_absolute_path "$TEST_DIR/old/app")" | sed 's/\\\\/\\/g')
    "$SCRIPT" --encoding windows --here "$source_native" -f || return 1
    assert_dir_exists "$TEST_DIR/current/app"
}

test_win_info_remove_and_prune() {
    create_mock_windows_project "$TEST_DIR/src" || return 1
    local output
    output=$("$SCRIPT" --encoding windows --info "$TEST_DIR/src") || return 1
    assert_output_has "$output" "History entries: 1" 'Info must count the Windows history entry' || return 1

    mkdir -p "$MOCK_CLAUDE_DIR/projects/orphan"
    "$SCRIPT" --encoding windows --prune -f || return 1
    assert_not_exists "$MOCK_CLAUDE_DIR/projects/orphan" || return 1

    PATH_ENCODING=windows
    local encoded
    encoded=$(encode_path "$(get_absolute_path "$TEST_DIR/src")")
    assert_exists "$MOCK_CLAUDE_DIR/projects/$encoded/session1.jsonl" || return 1
    "$SCRIPT" --encoding windows --remove "$TEST_DIR/src" -f || return 1
    assert_not_exists "$TEST_DIR/src" || return 1
    assert_not_exists "$MOCK_CLAUDE_DIR/projects/$encoded" || return 1
    assert_eq "$(cat "$MOCK_CLAUDE_DIR/history.jsonl")" ""
}

test_win_pack_unpack_transcript_forms() {
    create_mock_windows_project "$TEST_DIR/src" || return 1
    PATH_ENCODING=windows
    local old new old_enc new_enc transcript
    old=$(get_absolute_path "$TEST_DIR/src")
    new=$(get_absolute_path "$TEST_DIR/dst")
    old_enc=$(encode_path "$old")
    new_enc=$(encode_path "$new")
    transcript="$MOCK_CLAUDE_DIR/projects/$old_enc/session1.jsonl"
    local native_path native_sibling native_memory forward_path
    native_path=$(to_history_form "$old/child")
    native_sibling=$(to_history_form "$old-other/child")
    native_memory=$(to_history_form "C:/claude/projects/$old_enc/memory")
    forward_path=$(json_esc "$old/child")
    printf '{"native":"%s","forward":"%s","sibling":"%s","memory":"%s"}\n' \
        "$native_path" "$forward_path" "$native_sibling" "$native_memory" >> "$transcript"

    "$SCRIPT" --encoding windows --pack "$old" "$TEST_DIR/test.claudepack" -f || return 1
    : > "$MOCK_CLAUDE_DIR/history.jsonl"
    "$SCRIPT" --encoding windows --unpack "$TEST_DIR/test.claudepack" "$new" -f || return 1

    transcript="$MOCK_CLAUDE_DIR/projects/$new_enc/session1.jsonl"
    assert_contains "$transcript" "\"native\":\"$(to_history_form "$new/child")\"" || return 1
    assert_contains "$transcript" "\"forward\":\"$(json_esc "$new/child")\"" || return 1
    assert_contains "$transcript" "\"sibling\":\"$native_sibling\"" || return 1
    assert_contains "$transcript" "\"memory\":\"$(to_history_form "C:/claude/projects/$new_enc/memory")\"" || return 1
    assert_contains "$MOCK_CLAUDE_DIR/history.jsonl" "\"project\":\"$(to_history_form "$new")\"" || return 1
    assert_valid_jsonl "$MOCK_CLAUDE_DIR/history.jsonl" || return 1
    assert_valid_jsonl "$transcript"
}

test_move_rewrites_overlapping_memory_paths_once() {
    local old="$TEST_DIR/app" new="$TEST_DIR/app-sub" root_enc child_enc new_child_enc
    mkdir -p "$old/sub"
    root_enc=$(encode_path "$old")
    child_enc=$(encode_path "$old/sub")
    new_child_enc=$(encode_path "$new/sub")
    add_session "$root_enc" "$old" root.jsonl
    add_session "$child_enc" "$old/sub" child.jsonl
    printf '{"root":"/config/projects/%s/memory","child":"/config/projects/%s/memory"}\n' \
        "$root_enc" "$child_enc" >> "$MOCK_CLAUDE_DIR/projects/$root_enc/root.jsonl"

    "$SCRIPT" "$old" "$new" -f || return 1
    local transcript="$MOCK_CLAUDE_DIR/projects/$child_enc/root.jsonl"
    assert_contains "$transcript" "\"root\":\"/config/projects/$child_enc/memory\"" || return 1
    assert_contains "$transcript" "\"child\":\"/config/projects/$new_child_enc/memory\"" || return 1
    assert_valid_jsonl "$transcript"
}

# ============================================================================
# MAIN
# ============================================================================

main() {
    echo ""
    echo "clamp Test Suite"
    echo "==============================="
    echo ""

    # Check script exists
    if [[ ! -x "$SCRIPT" ]]; then
        echo "Error: Script not found or not executable: $SCRIPT"
        exit 1
    fi

    # List of all tests
    local all_tests=(
        test_basic_move
        test_relative_source
        test_relative_dest
        test_dest_is_directory
        test_special_chars_brackets
        test_special_chars_spaces
        test_special_chars_dots
        test_special_chars_underscore
        test_symlink_source
        test_dry_run
        test_nonexistent_source
        test_dest_exists
        test_dest_file_exists
        test_missing_parent
        test_no_history
        test_verbose_output
        test_backup_created
        test_no_backup_flag
        test_same_source_dest
        # v1.2.0 tests
        test_list_basic
        test_list_json
        test_list_empty
        test_list_broken_project
        test_here_mode
        test_parents_flag
        test_parents_flag_not_set
        test_verify_healthy
        test_verify_broken
        test_info_basic
        test_fix_explicit
        test_fix_auto_detect
        test_fix_nothing_broken
        # prune tests
        test_prune_orphaned
        test_prune_nothing
        test_prune_dry_run
        # case-sensitivity tests
        test_case_insensitive_path
        test_move_same_encoding
        # CLAUDE_CONFIG_DIR tests
        test_claude_config_dir_move
        test_claude_config_dir_list
        test_claude_config_dir_fix
        # nested project history tests
        test_move_nested_project_history
        test_move_nested_worktree_history
        test_move_skips_lookalike_sibling
        test_move_nested_dry_run
        test_fix_nested_project_history
        test_move_nested_multi_cwd_history
        test_move_merges_existing_history_folder
        test_fix_merges_existing_history_folder
        test_move_twice_keeps_nested_history
        test_fix_nested_with_stale_cwd
        test_move_prefix_extending_name
        test_move_same_encoding_with_nested
        test_fix_same_encoding_with_nested
        test_move_skips_sibling_with_stray_cwd
        test_move_merges_colliding_memory_dir
        test_move_rollback_restores_memory_merge
        test_fix_rollback_restores_merge_and_nested
        test_fix_rollback_restores_rename
        # overlapping folders, rollback journal, escaping, guards
        test_move_root_overlaps_child
        test_fix_root_overlaps_child
        test_move_child_overlaps_child
        test_fix_child_overlaps_child
        test_fix_rollback_overlapping_children
        test_fix_rollback_preserves_dir_mode
        test_fix_rollback_reports_incomplete
        test_move_ampersand_destination
        test_fix_ampersand_destination
        test_move_skips_competing_outside_owner
        test_move_twice_same_encoding_keeps_nested
        test_fix_rejects_symlinked_destination
        test_move_rejects_symlinked_destination
        test_fix_auto_unique_backups
        # backslashes, case aliases, shared owners, parents, dry run, non-dirs
        test_move_backslash_paths
        test_fix_backslash_paths
        test_pack_unpack_backslash_paths
        test_move_case_alias_child_overlaps_child
        test_fix_case_alias_child_overlaps_child
        test_fix_refuses_new_root_session_in_shared_folder
        test_move_refuses_indexed_child_in_shared_folder
        test_fix_refuses_indexed_child_in_shared_folder
        test_parents_not_created_when_plan_refused
        test_fix_auto_dry_run_shows_nested_plan
        test_move_refuses_regular_file_history
        test_fix_refuses_regular_file_history
        test_fix_refuses_case_aliased_destination_root
        test_move_parents_with_dotdot_after_missing_ancestor
        test_move_same_encoding_refuses_file_at_root
        test_fix_same_encoding_refuses_file_at_root
        # Windows path handling — helper tests
        test_encode_path_posix_basic
        test_encode_path_windows_git_bash_form
        test_encode_path_windows_forward_slash
        test_encode_path_windows_backslash
        test_encode_path_windows_lowercase_drive
        test_encode_path_windows_deep_multi_segment
        test_encode_path_hyphen_collision_documented
        test_to_history_form_posix_identity
        test_to_history_form_windows
        test_to_history_form_windows_byte_exact
        test_from_history_form_posix_identity
        test_from_history_form_windows
        test_from_history_form_windows_byte_exact
        test_to_from_roundtrip_basic
        test_to_from_roundtrip_non_ascii
        test_to_from_roundtrip_with_spaces
        test_to_from_roundtrip_with_parens
        test_is_absolute_path_posix_relative_rejected
        test_is_absolute_path_windows_forms_accepted
        test_encode_path_unc_documented
        # Windows mode — integration tests
        test_win_list_with_real_projects
        test_win_verify_broken
        test_win_move_basic
        test_win_fix_explicit
        test_win_fix_auto_find_no_posix_leak
        test_win_move_with_spaces
        test_encoding_flag_validation
        test_windows_native_drive_and_ascii_encoding
        test_posix_rejects_windows_absolute_paths
        test_win_custom_config_dir
        test_move_reads_piped_confirmation
        test_fix_auto_reads_piped_answers
        test_win_move_nested_history
        test_win_fix_nested_history
        test_move_anchors_transcript_paths
        test_fix_anchors_transcript_paths
        test_unpack_anchors_transcript_paths
        test_move_rewrites_nested_transcripts
        test_move_rolls_back_transcript_edits
        test_fix_rolls_back_transcript_edits
        test_win_pack_unpack_transcript_forms
        test_move_rewrites_overlapping_memory_paths_once
        test_fix_reports_partial_transcript_restore
        test_win_here_with_backslash_argument
        test_win_info_remove_and_prune
    )

    # Run specific test or all tests
    if [[ $# -ge 1 ]]; then
        # Run specific test
        local test_name="$1"
        if declare -f "$test_name" > /dev/null; then
            run_test "$test_name"
        else
            echo "Error: Unknown test: $test_name"
            echo "Available tests:"
            for t in "${all_tests[@]}"; do
                echo "  $t"
            done
            exit 1
        fi
    else
        # Run all tests
        for test in "${all_tests[@]}"; do
            run_test "$test" || true
        done
    fi

    # Summary
    echo ""
    echo "==============================="
    echo "Results:"
    echo -e "  ${GREEN}Passed:${NC}  $TESTS_PASSED"
    echo -e "  ${RED}Failed:${NC}  $TESTS_FAILED"
    echo -e "  ${YELLOW}Skipped:${NC} $TESTS_SKIPPED"
    echo ""

    if [[ $TESTS_FAILED -gt 0 ]]; then
        exit 1
    fi
}

main "$@"

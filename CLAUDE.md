# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

`clamp` (**CL**aude **A**I **M**ove **P**roject) is a bash utility that moves, fixes, lists, verifies, prunes, and manages Claude Code projects while preserving all session history and settings. It handles three interconnected data stores:

1. **Project folder** - The actual project directory with code and `.claude/` settings
2. **History folder** - `~/.claude/projects/[encoded-path]/` containing session JSONL files
3. **History index** - `~/.claude/history.jsonl` with project path references

The encoded path format replaces every non-alphanumeric character with `-`: `/path/to/my_dir.v2` becomes `-path-to-my-dir-v2`. Only `encode_path` in `clamp` (and its mirror in `test.sh`) may implement this rule.

## Releasing

`VERSION="..."` inside the `clamp` script is the single source of truth. Run `scripts/release.sh X.Y.Z` to bump it, run tests, commit and tag. Pushing the `vX.Y.Z` tag triggers `.github/workflows/release.yml`, which builds artifacts via `scripts/build-dist.sh` (templates in `packaging/`) and creates the GitHub release. See the Releasing section in README.md.

## Testing

Test locally by running with `--dry-run` flag:
```bash
./clamp ./test-project ~/new-location --dry-run
```

## Key Implementation Details

- Uses `set -euo pipefail` for strict error handling
- Implements atomic rollback via EXIT trap if any step fails
- Handles macOS vs Linux `sed -i` differences
- Path resolution works for both existing and non-existing destination paths
- Must be compatible with bash 3.2 (macOS default), so no associative arrays
- Encoded path format is lossy (can't decode back), use history.jsonl as source of truth
- `_list_has` uses `grep -qFx --` (note `--` to handle values starting with `-`)

## Migration Sequence

The script performs operations in this order (critical for rollback):
1. Backup `history.jsonl`
2. Move project folder
3. Rename history folder in `~/.claude/projects/`, plus nested project
   folders (sub-projects, worktrees). If a destination folder already
   exists, merge into it (`merge_history_folder`, recursive for subfolders
   such as `memory/`; colliding files stay in the source with a warning)
4. Update path references in `history.jsonl` (exact path plus `OLD/` prefix)

Rollback reverses these steps if any operation fails. `--fix --from/--to`
runs steps 1, 3 and 4 with the same tracking and has its own `fix)` rollback
branch, which never touches the project folder.

## Nested History Folders

- `find_child_history_folders` must run before step 3 renames the root, and
  skips the old and new root names (`/w/proj -> /w/proj-v2` makes the new
  root match the old root's `-*` pattern).
- A folder is nested only if a session `cwd` or a `history.jsonl` project
  lies strictly under the source path AND encodes to the folder's exact name.
  Always try `history.jsonl` too: clamp never rewrites `cwd`, so after one
  move it still holds the original path.
- Paths that share an encoding (`my_app` -> `my-app`) rename nothing; never
  merge a folder into itself.
- Every merged entry, removed source directory, nested rename and root rename
  is recorded (`MERGED_*`, `CHILD_FOLDERS_*`, `HISTORY_FOLDER_MOVED`) and
  undone by `rollback_history_folders`.

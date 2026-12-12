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
- Rolls back via an EXIT trap if any step fails: replays the mv journal in reverse and restores `history.jsonl` when a backup exists; failed undo steps are reported, not hidden
- Handles macOS vs Linux `sed -i` differences
- Path resolution works for both existing and non-existing destination paths
- Must be compatible with bash 3.2 (macOS default), so no associative arrays or `${var^^}`
- Encoded path format is lossy (can't decode back), use history.jsonl as source of truth
- `--encoding windows` normalizes MSYS `/d/...`, forward/backslash Windows paths, and UNC paths via `windows_path`, `to_history_form`/`from_history_form`, `path_dirname`, and `filesystem_pwd` while keeping `encode_path`'s ASCII non-alphanumeric replacement rule intact and preserving `CLAUDE_CONFIG_DIR`
- Interactive confirmations use `read_confirmation` (stdin works for both tty and piped runs); auto-detect `--fix` iterates `$broken_paths` on FD 3 (`3<<<`) so confirmations never consume loop lines
- `_list_has` uses `grep -qFx --` (note `--` to handle values starting with `-`)

## Migration Sequence

The script performs operations in this order (critical for rollback):
1. Backup `history.jsonl` (`create_backup`; appends `.1`, `.2`, ... when a
   backup with the same timestamp exists)
2. Create missing parents (`--parents`, `NEED_CREATE_PARENTS`), then move
   the project folder
3. Rename history folder in `~/.claude/projects/`, plus nested project
   folders (sub-projects, worktrees). If a destination folder already
   exists, merge into it (`merge_history_folder`, recursive for subfolders
   such as `memory/`; colliding files stay in the source with a warning)
4. Rewrite matching bounded path references inside session transcript `.jsonl`
   files (`rewrite_paths_in_session_jsonls`: backs up modified files under
   `TRANSCRIPT_BACKUP_DIR` first, skips non-matching files, and uses
   boundary-anchored two-pass `sed` for root/nested paths and `/projects/<encoded>/`
   references)
5. Update path references in `history.jsonl` (`update_history_paths`:
   exact path plus `OLD/` or `OLD\\` prefix)
6. Commit (`commit_history_plan`): discard `TRANSCRIPT_BACKUP_DIR`, remove
   directories emptied by merges and give staged folders that still hold
   colliding files their name back

Rollback (EXIT trap) restores `history.jsonl` from the backup, if one was
made, restores modified session transcripts (`restore_transcript_backups`), and
replays the journal in reverse. `--fix --from/--to` runs steps 1, 3, 4, 5 and
6 with the same journal and never touches the project folder. Automatic `--fix`
commits each fix before the next, so rollback covers only the fix in progress.

## History Folder Plan

- `build_history_plan` lists every `(source, destination)` folder pair before
  anything is changed (in `validate_move` for move, at the top of
  `execute_fix_explicit` for fix). Previews and execution use the same plan;
  automatic `--fix --dry-run` runs `execute_fix_explicit` for every single
  match, so it shows the same plan. `validate_history_plan` refuses, before
  any write, a plan with `PLAN_AMBIGUOUS` entries or with symlinked,
  non-directory (a regular file at the old root path enters the plan) and
  aliased (`-ef`) endpoints. `validate_move` never creates directories:
  `--parents` only sets `NEED_CREATE_PARENTS` and `execute_move` runs
  `mkdir -p` after validation and confirmation.
- `plan_has_source` / `plan_has_destination` compare folders with
  `same_history_folder`: equal names or existing names that are the same
  directory (`-ef`, case-insensitive filesystems). `apply_history_plan`
  decides which sources to stage before anything moves.
- The new root name is not skipped when scanning `<old>-*`: with
  `proj -> proj-sub` the old `proj/sub` folder is the new root's name and
  still has to move on to `proj-sub/sub`. The new path competes only when a
  `cwd` or index entry in that folder names it (bare existence on disk does
  not): then the folder is shared with the destination and the plan is
  refused (`PLAN_AMBIGUOUS`).
- A folder is nested only if a session `cwd` or a `history.jsonl` project
  lies strictly under the source path AND encodes to the folder's exact name.
  Always try `history.jsonl` too: older sessions without an updated `cwd` can
  still match via `history.jsonl`, while `rewrite_paths_in_session_jsonls`
  keeps `cwd` current across moves and fixes. A folder with no `history.jsonl`
  entry and no `cwd` cannot be matched automatically.
- If an evidence path outside both the old and the new path encodes to the
  same folder name and is a live project (on disk or in `history.jsonl`),
  the folder is shared. If `history.jsonl` also lists the nested path under
  the old path, the plan is refused (`PLAN_AMBIGUOUS`), since the index
  rewrite would move that entry without its folder; otherwise the folder is
  skipped with a warning. Stale outside cwd values of paths that no longer
  exist do not compete.
- Paths that share an encoding (`my_app` -> `my-app`) plan nothing and never
  merge a folder into itself (though a symlink or non-directory at the old root
  history path is still refused before writes).
- `apply_history_plan`: when a source is another pair's destination, phase A
  moves such sources to `.clamp-stage-$$-<i>` inside `$PROJECTS_DIR`, phase B
  renames or merges every folder into its destination.

## Rollback Journal

- Every `mv` of a move or fix goes through `journal_mv`, which appends to
  `RB_OP`/`RB_SRC`/`RB_DST` in execution order. `rollback_journal` replays
  it from the last entry to the first.
- Merges never `rmdir` mid-migration; emptied directories go to
  `DEFERRED_RMDIRS` and are removed in `commit_history_plan`, so rollback
  finds every original directory with its own mode.
- A failed undo step (missing path, occupied original path, failed `mv`) is
  logged and counted in `ROLLBACK_ERRORS`; cleanup then prints
  `Rollback incomplete (N error(s))` instead of `Rollback complete`.
- `history.jsonl` and session files hold JSON strings (`\\` and `\"`). Every
  lookup or rewrite of a path uses `json_escape_string` first (then
  `escape_sed_pattern` on the left side and `escape_sed_replacement` (`\`,
  `&`, `|`) on the right side of `sed`, or `count_history_entries` for
  `grep -F` counts). Values read back (`json_field_values`) go through
  `json_unescape_stream` before they are compared with disk paths or
  encoded. The escape helpers use `sed`, not `${var//}`, so bash 3.2 and 5.2
  agree.

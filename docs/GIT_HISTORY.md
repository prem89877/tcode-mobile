# Part 13: commit, diff, history and safe reset

## APIs (`lib/services/git/git_history.dart`, `GitHistoryEngine`)

| API | Does |
| --- | --- |
| `identity` / `setIdentity` | `user.name` and `user.email` in `.git/config` only |
| `commit` | Commits what is staged |
| `diff(staged: true)` | HEAD to index, with rename detection |
| `diff(staged: false)` | Index to work tree, untracked files included |
| `log(skip, limit)` | Up to 100 commits, with parents and changed files |
| `show` | One commit and its diff against the first parent |
| `resetPreview` / `reset` | Soft, mixed and hard |

Models: `GitDiff`, `GitFileDiff`, `GitDiffHunk`, `GitDiffLine`,
`GitChangedFile`, `GitCommitInfo`, `GitLogPage`, `GitCommitDetails`,
`GitResetPreview`.

## Reset safeguards

- A hard reset needs the token of a preview. If HEAD, the target or a changed
  file differs since, it is refused.
- It is refused while it would overwrite a file that is not in the index.
- Resets are refused during a merge, rebase and the like, and with conflicts.
- The old HEAD is kept at `refs/tcode/backup/<time>`. This does not keep
  uncommitted changes.
- `runGitReset` shows the consequences, asks for a ticked box for a hard reset,
  and refuses one while editor tabs are unsaved.

## Limits and unsupported features

- Files over 1 MiB are marked `tooLarge`; 200 files and 5000 lines per diff;
  2000 characters per line; 50 changed files per log entry.
- No amend, hunk staging, submodule diffs, symbolic link diffs, combined merge
  diffs, or rename detection between index and work tree.
- Line endings are shown as stored; `.gitattributes` conversions are not applied.

## Not yet wired

No history or diff screen exists yet, so nothing in the command palette calls
these APIs.

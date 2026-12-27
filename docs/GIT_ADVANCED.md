# Stash, revert, cherry-pick and reset

Code: `JGitAdvanced.kt`, `lib/services/git/git_advanced.dart`,
`git_advanced_screen.dart`. Entry: **Source Control → repository sheet → Stash** or **Advanced**.
Conflicts use the workflow in [GIT_CONFLICTS.md](GIT_CONFLICTS.md).

## Status

| Operation | Status |
|---|---|
| Stash create, list, files, apply, pop, drop | Implemented |
| Stash untracked files | Implemented, off by default. Ignored files are never included |
| Revert | Implemented for commits with one parent |
| Cherry-pick | Implemented for commits with one parent; keeps the author |
| Reset soft, mixed, hard | Implemented earlier (see [GIT_HISTORY.md](GIT_HISTORY.md)) |
| Reset merge and keep, interactive rebase | Not supported by JGit 5.13 or not offered |

## Safety rules

- Every operation needs no other operation in progress and no conflicts.
- Apply, pop, revert and cherry-pick also need no uncommitted changes, and are
  refused if an untracked file stands where they would write.
- Pop keeps the stash when there are conflicts. Drop it yourself afterwards.
- Revert and cherry-pick ask first, then commit. After conflicts, resolve and
  press **Commit**. A result without changes cannot be committed; abort it.
- Abort is refused if files the operation did not touch have changed.
- Git records no state for a stash conflict. The app notes the stash in
  `.git/tcode-stash-apply`, which is what Abort reads.

## Limitations

- The commit list holds the newest 100 commits of local and remote branches.
- One commit at a time; no ranges.
- The revert message is JGit's and cannot be edited unless it conflicts.
- A stash applies to the work tree; the staged/unstaged split may not be kept.

## Manual device test

1. Change a file, stash it, check the file is back, then pop.
2. Cherry-pick a commit from another branch.
3. Revert it.
4. Make a conflicting cherry-pick, abort it, repeat, resolve and commit.

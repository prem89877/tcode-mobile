# Resolving merge conflicts

Code: `JGitConflicts.kt`, `lib/services/git/git_conflict.dart`,
`git_conflicts_screen.dart`. Builds on [GIT_MERGE.md](GIT_MERGE.md).

## Flow

Branches screen → "Resolve conflicts" on the merge banner → pick a file.

- **Compare:** base, ours and theirs, stacked, read from index stages 1, 2, 3.
  Conflict markers are never parsed. Reading changes nothing.
- **Edit in editor:** opens the working file in the normal editor. Save, then
  return to the list and mark it resolved.
- **Use ours / Use theirs:** JGit stage checkout, then add. A side that deleted
  the file removes it. Always confirmed. Offered only during a merge, where ours
  is HEAD and theirs is the merged branch.
- **Mark resolved:** stages the file as it is on disk.
- **Commit / Abort:** on the banner. Commit is disabled while paths are unmerged,
  and the engine refuses it too.

## Limitations

- JGit 5.13 does not detect renames while merging. Rename against edit shows as
  delete/modify on the old path, with the new path added separately.
- Binary files: no preview; take a side.
- Text over 256 KiB is not previewed.
- Symbolic links and submodules cannot be resolved in the app.
- Folder-against-file conflicts have no dedicated workflow.
- Stash, revert and cherry-pick conflicts are not handled yet (Part 18).

## Manual device test

1. Make two branches that change the same line, then merge one into the other.
2. Open "Resolve conflicts" and check the three versions.
3. Edit in editor, save, reopen the list, mark resolved, commit the merge.
4. Repeat with "Use theirs", and once with "Abort merge".

# Merging

Code: `JGitMerge.kt`, `lib/services/git/git_merge.dart`, the branches screen.

## Strategies

JGit's recursive strategy. A local branch or a remote-tracking branch is merged
into the current branch.

| Mode | Behaviour |
| --- | --- |
| `auto` | Fast-forward when possible, otherwise a true merge |
| `fastForwardOnly` | Refused (`GitDivergedFailure`) if a true merge is needed |
| `noFastForward` | Always a true merge |

The UI offers `auto` and `noFastForward`. Squash, octopus, other strategies,
detached HEAD and unrelated histories are not supported.

**A merge never commits.** A true merge leaves `MERGE_HEAD` and `MERGE_MSG`;
`GitHistoryEngine.commit` concludes it with both parents, using the identity
saved in the repository. A fast-forward has nothing to commit.

Pull is separate (see GIT_SYNC.md): it still refuses a conflicting merge.

## Before a merge

Refused, with nothing changed, when:

- a merge, rebase, cherry-pick or revert is in progress
- `.git/index.lock` exists
- there are staged or unstaged changes, or conflicts
- an untracked or ignored file would be overwritten

Merges run on the single local Git thread. Cancel works until the merge starts
writing files; after that it finishes.

## Results and state

`GitMergeResult.outcome`: `completed` (`fastForward` tells which kind),
`conflicts`, `upToDate`, `aborted`, `failed` (`reason`). Refusals are typed
failures, not results.

`GitMergeState`: `state` (clean, merging, rebasing, ...), `branch`, `head`,
`mergeHead`, `message`, `conflicts`, `isValid`, `canCommit`. It is read from the
repository every time, so it survives an app restart. `isValid` is false when
`MERGE_HEAD` cannot be used.

## Abort

JGit has no `merge --abort`. Abort is a hard reset to HEAD, which also clears
the merge state, allowed only when every changed file is one the merge could
have touched (differs between the merge base and `MERGE_HEAD`). Otherwise it is
refused, so edits elsewhere are kept. Edits to merged or conflicted files,
resolutions included, are discarded after confirmation. Untracked files stay.

If the app is killed while files are being written, before `MERGE_HEAD` exists,
the repository shows ordinary uncommitted changes (and possibly `index.lock`).
Nothing is cleaned up automatically.

## Contract for Part 17 (conflict editor)

1. Entry: `gitMergeServiceProvider.state(path)`; open the editor when
   `isMerging && isValid`, one item per path in `conflicts`.
2. The work tree file holds the conflict markers. `GitStatus.conflicts` gives
   each path's `GitConflictType` (including deletions).
3. Edit the work tree file, then `GitEngine.stage(path, [file])` to mark it
   resolved (staging a deleted file records the deletion).
4. Read `state` again. When `canCommit`, call
   `gitHistoryEngineProvider.commit(path, message)`.
5. To give up: `abort(path)`.

Not provided yet: reading the base/ours/theirs blobs of a conflicted path, and
"take ours/theirs". Part 17 adds those in the engine; never edit `.git` by hand.

## Tests

- `test/services/git/channel_git_merge_test.dart`: channel contract.
- `integration_test/git_merge_test.dart`: real repositories on an emulator
  (fast-forward, up to date, three-way, conflicts, abort, dirty tree, lock,
  damaged `MERGE_HEAD`, remote-tracking branch).

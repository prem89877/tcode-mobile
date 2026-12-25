# Fetch, pull and push (Part 14)

## Pull policy
Fetch first, then:
- Remote has nothing new: nothing happens.
- Only the remote has new commits: fast-forward.
- Both have new commits: rejected as diverged. A merge commit is made only
  after the user confirms, and only if an in-memory merge has no conflicts.
- Never rebase, reset or stash.

Refused with the branch and files unchanged: uncommitted changes, untracked or
ignored files that would be overwritten, unsaved editor tabs, detached HEAD, a
merge or rebase in progress. The fetch may still have updated remote-tracking
refs.

## Push and force policy
One branch per push: the current one, or a chosen one to a chosen name. There
is no force push and no remote branch deletion; refspec syntax is rejected.
A branch without an upstream starts tracking where it was pushed.

## Credential flow
The token is read from secure storage when the operation starts, sent only to
the remote's host over HTTPS, wiped afterwards, and never written to a URL or
config. Messages have `user:token@` removed.

## Serialization
Network work runs on one thread. The step of a pull that changes the branch
and work tree runs on the thread used by stage, commit and reset.

## Tests
- `integration_test/git_sync_test.dart` (bare repositories on the device):
  push, fetch, fast-forward, divergence, rejected push, merge, conflict, dirty
  and untracked protection, new remote branch, deleted branch and repository.
- `integration_test/git_remote_test.dart`: sign-in failures over HTTP.
- `test/services/git/channel_git_sync_test.dart`: typed errors, cancel before
  start, upstream handling.

## Limitations
- HTTPS only; no SSH.
- Protected branches are recognised from the server's message. This is not
  tested against a real server.
- Cancel stops the download. Once the work tree is being updated it finishes.
- No conflict resolution, rebase, shallow or submodule support.
- Fetch does not prune deleted remote branches.
- There is no history screen yet; status, branch and files are refreshed.

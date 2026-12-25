# Branches and tracking (Part 15)

Open **Git branches** from the command palette. All operations work on real
refs through JGit (`JGitBranches.kt`).

## Operations
- List local branches (with upstream and ahead/behind as of the last fetch)
  and remote-tracking branches. A detached HEAD is shown as such.
- Create from HEAD or a chosen commit, switch, rename, delete.
- Set or remove an upstream; check out a remote branch as a tracking branch.
- Push (a new branch starts tracking), pull the current branch, or
  fast-forward another branch from its upstream.
- Fetch and prune: drops tracking refs for branches gone on the remote.

## Safety
- A switch is refused when it would overwrite a changed, untracked or ignored
  file. Other uncommitted changes are carried over only after asking.
- Unsaved editor tabs block switching and pulling.
- The current branch cannot be deleted. An unmerged branch needs the commit
  that was shown to be confirmed.
- A backup ref under `refs/tcode/backup/` keeps the commits of a force-deleted
  branch, and of a detached HEAD left by switching.
- Changes to branches run on the one local Git thread. Branches are not
  renamed, deleted or switched during a merge or rebase.
- Names follow Git's ref rules. Renames that differ only in case are refused.

## Not supported
Deleting or renaming branches on the remote, force push, rebase, stash, and
merging one local branch into another.

## Tests
- `test/features/git/git_branches_screen_test.dart`
- `integration_test/git_branch_test.dart` (emulator, `git-spike.yml`)

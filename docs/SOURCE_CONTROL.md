# Source Control

Side drawer, **Source Control** tab (also in the command palette). It uses the
JGit engine (GIT_ENGINE.md, which also covers the license and storage limits).

The tab has **Changes** and **History**. Changed and new files are staged
automatically; conflicted files and files you unstaged by hand are left alone
until the app restarts.

The **...** button or the branch chip opens the repository sheet: Commit All,
Fetch, Pull, Push, Branches & Merge, Stash, Checkout Commit, Create Pull/Merge
Request, Git Credentials, Provider (remotes), Advanced, Terminal and Revert All.
Fetch, Pull, Push and pull requests are absent where the build has no network.
The explorer long-press menu still offers a pull request for a downloaded
folder inside the workspace, or for any folder of a multi-folder workspace:
Source Control only covers the folder of the active file.

**Checkout Commit** detaches HEAD. **Revert All** puts tracked files back to the
last commit and keeps new files.

Not included: hunk staging.

## Manual Android check
1. Open a repository, edit and save a file; it appears under Changes.
2. Open its diff, stage it, commit; it appears in History.
3. Fetch, pull and push against a test repository with test credentials.
4. Make a merge conflict; resolve it and commit the merge.
5. Stash, edit, apply; revert and cherry-pick a commit.
6. Turn the network off and push; the error should be readable.

## Credentials
HTTPS tokens are added under Settings, Accounts, and kept with the Android
Keystore. Remote URLs must not contain them (GIT_ENGINE.md).

## Build and test
`flutter pub get`, `flutter analyze`, `flutter test`,
`flutter build apk --flavor full --debug`, which writes
`build/app/outputs/flutter-apk/app-full-debug.apk`. The device tests are
`integration_test/git_*_test.dart`; `git_e2e_test.dart` covers whole flows.

# Source Control

Command palette: **Source Control**. It uses the JGit engine (GIT_ENGINE.md,
which also covers the license and storage limits).

Stage or unstage files (one or all), open a diff, commit, browse history, and
reach branches (pull, push, stash, revert, cherry-pick), remotes (fetch),
conflicts and the terminal (TERMINAL.md).

Not included: hunk staging, and progress or cancel on this screen (network
actions stay on the branch and remote screens).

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

# Local Git: analysis, engine choice and feasibility spike (Part 8 of 20)

Checked December 2026 against `main` at `0180fb5`. This part adds the
foundation only: no screen, button or command uses it yet.

## 1. What exists today

| Concern | Source |
|---|---|
| File access | `lib/services/filesystem/file_system_provider.dart`; `io/io_file_system_provider.dart`, `io/saf_file_system_provider.dart`, `web/web_file_system_provider.dart`; chosen by `provider_factory.dart` |
| Workspace roots | `lib/data/models/workspace.dart` (`providerScheme` + opaque `rootId`), reopened by `services/filesystem/root_resolver.dart` |
| Platform channel | `android/.../SafPlugin.kt` (`dev.tcode.mobile/saf`), registered in `MainActivity.kt` |
| Background work | Dart isolates (`filesystem/io/io_bulk_worker.dart`), `services/filesystem/cancellation.dart` |
| Errors | `lib/core/errors/failures.dart` (sealed `AppFailure`) |
| Commands and navigation | `services/commands/command_registry.dart`, `features/commands/application/shell_commands.dart`, `features/shell/presentation/` |
| Dependency injection | `lib/app/providers.dart`, `lib/app/bootstrap.dart` |
| Tokens | `lib/data/repositories/credentials_repository.dart` (Android Keystore) |
| GitHub / GitLab | `lib/services/git_host/`, `features/change_request/`, `features/repo/` |
| Android build | `android/app/build.gradle.kts`: flavours `play` (no permissions) and `full` (network) |

### GitHub and GitLab: REST only

No existing code runs a Git operation.

| Operation | How it is done |
|---|---|
| Download a repository | REST: resolve the branch to a SHA, then fetch the archive (`zipball`, `repository/archive.zip`) |
| Detect changes | Local blob ids (`git_blob_sha.dart`) compared with the host's tree |
| Open a pull request | GitHub REST: blobs, tree, commit, ref, pull |
| Open a merge request | GitLab REST: one `repository/commits` call, then the merge request |

A downloaded folder has `.tcode/`, not `.git/`. None of these files changed.
The two systems coexist: the engine keeps `.tcode/` out of commits through
`.git/info/exclude`.

## 2. Engine comparison

| | JGit 5.13.5 | JGit 7.8.1 / 8.0 | git2dart 0.5.6 (libgit2) | Bundled `git` binary |
|---|---|---|---|---|
| Runs on Android 8.0+ | Yes (tested on API 26) | 7.8.1: no, crashes below API 33 (tested). 8.0: needs Java 25 | Ships Android libraries; not run here | Binaries must be packaged as native libraries |
| ABIs | All (bytecode) | All | armeabi-v7a, arm64-v8a, x86, x86_64 | One build per ABI, maintained by us |
| Licence | EDL 1.0 (BSD-3-Clause) | EDL 1.0 | Wrapper MIT; libgit2 GPLv2 with linking exception; OpenSSL, libssh2 | GPLv2 |
| Maintenance | Old line, last release Aug 2025 | Current | Active, one publisher, pre-1.0 | Active upstream; packaging is ours |
| Shallow clone | No | Yes | libgit2 supports it | Yes |
| TLS | Android's own stack and trust store | Same | Bundles OpenSSL 3.0.15 and a CA file we would have to keep patched | Bundled |
| Progress and cancel | `ProgressMonitor` | Same | Native callbacks over FFI | Parse process output |
| Flutter integration | Method channel | Same | Dart FFI | Process plus parsing |
| Added native code | None | None | About 5 MB (armv7) to 6.7 MB (arm64) uncompressed per ABI | Several MB per ABI |

A native binary also cannot simply be downloaded or unpacked and run: apps
targeting Android 10+ may not execute files from their writable directory.

## 3. Decision: JGit 5.13.5

`org.eclipse.jgit:org.eclipse.jgit:5.13.5.202508271544-r`

- It is the newest line that runs on Android 8 to 12. 6.10.1 and 7.8.1 both
  reference `InputStream.readNBytes`. 7.8.1 was tried and failed on an API 26
  emulator with `NoSuchMethodError`; core library desugaring does not provide
  that method.
- It contains the fixes for CVE-2023-4759 (5.13.3) and CVE-2025-4949 (5.13.4).
- No native libraries, no bundled TLS, no change to the ABI splits.

**The cost, stated plainly:** 5.13 is a maintenance line. It gets no features,
and a future security fix is not guaranteed.

Rejected:

- **JGit 6.x, 7.x, 8.x**: would drop Android 8 to 12, or need a newer Java.
- **git2dart / libgit2**: viable, and the fallback. Rejected for now because it
  adds a bundled OpenSSL and CA list to keep patched, a young wrapper, and FFI
  work on the UI side. It does ship armeabi-v7a.
- **Native git**: cross-compiling and patching it for every ABI, output
  parsing, hooks and helper processes.

Revisit if shallow clone is required, or if a security fix does not reach 5.13.
The boundary below is what makes that a contained change.

## 4. Storage strategy

| Root (`providerScheme`) | Git can run | Why |
|---|---|---|
| `io` (app Projects folder) | Directly | A real directory with atomic rename and locks |
| `saf` | Not directly | `content://` URIs are not paths. JGit needs `java.io.File` |
| `web-fsa` | No | No engine on the web |

`resolveGitWorktree` (`lib/services/git/git_worktree.dart`) encodes this table.
It never converts a URI into a guessed `/storage/...` path.

**SAF folders (not implemented).** The plan is an explicit "Make a local Git
copy" action that copies into the Projects folder, with sync back only when the
user asks. Risks that the implementation must handle:

- Two copies drift. Never sync automatically; show what will be overwritten and
  compare hashes before writing back.
- A copy back that fails halfway leaves a mixed folder. Write through temporary
  names and report every file that failed.
- SAF keeps no executable bits or symlinks, and some providers ignore case.
- `.git` should stay in the local copy only.
- Uninstalling the app deletes app-private copies, including unpushed commits.

The `full` flavour's "All files access" could give a real path for some shared
folders. That needs its own design and test; this part does not rely on it.

## 5. Boundary and data flow

```
feature code (later parts)
  -> resolveGitWorktree(root)                 which folder, if any
  -> GitEngine                                lib/services/git/git_engine.dart
     -> ChannelGitEngine                      PlatformException -> AppFailure
        -> "dev.tcode.mobile/git"
           -> GitPlugin.kt                    one background thread
              -> JGitRepository.kt            the only file that imports JGit
```

Operations now: `init`, `status`, `commitAll`. Models: `GitStatus`,
`GitCommit`, `GitIdentity`.

| Channel code | Failure |
|---|---|
| `notARepository` | `NotARepositoryFailure` (new) |
| `nothingToCommit` | `NothingToCommitFailure` (new) |
| `conflict` | `MergeConflictFailure` (new) |
| `locked` | `RepositoryLockedFailure` (new) |
| `alreadyExists`, `permission`, `invalidPath`, `unsupported` | existing types |
| anything else | `UnknownFailure` |

Reused: `AppFailure`, `WorkspaceRoot`, and later `CancellationToken`,
`ProgressCallback`, `CredentialsRepository`, the command registry and the diff
view. New: `lib/services/git/` and the two Kotlin files.

Safety settings in the engine: only the repository's own config is read (no
system or user config), hooks are disabled, automatic garbage collection is
off, repositories with `filter.*` config are refused, linked worktrees and
`.git` files are refused, and parent folders are never searched for `.git`.

## 6. Background work, cancellation, progress, large repositories

Proposed for the parts that add long operations; **none of this is built**.

- Each long call gets an operation id. Progress arrives on an `EventChannel`,
  and `cancel(id)` sets a flag that the `ProgressMonitor` reports through
  `isCancelled()`. `CancellationToken` drives it from Dart.
- Clone, fetch and push accept a monitor. `add` and `commit` cannot be assumed
  to stop part way, so the UI must not offer a cancel that does nothing.
- A cancelled clone deletes its partial folder.
- Android may kill a backgrounded app. Long transfers need a foreground service,
  and startup must report stale `.lock` files without deleting them blindly.
- `status` walks the whole tree. Time and memory on large repositories have not
  been measured. Measure before adding clone, and set `WindowCache` limits.

## 7. Authentication (design only)

**HTTPS with a token.** Only the `full` flavour has network access.

1. Dart reads the token from `CredentialsRepository` when the operation starts.
2. It is passed as a channel argument for that call only.
3. Kotlin supplies it through a JGit `CredentialsProvider` that answers only for
   the expected host, then clears the `char[]`.
4. It never goes into a remote URL, `.git/config`, preferences, logs or a
   failure message. Redirects to another host must get no credential, matching
   the rule in `http_transport.dart`. This needs its own test.

A Dart `String` and the channel buffer cannot be wiped, so the token stays in
memory until garbage collection.

**SSH: assessed, not feasible as a small addition.** JGit needs a separate SSH
module (JSch or Apache MINA sshd). The app would also need key generation or
import, Keystore-protected key storage, passphrases and `known_hosts`
verification. None of the modules has been tried on Android here. HTTPS first.

## 8. Not supported

Clone, fetch, pull, push, branches, merge, rebase, log, diff, discard, partial
staging, shallow clone, submodules, linked worktrees, LFS, commit signing,
hooks, content filters, SSH, SAF folders, web, and Android 7.x (the app installs
there; the engine answers `unsupported`).

## 9. Risks

- JGit 5.13 is an old line (section 3).
- `commitAll` stages everything that is not ignored, secrets included. A UI must
  show the file list first.
- `status` writes `.tcode/` into `.git/info/exclude` when it is missing.
- R8 release builds compile with the keep rules, but Git has only been run on a
  **debug** build. Run it on a release build before any UI ships.
- Tested on x86_64 emulators only, not on a physical ARM phone.

## 10. Build changes

- `android/app/build.gradle.kts`: the JGit dependency.
- `android/app/proguard-rules.pro`: keep JGit; ignore classes Android lacks.
- `.github/workflows/git-spike.yml`: emulator test and release builds. It runs
  by hand or for `git-spike/**` branches.

## 11. Tests run

| Command | Result |
|---|---|
| `flutter analyze --no-fatal-infos` (Flutter 3.50.4) | Exit 0; infos only |
| `flutter test` (Flutter 3.50.4) | 876 passed |
| `flutter test integration_test/git_engine_test.dart --flavor full` on API 26 emulator (CI, Flutter 3.47.3) | 3 passed |
| Same on API 35 | 3 passed |
| `flutter build apk --release --split-per-abi`, `full` and `play` (CI) | Built |

Release APK sizes: armeabi-v7a 21.9 MB, arm64-v8a 24.0 MB, x86_64 25.6 MB.

To repeat the device check:

```bash
flutter test integration_test/git_engine_test.dart --flavor full -d <device>
```

## 12. Part 9: discovery and opening

Still no screen or command uses the engine.

```
feature code
  -> gitRepositoryServiceProvider          lib/app/providers.dart
     -> GitRepositoryService.lookUp(root)  SAF and web stop here
        -> GitEngine.discover(folder, boundary: root)
           -> GitPlugin.kt -> JGitRepository.discover
                              -> GitLocator.locate   path checks, plain files
                              -> FileRepositoryBuilder, Repository.exactRef,
                                 RevWalk.parseCommit, getRepositoryState,
                                 remote config
```

- **Range.** `.git` is looked for in the folder and its parents up to the
  workspace root. A repository above the opened root is not looked for, so it is
  reported as "no repository".
- **Result.** Found, none, or a typed failure. A damaged `.git` is a failure and
  does not fall through to a parent repository.
- **Read.** Work tree, Git directory, branch or detached HEAD, HEAD commit and
  its first line, operation in progress, remotes (URL user info removed).
  Discovery writes nothing.
- **Gitfile.** Followed when its target is inside the root. Linked worktrees
  (`commondir`) are refused: JGit 5.13 does not support them.
- **Refused.** Links leading outside the root (`.git`, its entries, refs,
  objects), `include` in the repository config, `core.worktree` elsewhere,
  object alternates, bare repositories. `status` and `commitAll` apply the same
  checks to `.git`.
- **Cancel and progress.** `discover` takes a `CancellationToken`; the channel
  has `cancel(id)`, and the engine checks it between steps. A single JGit call
  is not interrupted. Progress is the stage: locating, opening, reading.
- **Limits.** The checks happen before JGit opens the files; another program
  changing links in between is not guarded against. Links inside the work tree
  are not checked here.

New failures: `CorruptRepositoryFailure`, `OutsideWorkspaceFailure`.

## 13. Part 10: init, clone and worktree storage

**Where repositories live.** Clones and new repositories are folders in the
app's Projects folder (`io`), opened as ordinary workspaces, so the editor,
explorer and search work on them directly with the repository's own layout.

**Commands.** "Clone repository" (also on the welcome screen) and "Initialize
Git repository". Both use `lib/features/git/`.

**SAF folders.** Init offers a one-way copy into Projects. Nothing is written
back; use Export Complete Project to take files out. This replaces nothing in
the original folder. Uninstalling the app deletes app-private repositories.

**Clone.** HTTPS only (debug builds also accept a folder path, for tests). The
repository is built in `.tcode-clone-*` beside the destination and renamed into
place on success. Failure and cancel delete it; one left by a killed app is
removed by the next clone into the same folder. An existing non-empty
destination is refused. Full history and all branches' objects are fetched.

**Symbolic links** are checked out as plain files, so a repository cannot point
outside its folder.

**Large repositories.** Objects stay in packs on disk. The pack window cache is
16 MB, delta cache 8 MB, and files over 8 MB are streamed. Memory use on very
large repositories has not been measured on a phone.

**Credentials.** `GitCredentialSource` is the seam for Part 11; the default is
anonymous. The engine gives a credential only to the HTTPS host that was typed.
Part 11 (section 14) supplies and tests it.

**Errors.** `network`, `authRequired`, `repositoryNotFound`, `storageFull`,
`alreadyExists`, `invalidUrl` and `cancelled` map to typed failures.

**Cancel** is checked between objects and files. A blocked network read ends at
the 30 second timeout.

**Not supported.** Shallow and partial clone (JGit 5.13 has neither),
submodules, LFS, SSH, private repositories, choosing a branch, background
clone (there is no foreground service, so keep the app open).

**Permissions.** Unchanged. The `full` flavour already has network access; the
`play` flavour has none and does not offer clone.

## 14. Part 11: sign-ins and remotes

**Which token.** The personal access token saved under Settings, Accounts. The
app has no OAuth flow, so no OAuth token is involved. Git sends it as the HTTP
Basic password with the account's user name. GitHub needs "Contents" read and
write (fine-grained) or the `repo` scope (classic); changing files under
`.github/workflows` also needs the workflow permission. GitLab needs
`write_repository` or `api` to push. Scopes are not read in advance: the server
decides, and a refusal is reported.

**Storage.** Unchanged: `CredentialsRepository` over `flutter_secure_storage`
(Android Keystore). `AccountGitCredentials` reads it at the start of each
operation, only for `https://github.com` and `https://gitlab.com` on port 443.
Other hosts are contacted anonymously. Signed in, an account can be given a new
token ("Replace token") or signed out. Signing out deletes the local copy; the
token is revoked on the host's website.

**In the engine.** The token is a channel argument of one operation.
`GitAuth.HostCredentials` answers only for that HTTPS host, not for redirects
elsewhere, and clears its `char[]` afterwards. It is not written to addresses,
`.git/config`, logs or failure messages. Dart strings and channel buffers
cannot be wiped, so copies stay in memory until garbage collection.

**Remotes.** List, add, edit, rename and remove, with several remotes and a
separate push address each. Addresses must be `https://` without a sign-in,
query or fragment. A saved address that has a sign-in is shown redacted and
blocks fetch and push until edited. Extra addresses set by another program are
counted, and editing replaces them. `url.insteadOf` is refused, and the
repository's `http.*` settings are ignored.

**Fetch and push.** The default fetch remote is the upstream, then `origin`,
then the only remote. Push tries `branch.*.pushRemote` and `remote.pushDefault`
first. Fetch never merges. Push sends the current branch only, never by force,
and a branch with no upstream starts tracking where it was pushed.

**Failures.** `authRequired` (no token), `authRejected` (wrong, expired or
revoked), `authForbidden` (not enough access), `pushRejected`, and
`repositoryNotFound` (GitHub also answers this when a token cannot see a
private repository).

**SSH: not supported**, for the reasons in section 7.

**Tests.** `test/services/git/git_remote_test.dart` (fake engine and secure
store) and `integration_test/git_remote_test.dart` (emulator, a local HTTP
server with made-up tokens; debug builds allow plain HTTP to the device only).
No test signs in to the real GitHub or GitLab.

**Not supported.** Pull and merge, force push, pushing tags or other branches,
tokens for other hosts.

## 15. Part 12: status and staging

**Engine calls** (`JGitIndex.kt`): `status()`; `add()` twice, the second with
`setUpdate(true)` for deletions; `reset().addPath()`; `RenameDetector` over the
HEAD tree and the index.

**Semantics.** Each entry has a staged side (HEAD to index) and an unstaged
side (index to work tree). Renames and copies exist only on the staged side, as
in Git: before staging, a moved file is "deleted" plus "untracked". A copy is
only reported when its source was removed. Ignored files are not listed or
added; tracked files stay tracked even if a rule matches them. Paths are
literal, case-sensitive and relative to the repository.

**Conflicts.** Staging a conflicted file resolves it. Stage all skips
conflicted files. Unstage refuses them, and unstage all never resets without
paths, so a merge in progress is kept.

**Safety.** Index operations share one worker thread. Absolute paths, `..`,
`.git` and linked parents that leave the work tree are refused. No operation
writes to the work tree.

**Refresh.** `gitStatusProvider` scans while watched: after saves, explorer
changes and index operations, debounced by 400 ms. Changes made by other apps
in collapsed folders appear at the next refresh.

**Hunk staging: not supported.** JGit has no partial add. Building blobs from
patches by hand needs the diff viewer and careful line-ending handling.
`GitEngine.stagingCapabilities.hunkStaging` is false.

**Tests.** `test/services/git/git_status_test.dart` and, with real
repositories, `integration_test/git_status_test.dart`.

**Remaining.** The Source Control screen and the diff viewer.

# Changelog

Every release of Tcode Mobile, newest first. The format follows
[Keep a Changelog](https://keepachangelog.com), and versions follow
[semantic versioning](https://semver.org).

Write each change under **Unreleased** as you make it. A release moves those
lines under its own version number.

## [Unreleased]

### Added
- **Source Control** tab in a new side drawer (Projects, Files, Search, Source
  Control, Account): automatic staging, commit, history, and one repository
  sheet with sync, branches, stash, Checkout Commit and Revert All.
- Third-party notices for the Git engine (THIRD_PARTY_NOTICES.md).
- **Open terminal**: read-only commands in the project folder, without a
  shell or Git CLI (docs/TERMINAL.md).
- Stash (with optional untracked files), revert and cherry-pick, from Git
  branches.
- Resolve merge conflicts: compare base, ours and theirs, edit in the
  editor, take a side, and mark files resolved.
- **Git branches**, in the command palette: local and remote-tracking
  branches, switch, create (from HEAD or a commit), rename, delete, set or
  remove the upstream, check out a remote branch, push, pull and prune.
  Switching never overwrites local changes, the current branch cannot be
  deleted, and an unmerged branch is deleted only after a second confirmation.
- **Git status and staging** (engine only, no Source Control screen yet):
  typed status with staged and unstaged changes apart, renames, copies and
  conflicts; stage and unstage one file or all. Staging single hunks is not
  supported.
- **Git remotes**: list, add, edit, rename and remove remotes, choose the
  upstream and default push remote, fetch and push over HTTPS. Private GitHub
  and GitLab repositories use the token saved under Settings, Accounts, which
  can now be replaced without signing out first. SSH is not supported.
- **Clone repository**: copy a public HTTPS Git repository, history included,
  into the Projects folder, with progress and Cancel. A failed or cancelled
  clone leaves nothing behind. Not available in the Play build or on the web.
- **Initialize Git repository**: set up Git in a project folder or create a new
  one. A folder picked from the device can be copied into the app first.
- **Import ZIP**, in the explorer's More menu, the empty-space menu and a
  folder's menu. The archive's folder structure is recreated, missing folders
  included. Existing files are never replaced without asking (Replace, Keep
  Both, Skip or Cancel, with "apply to all"), unsafe paths are rejected,
  damaged archives change nothing, a failed or cancelled import is rolled back,
  and a summary is shown at the end.
- **Export Complete Project**, in the explorer's More menu and the command
  palette: the whole project folder as one ZIP. On Android you choose the
  folder and file name in the system save dialog; elsewhere it is shared like a
  folder export. Version history and downloaded caches (`.git`, `node_modules`,
  `.dart_tool`, `.gradle`) and the app's own `.tcode` folder are left out, and you are told when they are.
  Other hidden files are included. Progress is shown and can be cancelled, and
  you are asked before a ZIP with unreadable items is saved.

## [1.0.0] - 2026-09-24

First public release.

### Editing
- Syntax highlighting for 27 languages, code folding (by braces, and by
  indentation for Python and YAML), word completion, snippets, and find and
  replace with regex.
- Pinch to zoom, a row of coding keys above the keyboard, a selection toolbar,
  and a lock that makes a file read-only.

### Projects and files
- Open the Projects folder, any folder on the phone, or a downloaded
  repository.
- Explorer with undoable file operations, drag to move, and ZIP import and
  export.
- Tabs with preview, reorder and reopen closed.
- Recent folders and files.

### Finding things
- Command palette, go to file, go to line, outline, workspace search and
  replace, and Find in Folder.

### Running
- Run HTML pages and JavaScript with a console.
- Run Python with MicroPython.
- Markdown preview and JSON formatting.

### Safety
- Auto-save and hot exit.
- Local file history with compare and restore.
- A banner when a file changes on disk.

### GitHub and GitLab (standard edition)
- Download public repositories; with a token, private ones too.
- Create pull requests (GitHub) and merge requests (GitLab) from your changes.

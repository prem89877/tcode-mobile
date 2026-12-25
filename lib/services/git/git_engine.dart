/// The boundary between the app and whatever actually runs Git.
///
/// Features depend on this file only. No type here names a library, so the
/// engine behind it can change without touching a widget or a controller. See
/// docs/GIT_ENGINE.md.
///
/// Every [String] path is a real directory on this device, never a `content://`
/// URI: use `resolveGitWorktree` to find out whether a workspace root has one.
/// Failures are `AppFailure` subtypes.
library;

import 'package:flutter/foundation.dart';

/// Who a commit is recorded as. Never taken from a system Git config.
@immutable
class GitIdentity {
  const GitIdentity({required this.name, required this.email});

  final String name;
  final String email;
}

@immutable
class GitCommit {
  const GitCommit({required this.id, required this.message});

  /// The full 40-character object id.
  final String id;
  final String message;
}

/// How the work tree and index differ from the last commit. Paths are relative
/// to the repository root and use `/`.
@immutable
class GitStatus {
  const GitStatus({
    required this.branch,
    this.added = const <String>[],
    this.changed = const <String>[],
    this.modified = const <String>[],
    this.removed = const <String>[],
    this.missing = const <String>[],
    this.untracked = const <String>[],
    this.conflicting = const <String>[],
  });

  /// The branch name, or the commit id when HEAD is detached.
  final String branch;

  /// Staged: new files.
  final List<String> added;

  /// Staged: changed files.
  final List<String> changed;

  /// Not staged: changed files.
  final List<String> modified;

  /// Staged: deletions.
  final List<String> removed;

  /// Not staged: deletions.
  final List<String> missing;

  final List<String> untracked;

  final List<String> conflicting;

  bool get isClean =>
      added.isEmpty &&
      changed.isEmpty &&
      modified.isEmpty &&
      removed.isEmpty &&
      missing.isEmpty &&
      untracked.isEmpty &&
      conflicting.isEmpty;
}

/// Local repository operations. This is the feasibility-spike surface; later
/// parts extend it.
abstract interface class GitEngine {
  /// Makes [path] a new repository on branch `main`.
  Future<void> init(String path);

  Future<GitStatus> status(String path);

  /// Stages every change, deletions included, and commits it.
  Future<GitCommit> commitAll(
    String path, {
    required String message,
    required GitIdentity identity,
  });
}

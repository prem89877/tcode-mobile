/// Stash, revert and cherry-pick: models and the engine boundary.
/// See docs/GIT_ADVANCED.md.
library;

import 'package:flutter/foundation.dart';

@immutable
class GitCommitEntry {
  const GitCommitEntry({
    required this.id,
    required this.summary,
    required this.author,
    this.inHead = false,
    this.parents = 1,
  });

  final String id;
  final String summary;
  final String author;

  /// The current branch already has this commit.
  final bool inHead;
  final int parents;

  String get shortId => id.length > 7 ? id.substring(0, 7) : id;
}

enum GitOperationKind {
  none,
  cherryPick,
  revert,

  /// A stash apply or pop stopped with conflicts.
  stash,

  /// Unmerged paths left by something else.
  unmerged,

  /// A merge, rebase or other state handled elsewhere.
  other,
}

@immutable
class GitOperationState {
  const GitOperationState({
    this.kind = GitOperationKind.none,
    this.conflicts = const <String>[],
    this.message,
  });

  final GitOperationKind kind;
  final List<String> conflicts;

  /// The commit message the engine prepared.
  final String? message;

  bool get canContinue =>
      conflicts.isEmpty &&
      (kind == GitOperationKind.cherryPick || kind == GitOperationKind.revert);

  bool get canAbort =>
      kind == GitOperationKind.cherryPick ||
      kind == GitOperationKind.revert ||
      kind == GitOperationKind.stash;
}

enum GitApplyOutcome {
  completed,
  conflicts,

  /// The change is already there; nothing was committed.
  empty,
}

@immutable
class GitApplyResult {
  const GitApplyResult(this.outcome, [this.conflicts = const <String>[]]);

  final GitApplyOutcome outcome;
  final List<String> conflicts;
}

abstract interface class GitAdvancedEngine {
  /// Newest first. A stash is a commit.
  Future<List<GitCommitEntry>> stashList(String path);

  Future<List<String>> stashFiles(String path, String id);

  Future<void> stashCreate(
    String path, {
    String message = '',
    bool includeUntracked = false,
  });

  /// With [drop] the stash is removed only when it applies without conflicts.
  Future<GitApplyResult> stashApply(String path, String id, {bool drop = false});

  Future<void> stashDrop(String path, String id);

  /// Recent commits of every local and remote-tracking branch.
  Future<List<GitCommitEntry>> pickableCommits(String path);

  Future<GitApplyResult> revert(String path, String id);

  Future<GitApplyResult> cherryPick(String path, String id);

  Future<GitOperationState> operationState(String path);

  Future<void> abortOperation(String path);
}

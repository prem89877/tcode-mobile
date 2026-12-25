/// Branch merges and the merge-in-progress state: models, the engine boundary
/// and the service features call. See docs/GIT_MERGE.md.
library;

import 'package:flutter/foundation.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';
import 'package:pocket_code/services/git/git_engine.dart';

enum GitMergeMode {
  /// Fast-forward when possible, otherwise a true merge.
  auto,

  /// Refused with `GitDivergedFailure` when a true merge would be needed.
  fastForwardOnly,

  /// Always a true merge, so there is a merge commit to make.
  noFastForward,
}

enum GitMergeOutcome { completed, conflicts, upToDate, aborted, failed }

@immutable
class GitMergeResult {
  const GitMergeResult({
    required this.outcome,
    this.head,
    this.fastForward = false,
    this.conflicts = const <String>[],
    this.reason,
  });

  final GitMergeOutcome outcome;

  /// The commit HEAD points at afterwards.
  final String? head;

  /// HEAD moved to the other branch; there is nothing to commit.
  final bool fastForward;

  /// Repository-relative paths, only with [GitMergeOutcome.conflicts].
  final List<String> conflicts;

  /// Only with [GitMergeOutcome.failed].
  final String? reason;

  /// A true merge without conflicts that still has to be committed.
  bool get needsCommit =>
      outcome == GitMergeOutcome.completed && !fastForward;
}

@immutable
class GitMergeState {
  const GitMergeState({
    required this.state,
    this.branch,
    this.head,
    this.mergeHead,
    this.message,
    this.conflicts = const <String>[],
    this.isValid = true,
  });

  final GitRepositoryState state;
  final String? branch;
  final String? head;

  /// The commit being merged in, while [isMerging].
  final String? mergeHead;

  /// The commit message the engine prepared for the merge.
  final String? message;

  /// Paths still unresolved.
  final List<String> conflicts;

  /// False when the repository says it is merging but `MERGE_HEAD` is unusable.
  /// Only aborting is offered then.
  final bool isValid;

  bool get isMerging => state == GitRepositoryState.merging;

  /// Everything is resolved and the merge can be committed.
  bool get canCommit => isMerging && isValid && conflicts.isEmpty;
}

abstract interface class GitMergeEngine {
  /// Merges [ref] (`refs/heads/x` or `refs/remotes/origin/x`) into the current
  /// branch. Never commits. Cancelling works until the merge starts changing
  /// files.
  Future<GitMergeResult> merge(
    String path,
    String ref, {
    GitMergeMode mode = GitMergeMode.auto,
    CancellationToken? cancellation,
  });

  Future<GitMergeState> mergeState(String path);

  /// Throws `GitDirtyWorktreeFailure` when changes made outside the merge would
  /// be lost.
  Future<GitMergeResult> abortMerge(String path);
}

class GitMergeService {
  const GitMergeService(this._engine);

  final GitMergeEngine _engine;

  Future<GitMergeResult> mergeLocal(
    String path,
    String branch, {
    GitMergeMode mode = GitMergeMode.auto,
    CancellationToken? cancellation,
  }) =>
      _engine.merge(path, 'refs/heads/$branch',
          mode: mode, cancellation: cancellation);

  /// [name] is `origin/topic`. Fetch first to merge what the remote has now.
  Future<GitMergeResult> mergeRemote(
    String path,
    String name, {
    GitMergeMode mode = GitMergeMode.auto,
    CancellationToken? cancellation,
  }) =>
      _engine.merge(path, 'refs/remotes/$name',
          mode: mode, cancellation: cancellation);

  Future<GitMergeState> state(String path) => _engine.mergeState(path);

  Future<GitMergeResult> abort(String path) => _engine.abortMerge(path);
}

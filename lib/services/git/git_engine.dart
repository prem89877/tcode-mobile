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
import 'package:pocket_code/services/filesystem/cancellation.dart';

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

/// What the repository is in the middle of.
enum GitRepositoryState {
  /// Nothing in progress.
  clean,
  merging,
  rebasing,
  cherryPicking,
  reverting,
  bisecting,
  applyingPatches,
}

/// A configured remote. Credentials embedded in a URL are removed before it
/// gets here.
@immutable
class GitRemote {
  const GitRemote({required this.name, this.url, this.pushUrl});

  final String name;
  final String? url;

  /// Only set when pushing uses a different address from fetching.
  final String? pushUrl;
}

/// Where a repository is. Both paths are canonical (symbolic links resolved).
@immutable
class GitRepositoryIdentity {
  const GitRepositoryIdentity({required this.workTree, required this.gitDir});

  final String workTree;

  /// Usually `<workTree>/.git`; elsewhere when `.git` is a gitfile.
  final String gitDir;

  @override
  bool operator ==(Object other) =>
      other is GitRepositoryIdentity &&
      other.workTree == workTree &&
      other.gitDir == gitDir;

  @override
  int get hashCode => Object.hash(workTree, gitDir);
}

/// What was read when a repository was opened.
@immutable
class GitRepositoryInfo {
  const GitRepositoryInfo({
    required this.identity,
    required this.state,
    this.branch,
    this.headCommit,
    this.headSummary,
    this.remotes = const <GitRemote>[],
  });

  final GitRepositoryIdentity identity;
  final GitRepositoryState state;

  /// The current branch, or null when HEAD is detached.
  final String? branch;

  /// The 40-character id HEAD points at, or null before the first commit.
  final String? headCommit;

  /// The first line of that commit's message.
  final String? headSummary;

  final List<GitRemote> remotes;

  bool get isDetached => branch == null;

  bool get hasCommits => headCommit != null;
}

/// The result of looking for a repository. Finding none is a normal answer, not
/// a failure; a damaged or unreadable one is a failure.
@immutable
sealed class GitDiscovery {
  const GitDiscovery();
}

final class GitRepositoryFound extends GitDiscovery {
  const GitRepositoryFound(this.repository);

  final GitRepositoryInfo repository;
}

final class GitNoRepository extends GitDiscovery {
  const GitNoRepository();
}

/// The steps of opening a repository, in order.
enum GitStage { locating, opening, reading }

@immutable
class GitProgress {
  const GitProgress(this.stage);

  final GitStage stage;
}

typedef GitProgressCallback = void Function(GitProgress progress);

/// Local repository operations. Later parts extend it.
abstract interface class GitEngine {
  /// Makes [path] a new repository on branch `main`.
  Future<void> init(String path);

  /// Opens the repository that holds [folder], if there is one.
  ///
  /// Looks in [folder] and its parents, never above [boundary]. A repository
  /// that reaches outside [boundary] is refused. Writes nothing.
  Future<GitDiscovery> discover(
    String folder, {
    required String boundary,
    CancellationToken? cancellation,
    GitProgressCallback? onProgress,
  });

  Future<GitStatus> status(String path);

  /// Adds [files] (repository-relative, literal paths) to the index, deletions
  /// included. Staging a conflicted file marks it resolved.
  Future<void> stage(String path, List<String> files);

  /// Puts the HEAD version of [files] back in the index. The work tree is not
  /// touched. Conflicted files are refused.
  Future<void> unstage(String path, List<String> files);

  /// Stages every change except conflicted files.
  Future<void> stageAll(String path);

  Future<void> unstageAll(String path);

  /// What this engine can stage.
  GitStagingCapabilities get stagingCapabilities;

  /// Stages every change, deletions included, and commits it.
  Future<GitCommit> commitAll(
    String path, {
    required String message,
    required GitIdentity identity,
  });
}

enum GitChangeType { added, modified, deleted, renamed, copied, untracked }

/// The names follow JGit's `StageState`.
enum GitConflictType {
  bothDeleted,
  addedByUs,
  deletedByThem,
  addedByThem,
  deletedByUs,
  bothAdded,
  bothModified,
}

/// One path of the status, with its index side and work tree side kept apart.
@immutable
class GitFileChange {
  const GitFileChange({
    required this.path,
    this.oldPath,
    this.staged,
    this.unstaged,
    this.conflict,
  });

  final String path;

  /// The source of a staged rename or copy.
  final String? oldPath;

  /// HEAD to index.
  final GitChangeType? staged;

  /// Index to work tree.
  final GitChangeType? unstaged;

  final GitConflictType? conflict;

  bool get isConflicted => conflict != null;
}

@immutable
class GitStagingCapabilities {
  const GitStagingCapabilities({
    required this.hunkStaging,
    this.hunkStagingReason,
  });

  /// When false, the UI must not offer to stage part of a file.
  final bool hunkStaging;
  final String? hunkStagingReason;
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
    this.entries = const <GitFileChange>[],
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

  /// One typed entry per changed path, sorted by path. Ignored files are not
  /// listed.
  final List<GitFileChange> entries;

  List<GitFileChange> get stagedChanges => <GitFileChange>[
        for (final GitFileChange c in entries)
          if (c.staged != null) c,
      ];

  List<GitFileChange> get unstagedChanges => <GitFileChange>[
        for (final GitFileChange c in entries)
          if (c.unstaged != null) c,
      ];

  List<GitFileChange> get conflicts => <GitFileChange>[
        for (final GitFileChange c in entries)
          if (c.isConflicted) c,
      ];

  bool get isClean =>
      added.isEmpty &&
      changed.isEmpty &&
      modified.isEmpty &&
      removed.isEmpty &&
      missing.isEmpty &&
      untracked.isEmpty &&
      conflicting.isEmpty;
}

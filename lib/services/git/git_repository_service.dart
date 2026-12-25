/// Opens the Git repository of an open workspace folder.
///
/// This is what features call. It decides from the workspace root whether the
/// engine may run at all, and keeps every lookup inside that root.
library;

import 'package:flutter/foundation.dart';
import 'package:pocket_code/data/models/workspace.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';
import 'package:pocket_code/services/git/git_engine.dart';
import 'package:pocket_code/services/git/git_worktree.dart';

@immutable
sealed class GitProjectLookup {
  const GitProjectLookup();
}

final class GitProjectRepository extends GitProjectLookup {
  const GitProjectRepository(this.repository);

  final GitRepositoryInfo repository;
}

final class GitProjectWithoutRepository extends GitProjectLookup {
  const GitProjectWithoutRepository();
}

/// Git cannot look at this kind of folder, so whether it holds a repository is
/// not known.
final class GitProjectUnsupported extends GitProjectLookup {
  const GitProjectUnsupported(this.reason, {this.needsLocalCopy = false});

  final String reason;
  final bool needsLocalCopy;
}

class GitRepositoryService {
  const GitRepositoryService(this._engine);

  final GitEngine _engine;

  /// Looks for the repository holding [folder], a path inside [root]; the root
  /// itself when [folder] is null. Nothing above [root] is looked at.
  Future<GitProjectLookup> lookUp(
    WorkspaceRoot root, {
    String? folder,
    CancellationToken? cancellation,
    GitProgressCallback? onProgress,
  }) async {
    switch (resolveGitWorktree(root)) {
      case DirectWorktree(:final String path):
        final GitDiscovery found = await _engine.discover(
          folder ?? path,
          boundary: path,
          cancellation: cancellation,
          onProgress: onProgress,
        );
        return switch (found) {
          GitRepositoryFound(:final GitRepositoryInfo repository) =>
            GitProjectRepository(repository),
          GitNoRepository() => const GitProjectWithoutRepository(),
        };
      case CopyRequiredWorktree(:final String reason):
        return GitProjectUnsupported(reason, needsLocalCopy: true);
      case UnavailableWorktree(:final String reason):
        return GitProjectUnsupported(reason);
    }
  }
}

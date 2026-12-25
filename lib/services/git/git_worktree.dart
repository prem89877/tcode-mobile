/// Whether a workspace root can be handed to a `GitEngine` as it is.
///
/// Git needs a real directory with atomic renames. Only the `io` provider's
/// roots are that. A Storage Access Framework folder is reached through
/// `content://` URIs, so it needs an explicit local copy first, which is not
/// implemented yet (docs/GIT_ENGINE.md, "Storage strategy"). Nothing here ever
/// turns a URI into a guessed file path.
library;

import 'package:flutter/foundation.dart';
import 'package:pocket_code/data/models/workspace.dart';

@immutable
sealed class GitWorktree {
  const GitWorktree();
}

/// Git can run on the folder itself.
final class DirectWorktree extends GitWorktree {
  const DirectWorktree(this.path);

  final String path;
}

/// Git can only run on a copy of the folder in app-private storage.
final class CopyRequiredWorktree extends GitWorktree {
  const CopyRequiredWorktree(this.reason);

  final String reason;
}

/// Git cannot be used with this root.
final class UnavailableWorktree extends GitWorktree {
  const UnavailableWorktree(this.reason);

  final String reason;
}

GitWorktree resolveGitWorktree(WorkspaceRoot root) {
  if (!root.available) {
    return const UnavailableWorktree('This folder cannot be reached.');
  }
  return switch (root.providerScheme) {
    'io' when root.rootId.startsWith('/') => DirectWorktree(root.rootId),
    'saf' => const CopyRequiredWorktree(
        'Android gives this app access to the folder, but not a real path '
        'that Git can work in.',
      ),
    'web-fsa' => const UnavailableWorktree(
        'Local Git is not available in the browser.',
      ),
    _ => const UnavailableWorktree('This folder has no local path.'),
  };
}

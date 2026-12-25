/// The sides of one conflicted path. See docs/GIT_CONFLICTS.md.
library;

import 'package:flutter/foundation.dart';

enum GitConflictSide { ours, theirs }

/// One side of a conflict, read from the index.
@immutable
class GitConflictBlob {
  const GitConflictBlob({required this.size, this.isBinary = false, this.text});

  final int size;
  final bool isBinary;

  /// Null for binary files and for files too large to show.
  final String? text;
}

@immutable
class GitConflictDetail {
  const GitConflictDetail({
    required this.path,
    this.base,
    this.ours,
    this.theirs,
    this.workingExists = true,
    this.canAccept = false,
  });

  final String path;

  /// Null when that side does not have the file.
  final GitConflictBlob? base;
  final GitConflictBlob? ours;
  final GitConflictBlob? theirs;

  final bool workingExists;

  /// Taking a side is offered only during a merge.
  final bool canAccept;

  bool get isBinary => <GitConflictBlob?>[base, ours, theirs]
      .any((GitConflictBlob? blob) => blob?.isBinary ?? false);
}

abstract interface class GitConflictEngine {
  Future<GitConflictDetail> conflictDetail(String path, String file);

  /// Overwrites [file] with [side] (or removes it, if that side deleted it) and
  /// marks it resolved.
  Future<void> acceptSide(String path, String file, GitConflictSide side);
}

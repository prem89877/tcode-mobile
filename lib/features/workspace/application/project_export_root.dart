/// Which folder "Export Complete Project" exports.
///
/// Always a whole workspace root: never the folder selected in the explorer,
/// nor the parent of the file in the editor. In a multi-root workspace the
/// active file only says *which root*, the same rule the pull request command
/// follows, but with no fallback to the first root: exporting the wrong project
/// looks exactly like success.
///
/// Roots are reached only through [FileSystemProvider], and their ids are never
/// parsed, so a SAF `content://` URI works the same as a path.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/features/tabs/application/tabs_controller.dart';
import 'package:pocket_code/features/workspace/application/workspace_controller.dart';
import 'package:pocket_code/services/filesystem/file_system_provider.dart';

/// A workspace root that has been checked and is ready to export.
///
/// Passing [rootId] to `ZipService.export` gives entry paths relative to the
/// root, with no extra parent folder.
@immutable
class ProjectExportRoot {
  const ProjectExportRoot({
    required this.rootIndex,
    required this.rootId,
    required this.name,
    required this.provider,
  });

  final int rootIndex;
  final String rootId;

  /// The root's display name, for dialogs and the archive's file name.
  final String name;

  final FileSystemProvider provider;
}

/// Resolves the project root to export from [workspace].
///
/// [requestedRootIndex] is an explicit choice, such as a root header's menu, and
/// wins. Otherwise a single-root workspace has only one answer, and a multi-root
/// one takes [activeTabRootIndex].
///
/// Throws an [AppFailure] when there is no workspace, the choice is ambiguous,
/// or the root can no longer be listed.
Future<ProjectExportRoot> resolveProjectExportRoot({
  required OpenWorkspace? workspace,
  int? requestedRootIndex,
  int? activeTabRootIndex,
}) async {
  if (workspace == null || workspace.roots.isEmpty) {
    throw const UnsupportedOperationFailure(
      what: 'Open a folder before exporting a project.',
    );
  }

  final int? index = requestedRootIndex ??
      (workspace.isMultiRoot ? activeTabRootIndex : 0);
  if (index == null) {
    throw const UnsupportedOperationFailure(
      what: 'This workspace has several folders. Open a file from the one you '
          'want to export, then try again.',
    );
  }

  final LiveRoot? live = workspace.rootAt(index);
  if (live == null) {
    throw const NotFoundFailure();
  }

  final String rootId = live.root.rootId;
  if (!live.root.available) {
    throw WorkspaceAccessLostFailure(path: rootId);
  }

  // Listing is what an export needs first, and it fails for a root that was
  // deleted, unmounted, revoked, or is not a folder.
  try {
    await live.provider.list(rootId);
  } on PermissionDeniedFailure catch (failure) {
    throw WorkspaceAccessLostFailure(path: rootId, cause: failure);
  }

  return ProjectExportRoot(
    rootIndex: index,
    rootId: rootId,
    name: live.root.name,
    provider: live.provider,
  );
}

/// [resolveProjectExportRoot] bound to the app's live state.
typedef ProjectExportRootResolver = Future<ProjectExportRoot> Function({
  int? requestedRootIndex,
});

final Provider<ProjectExportRootResolver> projectExportRootResolverProvider =
    Provider<ProjectExportRootResolver>(
  (Ref ref) => ({int? requestedRootIndex}) {
    final OpenWorkspace? workspace = ref.read(workspaceProvider);
    return resolveProjectExportRoot(
      workspace: workspace,
      requestedRootIndex: requestedRootIndex,
      // Read only when it can matter.
      activeTabRootIndex: workspace != null && workspace.isMultiRoot
          ? ref.read(tabsProvider).active?.rootIndex
          : null,
    );
  },
);

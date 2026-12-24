/// "Export Complete Project": a whole workspace root as one ZIP.
///
/// Extends [ZipService]; the single-folder `export` and `import` are unchanged.
/// Reads only through [FileSystemProvider] and returns bytes. Nothing is written
/// into the project or to any destination, so saving stays with the platform.
///
/// * Entry paths are relative to the root. Dotfiles are included.
/// * Empty folders are kept as directory entries.
/// * Only folders named in [ProjectZipOptions.excludedFolders] are left out.
/// * Anything else that cannot be included is listed in
///   [ProjectZipResult.skipped]; exceeding a limit fails the whole export rather
///   than producing a partial archive.
library;

import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/data/models/file_node.dart';
import 'package:pocket_code/services/archive/project_zip_sink.dart';
import 'package:pocket_code/services/archive/project_zip_writer.dart';
import 'package:pocket_code/services/archive/zip_service.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';
import 'package:pocket_code/services/filesystem/file_system_provider.dart';
import 'package:pocket_code/services/filesystem/link_probe.dart';

/// Folders left out unless the caller says otherwise: version history (which can
/// hold credentials) and downloaded or generated caches that tools rebuild.
///
/// `build` and `dist` are deliberately absent: they are sometimes source.
const Set<String> kDefaultProjectZipExclusions = <String>{
  '.git',
  'node_modules',
  '.dart_tool',
  '.gradle',
};

@immutable
class ProjectZipOptions {
  const ProjectZipOptions({
    this.excludedFolders = kDefaultProjectZipExclusions,
    this.maxEntries = kMaxEntries,
    this.maxTotalBytes = kMaxExtractedBytes,
    this.maxDepth = 128,
  });

  /// Exact, case-sensitive folder names, matched at any depth. A *file* with
  /// one of these names is always included.
  final Set<String> excludedFolders;

  /// Files plus folders. Defaults to what `ZipService.import` will accept.
  final int maxEntries;

  /// Uncompressed bytes. Defaults to what `ZipService.import` will accept.
  final int maxTotalBytes;

  /// Stops a provider whose folders contain themselves.
  final int maxDepth;
}

enum ProjectZipSkipReason {
  unreadable,
  missing,
  link,
  duplicatePath,
  unsafeName,
  tooDeep,
}

@immutable
class ProjectZipSkip {
  const ProjectZipSkip(this.path, this.reason);

  final String path;
  final ProjectZipSkipReason reason;

  @override
  String toString() => '$path (${reason.name})';
}

@immutable
class ProjectZipResult {
  const ProjectZipResult({
    required this.bytes,
    required this.fileCount,
    required this.folderCount,
    required this.totalBytes,
    required this.excluded,
    required this.skipped,
  });

  final Uint8List bytes;
  final int fileCount;
  final int folderCount;

  /// Uncompressed size of the included files.
  final int totalBytes;

  /// Folders left out by the exclusion policy, for telling the user.
  final List<String> excluded;

  /// Entries that should have been included but were not.
  final List<ProjectZipSkip> skipped;

  bool get isComplete => skipped.isEmpty;
}

extension ProjectZipExport on ZipService {
  /// Zips everything under [rootId].
  ///
  /// Throws an [AppFailure] if the root cannot be listed, a limit is exceeded
  /// or [token] is cancelled.
  Future<ProjectZipResult> exportProject({
    required FileSystemProvider provider,
    required String rootId,
    ProjectZipOptions options = const ProjectZipOptions(),
    ProgressCallback? onProgress,
    CancellationToken? token,
  }) async {
    token?.throwIfCancelled();
    final ProjectZipSink sink = await createProjectZipSink();
    try {
      final _ProjectWalk walk = _ProjectWalk(
        provider,
        sink,
        options,
        onProgress,
        token,
      );
      // The root failing to list is fatal; a subfolder failing is not.
      await walk.visit(await provider.list(rootId), '', 1);

      // A root removed or revoked part-way would otherwise look like a project
      // with a few unreadable files.
      if (walk.skipped.isNotEmpty) {
        await provider.list(rootId);
      }
      token?.throwIfCancelled();

      return ProjectZipResult(
        bytes: await sink.finish(),
        fileCount: walk.fileCount,
        folderCount: walk.folderCount,
        totalBytes: walk.totalBytes,
        excluded: List<String>.unmodifiable(walk.excluded),
        skipped: List<ProjectZipSkip>.unmodifiable(walk.skipped),
      );
    } finally {
      await sink.close();
    }
  }
}

class _ProjectWalk {
  _ProjectWalk(
    this.provider,
    this.sink,
    this.options,
    this.onProgress,
    this.token,
  );

  final FileSystemProvider provider;
  final ProjectZipSink sink;
  final ProjectZipOptions options;
  final ProgressCallback? onProgress;
  final CancellationToken? token;

  final Set<String> _paths = <String>{};
  final List<String> excluded = <String>[];
  final List<ProjectZipSkip> skipped = <ProjectZipSkip>[];
  int fileCount = 0;
  int folderCount = 0;
  int totalBytes = 0;

  Future<void> visit(
    List<FileSystemNode> children,
    String prefix,
    int depth,
  ) async {
    final List<FileSystemNode> sorted = List<FileSystemNode>.of(children)
      ..sort((FileSystemNode a, FileSystemNode b) => a.name.compareTo(b.name));
    for (final FileSystemNode node in sorted) {
      token?.throwIfCancelled();
      // Keeps the UI responsive, and lets a Cancel tap be delivered.
      await Future<void>.delayed(Duration.zero);

      final String path = prefix.isEmpty ? node.name : '$prefix/${node.name}';
      if (!_isSafeName(node.name)) {
        _skip(path, ProjectZipSkipReason.unsafeName);
      } else if (node is FolderNode &&
          options.excludedFolders.contains(node.name)) {
        excluded.add(path);
      } else if (await _isLink(node)) {
        _skip(path, ProjectZipSkipReason.link);
      } else if (_paths.contains(path)) {
        _skip(path, ProjectZipSkipReason.duplicatePath);
      } else if (node is FolderNode) {
        await _addFolder(node, path, depth);
      } else {
        await _addFile(node, path);
      }
    }
  }

  Future<void> _addFolder(FolderNode node, String path, int depth) async {
    if (depth >= options.maxDepth) {
      _skip(path, ProjectZipSkipReason.tooDeep);
      return;
    }
    final List<FileSystemNode> children;
    try {
      children = await provider.list(node.id);
    } on AppFailure catch (failure) {
      _skipFailure(path, failure);
      return;
    }
    _claim(path);
    await sink.addDirectory(path);
    folderCount++;
    _report(path);
    await visit(children, path, depth + 1);
  }

  Future<void> _addFile(FileSystemNode node, String path) async {
    // Checked before reading, so an enormous file is never loaded at all, and
    // again afterwards, because the listed size can be stale or unknown.
    if (node is FileNode) {
      _checkSize(node.size);
    }
    final Uint8List bytes;
    try {
      bytes = await provider.readBytes(node.id);
    } on AppFailure catch (failure) {
      _skipFailure(path, failure);
      return;
    }
    token?.throwIfCancelled();
    _checkSize(bytes.length);
    final int length = bytes.length;
    _claim(path);
    await sink.addFile(path, bytes);
    totalBytes += length;
    fileCount++;
    _report(path);
  }

  Future<bool> _isLink(FileSystemNode node) async {
    if (node.kind == NodeKind.link) {
      return true;
    }
    final FileSystemProvider target = provider;
    return target is LinkProbe && await (target as LinkProbe).isLink(node.id);
  }

  static bool _isSafeName(String name) =>
      name.isNotEmpty &&
      name != '.' &&
      name != '..' &&
      !name.contains('/') &&
      !name.contains(r'\') &&
      !name.contains('\x00');

  void _claim(String path) {
    if (_paths.length >= options.maxEntries) {
      throw UnsupportedOperationFailure(
        what:
            'This project has more than ${options.maxEntries} files and '
            'folders, more than can be exported at once.',
      );
    }
    _paths.add(path);
  }

  void _checkSize(int size) {
    if (totalBytes + size > options.maxTotalBytes) {
      throw UnsupportedOperationFailure(
        what:
            'This project is larger than '
            '${options.maxTotalBytes ~/ (1024 * 1024)} MB, more than can be '
            'exported at once.',
      );
    }
  }

  void _skip(String path, ProjectZipSkipReason reason) =>
      skipped.add(ProjectZipSkip(path, reason));

  void _skipFailure(String path, AppFailure failure) {
    if (failure is CancelledFailure) {
      throw failure;
    }
    _skip(
      path,
      failure is NotFoundFailure
          ? ProjectZipSkipReason.missing
          : ProjectZipSkipReason.unreadable,
    );
  }

  void _report(String path) => onProgress?.call(
    FileOperationProgress(
      completed: fileCount + folderCount,
      total: 0,
      currentPath: path,
    ),
  );
}

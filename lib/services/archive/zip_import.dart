/// ZIP import that keeps the archive's folder structure.
///
/// Two steps, so every question is asked before anything is written:
/// [ZipImporter.plan] reads and verifies the archive and compares it with the
/// destination, then [ZipImporter.execute] writes it. A failure or a cancel
/// during `execute` puts the destination back the way it was.
///
/// Pure Dart, and reaches files only through [FileSystemProvider].
library;

import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/data/models/file_node.dart';
import 'package:pocket_code/features/explorer/application/copy_naming.dart';
import 'package:pocket_code/services/archive/zip_service.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';
import 'package:pocket_code/services/filesystem/file_system_provider.dart';
import 'package:pocket_code/services/filesystem/link_probe.dart';

/// What to do with a file that is already at the destination.
enum ZipConflictChoice { replace, keepBoth, skip }

/// One safe entry of the archive. [path] is relative and uses `/`.
class ZipImportEntry {
  const ZipImportEntry({required this.path, this.bytes});

  final String path;

  /// Null for a folder entry.
  final Uint8List? bytes;

  bool get isFolder => bytes == null;
}

/// A verified archive, before anything has been written.
class ZipArchiveContents {
  const ZipArchiveContents({required this.entries, required this.unsafe});

  final List<ZipImportEntry> entries;

  /// Entry names refused because they could write outside the destination.
  final List<String> unsafe;

  int get fileCount =>
      entries.where((ZipImportEntry e) => !e.isFolder).length;
}

class ZipImportPlan {
  const ZipImportPlan({
    required this.entries,
    required this.conflicts,
    required this.blocked,
    required this.unsafe,
  });

  final List<ZipImportEntry> entries;

  /// Relative paths of files that already exist at the destination.
  final List<String> conflicts;

  /// Relative paths that cannot be written: a file where a folder is needed,
  /// a folder where a file is needed, or a symbolic link on the way.
  final List<String> blocked;

  final List<String> unsafe;
}

class ZipImportReport {
  const ZipImportReport({
    required this.totalFiles,
    required this.imported,
    required this.replaced,
    required this.skipped,
    required this.foldersCreated,
    required this.unsafe,
    required this.blocked,
    this.failure,
    this.unrestored = const <String>[],
  });

  final int totalFiles;

  /// Files that are in place now. Zero after a rollback.
  final int imported;
  final int replaced;
  final int skipped;
  final int foldersCreated;
  final List<String> unsafe;
  final List<String> blocked;

  /// Set when the import stopped part way and was rolled back.
  final AppFailure? failure;

  /// Paths the rollback could not put back.
  final List<String> unrestored;

  bool get cancelled => failure is CancelledFailure;
}

class ZipImporter {
  const ZipImporter();

  static const UnknownFailure _corrupt = UnknownFailure(
    detail: 'That ZIP file is damaged, encrypted or incomplete, so nothing '
        'was imported.',
  );

  /// Decodes [bytes] and checks every file against its stored size and CRC.
  Future<ZipArchiveContents> read(
    Uint8List bytes, {
    ProgressCallback? onProgress,
    CancellationToken? token,
  }) async {
    if (!looksLikeZip(bytes)) {
      throw const UnknownFailure(detail: 'That is not a ZIP file.');
    }
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } on Object {
      throw _corrupt;
    }
    // A truncated archive decodes to nothing rather than throwing. Only the
    // end-of-archive signature may legitimately have no entries.
    if (archive.files.isEmpty && !(bytes[2] == 0x05 && bytes[3] == 0x06)) {
      throw _corrupt;
    }
    if (archive.files.length > kMaxEntries) {
      throw UnsupportedOperationFailure(
        what: 'That archive has ${archive.files.length} entries, more than '
            'this app will extract at once.',
      );
    }
    const UnsupportedOperationFailure tooBig = UnsupportedOperationFailure(
      what: 'That archive expands to more than this app will extract at once. '
          'Extract it with a file manager instead.',
    );
    final int declared = archive.files
        .fold(0, (int sum, ArchiveFile f) => sum + (f.isFile ? f.size : 0));
    if (declared > kMaxExtractedBytes) {
      throw tooBig;
    }

    final Map<String, ZipImportEntry> entries = <String, ZipImportEntry>{};
    final List<String> unsafe = <String>[];
    int total = 0;
    for (int i = 0; i < archive.files.length; i++) {
      token?.throwIfCancelled();
      final ArchiveFile file = archive.files[i];
      final String? path = sanitiseEntryPath(file.name);
      if (path == null ||
          file.isSymbolicLink ||
          path.codeUnits.any((int c) => c < 0x20 || c == 0x7f)) {
        unsafe.add(file.name);
        continue;
      }
      if (_isJunk(path)) {
        continue;
      }
      if (!file.isFile) {
        entries[path] = ZipImportEntry(path: path);
        continue;
      }
      final Uint8List content;
      try {
        content = file.content;
        if (content.length != file.size ||
            (file.crc32 != null && getCrc32(content) != file.crc32)) {
          throw _corrupt;
        }
      } on Object {
        throw _corrupt;
      }
      total += content.length;
      if (total > kMaxExtractedBytes) {
        throw tooBig;
      }
      entries[path] = ZipImportEntry(path: path, bytes: content);
      onProgress?.call(
        FileOperationProgress(
          completed: i + 1,
          total: archive.files.length,
          currentPath: path,
          stage: 'Reading archive',
        ),
      );
      await Future<void>.delayed(Duration.zero);
    }
    return ZipArchiveContents(
      entries: entries.values.toList(growable: false),
      unsafe: unsafe,
    );
  }

  /// Compares [contents] with [folderId] without writing anything.
  ///
  /// [stripPrefix] is a wrapper folder to remove from every path.
  Future<ZipImportPlan> plan({
    required FileSystemProvider provider,
    required String folderId,
    required ZipArchiveContents contents,
    String? stripPrefix,
    CancellationToken? token,
  }) async {
    final List<ZipImportEntry> entries = <ZipImportEntry>[];
    for (final ZipImportEntry entry in contents.entries) {
      if (stripPrefix == null) {
        entries.add(entry);
      } else if (entry.path.startsWith('$stripPrefix/')) {
        final String rest = entry.path.substring(stripPrefix.length + 1);
        entries.add(ZipImportEntry(path: rest, bytes: entry.bytes));
      }
    }

    final _Tree tree = _Tree(provider);
    final List<String> conflicts = <String>[];
    final List<String> blocked = <String>[];
    for (final ZipImportEntry entry in entries) {
      token?.throwIfCancelled();
      final List<String> parts = entry.path.split('/');
      final String name = parts.removeLast();
      String? parent = folderId;
      bool isBlocked = false;
      for (final String segment in parts) {
        if (parent == null) {
          break;
        }
        final FileSystemNode? node = await tree.child(parent, segment);
        if (node == null) {
          parent = null;
        } else if (node is! FolderNode || await tree.isLink(node)) {
          isBlocked = true;
          break;
        } else {
          parent = node.id;
        }
      }
      if (!isBlocked && parent != null) {
        final FileSystemNode? node = await tree.child(parent, name);
        if (node != null) {
          if (await tree.isLink(node) ||
              (node is FolderNode) != entry.isFolder) {
            isBlocked = true;
          } else if (!entry.isFolder) {
            conflicts.add(entry.path);
          }
        }
      }
      if (isBlocked) {
        blocked.add(entry.path);
      }
    }
    return ZipImportPlan(
      entries: entries,
      conflicts: conflicts,
      blocked: blocked,
      unsafe: contents.unsafe,
    );
  }

  /// Writes [plan] into [folderId]. Never throws: the report carries the
  /// failure, after the destination has been rolled back.
  ///
  /// A conflicting file with no entry in [choices] is skipped, never replaced.
  Future<ZipImportReport> execute({
    required FileSystemProvider provider,
    required String folderId,
    required ZipImportPlan plan,
    Map<String, ZipConflictChoice> choices =
        const <String, ZipConflictChoice>{},
    ProgressCallback? onProgress,
    CancellationToken? token,
  }) async {
    final _Tree tree = _Tree(provider);
    final Set<String> blocked = plan.blocked.toSet();
    final Set<String> conflicts = plan.conflicts.toSet();
    final int totalFiles =
        plan.entries.where((ZipImportEntry e) => !e.isFolder).length;

    final List<String> createdFolders = <String>[];
    final List<({String id, String path})> createdFiles =
        <({String id, String path})>[];
    final List<({String id, String path, Uint8List bytes})> backups =
        <({String id, String path, Uint8List bytes})>[];

    Future<String> folder(String parent, String name) async {
      final FileSystemNode? node = await tree.child(parent, name);
      if (node != null) {
        if (node is! FolderNode || await tree.isLink(node)) {
          throw AlreadyExistsFailure(path: name);
        }
        return node.id;
      }
      final FolderNode created = await provider.createFolder(parent, name);
      createdFolders.add(created.id);
      tree.add(parent, created);
      return created.id;
    }

    int imported = 0;
    int skipped = 0;
    int done = 0;
    AppFailure? failure;
    try {
      for (final ZipImportEntry entry in plan.entries) {
        token?.throwIfCancelled();
        if (blocked.contains(entry.path)) {
          continue;
        }
        final ZipConflictChoice choice =
            choices[entry.path] ?? ZipConflictChoice.skip;
        if (conflicts.contains(entry.path) &&
            choice == ZipConflictChoice.skip) {
          skipped++;
          continue;
        }
        final List<String> parts = entry.path.split('/');
        String name = parts.removeLast();
        String parent = folderId;
        for (final String segment in parts) {
          parent = await folder(parent, segment);
        }
        final Uint8List? bytes = entry.bytes;
        if (bytes == null) {
          await folder(parent, name);
          continue;
        }

        final FileSystemNode? existing = await tree.child(parent, name);
        if (existing != null &&
            conflicts.contains(entry.path) &&
            choice == ZipConflictChoice.replace) {
          backups.add((
            id: existing.id,
            path: entry.path,
            bytes: await provider.readBytes(existing.id),
          ));
          await provider.writeBytes(existing.id, bytes);
        } else {
          if (existing != null) {
            // A file that appeared after the plan was made is never replaced
            // without being asked about.
            if (!conflicts.contains(entry.path)) {
              throw AlreadyExistsFailure(path: entry.path);
            }
            // Names the archive itself will use are taken too.
            final String dir =
                entry.path.substring(0, entry.path.length - name.length);
            name = CopyNaming.nextCopyName(name, <String>{
              ...await tree.names(parent),
              for (final ZipImportEntry e in plan.entries)
                if (e.path.startsWith(dir)) e.path.substring(dir.length),
            });
          }
          final FileNode created = await provider.createFile(parent, name);
          createdFiles.add((id: created.id, path: entry.path));
          tree.add(parent, created);
          await provider.writeBytes(created.id, bytes);
        }
        imported++;
        done++;
        onProgress?.call(
          FileOperationProgress(
            completed: done + skipped,
            total: totalFiles,
            currentPath: entry.path,
            stage: 'Importing',
            detail: '${done + skipped} of $totalFiles\n${entry.path}',
          ),
        );
        await Future<void>.delayed(Duration.zero);
      }
    } on AppFailure catch (error) {
      failure = error;
    } on Object catch (error) {
      failure = UnknownFailure(detail: '$error', cause: error);
    }

    final List<String> unrestored = <String>[];
    if (failure != null) {
      // Deletes first: on a full disk they free the room restores need.
      for (final ({String id, String path}) file in createdFiles.reversed) {
        try {
          await provider.delete(file.id);
        } on Object {
          unrestored.add(file.path);
        }
      }
      for (final ({String id, String path, Uint8List bytes}) backup
          in backups.reversed) {
        try {
          await provider.writeBytes(backup.id, backup.bytes);
        } on Object {
          unrestored.add(backup.path);
        }
      }
      for (final String id in createdFolders.reversed) {
        try {
          // `delete` is recursive, so only a folder that is really empty goes.
          if ((await provider.list(id)).isEmpty) {
            await provider.delete(id);
          }
        } on Object {
          unrestored.add(provider.nameOf(id));
        }
      }
    }

    final bool rolledBack = failure != null;
    return ZipImportReport(
      totalFiles: totalFiles,
      imported: rolledBack ? 0 : imported,
      replaced: rolledBack ? 0 : backups.length,
      skipped: skipped,
      foldersCreated: rolledBack ? 0 : createdFolders.length,
      unsafe: plan.unsafe,
      blocked: plan.blocked,
      failure: failure,
      unrestored: unrestored,
    );
  }
}

/// Finder's metadata, which is never part of a project.
bool _isJunk(String path) {
  final List<String> parts = path.split('/');
  return parts.first == '__MACOSX' || parts.last == '.DS_Store';
}

/// The single folder everything in [contents] sits inside, or null.
String? zipWrapperFolder(ZipArchiveContents contents) {
  String? wrapper;
  for (final ZipImportEntry entry in contents.entries) {
    final int slash = entry.path.indexOf('/');
    if (slash < 0 && !entry.isFolder) {
      return null;
    }
    final String top = slash < 0 ? entry.path : entry.path.substring(0, slash);
    if (wrapper != null && wrapper != top) {
      return null;
    }
    wrapper = top;
  }
  return wrapper;
}

/// What to do about a wrapper folder.
enum ZipWrapperAdvice { keep, strip, ask }

/// Decides whether the archive's top folder would nest the project in itself.
///
/// Strips only when it has the destination's own name. A likely wrapper with a
/// different name is the user's call. A folder that already exists in the
/// destination is real structure and is always kept.
Future<ZipWrapperAdvice> adviseZipWrapper({
  required FileSystemProvider provider,
  required String folderId,
  required String folderName,
  required ZipArchiveContents contents,
}) async {
  final String? wrapper = zipWrapperFolder(contents);
  if (wrapper == null) {
    return ZipWrapperAdvice.keep;
  }
  final List<FileSystemNode> children = await provider.list(folderId);
  if (children.any((FileSystemNode n) => n.name == wrapper)) {
    return ZipWrapperAdvice.keep;
  }
  final String target = folderName.toLowerCase();
  final String top = wrapper.toLowerCase();
  if (top == target) {
    return ZipWrapperAdvice.strip;
  }
  if (top.startsWith('$target-')) {
    return ZipWrapperAdvice.ask;
  }
  final Set<String> folders = <String>{
    for (final FileSystemNode n in children)
      if (n is FolderNode) n.name,
  };
  final bool overlaps = contents.entries.any((ZipImportEntry e) {
    final List<String> parts = e.path.split('/');
    return (parts.length > 2 || (parts.length == 2 && e.isFolder)) &&
        folders.contains(parts[1]);
  });
  return overlaps ? ZipWrapperAdvice.ask : ZipWrapperAdvice.keep;
}

/// Folder listings, read once each, so entries are matched by name against
/// what is really there rather than by guessing ids.
class _Tree {
  _Tree(this.provider);

  final FileSystemProvider provider;
  final Map<String, Map<String, FileSystemNode>> _cache =
      <String, Map<String, FileSystemNode>>{};

  Future<Map<String, FileSystemNode>> _children(String id) async =>
      _cache[id] ??= <String, FileSystemNode>{
        for (final FileSystemNode n in await provider.list(id)) n.name: n,
      };

  Future<FileSystemNode?> child(String parent, String name) async {
    final Map<String, FileSystemNode> children = await _children(parent);
    final FileSystemNode? found = children[name];
    if (found != null) {
      return found;
    }
    // Shared storage ignores case: `Src` answers for `src`.
    final String id = provider.childId(parent, name);
    // Some providers cannot form a child id and hand back the parent's.
    if (id == parent || !await provider.exists(id)) {
      return null;
    }
    return children[name] = await provider.stat(id);
  }

  Future<Set<String>> names(String parent) async =>
      (await _children(parent)).keys.toSet();

  void add(String parent, FileSystemNode node) =>
      _cache[parent]?[node.name] = node;

  Future<bool> isLink(FileSystemNode node) async {
    final FileSystemProvider target = provider;
    return target is LinkProbe && await (target as LinkProbe).isLink(node.id);
  }
}

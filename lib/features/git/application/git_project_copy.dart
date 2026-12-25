/// Copies a folder Git cannot work in (a SAF folder) into app storage.
///
/// One way only: nothing is ever written back to the original folder.
library;

import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/data/models/file_node.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';
import 'package:pocket_code/services/filesystem/file_system_provider.dart';

const String _partialPrefix = '.tcode-copy-';

/// Copies everything in [sourceId], hidden files included, into a new folder
/// [name] under [parentId], and returns its id. The new folder appears only
/// when every file has been copied.
Future<String> copyFolderForGit({
  required FileSystemProvider source,
  required String sourceId,
  required FileSystemProvider target,
  required String parentId,
  required String name,
  CancellationToken? cancellation,
  ProgressCallback? onProgress,
}) async {
  if (await target.exists(target.childId(parentId, name))) {
    throw AlreadyExistsFailure(path: name);
  }
  final FolderNode partial = await target.createFolder(
    parentId,
    '$_partialPrefix${DateTime.now().microsecondsSinceEpoch}',
  );
  int copied = 0;

  Future<void> walk(String from, String to) async {
    for (final FileSystemNode node in await source.list(from)) {
      cancellation?.throwIfCancelled(path: name);
      if (node is FolderNode) {
        final FolderNode folder = await target.createFolder(to, node.name);
        await walk(node.id, folder.id);
      } else {
        final FileNode file = await target.createFile(to, node.name);
        await target.writeBytes(file.id, await source.readBytes(node.id));
        onProgress?.call(
          FileOperationProgress(
            completed: ++copied,
            total: 0,
            currentPath: node.name,
            stage: 'Copying files',
            detail: '$copied copied',
          ),
        );
      }
    }
  }

  try {
    await walk(sourceId, partial.id);
    cancellation?.throwIfCancelled(path: name);
    final FileSystemNode done = await target.rename(partial.id, name);
    return done.id;
  } on Object {
    await target.delete(partial.id).catchError((Object _) {});
    rethrow;
  }
}

/// The two steps of "Export Complete Project" that the UI does not own:
/// building the archive and handing it to a destination.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pocket_code/features/workspace/application/project_export_root.dart';
import 'package:pocket_code/services/archive/project_zip.dart';
import 'package:pocket_code/services/archive/zip_service.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';
import 'package:pocket_code/services/share/share_factory.dart';

/// Builds the ZIP of a whole, already resolved, project root.
typedef ProjectZipExporter = Future<ProjectZipResult> Function(
  ProjectExportRoot root, {
  ProgressCallback? onProgress,
  CancellationToken? token,
});

final Provider<ProjectZipExporter> projectZipExporterProvider =
    Provider<ProjectZipExporter>(
  (Ref ref) => (
    ProjectExportRoot root, {
    ProgressCallback? onProgress,
    CancellationToken? token,
  }) =>
      const ZipService().exportProject(
        provider: root.provider,
        rootId: root.rootId,
        onProgress: onProgress,
        token: token,
      ),
);

/// Gives the finished archive to the user.
typedef ProjectZipDelivery = Future<void> Function({
  required String name,
  required Uint8List bytes,
});

/// The share sheet, the same destination as "Export as ZIP" on a folder.
/// Overriding this provider changes where the archive goes.
final Provider<ProjectZipDelivery> projectZipDeliveryProvider =
    Provider<ProjectZipDelivery>(
  (Ref ref) => ({required String name, required Uint8List bytes}) =>
      createShareService().shareFile(name: name, bytes: bytes),
);

/// `<root name>.zip`, without characters a file name cannot hold.
String projectZipFileName(String rootName) {
  final String safe =
      rootName.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
  return '${safe.isEmpty || safe == '.' || safe == '..' ? 'project' : safe}.zip';
}

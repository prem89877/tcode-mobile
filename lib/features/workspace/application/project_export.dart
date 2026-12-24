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
import 'package:pocket_code/services/share/share_service.dart';

/// Allows one project export at a time.
class ProjectExportGuard {
  bool _running = false;

  bool get isRunning => _running;

  /// False when an export is already running.
  bool tryAcquire() {
    if (_running) {
      return false;
    }
    return _running = true;
  }

  void release() => _running = false;
}

final Provider<ProjectExportGuard> projectExportGuardProvider =
    Provider<ProjectExportGuard>((Ref ref) => ProjectExportGuard());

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

/// What became of the archive.
sealed class ProjectZipOutcome {
  const ProjectZipOutcome();
}

/// Handed to the share sheet, which does not say what happened next.
class ProjectZipShared extends ProjectZipOutcome {
  const ProjectZipShared();
}

/// Written to the document the user chose.
class ProjectZipSaved extends ProjectZipOutcome {
  const ProjectZipSaved(this.name);

  /// The final file name, which may differ from the suggested one.
  final String name;
}

/// The user dismissed the picker. Nothing was written.
class ProjectZipSaveCancelled extends ProjectZipOutcome {
  const ProjectZipSaveCancelled();
}

/// Gives an in-memory archive to the user.
typedef ProjectZipDelivery = Future<ProjectZipOutcome> Function({
  required String name,
  required Uint8List bytes,
});

/// Gives an archive in a temporary file to the user.
typedef ProjectZipFileDelivery = Future<ProjectZipOutcome> Function({
  required String name,
  required ProjectZipArchive archive,
  ProgressCallback? onProgress,
  CancellationToken? token,
});

final Provider<ShareService> projectZipShareServiceProvider =
    Provider<ShareService>((Ref ref) => createShareService());

ProjectZipOutcome _outcome(SavedDocument? saved) => saved == null
    ? const ProjectZipSaveCancelled()
    : ProjectZipSaved(saved.name);

/// The system "save as" picker where the platform has one (Android), otherwise
/// the share sheet, the same destination as "Export as ZIP" on a folder.
final Provider<ProjectZipDelivery> projectZipDeliveryProvider =
    Provider<ProjectZipDelivery>((Ref ref) {
  final ShareService service = ref.watch(projectZipShareServiceProvider);
  return ({required String name, required Uint8List bytes}) async {
    if (!service.canSaveDocument) {
      await service.shareFile(name: name, bytes: bytes);
      return const ProjectZipShared();
    }
    return _outcome(await service.saveDocument(name: name, bytes: bytes));
  };
});

/// The same destinations, streaming from the file so the archive is never held
/// in memory.
final Provider<ProjectZipFileDelivery> projectZipFileDeliveryProvider =
    Provider<ProjectZipFileDelivery>((Ref ref) {
  final ShareService service = ref.watch(projectZipShareServiceProvider);
  final ProjectZipDelivery fromBytes = ref.watch(projectZipDeliveryProvider);
  return ({
    required String name,
    required ProjectZipArchive archive,
    ProgressCallback? onProgress,
    CancellationToken? token,
  }) async {
    token?.throwIfCancelled();
    final String? path = archive.filePath;
    if (path == null || service is! FileShareService) {
      return fromBytes(name: name, bytes: archive.readBytesSync());
    }
    if (!service.canSaveDocument) {
      await service.shareLocalFile(name: name, path: path);
      return const ProjectZipShared();
    }
    return _outcome(
      await service.saveDocumentFromFile(
        name: name,
        path: path,
        onProgress: onProgress,
        token: token,
      ),
    );
  };
});

/// `<root name>.zip`, without characters a file name cannot hold.
String projectZipFileName(String rootName) {
  final String safe =
      rootName.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
  return '${safe.isEmpty || safe == '.' || safe == '..' ? 'project' : safe}.zip';
}

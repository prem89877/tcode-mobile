/// What the "Export Complete Project" command does: resolve the root, zip it
/// behind a cancellable progress dialog, then hand the archive over.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/features/explorer/presentation/progress_dialog.dart';
import 'package:pocket_code/features/workspace/application/project_export.dart';
import 'package:pocket_code/features/workspace/application/project_export_root.dart';
import 'package:pocket_code/services/archive/project_zip.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';

typedef _Built = ({ProjectZipResult? result, AppFailure? failure});
typedef _Delivered = ({ProjectZipOutcome? outcome, AppFailure? failure});

/// Exports the complete project root. Never the folder selected in the
/// explorer: the root comes from [projectExportRootResolverProvider] alone.
Future<void> runProjectExport(BuildContext context, WidgetRef ref) async {
  // Read up front: the widget behind `ref` may be gone after an await.
  final ProjectExportGuard guard = ref.read(projectExportGuardProvider);
  final ProjectExportRootResolver resolve =
      ref.read(projectExportRootResolverProvider);
  final ProjectZipExporter export = ref.read(projectZipExporterProvider);
  final ProjectZipDelivery deliver = ref.read(projectZipDeliveryProvider);
  final ProjectZipFileDelivery deliverFile =
      ref.read(projectZipFileDeliveryProvider);
  final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);

  void toast(String message) {
    if (messenger.mounted) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  void report(AppFailure failure) => failure is CancelledFailure
      ? toast('Export cancelled')
      : toast('${failure.message}. ${failure.hint}');

  if (!guard.tryAcquire()) {
    toast('An export is already running');
    return;
  }
  try {
    final ProjectExportRoot root;
    try {
      root = await resolve();
    } on AppFailure catch (failure) {
      report(failure);
      return;
    }
    if (!context.mounted) {
      return;
    }

    // The dialog only closes when the action returns, so nothing may escape it.
    final _Built? built = await runWithProgress<_Built>(
      context,
      title: 'Exporting ${root.name}',
      cancelOnDispose: true,
      action: (ProgressCallback onProgress, CancellationToken token) async {
        try {
          final ProjectZipResult result = await export(
            root,
            onProgress: onProgress,
            token: token,
          );
          if (token.isCancelled) {
            await result.archive.dispose();
            return (result: null, failure: const CancelledFailure());
          }
          return (result: result, failure: null);
        } on PermissionDeniedFailure catch (error) {
          return (
            result: null,
            failure:
                WorkspaceAccessLostFailure(path: root.rootId, cause: error),
          );
        } on AppFailure catch (failure) {
          return (result: null, failure: failure);
        } on Object catch (error) {
          return (
            result: null,
            failure: UnknownFailure(
              detail: 'The project could not be zipped.',
              cause: error,
            ),
          );
        }
      },
    );
    if (built == null) {
      return;
    }
    final ProjectZipResult? result = built.result;
    if (result == null) {
      report(built.failure!);
      return;
    }

    // From here the temporary archive is ours to remove, however this ends.
    try {
      if (result.fileCount == 0 && result.folderCount == 0) {
        toast(
          result.isComplete
              ? 'There is nothing to export in this project.'
              : 'Nothing could be exported: no item could be read.',
        );
        return;
      }

      // An archive with files missing looks like a success, so it is asked
      // about.
      if (!result.isComplete) {
        if (!context.mounted || !await _confirmIncomplete(context, result)) {
          return;
        }
      }
      if (!context.mounted) {
        return;
      }

      final String fileName = projectZipFileName(root.name);
      final _Delivered? delivered = await runWithProgress<_Delivered>(
        context,
        title: 'Saving $fileName',
        cancelOnDispose: true,
        action: (ProgressCallback onProgress, CancellationToken token) async {
          try {
            final ProjectZipOutcome outcome =
                result.archive.filePath == null
                    ? await deliver(name: fileName, bytes: result.bytes)
                    : await deliverFile(
                        name: fileName,
                        archive: result.archive,
                        onProgress: onProgress,
                        token: token,
                      );
            return (outcome: outcome, failure: null);
          } on AppFailure catch (failure) {
            return (outcome: null, failure: failure);
          } on Object catch (error) {
            return (
              outcome: null,
              failure: UnknownFailure(
                detail: 'The ZIP was created but could not be saved or shared.',
                cause: error,
              ),
            );
          }
        },
      );
      if (delivered == null) {
        return;
      }
      final ProjectZipOutcome? outcome = delivered.outcome;
      if (outcome == null) {
        report(delivered.failure!);
        return;
      }

      final Set<String> names = <String>{
        for (final String path in result.excluded) path.split('/').last,
      };
      final String? leftOut =
          names.isEmpty ? null : 'Left out of the ZIP: ${names.join(', ')}';

      switch (outcome) {
        case ProjectZipSaveCancelled():
          toast('Export cancelled');
        case ProjectZipSaved(:final String name):
          toast(leftOut == null ? 'Saved $name' : 'Saved $name. $leftOut');
        case ProjectZipShared():
          if (leftOut != null) {
            toast(leftOut);
          }
      }
    } finally {
      await result.archive.dispose();
    }
  } finally {
    guard.release();
  }
}

Future<bool> _confirmIncomplete(
  BuildContext context,
  ProjectZipResult result,
) async {
  const int shown = 5;
  final int count = result.skipped.length;
  final String list = <String>[
    for (final ProjectZipSkip skip in result.skipped.take(shown)) skip.path,
    if (count > shown) 'and ${count - shown} more',
  ].join('\n');
  return await showDialog<bool>(
        context: context,
        builder: (BuildContext context) => AlertDialog(
          title: const Text('Export an incomplete ZIP?'),
          content: SingleChildScrollView(
            child: Text(
              '${count == 1 ? '1 item' : '$count items'} could not be '
              'included:\n\n$list',
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Export anyway'),
            ),
          ],
        ),
      ) ??
      false;
}

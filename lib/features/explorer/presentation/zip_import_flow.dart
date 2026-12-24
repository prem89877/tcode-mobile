/// The "Import ZIP" conversation: progress, the questions, then a summary.
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/features/explorer/presentation/progress_dialog.dart';
import 'package:pocket_code/services/archive/zip_import.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';
import 'package:pocket_code/services/filesystem/file_system_provider.dart';

typedef _Result<T> = ({T? value, AppFailure? failure});

/// Imports [bytes] into [folderId]. Returns true if the destination may have
/// changed, so the caller knows to refresh the tree.
Future<bool> runZipImport(
  BuildContext context, {
  required FileSystemProvider provider,
  required String folderId,
  required String folderName,
  required Uint8List bytes,
}) async {
  const ZipImporter importer = ZipImporter();

  // A progress dialog only closes when its action returns, so nothing may
  // escape the action.
  Future<T?> step<T>(
    String title,
    Future<T> Function(ProgressCallback, CancellationToken) action,
  ) async {
    if (!context.mounted) {
      return null;
    }
    final _Result<T>? result = await runWithProgress<_Result<T>>(
      context,
      title: title,
      cancelOnDispose: true,
      action: (ProgressCallback onProgress, CancellationToken token) async {
        try {
          return (value: await action(onProgress, token), failure: null);
        } on AppFailure catch (failure) {
          return (value: null, failure: failure);
        } on Object catch (e) {
          return (
            value: null,
            failure: UnknownFailure(detail: '$e', cause: e),
          );
        }
      },
    );
    final AppFailure? failure = result?.failure;
    if (failure != null && context.mounted) {
      await _message(
        context,
        failure is CancelledFailure ? 'Import cancelled' : 'Import failed',
        failure is CancelledFailure
            ? 'Nothing was changed.'
            : '${failure.message}. ${failure.hint}',
      );
    }
    return result?.value;
  }

  final (ZipArchiveContents, ZipWrapperAdvice)? read =
      await step<(ZipArchiveContents, ZipWrapperAdvice)>(
    'Reading ZIP',
    (ProgressCallback onProgress, CancellationToken token) async {
      final ZipArchiveContents contents = await importer.read(
        bytes,
        onProgress: onProgress,
        token: token,
      );
      final ZipWrapperAdvice advice = await adviseZipWrapper(
        provider: provider,
        folderId: folderId,
        folderName: folderName,
        contents: contents,
      );
      return (contents, advice);
    },
  );
  if (read == null || !context.mounted) {
    return false;
  }
  final (ZipArchiveContents contents, ZipWrapperAdvice advice) = read;

  String? strip;
  if (advice != ZipWrapperAdvice.keep) {
    strip = zipWrapperFolder(contents);
    if (advice == ZipWrapperAdvice.ask) {
      final bool? remove = await _askWrapper(context, strip!, folderName);
      if (remove == null) {
        return false;
      }
      if (!remove) {
        strip = null;
      }
    }
  }

  final ZipImportPlan? plan = await step<ZipImportPlan>(
    'Checking project',
    (ProgressCallback _, CancellationToken token) => importer.plan(
      provider: provider,
      folderId: folderId,
      contents: contents,
      stripPrefix: strip,
      token: token,
    ),
  );
  if (plan == null) {
    return false;
  }

  // Every conflict is settled before the first write, so Cancel here leaves
  // the project untouched.
  final Map<String, ZipConflictChoice> choices = <String, ZipConflictChoice>{};
  ZipConflictChoice? forAll;
  for (int i = 0; i < plan.conflicts.length; i++) {
    final String path = plan.conflicts[i];
    if (forAll == null) {
      if (!context.mounted) {
        return false;
      }
      final (ZipConflictChoice, bool)? answer =
          await _askConflict(context, path, plan.conflicts.length - i);
      if (answer == null) {
        return false;
      }
      choices[path] = answer.$1;
      if (answer.$2) {
        forAll = answer.$1;
      }
    } else {
      choices[path] = forAll;
    }
  }

  final ZipImportReport? report = await step<ZipImportReport>(
    'Importing ZIP',
    (ProgressCallback onProgress, CancellationToken token) => importer.execute(
      provider: provider,
      folderId: folderId,
      plan: plan,
      choices: choices,
      onProgress: onProgress,
      token: token,
    ),
  );
  if (report == null) {
    return true;
  }
  if (context.mounted) {
    await _message(
      context,
      report.cancelled
          ? 'Import cancelled'
          : report.failure != null
              ? 'Import failed'
              : report.unsafe.isEmpty && report.blocked.isEmpty
                  ? 'Import complete'
                  : 'Import finished with warnings',
      describeZipReport(report, strippedFolder: strip),
    );
  }
  return true;
}

/// The summary text, apart from the dialog so it can be tested.
String describeZipReport(ZipImportReport report, {String? strippedFolder}) {
  String listed(List<String> paths) => <String>[
        ...paths.take(5).map((String p) => '• $p'),
        if (paths.length > 5) '• and ${paths.length - 5} more',
      ].join('\n');

  final AppFailure? failure = report.failure;
  return <String>[
    if (failure != null) ...<String>[
      if (!report.cancelled) '${failure.message}. ${failure.hint}',
      if (report.unrestored.isEmpty)
        'Changes were rolled back. Nothing was imported.'
      else
        'Could not restore, please check:\n${listed(report.unrestored)}',
    ] else ...<String>[
      'Imported ${report.imported} of ${report.totalFiles} files',
      'Folders created: ${report.foldersCreated}',
      if (report.replaced > 0) 'Replaced: ${report.replaced}',
      if (report.skipped > 0) 'Skipped: ${report.skipped}',
      if (strippedFolder != null)
        'Removed the top folder "$strippedFolder" to avoid double nesting.',
    ],
    if (report.unsafe.isNotEmpty)
      'Rejected as unsafe:\n${listed(report.unsafe)}',
    if (report.blocked.isNotEmpty)
      'Not imported (something is in the way):\n${listed(report.blocked)}',
  ].join('\n');
}

Future<void> _message(BuildContext context, String title, String body) {
  return showDialog<void>(
    context: context,
    builder: (BuildContext context) => AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(child: Text(body)),
      actions: <Widget>[
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}

/// True to remove the wrapper, false to keep it, null to cancel.
Future<bool?> _askWrapper(
  BuildContext context,
  String wrapper,
  String folderName,
) {
  return showDialog<bool>(
    context: context,
    builder: (BuildContext context) => AlertDialog(
      title: const Text('Remove the top folder?'),
      content: Text(
        'Everything in this ZIP is inside "$wrapper". Put its contents '
        'directly into "$folderName", or keep the folder?',
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel import'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Keep folder'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Remove'),
        ),
      ],
    ),
  );
}

/// The choice and whether it applies to the rest, or null to cancel.
Future<(ZipConflictChoice, bool)?> _askConflict(
  BuildContext context,
  String path,
  int remaining,
) {
  bool applyToAll = false;
  return showDialog<(ZipConflictChoice, bool)>(
    context: context,
    barrierDismissible: false,
    builder: (BuildContext context) => StatefulBuilder(
      builder: (BuildContext context, StateSetter setState) {
        void choose(ZipConflictChoice choice) =>
            Navigator.of(context).pop((choice, applyToAll));
        return AlertDialog(
          title: const Text('File already exists'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(path),
                const SizedBox(height: 8),
                const Text('Replacing cannot be undone.'),
                if (remaining > 1)
                  CheckboxListTile(
                    value: applyToAll,
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text('Apply to all $remaining conflicts'),
                    onChanged: (bool? value) =>
                        setState(() => applyToAll = value ?? false),
                  ),
              ],
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel import'),
            ),
            TextButton(
              onPressed: () => choose(ZipConflictChoice.skip),
              child: const Text('Skip'),
            ),
            TextButton(
              onPressed: () => choose(ZipConflictChoice.keepBoth),
              child: const Text('Keep Both'),
            ),
            FilledButton(
              onPressed: () => choose(ZipConflictChoice.replace),
              child: const Text('Replace'),
            ),
          ],
        );
      },
    ),
  );
}

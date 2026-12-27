/// The actions of the Source Control tab: commit, fetch, pull, push and
/// revert. They reuse the existing Git services.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pocket_code/app/providers.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/data/models/open_tab.dart';
import 'package:pocket_code/features/explorer/application/tree_controller.dart';
import 'package:pocket_code/features/explorer/presentation/progress_dialog.dart';
import 'package:pocket_code/features/git/application/git_status_store.dart';
import 'package:pocket_code/features/git/presentation/git_remote_dialogs.dart';
import 'package:pocket_code/features/tabs/application/tabs_controller.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';
import 'package:pocket_code/services/git/git_clone.dart';
import 'package:pocket_code/services/git/git_engine.dart';
import 'package:pocket_code/services/git/git_history.dart';
import 'package:pocket_code/services/git/git_remote.dart';

/// The repository a flow works on.
typedef GitTarget = ({String path, String name, int rootIndex});

enum GitSync { fetch, pull, push }

void gitToast(BuildContext context, String text) {
  if (context.mounted) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }
}

void _report(BuildContext context, AppFailure failure) =>
    gitToast(context, '${failure.message}. ${failure.hint}');

bool _unsaved(WidgetRef ref, int rootIndex) => ref
    .read(tabsProvider)
    .tabs
    .any((OpenTab tab) => tab.rootIndex == rootIndex && tab.isDirty);

/// Git rewrote files: re-read the tree and the open tabs.
Future<void> _reloadFiles(WidgetRef ref, int rootIndex) async {
  await ref.read(treeProvider.notifier).refresh();
  final List<String> open = <String>[
    for (final OpenTab tab in ref.read(tabsProvider).tabs)
      if (tab.rootIndex == rootIndex) tab.node.id,
  ];
  for (final String id in open) {
    await ref.read(tabsProvider.notifier).onExternalChange(id);
  }
}

/// Commits what is staged, asking for an identity the first time. True when
/// a commit was made.
Future<bool> commitStaged(
  BuildContext context,
  WidgetRef ref,
  GitTarget target,
  String message,
) async {
  final GitHistoryEngine engine = ref.read(gitHistoryEngineProvider);
  try {
    if (await engine.identity(target.path) == null) {
      if (!context.mounted) {
        return false;
      }
      final GitIdentity? identity = await showDialog<GitIdentity>(
        context: context,
        builder: (_) => const _IdentityDialog(),
      );
      if (identity == null) {
        return false;
      }
      await engine.setIdentity(target.path, identity);
    }
    await engine.commit(target.path, message.trim());
    if (context.mounted) {
      gitToast(context, 'Committed.');
    }
    return true;
  } on AppFailure catch (failure) {
    if (context.mounted) {
      _report(context, failure);
    }
    return false;
  }
}

/// Stages every change, asks for a message and commits.
Future<void> commitAll(
  BuildContext context,
  WidgetRef ref,
  GitTarget target,
  GitStatusStore store,
) async {
  final GitStatus? status = store.value.status;
  if (status == null || status.entries.isEmpty) {
    gitToast(context, 'Nothing to commit.');
    return;
  }
  if (status.entries.any((GitFileChange c) => c.isConflicted)) {
    gitToast(context, 'Resolve the conflicts first.');
    return;
  }
  String message = '';
  final bool ok = await showDialog<bool>(
        context: context,
        builder: (BuildContext context) => AlertDialog(
          title: const Text('Commit all changes'),
          content: TextField(
            autofocus: true,
            minLines: 1,
            maxLines: 4,
            decoration: const InputDecoration(labelText: 'Commit message'),
            onChanged: (String v) => message = v,
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (message.trim().isNotEmpty) {
                  Navigator.pop(context, true);
                }
              },
              child: const Text('Commit'),
            ),
          ],
        ),
      ) ??
      false;
  if (!ok || !context.mounted) {
    return;
  }
  try {
    await store.stageAll();
  } on AppFailure catch (failure) {
    if (context.mounted) {
      _report(context, failure);
    }
    return;
  }
  if (context.mounted) {
    await commitStaged(context, ref, target, message);
    await store.refresh();
  }
}

/// Fetches, pulls or pushes with the branch's upstream, or the default remote.
Future<void> runGitSync(
  BuildContext context,
  WidgetRef ref,
  GitTarget target,
  GitSync sync, {
  bool allowMerge = false,
}) async {
  if (sync == GitSync.pull && _unsaved(ref, target.rootIndex)) {
    gitToast(context, 'Save or close unsaved files before pulling.');
    return;
  }
  final GitRemoteService service = ref.read(gitRemoteServiceProvider);
  final GitRemoteList list;
  try {
    list = await service.list(target.path);
  } on AppFailure catch (failure) {
    if (context.mounted) {
      _report(context, failure);
    }
    return;
  }
  if (!context.mounted) {
    return;
  }
  final String? remote = list.upstream ??
      (sync == GitSync.push ? list.defaultPush : list.defaultFetch);
  if (remote == null) {
    gitToast(context, 'Add a remote or pick an upstream under Provider.');
    return;
  }
  AppFailure? failure;
  bool changed = false;
  final String? done = await runWithProgress<String>(
    context,
    title: switch (sync) {
      GitSync.fetch => 'Fetching from $remote',
      GitSync.pull => 'Pulling from $remote',
      GitSync.push => 'Pushing to $remote',
    },
    cancelOnDispose: true,
    action: (ProgressCallback onProgress, CancellationToken token) async {
      void progress(GitCloneProgress p) => onProgress(
            FileOperationProgress(
              completed: p.completed,
              total: p.total,
              currentPath: target.name,
              stage: p.task,
            ),
          );
      try {
        switch (sync) {
          case GitSync.fetch:
            await service.fetch(
              target.path,
              remote: remote,
              cancellation: token,
              onProgress: progress,
            );
            return 'Fetched from $remote. Nothing was merged.';
          case GitSync.pull:
            final GitPullResult result = await service.pull(
              target.path,
              remote: remote,
              allowMerge: allowMerge,
              cancellation: token,
              onProgress: progress,
            );
            changed = result.outcome != GitPullOutcome.upToDate;
            return changed
                ? 'Pulled $remote/${result.branch}.'
                : 'Already up to date.';
          case GitSync.push:
            final GitPushResult result = await service.push(
              target.path,
              remote: remote,
              cancellation: token,
              onProgress: progress,
            );
            final String note =
                result.upstreamFailed ? ' The upstream was not saved.' : '';
            return result.upToDate
                ? '$remote/${result.branch} is already up to date.$note'
                : 'Pushed to $remote/${result.branch}.$note';
        }
      } on AppFailure catch (e) {
        failure = e;
      } on Object catch (e) {
        failure = UnknownFailure(detail: redactRemoteUrl('$e'));
      }
      // Nothing may be thrown out of the dialog's action.
      return '';
    },
  );
  if (!context.mounted) {
    return;
  }
  if (failure case final AppFailure failed) {
    if (failed is GitDivergedFailure && !allowMerge) {
      if (await confirmMergePull(context, remote) && context.mounted) {
        await runGitSync(context, ref, target, sync, allowMerge: true);
      }
      return;
    }
    _report(context, failed);
  } else if (done != null) {
    gitToast(context, done);
  }
  // A failed pull can still have left conflicts in the files.
  if (changed || (sync == GitSync.pull && failure != null)) {
    await _reloadFiles(ref, target.rootIndex);
  }
}

/// Puts tracked files back to the last commit. Untracked and newly added files
/// are kept.
Future<void> revertAll(
  BuildContext context,
  WidgetRef ref,
  GitTarget target,
  GitStatusStore store,
) async {
  if (_unsaved(ref, target.rootIndex)) {
    gitToast(context, 'Save or close unsaved files before reverting.');
    return;
  }
  await store.refresh();
  if (!context.mounted) {
    return;
  }
  final List<GitFileChange> all =
      store.value.status?.entries ?? const <GitFileChange>[];
  if (all.any((GitFileChange c) => c.isConflicted)) {
    gitToast(context, 'Resolve or abort the merge first.');
    return;
  }
  final List<String> affected = <String>[
    for (final GitFileChange c in all)
      if (c.staged != GitChangeType.added &&
          c.unstaged != GitChangeType.untracked)
        c.oldPath ?? c.path,
  ];
  if (affected.isEmpty) {
    gitToast(context, 'Nothing to revert. New files are always kept.');
    return;
  }
  final bool ok = await showDialog<bool>(
        context: context,
        builder: (BuildContext context) => AlertDialog(
          title: Text('Revert ${affected.length} file(s)?'),
          content: SingleChildScrollView(
            child: Text(
              'These changes are permanently lost. New files are kept.\n\n'
              '${affected.join('\n')}',
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Revert All'),
            ),
          ],
        ),
      ) ??
      false;
  if (!ok || !context.mounted) {
    return;
  }
  // Held back so auto-stage cannot re-add a new file before the hard reset,
  // which would delete it.
  final Set<String> held = ref.read(gitHeldBackProvider(target.path));
  final List<String> added = <String>[
    for (final GitFileChange c in all)
      if (!held.contains(c.path)) c.path,
  ];
  held.addAll(added);
  final GitHistoryEngine history = ref.read(gitHistoryEngineProvider);
  try {
    await ref.read(gitEngineProvider).unstageAll(target.path);
    final GitResetPreview preview =
        await history.resetPreview(target.path, 'HEAD');
    await history.reset(
      target.path,
      'HEAD',
      GitResetMode.hard,
      confirmed: preview,
    );
    if (context.mounted) {
      gitToast(context, 'Reverted.');
    }
  } on AppFailure catch (failure) {
    if (context.mounted) {
      _report(context, failure);
    }
  } finally {
    held.removeAll(added);
  }
  await _reloadFiles(ref, target.rootIndex);
  await store.refresh();
}

class _IdentityDialog extends StatefulWidget {
  const _IdentityDialog();

  @override
  State<_IdentityDialog> createState() => _IdentityDialogState();
}

class _IdentityDialogState extends State<_IdentityDialog> {
  String _name = '';
  String _email = '';

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Who is committing?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            TextField(
              decoration: const InputDecoration(labelText: 'Name'),
              onChanged: (String v) => _name = v.trim(),
            ),
            TextField(
              decoration: const InputDecoration(labelText: 'Email'),
              keyboardType: TextInputType.emailAddress,
              onChanged: (String v) => _email = v.trim(),
            ),
          ],
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              if (_name.isNotEmpty && _email.isNotEmpty) {
                Navigator.pop(
                  context,
                  GitIdentity(name: _name, email: _email),
                );
              }
            },
            child: const Text('Save'),
          ),
        ],
      );
}

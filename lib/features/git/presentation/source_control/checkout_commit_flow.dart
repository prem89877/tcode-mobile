/// "Checkout Commit": pick a commit and switch to it (detached HEAD).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pocket_code/app/providers.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/data/models/open_tab.dart';
import 'package:pocket_code/features/explorer/application/tree_controller.dart';
import 'package:pocket_code/features/git/presentation/git_branch_dialogs.dart';
import 'package:pocket_code/features/git/presentation/source_control/git_flows.dart';
import 'package:pocket_code/features/tabs/application/tabs_controller.dart';
import 'package:pocket_code/services/git/git_history.dart';

Future<void> checkoutCommitFlow(
  BuildContext context,
  WidgetRef ref,
  GitTarget target,
) async {
  final bool unsaved = ref
      .read(tabsProvider)
      .tabs
      .any((OpenTab tab) => tab.rootIndex == target.rootIndex && tab.isDirty);
  if (unsaved) {
    gitToast(context, 'Save or close unsaved files before switching.');
    return;
  }
  try {
    final GitLogPage page = await ref
        .read(gitHistoryEngineProvider)
        .log(target.path);
    if (!context.mounted) {
      return;
    }
    if (page.commits.isEmpty) {
      gitToast(context, 'No commits yet.');
      return;
    }
    final GitCommitInfo? commit = await showDialog<GitCommitInfo>(
      context: context,
      builder: (BuildContext context) => SimpleDialog(
        title: const Text('Checkout a commit'),
        children: <Widget>[
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(
              'HEAD is detached afterwards. Switch to a branch before you '
              'commit new work.',
            ),
          ),
          for (final GitCommitInfo c in page.commits)
            ListTile(
              title: Text(
                c.summary,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(c.id.length > 7 ? c.id.substring(0, 7) : c.id),
              onTap: () => Navigator.pop(context, c),
            ),
        ],
      ),
    );
    if (commit == null || !context.mounted) {
      return;
    }
    try {
      await ref
          .read(gitBranchServiceProvider)
          .checkoutCommit(target.path, commit.id);
    } on GitUncommittedChangesFailure catch (failure) {
      if (!context.mounted ||
          !await confirmKeepChanges(context, failure.hint) ||
          !context.mounted) {
        return;
      }
      await ref
          .read(gitBranchServiceProvider)
          .checkoutCommit(target.path, commit.id, keepChanges: true);
    }
    await ref.read(treeProvider.notifier).refresh();
    for (final OpenTab tab in ref.read(tabsProvider).tabs.toList()) {
      if (tab.rootIndex == target.rootIndex) {
        await ref.read(tabsProvider.notifier).onExternalChange(tab.node.id);
      }
    }
    if (context.mounted) {
      gitToast(context, 'Now at ${commit.summary}');
    }
  } on AppFailure catch (failure) {
    if (context.mounted) {
      gitToast(context, '${failure.message}. ${failure.hint}');
    }
  }
}

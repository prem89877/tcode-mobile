/// The bottom sheet with every repository action.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pocket_code/features/accounts/application/accounts_controller.dart';
import 'package:pocket_code/features/accounts/presentation/accounts_screen.dart';
import 'package:pocket_code/features/git/application/git_status_store.dart';
import 'package:pocket_code/features/git/presentation/git_advanced_screen.dart';
import 'package:pocket_code/features/git/presentation/git_branches_screen.dart';
import 'package:pocket_code/features/git/presentation/git_remotes_screen.dart';
import 'package:pocket_code/features/git/presentation/source_control/checkout_commit_flow.dart';
import 'package:pocket_code/features/git/presentation/source_control/git_flows.dart';
import 'package:pocket_code/features/terminal/terminal_screen.dart';

Future<void> showRepositorySheet(
  BuildContext context,
  WidgetRef ref, {
  required GitTarget target,
  required GitStatusStore store,
  VoidCallback? onProposeChanges,
}) async {
  final String branch = store.value.status?.branch ?? 'Detached HEAD';
  final NavigatorState navigator = Navigator.of(context);
  final bool online = ref.read(httpTransportProvider).isAvailable;

  // The sheet returns the chosen action; it runs with the tab's context.
  final Future<void> Function()?
  action = await showModalBottomSheet<Future<void> Function()>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (BuildContext sheet) {
      void choose(Future<void> Function() run) => Navigator.pop(sheet, run);
      Future<void> open(Widget screen) async {
        await navigator.push(MaterialPageRoute<void>(builder: (_) => screen));
        await store.refresh();
      }

      Widget quick(IconData icon, String label, Future<void> Function() run) =>
          Expanded(
            child: InkWell(
              onTap: () => choose(run),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Column(
                  children: <Widget>[
                    Icon(icon),
                    const SizedBox(height: 4),
                    Text(label, textAlign: TextAlign.center),
                  ],
                ),
              ),
            ),
          );

      Future<void> sync(GitSync kind) async {
        await runGitSync(context, ref, target, kind);
        await store.refresh();
      }

      Widget item(
        IconData icon,
        String label,
        Future<void> Function() run, {
        Color? color,
      }) => ListTile(
        leading: Icon(icon, color: color),
        title: Text(label, style: TextStyle(color: color)),
        onTap: () => choose(run),
      );

      final Widget branches = GitBranchesScreen(
        path: target.path,
        name: target.name,
        rootIndex: target.rootIndex,
      );
      final Widget advanced = GitAdvancedScreen(
        path: target.path,
        rootIndex: target.rootIndex,
      );
      return ListView(
        shrinkWrap: true,
        children: <Widget>[
          ListTile(
            title: Text(branch),
            subtitle: Text(target.name),
            trailing: IconButton(
              tooltip: 'Close',
              icon: const Icon(Icons.close),
              onPressed: () => Navigator.pop(sheet),
            ),
          ),
          Row(
            children: <Widget>[
              quick(
                Icons.check,
                'Commit All',
                () => commitAll(context, ref, target, store),
              ),
              if (online) ...<Widget>[
                quick(Icons.sync, 'Fetch', () => sync(GitSync.fetch)),
                quick(
                  Icons.download_outlined,
                  'Pull',
                  () => sync(GitSync.pull),
                ),
                quick(Icons.upload_outlined, 'Push', () => sync(GitSync.push)),
              ],
            ],
          ),
          const Divider(height: 1),
          item(
            Icons.account_tree_outlined,
            'Branches & Merge',
            () => open(branches),
          ),
          item(Icons.inventory_2_outlined, 'Stash', () => open(advanced)),
          item(Icons.commit, 'Checkout Commit', () async {
            await checkoutCommitFlow(context, ref, target);
            await store.refresh();
          }),
          if (onProposeChanges != null)
            item(
              Icons.merge_type,
              'Create Pull/Merge Request',
              () async => onProposeChanges(),
            ),
          item(
            Icons.key_outlined,
            'Git Credentials',
            () => open(const AccountsScreen()),
          ),
          item(
            Icons.cloud_outlined,
            'Provider',
            () => open(
              GitRemotesScreen(
                path: target.path,
                name: target.name,
                rootIndex: target.rootIndex,
              ),
            ),
          ),
          item(Icons.tune, 'Advanced', () => open(advanced)),
          item(Icons.terminal, 'Terminal', () async {
            await runTerminal(context, ref);
            await store.refresh();
          }),
          item(
            Icons.restore,
            'Revert All',
            () => revertAll(context, ref, target, store),
            color: Theme.of(sheet).colorScheme.error,
          ),
        ],
      );
    },
  );
  if (action != null && context.mounted) {
    await action();
  }
}

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/features/accounts/application/accounts_controller.dart';
import 'package:pocket_code/features/git/presentation/git_project_actions.dart';
import 'package:pocket_code/features/tabs/application/tabs_controller.dart';
import 'package:pocket_code/features/workspace/application/workspace_controller.dart';
import 'package:pocket_code/features/workspace/presentation/recent_list.dart';

/// Switching, opening, creating and closing projects.
class ProjectsTab extends ConsumerWidget {
  const ProjectsTab({required this.onCloseFolder, super.key});

  final Future<void> Function() onCloseFolder;

  /// Another folder closes the tabs, so unsaved work blocks the switch.
  bool _canLeave(BuildContext context, WidgetRef ref) {
    if (!ref.read(tabsProvider).anyDirty) {
      return true;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Save or close your unsaved files first.')),
    );
    return false;
  }

  Future<void> _switch(
    BuildContext context,
    WidgetRef ref,
    Future<bool> Function(WorkspaceController workspace) open,
  ) async {
    if (!_canLeave(context, ref)) {
      return;
    }
    // Read first: the drawer can be gone by the time the picker returns.
    final TabsController tabs = ref.read(tabsProvider.notifier);
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    try {
      if (await open(ref.read(workspaceProvider.notifier))) {
        tabs.closeAll(force: true);
      }
    } on AppFailure catch (failure) {
      messenger.showSnackBar(
        SnackBar(content: Text('${failure.message}. ${failure.hint}')),
      );
    }
  }

  Widget _action(IconData icon, String label, VoidCallback onTap) =>
      ListTile(leading: Icon(icon), title: Text(label), onTap: onTap);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool canPick = ref.watch(canPickFolderProvider);
    final bool online =
        !kIsWeb && ref.watch(httpTransportProvider).isAvailable;
    final TabsController tabs = ref.read(tabsProvider.notifier);

    return ListView(
      children: <Widget>[
        _action(
          Icons.folder_special_outlined,
          'Open my projects',
          () => _switch(context, ref, (WorkspaceController w) async {
            await w.openProjects();
            return true;
          }),
        ),
        if (canPick)
          _action(
            Icons.folder_open_outlined,
            'Open folder',
            () => _switch(
              context,
              ref,
              (WorkspaceController w) => w.openPickedFolder(),
            ),
          ),
        if (online)
          _action(
            Icons.download_for_offline_outlined,
            'Clone repository',
            () => runGitClone(context, ref),
          ),
        _action(
          Icons.add_box_outlined,
          'New Git repository',
          () => runGitInit(context, ref),
        ),
        _action(Icons.close, 'Close folder', onCloseFolder),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: RecentWorkspaceList(
            beforeOpen: () => _canLeave(context, ref),
            onOpened: () => tabs.closeAll(force: true),
          ),
        ),
      ],
    );
  }
}

/// The side panel: an icon tab bar over one page per tab.
///
/// A page is built the first time its tab is shown and then kept, so switching
/// tabs does not lose what was typed or scrolled.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pocket_code/core/theme/app_color_tokens.dart';
import 'package:pocket_code/features/shell/presentation/drawer/drawer_state.dart';

class SideDrawer extends ConsumerStatefulWidget {
  const SideDrawer({required this.pageBuilder, super.key});

  final Widget Function(DrawerTab tab) pageBuilder;

  @override
  ConsumerState<SideDrawer> createState() => _SideDrawerState();
}

class _SideDrawerState extends ConsumerState<SideDrawer> {
  final Set<DrawerTab> _visited = <DrawerTab>{};

  static (IconData, String) _describe(DrawerTab tab) => switch (tab) {
        DrawerTab.projects => (Icons.near_me_outlined, 'Projects'),
        DrawerTab.files => (Icons.folder_outlined, 'Files'),
        DrawerTab.search => (Icons.search, 'Search'),
        DrawerTab.sourceControl => (Icons.call_split, 'Source Control'),
        DrawerTab.account => (Icons.account_circle_outlined, 'Account'),
      };

  @override
  Widget build(BuildContext context) {
    final AppColorTokens tokens = Theme.of(context).extension<AppColorTokens>()!;
    final DrawerTab active = ref.watch(drawerTabProvider);
    _visited.add(active);

    return Material(
      color: tokens.surface,
      child: Column(
        children: <Widget>[
          Row(
            children: <Widget>[
              for (final DrawerTab tab in DrawerTab.values)
                Expanded(child: _tab(tokens, tab, tab == active)),
            ],
          ),
          Divider(height: 1, color: tokens.border),
          Expanded(
            child: IndexedStack(
              index: active.index,
              sizing: StackFit.expand,
              children: <Widget>[
                for (final DrawerTab tab in DrawerTab.values)
                  _visited.contains(tab)
                      ? widget.pageBuilder(tab)
                      : const SizedBox.shrink(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _tab(AppColorTokens tokens, DrawerTab tab, bool selected) {
    final (IconData icon, String label) = _describe(tab);
    return Semantics(
      selected: selected,
      child: Tooltip(
        message: label,
        child: InkWell(
          onTap: () => ref.read(drawerTabProvider.notifier).select(tab),
          child: Container(
            height: 52,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  width: 2,
                  color: selected ? tokens.textPrimary : Colors.transparent,
                ),
              ),
            ),
            child: Icon(
              icon,
              size: 22,
              color: selected ? tokens.textPrimary : tokens.textMuted,
            ),
          ),
        ),
      ),
    );
  }
}

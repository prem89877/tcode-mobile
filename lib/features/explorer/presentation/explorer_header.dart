/// The explorer's header, in its three forms: normal actions, the pending
/// clipboard chip, and the multi-select action bar.
library;

import 'package:flutter/material.dart';
import 'package:pocket_code/core/constants/sizes.dart';
import 'package:pocket_code/core/theme/app_color_tokens.dart';
import 'package:pocket_code/services/clipboard/file_clipboard.dart';

enum _HeaderAction { importZip, exportProject, closeFolder }

/// "Files" with its actions, then the project name with the tree controls.
class ExplorerHeader extends StatelessWidget {
  const ExplorerHeader({
    required this.title,
    required this.enabled,
    required this.showHidden,
    required this.onSearch,
    required this.onSelect,
    required this.onRefresh,
    required this.onLocate,
    required this.onCollapseAll,
    required this.onToggleHidden,
    required this.onCloseFolder,
    this.onImportZip,
    this.onExportProject,
    this.canExportProject,
    super.key,
  });

  /// The project's name.
  final String title;
  final bool enabled;
  final bool showHidden;
  final VoidCallback onSearch;
  final VoidCallback onSelect;
  final VoidCallback onRefresh;
  final VoidCallback onLocate;
  final VoidCallback onCollapseAll;
  final VoidCallback onToggleHidden;

  /// Closes the whole workspace, prompting about unsaved work.
  final VoidCallback onCloseFolder;

  /// Imports a ZIP into the top of the project.
  final VoidCallback? onImportZip;

  final VoidCallback? onExportProject;

  /// Asked each time the menu opens. Null or false greys the item out.
  final bool Function()? canExportProject;

  PopupMenuItem<_HeaderAction> _item(
    _HeaderAction value,
    IconData icon,
    String label, {
    bool enabled = true,
  }) =>
      PopupMenuItem<_HeaderAction>(
        value: value,
        enabled: enabled,
        child: Row(
          children: <Widget>[
            Icon(icon, size: 18),
            const SizedBox(width: 12),
            Flexible(child: Text(label)),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final AppColorTokens tokens = Theme.of(context).extension<AppColorTokens>()!;
    final TextTheme text = Theme.of(context).textTheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      child: Column(
        children: <Widget>[
          SizedBox(
            height: AppSizes.toolbarHeight,
            child: Row(
              children: <Widget>[
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    'Files',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.titleSmall,
                  ),
                ),
                _Action(
                  tooltip: 'Search files',
                  icon: Icons.search,
                  onPressed: enabled ? onSearch : null,
                ),
                _Action(
                  tooltip: 'Select items',
                  icon: Icons.checklist,
                  onPressed: enabled ? onSelect : null,
                ),
                _Action(
                  tooltip: 'Refresh',
                  icon: Icons.refresh,
                  onPressed: enabled ? onRefresh : null,
                ),
                PopupMenuButton<_HeaderAction>(
                  tooltip: 'More',
                  enabled: enabled,
                  icon: const Icon(Icons.more_horiz, size: 20),
                  onSelected: (_HeaderAction action) => switch (action) {
                    _HeaderAction.importZip => onImportZip?.call(),
                    _HeaderAction.exportProject => onExportProject?.call(),
                    _HeaderAction.closeFolder => onCloseFolder(),
                  },
                  itemBuilder: (BuildContext context) =>
                      <PopupMenuEntry<_HeaderAction>>[
                    _item(
                      _HeaderAction.importZip,
                      Icons.unarchive_outlined,
                      'Import ZIP',
                    ),
                    _item(
                      _HeaderAction.exportProject,
                      Icons.folder_zip_outlined,
                      'Export Complete Project',
                      enabled: canExportProject?.call() ?? false,
                    ),
                    _item(
                      _HeaderAction.closeFolder,
                      Icons.folder_off_outlined,
                      'Close folder',
                    ),
                  ],
                ),
              ],
            ),
          ),
          SizedBox(
            height: AppSizes.toolbarHeight,
            child: Row(
              children: <Widget>[
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall?.copyWith(color: tokens.textMuted),
                  ),
                ),
                _Action(
                  tooltip: 'Locate active file',
                  icon: Icons.my_location,
                  onPressed: enabled ? onLocate : null,
                ),
                _Action(
                  tooltip: 'Collapse all',
                  icon: Icons.unfold_less,
                  onPressed: enabled ? onCollapseAll : null,
                ),
                _Action(
                  tooltip: showHidden
                      ? 'Hide hidden files'
                      : 'Show hidden files',
                  icon: Icons.tune,
                  color: showHidden ? tokens.accent : null,
                  onPressed: enabled ? onToggleHidden : null,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// "2 items to paste", with a way out.
///
/// Without this, a cut made three screens ago is invisible state that quietly
/// changes what Paste does.
class ClipboardChip extends StatelessWidget {
  const ClipboardChip({
    required this.clipboard,
    required this.onClear,
    super.key,
  });

  final FileClipboard clipboard;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final AppColorTokens tokens = Theme.of(context).extension<AppColorTokens>()!;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
      color: tokens.accent.withValues(alpha: 0.12),
      child: Row(
        children: <Widget>[
          // The icon distinguishes a pending cut from a pending copy without
          // relying on the wording alone.
          Icon(
            clipboard.isCut ? Icons.content_cut : Icons.content_copy,
            size: 14,
            color: tokens.accent,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              clipboard.chipLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: tokens.accent),
            ),
          ),
          _Action(
            tooltip: 'Clear clipboard',
            icon: Icons.close,
            onPressed: onClear,
          ),
        ],
      ),
    );
  }
}

/// Header while multi-select is on: the count, then the actions that make
/// sense for a set of items.
class SelectionActionBar extends StatelessWidget {
  const SelectionActionBar({
    required this.count,
    required this.onCut,
    required this.onCopy,
    required this.onDelete,
    required this.onClose,
    super.key,
  });

  final int count;
  final VoidCallback onCut;
  final VoidCallback onCopy;
  final VoidCallback onDelete;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final AppColorTokens tokens = Theme.of(context).extension<AppColorTokens>()!;
    final bool any = count > 0;
    return Container(
      height: AppSizes.toolbarHeight,
      padding: const EdgeInsets.only(left: 12, right: 4),
      decoration: BoxDecoration(
        color: tokens.sidebarActive,
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              count == 1 ? '1 selected' : '$count selected',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          _Action(
            tooltip: 'Cut',
            icon: Icons.content_cut,
            onPressed: any ? onCut : null,
          ),
          _Action(
            tooltip: 'Copy',
            icon: Icons.content_copy,
            onPressed: any ? onCopy : null,
          ),
          _Action(
            tooltip: 'Delete',
            icon: Icons.delete_outline,
            color: tokens.danger,
            onPressed: any ? onDelete : null,
          ),
          _Action(
            tooltip: 'Close selection',
            icon: Icons.close,
            onPressed: onClose,
          ),
        ],
      ),
    );
  }
}

class _Action extends StatelessWidget {
  const _Action({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.color,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      // Tooltip doubles as the semantics label, so every icon button here is
      // announced without a second string to keep in sync.
      tooltip: tooltip,
      icon: Icon(icon, size: 20, color: onPressed == null ? null : color),
      onPressed: onPressed,
    );
  }
}

/// The confirmation shown before a reset, and the guarded action behind it.
library;

import 'package:flutter/material.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/git/git_history.dart';

const int _listed = 20;

/// Previews the reset, asks, and runs it. Returns true when it happened.
/// Nothing changes unless the user confirms.
Future<bool> runGitReset(
  BuildContext context, {
  required GitHistoryEngine history,
  required String path,
  required String target,
  required GitResetMode mode,
  required bool hasUnsaved,
  VoidCallback? onChanged,
}) async {
  final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
  void toast(String message) {
    if (messenger.mounted) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  // An open edit would be saved over the reset files.
  if (mode == GitResetMode.hard && hasUnsaved) {
    toast('Save or close your unsaved files first.');
    return false;
  }
  try {
    final GitResetPreview preview = await history.resetPreview(path, target);
    if (!context.mounted) {
      return false;
    }
    final bool? agreed = await showDialog<bool>(
      context: context,
      builder: (_) => GitResetDialog(preview: preview, mode: mode),
    );
    if (agreed != true) {
      return false;
    }
    await history.reset(path, preview.target, mode, confirmed: preview);
    onChanged?.call();
    toast('Reset complete.');
    return true;
  } on AppFailure catch (failure) {
    toast('${failure.message}. ${failure.hint}');
    return false;
  }
}

/// Pops true only on an explicit confirmation. A hard reset also needs its box
/// ticked, and is unavailable while untracked files are in the way.
class GitResetDialog extends StatefulWidget {
  const GitResetDialog({super.key, required this.preview, required this.mode});

  final GitResetPreview preview;
  final GitResetMode mode;

  @override
  State<GitResetDialog> createState() => _GitResetDialogState();
}

class _GitResetDialogState extends State<GitResetDialog> {
  bool _understood = false;

  @override
  Widget build(BuildContext context) {
    final GitResetPreview preview = widget.preview;
    final bool hard = widget.mode == GitResetMode.hard;
    final bool blocked = hard && preview.blockedFiles.isNotEmpty;

    List<Widget> files(String title, List<String> paths) => <Widget>[
          const SizedBox(height: 12),
          Text(title, style: Theme.of(context).textTheme.titleSmall),
          for (final String p in paths.take(_listed)) Text(p),
          if (paths.length > _listed)
            Text('and ${paths.length - _listed} more'),
        ];

    return AlertDialog(
      title: Text('${widget.mode.name[0].toUpperCase()}'
          '${widget.mode.name.substring(1)} reset'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('To commit ${preview.target.substring(0, 7)}. '
                '${widget.mode.consequence}'),
            if (preview.droppedCommits > 0)
              Text('Commits leaving the branch: ${preview.droppedCommits}. '
                  'A backup reference is kept.'),
            if (hard && preview.lostFiles.isNotEmpty)
              ...files('These changes will be lost:', preview.lostFiles),
            if (blocked)
              ...files(
                  'Move these untracked files first:', preview.blockedFiles),
            if (hard && !blocked)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: _understood,
                onChanged: (bool? v) => setState(() => _understood = v ?? false),
                title: const Text('I understand this cannot be undone'),
              ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: blocked || (hard && !_understood)
              ? null
              : () => Navigator.of(context).pop(true),
          child: const Text('Reset'),
        ),
      ],
    );
  }
}

/// Merge dialogs and the "merge in progress" banner of the branches screen.
library;

import 'package:flutter/material.dart';
import 'package:pocket_code/services/git/git_merge.dart';

String describeMerge(GitMergeResult result, String source) =>
    switch (result.outcome) {
      GitMergeOutcome.upToDate => 'Already up to date.',
      GitMergeOutcome.completed => result.fastForward
          ? 'Fast-forwarded to $source.'
          : 'Merged $source. Commit the merge to finish.',
      GitMergeOutcome.conflicts =>
        '${result.conflicts.length} file(s) have conflicts.',
      GitMergeOutcome.aborted => 'Merge aborted.',
      GitMergeOutcome.failed => 'The merge failed: ${result.reason ?? '?'}',
    };

/// Asks before merging; returns the mode, or null when cancelled.
class GitMergeDialog extends StatefulWidget {
  const GitMergeDialog({required this.source, required this.target, super.key});

  final String source;
  final String target;

  @override
  State<GitMergeDialog> createState() => _GitMergeDialogState();
}

class _GitMergeDialogState extends State<GitMergeDialog> {
  bool _noFastForward = false;

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text('Merge ${widget.source}?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text('Its changes are merged into ${widget.target}. '
                'A merge commit is not made until you commit it.'),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _noFastForward,
              title: const Text('No fast-forward'),
              subtitle: const Text('Always make a merge commit.'),
              onChanged: (bool? value) =>
                  setState(() => _noFastForward = value ?? false),
            ),
          ],
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(_noFastForward
                ? GitMergeMode.noFastForward
                : GitMergeMode.auto),
            child: const Text('Merge'),
          ),
        ],
      );
}

/// Returns the commit message, or null when cancelled.
class GitMergeCommitDialog extends StatefulWidget {
  const GitMergeCommitDialog({required this.message, super.key});

  final String message;

  @override
  State<GitMergeCommitDialog> createState() => _GitMergeCommitDialogState();
}

class _GitMergeCommitDialogState extends State<GitMergeCommitDialog> {
  late final TextEditingController _message =
      TextEditingController(text: widget.message.trim());

  @override
  void dispose() {
    _message.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Commit merge'),
        content: TextField(
          controller: _message,
          minLines: 2,
          maxLines: 6,
          decoration: const InputDecoration(labelText: 'Message'),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (_message.text.trim().isNotEmpty) {
                Navigator.of(context).pop(_message.text);
              }
            },
            child: const Text('Commit'),
          ),
        ],
      );
}

Future<bool> confirmAbortMerge(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('Abort merge?'),
        content: const Text('Files changed by the merge go back to how they '
            'were, including any conflict resolutions you made.'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Abort merge'),
          ),
        ],
      ),
    ) ??
    false;

class GitMergeBanner extends StatelessWidget {
  const GitMergeBanner({
    required this.state,
    required this.busy,
    required this.onAbort,
    required this.onCommit,
    this.onResolve,
    super.key,
  });

  final GitMergeState state;
  final bool busy;
  final VoidCallback onAbort;
  final VoidCallback onCommit;
  final VoidCallback? onResolve;

  @override
  Widget build(BuildContext context) {
    final String status = !state.isValid
        ? 'The merge state is damaged. Abort the merge.'
        : state.conflicts.isEmpty
            ? 'No conflicts left. Commit to finish.'
            : 'Conflicts:\n${state.conflicts.join('\n')}';
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('Merge in progress',
                style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(status),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: <Widget>[
                OutlinedButton(
                  onPressed: busy ? null : onAbort,
                  child: const Text('Abort merge'),
                ),
                if (state.isValid && state.conflicts.isNotEmpty)
                  FilledButton.tonal(
                    onPressed: busy ? null : onResolve,
                    child: const Text('Resolve conflicts'),
                  ),
                FilledButton(
                  onPressed: busy || !state.canCommit ? null : onCommit,
                  child: const Text('Commit merge'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The dialogs of the Git branches screen.
library;

import 'package:flutter/material.dart';
import 'package:pocket_code/services/git/git_branch.dart';
import 'package:pocket_code/services/git/git_history.dart';

/// [start] is null for the current HEAD.
typedef GitNewBranch = ({String name, String? start, bool checkout});

class GitNewBranchDialog extends StatefulWidget {
  const GitNewBranchDialog({
    this.commits = const <GitCommitInfo>[],
    this.start,
    super.key,
  });

  /// Recent commits offered as a starting point.
  final List<GitCommitInfo> commits;

  /// A fixed starting commit; no choice is offered then.
  final String? start;

  @override
  State<GitNewBranchDialog> createState() => _GitNewBranchDialogState();
}

class _GitNewBranchDialogState extends State<GitNewBranchDialog> {
  final TextEditingController _name = TextEditingController();
  late String? _start = widget.start;
  bool _checkout = true;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    final String name = _name.text.trim();
    final String? problem = branchNameProblem(name);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    Navigator.of(context)
        .pop((name: name, start: _start, checkout: _checkout));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('New branch'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            TextField(
              controller: _name,
              autofocus: true,
              autocorrect: false,
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: 'Branch name',
                errorText: _error,
                errorMaxLines: 3,
              ),
            ),
            if (widget.start == null && widget.commits.isNotEmpty)
              DropdownButton<String?>(
                isExpanded: true,
                value: _start,
                onChanged: (String? value) => setState(() => _start = value),
                items: <DropdownMenuItem<String?>>[
                  const DropdownMenuItem<String?>(
                    child: Text('From current HEAD'),
                  ),
                  for (final GitCommitInfo commit in widget.commits)
                    DropdownMenuItem<String?>(
                      value: commit.id,
                      child: Text(
                        '${commit.id.substring(0, 7)} ${commit.summary}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
              ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Switch to it'),
              value: _checkout,
              onChanged: (bool? value) =>
                  setState(() => _checkout = value ?? false),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Create')),
      ],
    );
  }
}

/// Asks for one branch name.
class GitBranchNameDialog extends StatefulWidget {
  const GitBranchNameDialog({
    required this.title,
    required this.action,
    this.initial = '',
    super.key,
  });

  final String title;
  final String action;
  final String initial;

  @override
  State<GitBranchNameDialog> createState() => _GitBranchNameDialogState();
}

class _GitBranchNameDialogState extends State<GitBranchNameDialog> {
  late final TextEditingController _name =
      TextEditingController(text: widget.initial);
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    final String name = _name.text.trim();
    final String? problem = branchNameProblem(name);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _name,
        autofocus: true,
        autocorrect: false,
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(
          labelText: 'Branch name',
          errorText: _error,
          errorMaxLines: 3,
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: Text(widget.action)),
      ],
    );
  }
}

Future<bool> _confirm(
  BuildContext context,
  String title,
  String body,
  String action,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: Text(body)),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

Future<bool> confirmKeepChanges(BuildContext context, String detail) =>
    _confirm(
      context,
      'Switch with uncommitted changes?',
      '$detail\n\nThey are not affected by this switch and will stay in your '
          'files on the other branch.',
      'Keep changes and switch',
    );

Future<bool> confirmDeleteBranch(BuildContext context, String name) =>
    _confirm(
      context,
      'Delete $name?',
      'The local branch is removed. Remote branches are not touched.',
      'Delete',
    );

Future<bool> confirmForceDelete(BuildContext context, GitLocalBranch branch) =>
    _confirm(
      context,
      'Delete unmerged branch?',
      '${branch.name} has commits that are not merged into the current branch '
          'or its upstream. Deleting it removes them from your branches.\n\n'
          'Last commit: ${branch.summary}',
      'Delete anyway',
    );

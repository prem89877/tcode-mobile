/// The add, edit, rename and remove dialogs of the Git remotes screen.
library;

import 'package:flutter/material.dart';
import 'package:pocket_code/services/git/git_remote.dart';

typedef GitRemoteForm = ({String name, String url, String pushUrl});

/// Adds a remote, or edits the addresses of [remote].
class GitRemoteDialog extends StatefulWidget {
  const GitRemoteDialog({this.remote, super.key});

  final GitRemoteEntry? remote;

  @override
  State<GitRemoteDialog> createState() => _GitRemoteDialogState();
}

class _GitRemoteDialogState extends State<GitRemoteDialog> {
  late final TextEditingController _name =
      TextEditingController(text: widget.remote?.name ?? '');
  late final TextEditingController _url =
      TextEditingController(text: widget.remote?.url ?? '');
  late final TextEditingController _pushUrl =
      TextEditingController(text: widget.remote?.pushUrl ?? '');
  String? _nameError;
  String? _urlError;
  String? _pushError;

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _pushUrl.dispose();
    super.dispose();
  }

  void _submit() {
    final String name = _name.text.trim();
    final String url = _url.text.trim();
    final String push = _pushUrl.text.trim();
    setState(() {
      _nameError = widget.remote == null ? remoteNameProblem(name) : null;
      _urlError = remoteUrlProblem(url);
      _pushError = push.isEmpty ? null : remoteUrlProblem(push);
    });
    if (_nameError == null && _urlError == null && _pushError == null) {
      Navigator.of(context).pop((name: name, url: url, pushUrl: push));
    }
  }

  Widget _field(
    TextEditingController controller,
    String label,
    String? error,
  ) =>
      TextField(
        controller: controller,
        autocorrect: false,
        enableSuggestions: false,
        keyboardType: TextInputType.url,
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(
          labelText: label,
          errorText: error,
          errorMaxLines: 3,
        ),
      );

  @override
  Widget build(BuildContext context) {
    final bool adding = widget.remote == null;
    return AlertDialog(
      title: Text(adding ? 'Add a remote' : 'Edit ${widget.remote!.name}'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (adding) _field(_name, 'Name', _nameError),
            _field(_url, 'HTTPS address', _urlError),
            _field(_pushUrl, 'Push address (optional)', _pushError),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Save')),
      ],
    );
  }
}

class GitRemoteRenameDialog extends StatefulWidget {
  const GitRemoteRenameDialog({required this.name, super.key});

  final String name;

  @override
  State<GitRemoteRenameDialog> createState() => _GitRemoteRenameDialogState();
}

class _GitRemoteRenameDialogState extends State<GitRemoteRenameDialog> {
  late final TextEditingController _name =
      TextEditingController(text: widget.name);
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    final String name = _name.text.trim();
    final String? problem = remoteNameProblem(name);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Rename ${widget.name}'),
      content: TextField(
        controller: _name,
        autofocus: true,
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(labelText: 'Name', errorText: _error),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Rename')),
      ],
    );
  }
}

Future<bool> confirmRemoveRemote(BuildContext context, String name) async {
  return await showDialog<bool>(
        context: context,
        builder: (BuildContext context) => AlertDialog(
          title: Text('Remove the remote "$name"?'),
          content: const Text(
            'Its address and remote-tracking branches are removed from this '
            'repository. Nothing on the server changes.',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Remove'),
            ),
          ],
        ),
      ) ??
      false;
}

/// Asked only when a pull found new commits on both sides.
Future<bool> confirmMergePull(BuildContext context, String remote) async =>
    await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('Merge remote changes?'),
        content: Text(
          'This branch and $remote both have new commits. Merging creates a '
          'merge commit. If there would be conflicts, your branch is not '
          'changed.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Merge'),
          ),
        ],
      ),
    ) ??
    false;

/// A local branch and, optionally, the name it gets on the remote.
typedef GitPushForm = ({String branch, String? remoteBranch});

class GitPushBranchDialog extends StatefulWidget {
  const GitPushBranchDialog({this.branch, super.key});

  final String? branch;

  @override
  State<GitPushBranchDialog> createState() => _GitPushBranchDialogState();
}

class _GitPushBranchDialogState extends State<GitPushBranchDialog> {
  late final TextEditingController _local =
      TextEditingController(text: widget.branch);
  final TextEditingController _remote = TextEditingController();

  @override
  void dispose() {
    _local.dispose();
    _remote.dispose();
    super.dispose();
  }

  void _submit() {
    final String branch = _local.text.trim();
    final String remote = _remote.text.trim();
    if (branch.isNotEmpty) {
      Navigator.of(context).pop<GitPushForm>(
        (branch: branch, remoteBranch: remote.isEmpty ? null : remote),
      );
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Push a branch'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            TextField(
              controller: _local,
              autocorrect: false,
              decoration: const InputDecoration(labelText: 'Local branch'),
            ),
            TextField(
              controller: _remote,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Remote branch (optional)',
              ),
              onSubmitted: (_) => _submit(),
            ),
          ],
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(onPressed: _submit, child: const Text('Push')),
        ],
      );
}

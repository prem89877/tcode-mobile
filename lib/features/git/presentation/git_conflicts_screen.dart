/// Lists the conflicted files of a merge, compares their sides and resolves
/// them. Editing happens in the app's own editor.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pocket_code/app/providers.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/data/models/file_node.dart';
import 'package:pocket_code/data/models/open_tab.dart';
import 'package:pocket_code/features/explorer/application/tree_controller.dart';
import 'package:pocket_code/features/tabs/application/tabs_controller.dart';
import 'package:pocket_code/features/workspace/application/workspace_controller.dart';
import 'package:pocket_code/services/git/git_conflict.dart';
import 'package:pocket_code/services/git/git_engine.dart';

String describeConflict(GitConflictType? type) => switch (type) {
      GitConflictType.bothModified => 'Changed on both sides',
      GitConflictType.bothAdded => 'Added on both sides',
      GitConflictType.bothDeleted => 'Deleted on both sides',
      GitConflictType.deletedByUs => 'Deleted by us, changed by them',
      GitConflictType.deletedByThem => 'Changed by us, deleted by them',
      GitConflictType.addedByUs => 'Added by us',
      GitConflictType.addedByThem => 'Added by them',
      null => 'Conflict',
    };

class GitConflictsScreen extends ConsumerStatefulWidget {
  const GitConflictsScreen({
    required this.path,
    this.rootIndex = 0,
    super.key,
  });

  final String path;
  final int rootIndex;

  @override
  ConsumerState<GitConflictsScreen> createState() => _GitConflictsScreenState();
}

class _GitConflictsScreenState extends ConsumerState<GitConflictsScreen> {
  List<GitFileChange>? _files;
  AppFailure? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final GitStatus status =
          await ref.read(gitEngineProvider).status(widget.path);
      if (mounted) {
        setState(() {
          _files = status.conflicts;
          _error = null;
        });
      }
    } on AppFailure catch (failure) {
      if (mounted) {
        setState(() => _error = failure);
      }
    }
  }

  Future<void> _open(GitFileChange file) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => GitConflictFileScreen(
          path: widget.path,
          rootIndex: widget.rootIndex,
          change: file,
        ),
      ),
    );
    if (mounted) {
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final List<GitFileChange>? files = _files;
    final AppFailure? error = _error;
    return Scaffold(
      appBar: AppBar(title: const Text('Resolve conflicts')),
      body: error != null
          ? Center(child: Text('${error.message}. ${error.hint}'))
          : files == null
              ? const Center(child: CircularProgressIndicator())
              : files.isEmpty
                  ? const Center(
                      child: Text('All conflicts are resolved. Go back to '
                          'finish the operation.'),
                    )
                  : ListView(
                      children: <Widget>[
                        for (final GitFileChange file in files)
                          ListTile(
                            leading: const Icon(Icons.warning_amber),
                            title: Text(file.path),
                            subtitle: Text(describeConflict(file.conflict)),
                            onTap: () => _open(file),
                          ),
                      ],
                    ),
    );
  }
}

class GitConflictFileScreen extends ConsumerStatefulWidget {
  const GitConflictFileScreen({
    required this.path,
    required this.change,
    this.rootIndex = 0,
    super.key,
  });

  final String path;
  final GitFileChange change;
  final int rootIndex;

  @override
  ConsumerState<GitConflictFileScreen> createState() =>
      _GitConflictFileScreenState();
}

class _GitConflictFileScreenState extends ConsumerState<GitConflictFileScreen> {
  GitConflictDetail? _detail;
  AppFailure? _error;
  bool _busy = false;

  String get _file => widget.change.path;

  String get _fileId => '${widget.path}/$_file';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final GitConflictDetail detail = await ref
          .read(gitConflictEngineProvider)
          .conflictDetail(widget.path, _file);
      if (mounted) {
        setState(() => _detail = detail);
      }
    } on AppFailure catch (failure) {
      if (mounted) {
        setState(() => _error = failure);
      }
    }
  }

  void _toast(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  bool _unsaved() {
    final bool unsaved = ref
        .read(tabsProvider)
        .tabs
        .any((OpenTab tab) => tab.node.id == _fileId && tab.isDirty);
    if (unsaved) {
      _toast('Save this file in the editor first.');
    }
    return unsaved;
  }

  Future<bool> _confirm(String title, String body, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (BuildContext context) => AlertDialog(
          title: Text(title),
          content: Text(body),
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

  /// Changes the index, then returns to the list.
  Future<void> _resolve(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
      if (ref.read(workspaceProvider) != null) {
        await ref.read(treeProvider.notifier).refresh();
        await ref.read(tabsProvider.notifier).onExternalChange(_fileId);
      }
      if (mounted) {
        Navigator.of(context).pop();
      }
    } on AppFailure catch (failure) {
      _toast('${failure.message}. ${failure.hint}');
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _accept(GitConflictSide side, GitConflictBlob? blob) async {
    if (_unsaved()) {
      return;
    }
    final String name = side.name;
    final bool confirmed = await _confirm(
      blob == null ? 'Delete the file?' : 'Use $name?',
      blob == null
          ? '"$name" deleted $_file. The file is removed, including any edits '
              'you made to it.'
          : '$_file is replaced with the "$name" version. Edits you made to it '
              'are lost.',
      blob == null ? 'Delete' : 'Use $name',
    );
    if (confirmed && mounted) {
      await _resolve(() => ref
          .read(gitConflictEngineProvider)
          .acceptSide(widget.path, _file, side));
    }
  }

  Future<void> _markResolved(GitConflictDetail detail) async {
    if (_unsaved()) {
      return;
    }
    final bool confirmed = await _confirm(
      'Mark as resolved?',
      !detail.workingExists
          ? '$_file does not exist now, so its deletion is recorded.'
          : detail.isBinary
              ? 'The file as it is now on disk is kept.'
              : 'The file as saved now is kept. Check that no conflict markers '
                  '(<<<<<<<, =======, >>>>>>>) are left.',
      'Mark resolved',
    );
    if (confirmed && mounted) {
      await _resolve(() =>
          ref.read(gitEngineProvider).stage(widget.path, <String>[_file]));
    }
  }

  /// Shows the work tree file in the editor, closing the Git screens.
  Future<void> _edit() async {
    final LiveRoot? root =
        ref.read(workspaceProvider)?.rootAt(widget.rootIndex);
    if (root == null) {
      _toast('The folder is not open.');
      return;
    }
    try {
      final FileSystemNode node = await root.provider.stat(_fileId);
      if (node is! FileNode || !mounted) {
        return;
      }
      await ref
          .read(tabsProvider.notifier)
          .open(node, widget.rootIndex, preview: false);
      if (!mounted) {
        return;
      }
      ref.read(treeProvider.notifier).setActiveFile(node.id);
      Navigator.of(context).popUntil((Route<void> route) => route.isFirst);
    } on AppFailure catch (failure) {
      _toast('${failure.message}. ${failure.hint}');
    }
  }

  Widget _side(String label, GitConflictBlob? blob) => Card(
        child: ExpansionTile(
          initiallyExpanded: blob?.text != null && label != 'Base',
          title: Text(label),
          subtitle: Text(blob == null
              ? 'No file on this side'
              : blob.isBinary
                  ? 'Binary file, ${blob.size} bytes'
                  : blob.text == null
                      ? 'Too large to show, ${blob.size} bytes'
                      : '${blob.size} bytes'),
          children: <Widget>[
            if (blob?.text case final String text)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(12),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: SelectableText(
                      text,
                      style: const TextStyle(fontFamily: 'monospace'),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final GitConflictDetail? detail = _detail;
    final AppFailure? error = _error;
    return Scaffold(
      appBar: AppBar(title: Text(_file)),
      body: error != null
          ? Center(child: Text('${error.message}. ${error.hint}'))
          : detail == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: <Widget>[
                    Text(describeConflict(widget.change.conflict)),
                    const SizedBox(height: 8),
                    _side('Base', detail.base),
                    _side('Ours (current branch)', detail.ours),
                    _side('Theirs (incoming change)', detail.theirs),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        if (detail.workingExists && !detail.isBinary)
                          OutlinedButton(
                            onPressed: _busy ? null : _edit,
                            child: const Text('Edit in editor'),
                          ),
                        if (detail.canAccept) ...<Widget>[
                          OutlinedButton(
                            onPressed: _busy
                                ? null
                                : () => _accept(
                                    GitConflictSide.ours, detail.ours),
                            child: const Text('Use ours'),
                          ),
                          OutlinedButton(
                            onPressed: _busy
                                ? null
                                : () => _accept(
                                    GitConflictSide.theirs, detail.theirs),
                            child: const Text('Use theirs'),
                          ),
                        ],
                        FilledButton(
                          onPressed:
                              _busy ? null : () => _markResolved(detail),
                          child: const Text('Mark resolved'),
                        ),
                      ],
                    ),
                  ],
                ),
    );
  }
}

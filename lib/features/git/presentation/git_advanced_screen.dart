/// Stashes, revert and cherry-pick, and finishing or aborting whichever of them
/// stopped. See docs/GIT_ADVANCED.md.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pocket_code/app/providers.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/data/models/open_tab.dart';
import 'package:pocket_code/features/explorer/application/tree_controller.dart';
import 'package:pocket_code/features/git/presentation/git_conflicts_screen.dart';
import 'package:pocket_code/features/tabs/application/tabs_controller.dart';
import 'package:pocket_code/features/workspace/application/workspace_controller.dart';
import 'package:pocket_code/services/git/git_advanced.dart';

class GitAdvancedScreen extends ConsumerStatefulWidget {
  const GitAdvancedScreen({
    required this.path,
    this.rootIndex = 0,
    super.key,
  });

  final String path;
  final int rootIndex;

  @override
  ConsumerState<GitAdvancedScreen> createState() => _GitAdvancedScreenState();
}

class _GitAdvancedScreenState extends ConsumerState<GitAdvancedScreen> {
  GitOperationState _state = const GitOperationState();
  List<GitCommitEntry> _stashes = const <GitCommitEntry>[];
  List<GitCommitEntry> _commits = const <GitCommitEntry>[];
  bool _loading = true;
  bool _busy = false;

  GitAdvancedEngine get _engine => ref.read(gitAdvancedEngineProvider);

  bool get _idle => _state.kind == GitOperationKind.none;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final GitOperationState state = await _engine.operationState(widget.path);
      final List<GitCommitEntry> stashes =
          await _engine.stashList(widget.path);
      final List<GitCommitEntry> commits =
          await _engine.pickableCommits(widget.path);
      if (mounted) {
        setState(() {
          _state = state;
          _stashes = stashes;
          _commits = commits;
        });
      }
    } on AppFailure catch (failure) {
      _report(failure);
    }
    if (mounted) {
      setState(() => _loading = false);
    }
  }

  void _toast(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  void _report(AppFailure failure) =>
      _toast('${failure.message}. ${failure.hint}');

  bool _unsaved() {
    final bool unsaved = ref.read(tabsProvider).tabs.any(
          (OpenTab tab) => tab.rootIndex == widget.rootIndex && tab.isDirty,
        );
    if (unsaved) {
      _toast('Save or close your unsaved files first.');
    }
    return unsaved;
  }

  /// One change at a time; files, tree and lists are read again afterwards.
  Future<void> _run(Future<void> Function() action) async {
    if (_busy || _unsaved()) {
      return;
    }
    setState(() => _busy = true);
    try {
      await action();
    } on AppFailure catch (failure) {
      _report(failure);
    }
    await _reloadFiles();
    await _load();
    if (mounted) {
      setState(() => _busy = false);
    }
  }

  Future<void> _reloadFiles() async {
    if (!mounted || ref.read(workspaceProvider) == null) {
      return;
    }
    await ref.read(treeProvider.notifier).refresh();
    if (!mounted) {
      return;
    }
    final List<String> open = <String>[
      for (final OpenTab tab in ref.read(tabsProvider).tabs)
        if (tab.rootIndex == widget.rootIndex) tab.node.id,
    ];
    for (final String id in open) {
      await ref.read(tabsProvider.notifier).onExternalChange(id);
    }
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

  void _finish(GitApplyResult result, String done) => _toast(
        switch (result.outcome) {
          GitApplyOutcome.completed => done,
          GitApplyOutcome.conflicts =>
            'Stopped with ${result.conflicts.length} conflicted file(s).',
          GitApplyOutcome.empty =>
            'Nothing to commit: the change is already there.',
        },
      );

  Future<void> _create() async {
    final ({String message, bool untracked})? choice =
        await showDialog<({String message, bool untracked})>(
      context: context,
      builder: (_) => const _StashDialog(),
    );
    if (choice == null) {
      return;
    }
    await _run(() async {
      await _engine.stashCreate(
        widget.path,
        message: choice.message,
        includeUntracked: choice.untracked,
      );
      _toast('Changes stashed.');
    });
  }

  Future<void> _stashAction(String action, GitCommitEntry stash) async {
    switch (action) {
      case 'files':
        try {
          final List<String> files =
              await _engine.stashFiles(widget.path, stash.id);
          if (!mounted) {
            return;
          }
          await showDialog<void>(
            context: context,
            builder: (BuildContext context) => SimpleDialog(
              title: Text(stash.summary),
              children: <Widget>[
                for (final String file in files)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Text(file),
                  ),
              ],
            ),
          );
        } on AppFailure catch (failure) {
          _report(failure);
        }
      case 'apply' || 'pop':
        await _run(() async => _finish(
              await _engine.stashApply(widget.path, stash.id,
                  drop: action == 'pop'),
              action == 'pop' ? 'Stash popped.' : 'Stash applied.',
            ));
      case 'drop':
        if (await _confirm('Drop this stash?',
            '"${stash.summary}" cannot be restored from the app.', 'Drop')) {
          await _run(() => _engine.stashDrop(widget.path, stash.id));
        }
    }
  }

  Future<void> _pick(GitCommitEntry commit) async {
    final bool revert = commit.inHead;
    final bool confirmed = await _confirm(
      revert ? 'Revert ${commit.shortId}?' : 'Cherry-pick ${commit.shortId}?',
      revert
          ? 'A new commit "Revert "${commit.summary}"" undoes this change. '
              'History is not rewritten.'
          : '"${commit.summary}" is committed onto the current branch.',
      revert ? 'Revert' : 'Cherry-pick',
    );
    if (confirmed) {
      await _run(() async => _finish(
            revert
                ? await _engine.revert(widget.path, commit.id)
                : await _engine.cherryPick(widget.path, commit.id),
            revert ? 'Commit reverted.' : 'Commit cherry-picked.',
          ));
    }
  }

  Future<void> _continue() async {
    final String message = _state.message?.trim() ?? '';
    if (await _confirm('Commit the result?', message, 'Commit')) {
      await _run(() async {
        await ref.read(gitHistoryEngineProvider).commit(widget.path, message);
        _toast('Committed.');
      });
    }
  }

  Future<void> _abort() async {
    if (await _confirm(
      'Abort?',
      'Files go back to the last commit. Your resolutions are discarded. A '
          'stash stays in the list.',
      'Abort',
    )) {
      await _run(() => _engine.abortOperation(widget.path));
    }
  }

  Future<void> _resolve() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => GitConflictsScreen(
          path: widget.path,
          rootIndex: widget.rootIndex,
        ),
      ),
    );
    await _load();
  }

  Widget _banner() => Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                switch (_state.kind) {
                  GitOperationKind.cherryPick => 'Cherry-pick in progress',
                  GitOperationKind.revert => 'Revert in progress',
                  GitOperationKind.stash => 'Stash apply has conflicts',
                  GitOperationKind.unmerged => 'There are unresolved files',
                  GitOperationKind.other ||
                  GitOperationKind.none =>
                    'Finish the current operation first (see Branches)',
                },
              ),
              Wrap(
                spacing: 8,
                children: <Widget>[
                  if (_state.conflicts.isNotEmpty &&
                      _state.kind != GitOperationKind.other)
                    FilledButton.tonal(
                      onPressed: _busy ? null : _resolve,
                      child: const Text('Resolve conflicts'),
                    ),
                  if (_state.canContinue)
                    FilledButton(
                      onPressed: _busy ? null : _continue,
                      child: const Text('Commit'),
                    ),
                  if (_state.canAbort)
                    TextButton(
                      onPressed: _busy ? null : _abort,
                      child: const Text('Abort'),
                    ),
                ],
              ),
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final bool enabled = _idle && !_busy;
    final TextStyle? heading = Theme.of(context).textTheme.titleSmall;
    return Scaffold(
      appBar: AppBar(title: const Text('Stash and commits')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(12),
              children: <Widget>[
                if (_busy) const LinearProgressIndicator(),
                if (!_idle) _banner(),
                Row(
                  children: <Widget>[
                    Expanded(child: Text('Stashes', style: heading)),
                    OutlinedButton(
                      onPressed: enabled ? _create : null,
                      child: const Text('Stash changes'),
                    ),
                  ],
                ),
                if (_stashes.isEmpty) const Text('No stashes.'),
                for (final GitCommitEntry stash in _stashes)
                  ListTile(
                    title: Text(stash.summary),
                    subtitle: Text(stash.shortId),
                    trailing: PopupMenuButton<String>(
                      tooltip: 'Stash actions',
                      enabled: !_busy,
                      onSelected: (String action) =>
                          _stashAction(action, stash),
                      itemBuilder: (_) => <PopupMenuEntry<String>>[
                        const PopupMenuItem<String>(
                            value: 'files', child: Text('Show files')),
                        PopupMenuItem<String>(
                            value: 'apply',
                            enabled: _idle,
                            child: const Text('Apply')),
                        PopupMenuItem<String>(
                            value: 'pop',
                            enabled: _idle,
                            child: const Text('Pop')),
                        const PopupMenuItem<String>(
                            value: 'drop', child: Text('Drop')),
                      ],
                    ),
                  ),
                const Divider(),
                Text('Recent commits', style: heading),
                for (final GitCommitEntry commit in _commits)
                  ListTile(
                    title: Text(commit.summary,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text('${commit.shortId} · ${commit.author}'),
                    trailing: commit.parents == 1
                        ? TextButton(
                            onPressed: enabled ? () => _pick(commit) : null,
                            child: Text(
                                commit.inHead ? 'Revert' : 'Cherry-pick'),
                          )
                        : null,
                  ),
              ],
            ),
    );
  }
}

class _StashDialog extends StatefulWidget {
  const _StashDialog();

  @override
  State<_StashDialog> createState() => _StashDialogState();
}

class _StashDialogState extends State<_StashDialog> {
  final TextEditingController _message = TextEditingController();
  bool _untracked = false;

  @override
  void dispose() {
    _message.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Stash changes'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            TextField(
              controller: _message,
              decoration:
                  const InputDecoration(labelText: 'Message (optional)'),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _untracked,
              onChanged: (bool? value) =>
                  setState(() => _untracked = value ?? false),
              title: const Text('Include untracked files'),
              subtitle: const Text(
                  'They are removed from the folder until you apply.'),
            ),
          ],
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(
              (message: _message.text, untracked: _untracked),
            ),
            child: const Text('Stash'),
          ),
        ],
      );
}

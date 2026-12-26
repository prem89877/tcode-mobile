import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pocket_code/app/providers.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/features/git/application/git_status_store.dart';
import 'package:pocket_code/features/git/presentation/git_branches_screen.dart';
import 'package:pocket_code/features/git/presentation/git_conflicts_screen.dart';
import 'package:pocket_code/features/git/presentation/git_diff_view.dart';
import 'package:pocket_code/features/git/presentation/git_history_screen.dart';
import 'package:pocket_code/features/git/presentation/git_remotes_screen.dart';
import 'package:pocket_code/features/tabs/application/tabs_controller.dart';
import 'package:pocket_code/features/terminal/terminal_screen.dart';
import 'package:pocket_code/features/workspace/application/workspace_controller.dart';
import 'package:pocket_code/services/git/git_engine.dart';
import 'package:pocket_code/services/git/git_history.dart';
import 'package:pocket_code/services/git/git_worktree.dart';

/// Opens Source Control for the folder holding the active tab.
Future<void> runGitSourceControl(BuildContext context, WidgetRef ref) async {
  void toast(String message) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
  final OpenWorkspace? open = ref.read(workspaceProvider);
  final int rootIndex = ref.read(tabsProvider).active?.rootIndex ?? 0;
  final LiveRoot? root = open?.rootAt(rootIndex);
  if (root == null) {
    toast('Open a Git repository first.');
    return;
  }
  switch (resolveGitWorktree(root.root)) {
    case DirectWorktree(:final String path):
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) =>
              GitSourceControlScreen(path: path, rootIndex: rootIndex),
        ),
      );
    case CopyRequiredWorktree(:final String reason):
      toast(reason);
    case UnavailableWorktree(:final String reason):
      toast(reason);
  }
}

class GitSourceControlScreen extends ConsumerStatefulWidget {
  const GitSourceControlScreen({
    required this.path,
    this.rootIndex = 0,
    super.key,
  });
  final String path;
  final int rootIndex;

  @override
  ConsumerState<GitSourceControlScreen> createState() =>
      _GitSourceControlScreenState();
}

class _GitSourceControlScreenState
    extends ConsumerState<GitSourceControlScreen> {
  final TextEditingController _message = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _message.dispose();
    super.dispose();
  }

  void _toast(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(text)));
    }
  }

  /// One operation at a time, with its failure shown.
  Future<void> _run(Future<void> Function() action) async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      await action();
    } on AppFailure catch (failure) {
      _toast('${failure.message}. ${failure.hint}');
    } finally {
      // Any other error must not leave every button disabled.
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _commit(GitStatusStore store) => _run(() async {
    final GitHistoryEngine engine = ref.read(gitHistoryEngineProvider);
    if (await engine.identity(widget.path) == null) {
      final GitIdentity? identity = await _askIdentity();
      if (identity == null) {
        return;
      }
      await engine.setIdentity(widget.path, identity);
    }
    await engine.commit(widget.path, _message.text.trim());
    _message.clear();
    await store.refresh();
    _toast('Committed.');
  });

  Future<GitIdentity?> _askIdentity() async {
    if (!mounted) {
      return null;
    }
    String name = '';
    String email = '';
    return showDialog<GitIdentity>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('Who is committing?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            TextField(
              decoration: const InputDecoration(labelText: 'Name'),
              onChanged: (String v) => name = v.trim(),
            ),
            TextField(
              decoration: const InputDecoration(labelText: 'Email'),
              keyboardType: TextInputType.emailAddress,
              onChanged: (String v) => email = v.trim(),
            ),
          ],
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              if (name.isNotEmpty && email.isNotEmpty) {
                Navigator.pop(context, GitIdentity(name: name, email: email));
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  /// Opens another screen and rescans when it closes.
  Future<void> _visit(
    GitStatusStore store,
    Future<void> Function() open,
  ) async {
    await open();
    if (mounted) {
      await store.refresh();
    }
  }

  Future<void> _push(Widget screen) =>
      Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => screen));

  Widget _link(IconData icon, String title, VoidCallback onTap) => ListTile(
    leading: Icon(icon),
    title: Text(title),
    onTap: _busy ? null : onTap,
  );

  Widget _file(
    GitStatusStore store,
    GitFileChange change, {
    required bool staged,
  }) => ListTile(
    dense: true,
    title: Text(change.path),
    subtitle: Text((staged ? change.staged : change.unstaged)!.name),
    onTap: () => _push(
      GitDiffScreen(
        title: change.path,
        load: () => ref
            .read(gitHistoryEngineProvider)
            .diff(widget.path, staged: staged, file: change.path),
      ),
    ),
    trailing: IconButton(
      tooltip: staged ? 'Unstage' : 'Stage',
      icon: Icon(staged ? Icons.remove : Icons.add),
      onPressed: _busy
          ? null
          : () => _run(
              () => staged ? store.unstage(change) : store.stage(change),
            ),
    ),
  );

  Widget _heading(String title, String action, VoidCallback? onPressed) =>
      ListTile(
        title: Text(title, style: Theme.of(context).textTheme.titleSmall),
        trailing: TextButton(
          onPressed: _busy ? null : onPressed,
          child: Text(action),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final GitStatusStore store = ref.watch(gitStatusProvider(widget.path));
    return ValueListenableBuilder<GitStatusState>(
      valueListenable: store,
      builder: (BuildContext context, GitStatusState state, _) {
        final List<GitFileChange> all =
            state.status?.entries ?? const <GitFileChange>[];
        final List<GitFileChange> conflicts = <GitFileChange>[
          for (final GitFileChange c in all)
            if (c.isConflicted) c,
        ];
        final List<GitFileChange> staged = <GitFileChange>[
          for (final GitFileChange c in all)
            if (c.staged != null && !c.isConflicted) c,
        ];
        final List<GitFileChange> changes = <GitFileChange>[
          for (final GitFileChange c in all)
            if (c.unstaged != null && !c.isConflicted) c,
        ];
        return Scaffold(
          appBar: AppBar(
            title: Text(state.status?.branch ?? 'Source Control'),
            actions: <Widget>[
              IconButton(
                tooltip: 'Refresh',
                icon: const Icon(Icons.refresh),
                onPressed: store.refresh,
              ),
            ],
          ),
          body: ListView(
            children: <Widget>[
              if (state.isLoading || _busy) const LinearProgressIndicator(),
              if (state.failure case final AppFailure failure)
                ListTile(
                  title: Text(failure.message),
                  subtitle: Text(failure.hint),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: TextField(
                  controller: _message,
                  minLines: 1,
                  maxLines: 4,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: 'Commit message',
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: FilledButton(
                  onPressed:
                      _busy ||
                          staged.isEmpty ||
                          conflicts.isNotEmpty ||
                          _message.text.trim().isEmpty
                      ? null
                      : () => _commit(store),
                  child: const Text('Commit'),
                ),
              ),
              if (conflicts.isNotEmpty)
                _link(
                  Icons.warning_amber,
                  'Resolve ${conflicts.length} conflicted file(s)',
                  () => _visit(
                    store,
                    () => _push(
                      GitConflictsScreen(
                        path: widget.path,
                        rootIndex: widget.rootIndex,
                      ),
                    ),
                  ),
                ),
              _heading(
                'Staged Changes (${staged.length})',
                'Unstage all',
                staged.isEmpty ? null : () => _run(store.unstageAll),
              ),
              for (final GitFileChange c in staged)
                _file(store, c, staged: true),
              _heading(
                'Changes (${changes.length})',
                'Stage all',
                // Staging everything would mark conflicts as resolved.
                changes.isEmpty || conflicts.isNotEmpty
                    ? null
                    : () => _run(store.stageAll),
              ),
              for (final GitFileChange c in changes)
                _file(store, c, staged: false),
              const Divider(),
              _link(
                Icons.history,
                'History',
                () => _visit(
                  store,
                  () => _push(GitHistoryScreen(path: widget.path)),
                ),
              ),
              _link(
                Icons.account_tree_outlined,
                'Branches, pull, push, stash',
                () => _visit(store, () => runGitBranches(context, ref)),
              ),
              _link(
                Icons.cloud_outlined,
                'Remotes and fetch',
                () => _visit(store, () => runGitRemotes(context, ref)),
              ),
              _link(
                Icons.terminal,
                'Terminal',
                () => _visit(store, () => runTerminal(context, ref)),
              ),
            ],
          ),
        );
      },
    );
  }
}

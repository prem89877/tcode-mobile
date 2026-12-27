/// The drawer's Source Control tab: the changes and history of the repository
/// holding the active file.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pocket_code/app/providers.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/features/git/application/git_status_store.dart';
import 'package:pocket_code/features/git/presentation/git_conflicts_screen.dart';
import 'package:pocket_code/features/git/presentation/git_diff_view.dart';
import 'package:pocket_code/features/git/presentation/git_history_screen.dart';
import 'package:pocket_code/features/git/presentation/git_project_actions.dart';
import 'package:pocket_code/features/git/presentation/source_control/git_flows.dart';
import 'package:pocket_code/features/git/presentation/source_control/repository_sheet.dart';
import 'package:pocket_code/features/tabs/application/tabs_controller.dart';
import 'package:pocket_code/features/workspace/application/workspace_controller.dart';
import 'package:pocket_code/services/git/git_engine.dart';
import 'package:pocket_code/services/git/git_worktree.dart';

class SourceControlTab extends ConsumerWidget {
  const SourceControlTab({this.onProposeChanges, super.key});

  /// Opens the pull request screen for a root, also without a repository.
  final void Function(LiveRoot root, int rootIndex)? onProposeChanges;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final OpenWorkspace? open = ref.watch(workspaceProvider);
    final int rootIndex = ref.watch(tabsProvider).active?.rootIndex ?? 0;
    final LiveRoot? root = open?.rootAt(rootIndex);
    final VoidCallback? propose = root == null || onProposeChanges == null
        ? null
        : () => onProposeChanges!(root, rootIndex);
    if (root == null) {
      return const _NoRepository(message: 'No folder is open.');
    }
    return switch (resolveGitWorktree(root.root)) {
      DirectWorktree(:final String path) => RepositoryView(
          key: ValueKey<String>(path),
          target: (path: path, name: root.root.name, rootIndex: rootIndex),
          onProposeChanges: propose,
        ),
      CopyRequiredWorktree(:final String reason) =>
        _NoRepository(message: reason, onProposeChanges: propose),
      UnavailableWorktree(:final String reason) =>
        _NoRepository(message: reason, onProposeChanges: propose),
    };
  }
}

class _NoRepository extends ConsumerWidget {
  const _NoRepository({required this.message, this.onProposeChanges});

  final String message;
  final VoidCallback? onProposeChanges;

  @override
  Widget build(BuildContext context, WidgetRef ref) => ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          Text(message, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () => runGitInit(context, ref),
            child: const Text('Initialize Repository'),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: () => runGitClone(context, ref),
            child: const Text('Clone Repository'),
          ),
          if (onProposeChanges != null)
            TextButton(
              onPressed: onProposeChanges,
              child: const Text('Create Pull/Merge Request'),
            ),
        ],
      );
}

class RepositoryView extends ConsumerStatefulWidget {
  const RepositoryView({
    required this.target,
    this.onProposeChanges,
    super.key,
  });

  final GitTarget target;
  final VoidCallback? onProposeChanges;

  @override
  ConsumerState<RepositoryView> createState() => _RepositoryViewState();
}

class _RepositoryViewState extends ConsumerState<RepositoryView> {
  final TextEditingController _message = TextEditingController();
  bool _history = false;
  bool _searching = false;
  bool _busy = false;
  String _filter = '';

  @override
  void dispose() {
    _message.dispose();
    super.dispose();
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
      if (mounted) {
        gitToast(context, '${failure.message}. ${failure.hint}');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _visit(GitStatusStore store, Widget screen) async {
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => screen));
    if (mounted) {
      await store.refresh();
    }
  }

  void _sheet(GitStatusStore store) => showRepositorySheet(
        context,
        ref,
        target: widget.target,
        store: store,
        onProposeChanges: widget.onProposeChanges,
      );

  @override
  Widget build(BuildContext context) {
    final GitStatusStore store =
        ref.watch(gitStatusProvider(widget.target.path));
    return ValueListenableBuilder<GitStatusState>(
      valueListenable: store,
      builder: (BuildContext context, GitStatusState state, _) {
        final GitStatus? status = state.status;
        if (status == null) {
          final AppFailure? failure = state.failure;
          return failure == null
              ? const Center(child: CircularProgressIndicator())
              : _NoRepository(
                  message: '${failure.message}. ${failure.hint}',
                  onProposeChanges: widget.onProposeChanges,
                );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _header(store),
            if (_searching)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: TextField(
                  autofocus: true,
                  decoration: const InputDecoration(hintText: 'Filter files'),
                  onChanged: (String v) =>
                      setState(() => _filter = v.toLowerCase()),
                ),
              ),
            _tabs(store, status),
            if (state.isLoading || _busy)
              const LinearProgressIndicator(minHeight: 2)
            else
              const Divider(height: 2),
            if (state.failure case final AppFailure failure)
              ListTile(
                title: Text(failure.message),
                subtitle: Text(failure.hint),
              ),
            Expanded(
              child: _history
                  ? GitHistoryScreen(path: widget.target.path, embedded: true)
                  : _changes(store, status),
            ),
          ],
        );
      },
    );
  }

  Widget _header(GitStatusStore store) => Row(
        children: <Widget>[
          const SizedBox(width: 16),
          Expanded(
            child: Text(
              'Repository',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          IconButton(
            tooltip: 'Search changes',
            icon: const Icon(Icons.search),
            onPressed: () => setState(() {
              _searching = !_searching;
              _filter = '';
            }),
          ),
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: store.refresh,
          ),
          IconButton(
            tooltip: 'Repository actions',
            icon: const Icon(Icons.more_horiz),
            onPressed: () => _sheet(store),
          ),
        ],
      );

  Widget _tabs(GitStatusStore store, GitStatus status) {
    Widget tab(String label, bool history) => TextButton(
          onPressed: () => setState(() => _history = history),
          style: TextButton.styleFrom(
            minimumSize: const Size(48, 48),
            foregroundColor: _history == history
                ? Theme.of(context).colorScheme.primary
                : Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          child: Text(label),
        );
    return Row(
      children: <Widget>[
        const SizedBox(width: 4),
        tab('Changes', false),
        tab('History', true),
        Expanded(
          child: Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ActionChip(
                avatar: const Icon(Icons.call_split, size: 16),
                label: Text(
                  status.branch,
                  overflow: TextOverflow.ellipsis,
                ),
                onPressed: () => _sheet(store),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _changes(GitStatusStore store, GitStatus status) {
    bool shown(GitFileChange c) => c.path.toLowerCase().contains(_filter);
    final List<GitFileChange> conflicts = <GitFileChange>[
      for (final GitFileChange c in status.entries)
        if (c.isConflicted) c,
    ];
    final List<GitFileChange> staged = <GitFileChange>[
      for (final GitFileChange c in status.entries)
        if (c.staged != null && !c.isConflicted) c,
    ];
    final List<GitFileChange> unstaged = <GitFileChange>[
      for (final GitFileChange c in status.entries)
        if (c.unstaged != null && !c.isConflicted) c,
    ];
    if (status.entries.isEmpty) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.check_circle_outline, size: 48),
            SizedBox(height: 8),
            Text('Nothing to commit'),
          ],
        ),
      );
    }
    final bool canCommit = !_busy &&
        staged.isNotEmpty &&
        conflicts.isEmpty &&
        _message.text.trim().isNotEmpty;
    return ListView(
      children: <Widget>[
        if (conflicts.isNotEmpty)
          ListTile(
            leading: const Icon(Icons.warning_amber),
            title: Text('Resolve ${conflicts.length} conflicted file(s)'),
            onTap: () => _visit(
              store,
              GitConflictsScreen(
                path: widget.target.path,
                rootIndex: widget.target.rootIndex,
              ),
            ),
          ),
        _heading(
          'Staged (${staged.length})',
          'Unstage all',
          staged.isEmpty ? null : () => _run(store.unstageAll),
        ),
        for (final GitFileChange c in staged.where(shown))
          _file(store, c, staged: true),
        if (unstaged.isNotEmpty) ...<Widget>[
          _heading(
            'Not staged (${unstaged.length})',
            'Stage all',
            // Staging everything would mark conflicts as resolved.
            conflicts.isNotEmpty ? null : () => _run(store.stageAll),
          ),
          for (final GitFileChange c in unstaged.where(shown))
            _file(store, c, staged: false),
        ],
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: TextField(
            controller: _message,
            minLines: 1,
            maxLines: 4,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: 'Commit message'),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: FilledButton(
            onPressed: canCommit
                ? () => _run(() async {
                      if (await commitStaged(
                        context,
                        ref,
                        widget.target,
                        _message.text,
                      )) {
                        _message.clear();
                        await store.refresh();
                      }
                    })
                : null,
            child: const Text('Commit'),
          ),
        ),
      ],
    );
  }

  Widget _heading(String title, String action, VoidCallback? onPressed) =>
      Padding(
        padding: const EdgeInsets.only(left: 16, right: 4),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(title, style: Theme.of(context).textTheme.titleSmall),
            ),
            TextButton(
              onPressed: _busy ? null : onPressed,
              child: Text(action),
            ),
          ],
        ),
      );

  Widget _file(
    GitStatusStore store,
    GitFileChange change, {
    required bool staged,
  }) {
    final GitChangeType type = (staged ? change.staged : change.unstaged)!;
    final String letter = switch (type) {
      GitChangeType.added || GitChangeType.untracked => 'A',
      GitChangeType.deleted => 'D',
      _ => 'M',
    };
    return ListTile(
      contentPadding: const EdgeInsets.only(left: 16, right: 4),
      leading: Text(letter, semanticsLabel: type.name),
      title: Text(change.path, overflow: TextOverflow.ellipsis),
      onTap: () => _visit(
        store,
        GitDiffScreen(
          title: change.path,
          load: () => ref
              .read(gitHistoryEngineProvider)
              .diff(widget.target.path, staged: staged, file: change.path),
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
  }
}

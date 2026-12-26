/// The "Git branches" screen: local and remote-tracking branches, switch,
/// create, rename, delete, upstream, pull, push and prune.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pocket_code/app/providers.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/data/models/open_tab.dart';
import 'package:pocket_code/features/explorer/application/tree_controller.dart';
import 'package:pocket_code/features/git/presentation/git_advanced_screen.dart';
import 'package:pocket_code/features/git/presentation/git_branch_dialogs.dart';
import 'package:pocket_code/features/git/presentation/git_conflicts_screen.dart';
import 'package:pocket_code/features/git/presentation/git_merge_widgets.dart';
import 'package:pocket_code/features/git/presentation/git_remote_dialogs.dart';
import 'package:pocket_code/features/tabs/application/tabs_controller.dart';
import 'package:pocket_code/features/workspace/application/workspace_controller.dart';
import 'package:pocket_code/services/git/git_branch.dart';
import 'package:pocket_code/services/git/git_engine.dart';
import 'package:pocket_code/services/git/git_history.dart';
import 'package:pocket_code/services/git/git_merge.dart';
import 'package:pocket_code/services/git/git_remote.dart';
import 'package:pocket_code/services/git/git_worktree.dart';

/// Opens the screen for the folder holding the active tab.
Future<void> runGitBranches(BuildContext context, WidgetRef ref) async {
  final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
  void toast(String message) => messenger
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
          builder: (_) => GitBranchesScreen(
            path: path,
            name: root.root.name,
            rootIndex: rootIndex,
          ),
        ),
      );
    case CopyRequiredWorktree(:final String reason):
      toast(reason);
    case UnavailableWorktree(:final String reason):
      toast(reason);
  }
}

enum _Local {
  checkout,
  branchFrom,
  rename,
  delete,
  setUpstream,
  removeUpstream,
  pull,
  push,
  merge,
}

class GitBranchesScreen extends ConsumerStatefulWidget {
  const GitBranchesScreen({
    required this.path,
    required this.name,
    this.rootIndex = 0,
    super.key,
  });

  /// The repository's real folder.
  final String path;
  final String name;

  /// The workspace root whose files a switch or pull changes.
  final int rootIndex;

  @override
  ConsumerState<GitBranchesScreen> createState() => _GitBranchesScreenState();
}

class _GitBranchesScreenState extends ConsumerState<GitBranchesScreen> {
  GitBranchList? _list;
  GitMergeState? _merge;
  AppFailure? _error;
  bool _busy = false;

  GitBranchService get _service => ref.read(gitBranchServiceProvider);

  GitMergeService get _merges => ref.read(gitMergeServiceProvider);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    GitMergeState? merge;
    try {
      merge = await _merges.state(widget.path);
    } on AppFailure {
      // The list below reports what is wrong with the repository.
    }
    try {
      final GitBranchList list = await _service.list(widget.path);
      if (mounted) {
        setState(() {
          _list = list;
          _merge = merge;
          _error = null;
        });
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

  void _report(AppFailure failure) =>
      _toast('${failure.message}. ${failure.hint}');

  /// One change at a time, then the list is read again.
  Future<void> _run(Future<void> Function() action) async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      await action();
    } on AppFailure catch (failure) {
      _report(failure);
    }
    await _load();
    if (mounted) {
      setState(() => _busy = false);
    }
  }

  bool _unsaved() {
    final bool unsaved = ref.read(tabsProvider).tabs.any(
          (OpenTab tab) => tab.rootIndex == widget.rootIndex && tab.isDirty,
        );
    if (unsaved) {
      _toast('Save or close your unsaved files first.');
    }
    return unsaved;
  }

  /// Files were rewritten: re-read the tree and the open tabs.
  Future<void> _reloadFiles() async {
    if (!mounted) {
      return;
    }
    if (ref.read(workspaceProvider) == null) {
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

  /// Runs a switch. Uncommitted changes are carried over only after asking.
  Future<void> _switching(
    Future<void> Function(bool keepChanges) action,
    String done,
  ) async {
    if (_unsaved()) {
      return;
    }
    await _run(() async {
      try {
        await action(false);
      } on GitUncommittedChangesFailure catch (failure) {
        if (!mounted || !await confirmKeepChanges(context, failure.hint)) {
          return;
        }
        await action(true);
      }
      await _reloadFiles();
      _toast(done);
    });
  }

  Future<void> _create({String? start}) async {
    final GitBranchList? list = _list;
    if (list == null) {
      return;
    }
    List<GitCommitInfo> commits = const <GitCommitInfo>[];
    if (start == null) {
      try {
        commits = (await ref.read(gitHistoryEngineProvider).log(widget.path))
            .commits;
      } on AppFailure {
        // The branch can still be created from HEAD.
      }
    }
    if (!mounted) {
      return;
    }
    final GitNewBranch? form = await showDialog<GitNewBranch>(
      context: context,
      builder: (_) => GitNewBranchDialog(commits: commits, start: start),
    );
    if (form == null) {
      return;
    }
    if (form.checkout) {
      await _switching(
        (bool keep) => _service.create(
          widget.path,
          form.name,
          start: form.start,
          checkout: true,
          keepChanges: keep,
        ),
        'Switched to ${form.name}.',
      );
    } else {
      await _run(
        () => _service.create(widget.path, form.name, start: form.start),
      );
    }
  }

  Future<void> _rename(GitLocalBranch branch) async {
    final String? name = await showDialog<String>(
      context: context,
      builder: (_) => GitBranchNameDialog(
        title: 'Rename ${branch.name}',
        action: 'Rename',
        initial: branch.name,
      ),
    );
    if (name != null && name != branch.name) {
      await _run(() => _service.rename(widget.path, branch.name, name));
    }
  }

  Future<void> _delete(GitLocalBranch branch) async {
    if (!await confirmDeleteBranch(context, branch.name)) {
      return;
    }
    await _run(() async {
      try {
        await _service.delete(widget.path, branch.name);
      } on GitBranchNotMergedFailure {
        if (!mounted || !await confirmForceDelete(context, branch)) {
          return;
        }
        await _service.delete(widget.path, branch.name,
            confirmedTip: branch.id);
      }
    });
  }

  Future<void> _setUpstream(GitLocalBranch branch) async {
    final List<GitRemoteBranch> choices = _list?.remote ?? <GitRemoteBranch>[];
    if (choices.isEmpty) {
      _toast('Fetch from a remote first.');
      return;
    }
    final String? ref = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => SimpleDialog(
        title: Text('Upstream of ${branch.name}'),
        children: <Widget>[
          for (final GitRemoteBranch remote in choices)
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(remote.name),
              child: Text(remote.name),
            ),
        ],
      ),
    );
    if (ref != null) {
      await _run(() => _service.setUpstream(widget.path, branch.name, ref));
    }
  }

  Future<void> _pull(GitLocalBranch branch, {bool allowMerge = false}) async {
    final String? remote = branch.upstreamRemote;
    if (remote == null) {
      _toast('Set an upstream for ${branch.name} first.');
      return;
    }
    if (!branch.isCurrent) {
      await _run(() async {
        final GitBranchUpdate result =
            await _service.update(widget.path, branch);
        _toast(result == GitBranchUpdate.upToDate
            ? '${branch.name} is already up to date.'
            : 'Updated ${branch.name}.');
      });
      return;
    }
    if (_unsaved()) {
      return;
    }
    bool diverged = false;
    await _run(() async {
      try {
        final GitPullResult result = await ref
            .read(gitRemoteServiceProvider)
            .pull(widget.path, remote: remote, allowMerge: allowMerge);
        if (result.outcome != GitPullOutcome.upToDate) {
          await _reloadFiles();
        }
        _toast(result.outcome == GitPullOutcome.upToDate
            ? 'Already up to date.'
            : 'Updated ${branch.name}.');
      } on GitDivergedFailure {
        if (allowMerge) {
          rethrow;
        }
        diverged = true;
      }
    });
    if (diverged && mounted && await confirmMergePull(context, remote)) {
      await _pull(branch, allowMerge: true);
    }
  }

  Future<void> _push(GitLocalBranch branch) => _run(() async {
        final GitPushResult result =
            await ref.read(gitRemoteServiceProvider).push(
                  widget.path,
                  remote: branch.upstreamRemote,
                  branch: branch.name,
                );
        final String note =
            result.upstreamFailed ? ' The upstream was not saved.' : '';
        _toast('Pushed to ${result.branch}.$note');
      });

  Future<void> _prune(String remote) => _run(() async {
        final List<String> gone = await _service.prune(widget.path, remote);
        _toast(gone.isEmpty
            ? 'Nothing to prune on $remote.'
            : 'Removed ${gone.join(', ')}.');
      });

  /// Merges into the current branch; [fetch] downloads the remote first.
  Future<void> _mergeFrom(String name, {GitRemoteBranch? fetch}) async {
    final String? current = _list?.current;
    if (current == null || _unsaved()) {
      return;
    }
    final GitMergeMode? mode = await showDialog<GitMergeMode>(
      context: context,
      builder: (_) => GitMergeDialog(source: name, target: current),
    );
    if (mode == null) {
      return;
    }
    await _run(() async {
      if (fetch != null) {
        await ref
            .read(gitRemoteServiceProvider)
            .fetch(widget.path, remote: fetch.remote);
      }
      final GitMergeResult result = fetch == null
          ? await _merges.mergeLocal(widget.path, name, mode: mode)
          : await _merges.mergeRemote(widget.path, name, mode: mode);
      // Conflict markers and merged files are now on disk.
      if (result.outcome != GitMergeOutcome.upToDate) {
        await _reloadFiles();
      }
      _toast(describeMerge(result, name));
    });
  }

  Future<void> _abortMerge() async {
    if (_unsaved() || !await confirmAbortMerge(context)) {
      return;
    }
    await _run(() async {
      await _merges.abort(widget.path);
      await _reloadFiles();
      _toast('Merge aborted.');
    });
  }

  Future<void> _openAdvanced() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => GitAdvancedScreen(
          path: widget.path,
          rootIndex: widget.rootIndex,
        ),
      ),
    );
    if (mounted) {
      await _load();
    }
  }

  Future<void> _resolveConflicts() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => GitConflictsScreen(
          path: widget.path,
          rootIndex: widget.rootIndex,
        ),
      ),
    );
    if (mounted) {
      await _load();
    }
  }

  Future<void> _commitMerge(GitMergeState merge) async {
    if (_unsaved()) {
      return;
    }
    final String? message = await showDialog<String>(
      context: context,
      builder: (_) => GitMergeCommitDialog(message: merge.message ?? ''),
    );
    if (message == null) {
      return;
    }
    await _run(() async {
      await ref.read(gitHistoryEngineProvider).commit(widget.path, message);
      await _reloadFiles();
      _toast('Merge committed.');
    });
  }

  Future<void> _track(GitRemoteBranch remote) async {
    final String? name = await showDialog<String>(
      context: context,
      builder: (_) => GitBranchNameDialog(
        title: 'Check out ${remote.name}',
        action: 'Check out',
        initial: remote.branch,
      ),
    );
    if (name != null) {
      await _switching(
        (bool keep) => _service.track(
          widget.path,
          remote.name,
          name,
          keepChanges: keep,
        ),
        'Switched to $name.',
      );
    }
  }

  Future<void> _local(_Local action, GitLocalBranch branch) =>
      switch (action) {
        _Local.checkout => _switching(
            (bool keep) => _service.checkout(
              widget.path,
              branch.name,
              keepChanges: keep,
            ),
            'Switched to ${branch.name}.',
          ),
        _Local.branchFrom => _create(start: branch.id),
        _Local.rename => _rename(branch),
        _Local.delete => _delete(branch),
        _Local.setUpstream => _setUpstream(branch),
        _Local.removeUpstream =>
          _run(() => _service.removeUpstream(widget.path, branch.name)),
        _Local.pull => _pull(branch),
        _Local.push => _push(branch),
        _Local.merge => _mergeFrom(branch.name),
      };

  /// On a branch with a commit, and nothing else in progress.
  bool get _canMerge =>
      _list?.current != null &&
      _list?.head != null &&
      _merge?.state == GitRepositoryState.clean;

  Widget _localTile(GitLocalBranch branch) {
    final String? upstream = branch.upstream;
    final List<String> lines = <String>[
      '${_short(branch.id)} ${branch.summary}',
      if (upstream != null)
        branch.upstreamGone
            ? 'Tracks $upstream (gone)'
            : 'Tracks $upstream, ${branch.ahead ?? 0} ahead, '
                '${branch.behind ?? 0} behind',
    ];
    PopupMenuItem<_Local> item(_Local value, String label) =>
        PopupMenuItem<_Local>(value: value, child: Text(label));
    return ListTile(
      leading: Icon(branch.isCurrent ? Icons.check : Icons.call_split),
      title: Text(branch.name),
      subtitle: Text(lines.join('\n')),
      trailing: PopupMenuButton<_Local>(
        tooltip: 'Actions for ${branch.name}',
        enabled: !_busy,
        onSelected: (_Local action) => _local(action, branch),
        itemBuilder: (_) => <PopupMenuEntry<_Local>>[
          if (!branch.isCurrent) item(_Local.checkout, 'Switch to'),
          if (!branch.isCurrent && _canMerge)
            item(_Local.merge, 'Merge into current'),
          item(_Local.branchFrom, 'New branch from here'),
          item(_Local.rename, 'Rename'),
          item(_Local.setUpstream, 'Set upstream'),
          if (upstream != null) ...<PopupMenuEntry<_Local>>[
            item(_Local.removeUpstream, 'Remove upstream'),
            item(_Local.pull, 'Pull'),
          ],
          item(_Local.push, 'Push'),
          if (!branch.isCurrent) item(_Local.delete, 'Delete'),
        ],
      ),
    );
  }

  String _short(String id) => id.length > 7 ? id.substring(0, 7) : id;

  Widget _heading(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Text(text, style: Theme.of(context).textTheme.titleSmall),
      );

  @override
  Widget build(BuildContext context) {
    final GitBranchList? list = _list;
    final AppFailure? error = _error;
    final Widget body;
    if (error != null) {
      body = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text('${error.message}. ${error.hint}'),
        ),
      );
    } else if (list == null) {
      body = const Center(child: CircularProgressIndicator());
    } else {
      final String? head = list.head;
      body = ListView(
        children: <Widget>[
          ListTile(
            title: Text(
              list.isDetached
                  ? 'Detached HEAD at ${head == null ? '?' : _short(head)}'
                  : 'On branch ${list.current}',
            ),
            subtitle: list.isDetached
                ? const Text('You are not on a branch. Create one to keep '
                    'new commits.')
                : head == null
                    ? const Text('No commits yet.')
                    : null,
          ),
          if (_merge case final GitMergeState merge when merge.isMerging)
            GitMergeBanner(
              state: merge,
              busy: _busy,
              onAbort: _abortMerge,
              onCommit: () => _commitMerge(merge),
              onResolve: _resolveConflicts,
            ),
          _heading('Local'),
          for (final GitLocalBranch branch in list.local) _localTile(branch),
          if (list.remote.isNotEmpty) _heading('Remote tracking'),
          for (final GitRemoteBranch remote in list.remote)
            ListTile(
              leading: const Icon(Icons.cloud_outlined),
              title: Text(remote.name),
              subtitle: Text('${_short(remote.id)} ${remote.summary}'),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (_canMerge)
                    IconButton(
                      tooltip: 'Fetch and merge ${remote.name}',
                      icon: const Icon(Icons.merge),
                      onPressed: _busy
                          ? null
                          : () => _mergeFrom(remote.name, fetch: remote),
                    ),
                  IconButton(
                    tooltip: 'Check out ${remote.name}',
                    icon: const Icon(Icons.download_outlined),
                    onPressed: _busy ? null : () => _track(remote),
                  ),
                ],
              ),
            ),
        ],
      );
    }
    final List<String> remotes = list?.remotes ?? const <String>[];
    return Scaffold(
      appBar: AppBar(
        title: Text('Branches: ${widget.name}'),
        actions: <Widget>[
          IconButton(
            tooltip: 'Stash and commits',
            icon: const Icon(Icons.inventory_2_outlined),
            onPressed: _busy ? null : _openAdvanced,
          ),
          if (remotes.isNotEmpty)
            PopupMenuButton<String>(
              tooltip: 'Prune',
              icon: const Icon(Icons.cleaning_services_outlined),
              enabled: !_busy,
              onSelected: _prune,
              itemBuilder: (_) => <PopupMenuEntry<String>>[
                for (final String remote in remotes)
                  PopupMenuItem<String>(
                    value: remote,
                    child: Text('Fetch and prune $remote'),
                  ),
              ],
            ),
          IconButton(
            tooltip: 'New branch',
            icon: const Icon(Icons.add),
            onPressed: list == null || list.head == null || _busy
                ? null
                : _create,
          ),
        ],
        bottom: _busy
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
      ),
      body: body,
    );
  }
}

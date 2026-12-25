/// The "Git remotes" screen: list, add, edit, rename and remove remotes, pick
/// the upstream and default push remote, fetch, pull and push.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pocket_code/app/providers.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/data/models/open_tab.dart';
import 'package:pocket_code/features/accounts/presentation/accounts_screen.dart';
import 'package:pocket_code/features/explorer/application/tree_controller.dart';
import 'package:pocket_code/features/explorer/presentation/progress_dialog.dart';
import 'package:pocket_code/features/git/presentation/git_remote_dialogs.dart';
import 'package:pocket_code/features/tabs/application/tabs_controller.dart';
import 'package:pocket_code/features/workspace/application/workspace_controller.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';
import 'package:pocket_code/services/git/git_clone.dart';
import 'package:pocket_code/services/git/git_remote.dart';
import 'package:pocket_code/services/git/git_worktree.dart';

/// Opens the screen for the folder holding the active tab.
Future<void> runGitRemotes(BuildContext context, WidgetRef ref) async {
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
          builder: (_) => GitRemotesScreen(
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

enum _Action { fetch, pull, push, pushOther, edit, rename, upstream, pushDefault, remove }

class GitRemotesScreen extends ConsumerStatefulWidget {
  const GitRemotesScreen({
    required this.path,
    required this.name,
    this.rootIndex = 0,
    super.key,
  });

  /// The workspace root whose files a pull changes.
  final int rootIndex;

  /// The repository's real folder.
  final String path;
  final String name;

  @override
  ConsumerState<GitRemotesScreen> createState() => _GitRemotesScreenState();
}

class _GitRemotesScreenState extends ConsumerState<GitRemotesScreen> {
  GitRemoteList? _list;
  AppFailure? _error;

  GitRemoteService get _service => ref.read(gitRemoteServiceProvider);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final GitRemoteList list = await _service.list(widget.path);
      if (mounted) {
        setState(() {
          _list = list;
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

  void _report(AppFailure failure) => failure is CancelledFailure
      ? _toast('Cancelled.')
      : _toast('${failure.message}. ${failure.hint}');

  Future<void> _change(Future<void> Function() action) async {
    try {
      await action();
    } on AppFailure catch (failure) {
      _report(failure);
    }
    await _load();
  }

  /// Fetch and push, behind the progress dialog with Cancel.
  Future<void> _transfer(
    String title,
    Future<String> Function(CancellationToken, GitCloneProgressCallback) action,
  ) async {
    AppFailure? failure;
    final String? done = await runWithProgress<String>(
      context,
      title: title,
      cancelOnDispose: true,
      action: (ProgressCallback onProgress, CancellationToken token) async {
        try {
          return await action(
            token,
            (GitCloneProgress progress) => onProgress(
              FileOperationProgress(
                completed: progress.completed,
                total: progress.total,
                currentPath: widget.name,
                stage: progress.task,
              ),
            ),
          );
        } on AppFailure catch (e) {
          failure = e;
        } on Object catch (e) {
          failure = UnknownFailure(detail: redactRemoteUrl('$e'));
        }
        // Nothing may be thrown out of the dialog's action.
        return '';
      },
    );
    final AppFailure? failed = failure;
    if (failed != null) {
      _report(failed);
    } else if (done != null) {
      _toast(done);
    }
    await _load();
  }

  Future<void> _fetch(String remote) => _transfer(
        'Fetching from $remote',
        (CancellationToken token, GitCloneProgressCallback onProgress) async {
          await _service.fetch(
            widget.path,
            remote: remote,
            cancellation: token,
            onProgress: onProgress,
          );
          return 'Fetched from $remote. Nothing was merged.';
        },
      );

  Future<void> _pull(String remote, {bool allowMerge = false}) async {
    final bool unsaved = ref.read(tabsProvider).tabs.any(
        (OpenTab tab) => tab.rootIndex == widget.rootIndex && tab.isDirty);
    if (unsaved) {
      _toast('Save or close unsaved files before pulling.');
      return;
    }
    bool diverged = false;
    bool changed = false;
    await _transfer(
      'Pulling from $remote',
      (CancellationToken token, GitCloneProgressCallback onProgress) async {
        try {
          final GitPullResult result = await _service.pull(
            widget.path,
            remote: remote,
            allowMerge: allowMerge,
            cancellation: token,
            onProgress: onProgress,
          );
          changed = result.outcome != GitPullOutcome.upToDate;
          return switch (result.outcome) {
            GitPullOutcome.upToDate => 'Already up to date.',
            GitPullOutcome.fastForward =>
              'Updated from $remote/${result.branch}.',
            GitPullOutcome.merged => 'Merged $remote/${result.branch}.',
          };
        } on GitDivergedFailure {
          diverged = true;
          rethrow;
        }
      },
    );
    if (!mounted) {
      return;
    }
    if (diverged && !allowMerge) {
      if (await confirmMergePull(context, remote) && mounted) {
        await _pull(remote, allowMerge: true);
      }
    } else if (changed) {
      await _reloadFiles();
    }
  }

  /// The pull rewrote files: re-read the tree (which also rescans status) and
  /// the open tabs.
  Future<void> _reloadFiles() async {
    await ref.read(treeProvider.notifier).refresh();
    final List<String> open = <String>[
      for (final OpenTab tab in ref.read(tabsProvider).tabs)
        if (tab.rootIndex == widget.rootIndex) tab.node.id,
    ];
    for (final String id in open) {
      await ref.read(tabsProvider.notifier).onExternalChange(id);
    }
  }

  Future<void> _pushOther(String remote) async {
    final GitPushForm? form = await showDialog<GitPushForm>(
      context: context,
      builder: (_) => GitPushBranchDialog(branch: _list?.branch),
    );
    if (form != null && mounted) {
      await _push(remote, branch: form.branch, remoteBranch: form.remoteBranch);
    }
  }

  Future<void> _push(String remote, {String? branch, String? remoteBranch}) =>
      _transfer(
        'Pushing to $remote',
        (CancellationToken token, GitCloneProgressCallback onProgress) async {
          final GitPushResult result = await _service.push(
            widget.path,
            remote: remote,
            branch: branch,
            remoteBranch: remoteBranch,
            cancellation: token,
            onProgress: onProgress,
          );
          final String note =
              result.upstreamFailed ? ' The upstream was not saved.' : '';
          return result.upToDate
              ? '$remote/${result.branch} is already up to date.$note'
              : 'Pushed to $remote/${result.branch}.$note';
        },
      );

  Future<void> _edit(GitRemoteEntry? remote) async {
    final GitRemoteForm? form = await showDialog<GitRemoteForm>(
      context: context,
      builder: (_) => GitRemoteDialog(remote: remote),
    );
    if (form == null) {
      return;
    }
    await _change(
      () => remote == null
          ? _service.add(widget.path, form.name, form.url,
              pushUrl: form.pushUrl)
          : _service.setUrl(widget.path, remote.name, form.url,
              pushUrl: form.pushUrl),
    );
  }

  Future<void> _rename(String name) async {
    final String? newName = await showDialog<String>(
      context: context,
      builder: (_) => GitRemoteRenameDialog(name: name),
    );
    if (newName != null && newName != name) {
      await _change(() => _service.rename(widget.path, name, newName));
    }
  }

  Future<void> _remove(String name) async {
    if (await confirmRemoveRemote(context, name)) {
      await _change(() => _service.remove(widget.path, name));
    }
  }

  Future<void> _run(_Action action, GitRemoteEntry remote) {
    final String name = remote.name;
    return switch (action) {
      _Action.fetch => _fetch(name),
      _Action.pull => _pull(name),
      _Action.push => _push(name),
      _Action.pushOther => _pushOther(name),
      _Action.edit => _edit(remote),
      _Action.rename => _rename(name),
      _Action.upstream =>
        _change(() => _service.setUpstream(widget.path, name)),
      _Action.pushDefault => _change(
          () => _service.setPushDefault(
            widget.path,
            _list?.pushDefault == name ? null : name,
          ),
        ),
      _Action.remove => _remove(name),
    };
  }

  Widget _tile(GitRemoteList list, GitRemoteEntry remote) {
    final String? branch = list.branch;
    final List<String> lines = <String>[
      remote.url ?? 'No address',
      if (remote.pushUrl != null) 'Push: ${remote.pushUrl}',
      if (remote.extraUrls > 0) '${remote.extraUrls} more address(es)',
      if (branch != null && list.upstream == remote.name)
        'Upstream of $branch',
      if (list.pushDefault == remote.name) 'Default push remote',
      if (remote.hasSignIn)
        'The saved address contains a sign-in. Edit it before using it.',
    ];
    PopupMenuItem<_Action> item(_Action value, String label) =>
        PopupMenuItem<_Action>(value: value, child: Text(label));
    return ListTile(
      title: Text(remote.name),
      subtitle: Text(lines.join('\n')),
      trailing: PopupMenuButton<_Action>(
        tooltip: 'Actions for ${remote.name}',
        onSelected: (_Action action) => _run(action, remote),
        itemBuilder: (_) => <PopupMenuEntry<_Action>>[
          item(_Action.fetch, 'Fetch'),
          if (branch != null) item(_Action.pull, 'Pull into $branch'),
          if (branch != null) item(_Action.push, 'Push $branch'),
          item(_Action.pushOther, 'Push a branch to…'),
          item(_Action.edit, 'Edit address'),
          item(_Action.rename, 'Rename'),
          if (branch != null) item(_Action.upstream, 'Track from $branch'),
          item(
            _Action.pushDefault,
            list.pushDefault == remote.name
                ? 'Stop pushing here by default'
                : 'Push here by default',
          ),
          item(_Action.remove, 'Remove'),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final GitRemoteList? list = _list;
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
    } else if (list.remotes.isEmpty) {
      body = const Center(child: Text('No remotes yet.'));
    } else {
      body = ListView(
        children: <Widget>[
          for (final GitRemoteEntry remote in list.remotes)
            _tile(list, remote),
        ],
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: Text('Remotes: ${widget.name}'),
        actions: <Widget>[
          IconButton(
            tooltip: 'Accounts',
            icon: const Icon(Icons.key_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const AccountsScreen()),
            ),
          ),
          IconButton(
            tooltip: 'Add remote',
            icon: const Icon(Icons.add),
            onPressed: list == null ? null : () => _edit(null),
          ),
        ],
      ),
      body: body,
    );
  }
}

/// [GitEngine] over the Android method channel (JGit, see `GitPlugin.kt`).
///
/// Anywhere without that channel (web, desktop, tests with no mock) reports
/// [UnsupportedOperationFailure].
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';
import 'package:pocket_code/services/git/git_advanced.dart';
import 'package:pocket_code/services/git/git_branch.dart';
import 'package:pocket_code/services/git/git_clone.dart';
import 'package:pocket_code/services/git/git_conflict.dart';
import 'package:pocket_code/services/git/git_engine.dart';
import 'package:pocket_code/services/git/git_merge.dart';
import 'package:pocket_code/services/git/git_remote.dart';

class ChannelGitEngine
    implements GitEngine, GitCloneEngine, GitRemoteEngine, GitBranchEngine,
        GitMergeEngine,
        GitConflictEngine,
        GitAdvancedEngine {
  const ChannelGitEngine([
    this.channel = const MethodChannel('dev.tcode.mobile/git'),
    this.allowLocalSources = false,
  ]);

  final MethodChannel channel;

  /// Lets a folder path be cloned. For tests; release builds ignore it.
  final bool allowLocalSources;

  static final Map<String, GitCloneProgressCallback> _cloneListeners =
      <String, GitCloneProgressCallback>{};

  /// Who is listening for the progress of each running operation.
  static final Map<String, GitProgressCallback> _listeners =
      <String, GitProgressCallback>{};
  static int _lastId = 0;

  /// How often a [CancellationToken] is looked at while the engine works.
  static const Duration _cancelPoll = Duration(milliseconds: 20);

  @override
  Future<void> init(String path) async {
    await _invoke('init', path);
  }

  @override
  Future<void> clone(
    String url,
    String destination, {
    GitCredential? credential,
    CancellationToken? cancellation,
    GitCloneProgressCallback? onProgress,
  }) async {
    await _transfer('clone', destination, <String, Object?>{'url': url},
        credential, cancellation, onProgress);
  }

  @override
  Future<void> fetch(
    String path,
    String name, {
    GitCredential? credential,
    String? credentialHost,
    CancellationToken? cancellation,
    GitCloneProgressCallback? onProgress,
  }) async {
    await _transfer(
        'fetch',
        path,
        <String, Object?>{'name': name, 'credentialHost': credentialHost},
        credential,
        cancellation,
        onProgress);
  }

  @override
  Future<GitPushResult> push(
    String path,
    String name, {
    GitCredential? credential,
    String? credentialHost,
    CancellationToken? cancellation,
    GitCloneProgressCallback? onProgress,
    String? branch,
    String? remoteBranch,
  }) async {
    final Map<String, Object?> map = _asMap(
      await _transfer(
          'push',
          path,
          <String, Object?>{
            'name': name,
            'credentialHost': credentialHost,
            if (branch != null) 'branch': branch,
            if (remoteBranch != null) 'remoteBranch': remoteBranch,
          },
          credential,
          cancellation,
          onProgress),
      path,
    );
    return GitPushResult(
      branch: _text(map, 'branch', path),
      upToDate: map['upToDate'] == true,
      localBranch: _optionalText(map, 'localBranch', path),
      hasUpstream: map['hasUpstream'] as bool?,
    );
  }

  @override
  Future<GitPullResult> pull(
    String path,
    String name, {
    String? remoteBranch,
    bool allowMerge = false,
    GitCredential? credential,
    String? credentialHost,
    CancellationToken? cancellation,
    GitCloneProgressCallback? onProgress,
  }) async {
    final Map<String, Object?> map = _asMap(
      await _transfer(
          'pull',
          path,
          <String, Object?>{
            'name': name,
            'credentialHost': credentialHost,
            if (remoteBranch != null) 'remoteBranch': remoteBranch,
            'allowMerge': allowMerge,
          },
          credential,
          cancellation,
          onProgress),
      path,
    );
    return GitPullResult(
      outcome: GitPullOutcome.values.asNameMap()[map['outcome']] ??
          (throw _unexpected(path)),
      branch: _text(map, 'branch', path),
    );
  }

  @override
  Future<GitRemoteList> remotes(String path) async {
    final Map<String, Object?> map =
        _asMap(await _invoke('remotes', path), path);
    final Object? entries = map['remotes'];
    if (entries is! List<Object?>) {
      throw _unexpected(path);
    }
    return GitRemoteList(
      branch: _optionalText(map, 'branch', path),
      upstream: _optionalText(map, 'upstream', path),
      pushDefault: _optionalText(map, 'pushDefault', path),
      defaultFetch: _optionalText(map, 'defaultFetch', path),
      defaultPush: _optionalText(map, 'defaultPush', path),
      remotes: <GitRemoteEntry>[
        for (final Object? entry in entries)
          _remoteEntry(_asMap(entry, path), path),
      ],
    );
  }

  GitRemoteEntry _remoteEntry(Map<String, Object?> map, String path) {
    final String? url = _optionalText(map, 'url', path);
    final String? pushUrl = _optionalText(map, 'pushUrl', path);
    return GitRemoteEntry(
      name: _text(map, 'name', path),
      url: url == null ? null : redactRemoteUrl(url),
      pushUrl: pushUrl == null ? null : redactRemoteUrl(pushUrl),
      hasSignIn: map['hasSignIn'] == true,
      extraUrls: map['extraUrls'] as int? ?? 0,
    );
  }

  @override
  Future<void> addRemote(String path, String name, String url,
      {String? pushUrl}) async {
    await _invoke('addRemote', path, <String, Object?>{'name': name, 'url': url, 'pushUrl': pushUrl});
  }

  @override
  Future<void> setRemoteUrl(String path, String name, String url,
      {String? pushUrl}) async {
    await _invoke('setRemoteUrl', path, <String, Object?>{'name': name, 'url': url, 'pushUrl': pushUrl});
  }

  @override
  Future<void> renameRemote(String path, String name, String newName) async {
    await _invoke('renameRemote', path, <String, Object?>{'name': name, 'newName': newName});
  }

  @override
  Future<void> removeRemote(String path, String name) async {
    await _invoke('removeRemote', path, <String, Object?>{'name': name});
  }

  @override
  Future<void> setUpstream(String path, String name,
      {String? branch, String? remoteBranch}) async {
    await _invoke('setUpstream', path, <String, Object?>{
      'name': name,
      if (branch != null) 'branch': branch,
      if (remoteBranch != null) 'remoteBranch': remoteBranch,
    });
  }

  @override
  Future<void> setPushDefault(String path, String? name) async {
    await _invoke('setPushDefault', path, <String, Object?>{'name': name});
  }

  @override
  Future<GitBranchList> branches(String path) async {
    final Map<String, Object?> map =
        _asMap(await _invoke('branches', path), path);
    List<Map<String, Object?>> list(String key) => switch (map[key]) {
          final List<Object?> values => <Map<String, Object?>>[
              for (final Object? value in values) _asMap(value, path),
            ],
          _ => throw _unexpected(path),
        };
    return GitBranchList(
      current: _optionalText(map, 'current', path),
      head: _optionalText(map, 'head', path),
      remotes: switch (map['remotes']) {
        final List<Object?> values => values.whereType<String>().toList(),
        _ => throw _unexpected(path),
      },
      local: <GitLocalBranch>[
        for (final Map<String, Object?> branch in list('local'))
          GitLocalBranch(
            name: _text(branch, 'name', path),
            id: _text(branch, 'id', path),
            summary: _optionalText(branch, 'summary', path) ?? '',
            isCurrent: branch['current'] == true,
            // Unknown counts as unmerged, so deleting asks first.
            isMerged: branch['merged'] == true,
            upstreamRemote: _optionalText(branch, 'upstreamRemote', path),
            upstreamBranch: _optionalText(branch, 'upstreamBranch', path),
            upstreamGone: branch['upstreamGone'] == true,
            ahead: branch['ahead'] as int?,
            behind: branch['behind'] as int?,
          ),
      ],
      remote: <GitRemoteBranch>[
        for (final Map<String, Object?> branch in list('remote'))
          GitRemoteBranch(
            name: _text(branch, 'name', path),
            remote: _text(branch, 'remote', path),
            branch: _text(branch, 'branch', path),
            id: _text(branch, 'id', path),
            summary: _optionalText(branch, 'summary', path) ?? '',
          ),
      ],
    );
  }

  @override
  Future<void> createBranch(String path, String name,
      {String? start, bool checkout = false, bool keepChanges = false}) async {
    await _invoke('createBranch', path, <String, Object?>{
      'name': name,
      if (start != null) 'start': start,
      'checkout': checkout,
      'keep': keepChanges,
    });
  }

  @override
  Future<void> checkoutBranch(String path, String name,
      {bool keepChanges = false}) async {
    await _invoke('checkoutBranch', path,
        <String, Object?>{'name': name, 'keep': keepChanges});
  }

  @override
  Future<void> checkoutCommit(String path, String id,
      {bool keepChanges = false}) async {
    await _invoke('checkoutCommit', path,
        <String, Object?>{'commit': id, 'keep': keepChanges});
  }

  @override
  Future<void> trackBranch(String path, String remoteRef, String name,
      {bool checkout = true, bool keepChanges = false}) async {
    await _invoke('trackBranch', path, <String, Object?>{
      'remoteRef': remoteRef,
      'name': name,
      'checkout': checkout,
      'keep': keepChanges,
    });
  }

  @override
  Future<void> renameBranch(String path, String name, String newName) async {
    await _invoke('renameBranch', path,
        <String, Object?>{'name': name, 'newName': newName});
  }

  @override
  Future<void> deleteBranch(String path, String name,
      {String? confirmedTip}) async {
    await _invoke('deleteBranch', path, <String, Object?>{
      'name': name,
      if (confirmedTip != null) 'confirmedTip': confirmedTip,
    });
  }

  @override
  Future<void> setBranchUpstream(
      String path, String name, String remoteRef) async {
    await _invoke('setBranchUpstream', path,
        <String, Object?>{'name': name, 'remoteRef': remoteRef});
  }

  @override
  Future<void> removeBranchUpstream(String path, String name) async {
    await _invoke('removeBranchUpstream', path, <String, Object?>{'name': name});
  }

  @override
  Future<GitBranchUpdate> updateBranch(
    String path,
    String remote,
    String branch, {
    GitCredential? credential,
    String? credentialHost,
    CancellationToken? cancellation,
    GitCloneProgressCallback? onProgress,
  }) async {
    final Object? answer = await _transfer(
        'updateBranch',
        path,
        <String, Object?>{
          'name': remote,
          'branch': branch,
          'credentialHost': credentialHost,
        },
        credential,
        cancellation,
        onProgress);
    return GitBranchUpdate.values.asNameMap()[answer] ??
        (throw _unexpected(path));
  }

  @override
  Future<GitMergeResult> merge(
    String path,
    String ref, {
    GitMergeMode mode = GitMergeMode.auto,
    CancellationToken? cancellation,
  }) async {
    cancellation?.throwIfCancelled(path: path);
    final String id = 'merge-${++_lastId}';
    final Timer? poll = _watch(cancellation, id);
    try {
      // No cancel check after the answer: the files have already changed.
      return _mergeResult(
          await _invoke('merge', path, <String, Object?>{
            'ref': ref,
            'mode': mode.name,
            'id': id,
          }),
          path);
    } finally {
      poll?.cancel();
    }
  }

  @override
  Future<GitMergeState> mergeState(String path) async {
    final Map<String, Object?> map =
        _asMap(await _invoke('mergeState', path), path);
    return GitMergeState(
      state: _state(_text(map, 'state', path), path),
      branch: _optionalText(map, 'branch', path),
      head: _optionalText(map, 'head', path),
      mergeHead: _optionalText(map, 'mergeHead', path),
      message: _optionalText(map, 'message', path),
      conflicts: _paths(map['conflicts'], path),
      isValid: map['valid'] == true,
    );
  }

  @override
  Future<GitMergeResult> abortMerge(String path) async =>
      _mergeResult(await _invoke('abortMerge', path), path);

  @override
  Future<GitConflictDetail> conflictDetail(String path, String file) async {
    final Map<String, Object?> map = _asMap(
        await _invoke('conflictDetail', path, <String, Object?>{'file': file}),
        path);
    GitConflictBlob? blob(Object? value) {
      if (value == null) {
        return null;
      }
      final Map<String, Object?> side = _asMap(value, path);
      final Object? text = side['text'];
      return GitConflictBlob(
        size: switch (side['size']) {
          final int size => size,
          _ => throw _unexpected(path),
        },
        isBinary: side['binary'] == true,
        text: text is String ? text : null,
      );
    }

    return GitConflictDetail(
      path: file,
      base: blob(map['base']),
      ours: blob(map['ours']),
      theirs: blob(map['theirs']),
      workingExists: map['workingExists'] == true,
      canAccept: map['canAccept'] == true,
    );
  }

  @override
  Future<void> acceptSide(
      String path, String file, GitConflictSide side) async {
    await _invoke('acceptSide', path,
        <String, Object?>{'file': file, 'side': side.name});
  }

  @override
  Future<List<GitCommitEntry>> stashList(String path) async =>
      _commits(await _invoke('stashList', path), path);

  @override
  Future<List<String>> stashFiles(String path, String id) async => _strings(
      await _invoke('stashShow', path, <String, Object?>{'id': id}), path);

  @override
  Future<void> stashCreate(
    String path, {
    String message = '',
    bool includeUntracked = false,
  }) async {
    await _invoke('stashCreate', path, <String, Object?>{
      'message': message,
      'untracked': includeUntracked,
    });
  }

  @override
  Future<GitApplyResult> stashApply(String path, String id,
          {bool drop = false}) async =>
      _applyResult(
          await _invoke(
              'stashApply', path, <String, Object?>{'id': id, 'drop': drop}),
          path);

  @override
  Future<void> stashDrop(String path, String id) async {
    await _invoke('stashDrop', path, <String, Object?>{'id': id});
  }

  @override
  Future<List<GitCommitEntry>> pickableCommits(String path) async =>
      _commits(await _invoke('pickableCommits', path), path);

  @override
  Future<GitApplyResult> revert(String path, String id) async => _applyResult(
      await _invoke('revert', path, <String, Object?>{'id': id}), path);

  @override
  Future<GitApplyResult> cherryPick(String path, String id) async =>
      _applyResult(
          await _invoke('cherryPick', path, <String, Object?>{'id': id}), path);

  @override
  Future<GitOperationState> operationState(String path) async {
    final Map<String, Object?> map =
        _asMap(await _invoke('operationState', path), path);
    return GitOperationState(
      kind: GitOperationKind.values.asNameMap()[map['kind']] ??
          (throw _unexpected(path)),
      conflicts: _strings(map['conflicts'], path),
      message: _optionalText(map, 'message', path),
    );
  }

  @override
  Future<void> abortOperation(String path) async {
    await _invoke('abortOperation', path);
  }

  List<String> _strings(Object? value, String path) => value is List<Object?>
      ? <String>[for (final Object? item in value) '$item']
      : throw _unexpected(path);

  List<GitCommitEntry> _commits(Object? value, String path) {
    if (value is! List<Object?>) {
      throw _unexpected(path);
    }
    return <GitCommitEntry>[
      for (final Object? item in value) _commit(_asMap(item, path), path),
    ];
  }

  GitCommitEntry _commit(Map<String, Object?> map, String path) =>
      GitCommitEntry(
        id: _text(map, 'id', path),
        summary: _text(map, 'summary', path),
        author: _text(map, 'author', path),
        inHead: map['inHead'] == true,
        parents: switch (map['parents']) {
          final int parents => parents,
          _ => 1,
        },
      );

  GitApplyResult _applyResult(Object? value, String path) {
    final Map<String, Object?> map = _asMap(value, path);
    return GitApplyResult(
      GitApplyOutcome.values.asNameMap()[map['outcome']] ??
          (throw _unexpected(path)),
      _strings(map['conflicts'], path),
    );
  }

  GitMergeResult _mergeResult(Object? answer, String path) {
    final Map<String, Object?> map = _asMap(answer, path);
    return GitMergeResult(
      outcome: GitMergeOutcome.values.asNameMap()[map['outcome']] ??
          (throw _unexpected(path)),
      head: _optionalText(map, 'head', path),
      fastForward: map['fastForward'] == true,
      conflicts: _paths(map['conflicts'], path),
      reason: _optionalText(map, 'reason', path),
    );
  }

  List<String> _paths(Object? value, String path) => switch (value) {
        final List<Object?> values => values.whereType<String>().toList(),
        _ => throw _unexpected(path),
      };

  @override
  Future<List<String>> pruneRemote(
    String path,
    String remote, {
    GitCredential? credential,
    String? credentialHost,
    CancellationToken? cancellation,
    GitCloneProgressCallback? onProgress,
  }) async {
    final Object? answer = await _transfer(
        'pruneRemote',
        path,
        <String, Object?>{'name': remote, 'credentialHost': credentialHost},
        credential,
        cancellation,
        onProgress);
    if (answer is! List<Object?>) {
      throw _unexpected(path);
    }
    return answer.whereType<String>().toList();
  }

  /// A network operation: progress, cancel, and a sign-in for this call only.
  Future<Object?> _transfer(
    String method,
    String path,
    Map<String, Object?> arguments,
    GitCredential? credential,
    CancellationToken? cancellation,
    GitCloneProgressCallback? onProgress,
  ) async {
    cancellation?.throwIfCancelled(path: path);
    final String id = '$method-${++_lastId}';
    if (onProgress != null) {
      _cloneListeners[id] = onProgress;
      channel.setMethodCallHandler(_onEngineCall);
    }
    final Timer? poll = _watch(cancellation, id);
    try {
      // No cancel check after the answer: what finished has happened, and
      // saying otherwise would be untrue.
      return await _invoke(method, path, <String, Object?>{
        ...arguments,
        'id': id,
        if (allowLocalSources) 'allowLocal': true,
        if (credential != null) ...<String, Object?>{
          'username': credential.username,
          'secret': credential.secret,
        },
      });
    } finally {
      poll?.cancel();
      _cloneListeners.remove(id);
    }
  }

  Timer? _watch(CancellationToken? cancellation, String id) {
    if (cancellation == null) {
      return null;
    }
    return Timer.periodic(_cancelPoll, (Timer timer) {
      if (cancellation.isCancelled) {
        timer.cancel();
        unawaited(_cancel(id));
      }
    });
  }

  @override
  Future<GitDiscovery> discover(
    String folder, {
    required String boundary,
    CancellationToken? cancellation,
    GitProgressCallback? onProgress,
  }) async {
    cancellation?.throwIfCancelled(path: folder);
    final String id = 'discover-${++_lastId}';
    if (onProgress != null) {
      _listeners[id] = onProgress;
      channel.setMethodCallHandler(_onEngineCall);
    }
    final Timer? poll = _watch(cancellation, id);
    try {
      final Object? answer = await _invoke('discover', folder, <String, Object?>{
        'boundary': boundary,
        'id': id,
      });
      // An answer that arrives after a cancel is not wanted.
      cancellation?.throwIfCancelled(path: folder);
      if (answer == null) {
        return const GitNoRepository();
      }
      return GitRepositoryFound(_info(_asMap(answer, folder), folder));
    } finally {
      poll?.cancel();
      _listeners.remove(id);
    }
  }

  @override
  Future<GitStatus> status(String path) async {
    final Map<String, Object?> map = _asMap(await _invoke('status', path), path);
    List<String> list(String key) => switch (map[key]) {
          final List<Object?> values => values.whereType<String>().toList(),
          _ => const <String>[],
        };
    return GitStatus(
      branch: _text(map, 'branch', path),
      added: list('added'),
      changed: list('changed'),
      modified: list('modified'),
      removed: list('removed'),
      missing: list('missing'),
      untracked: list('untracked'),
      conflicting: list('conflicting'),
      entries: switch (map['entries']) {
        null => const <GitFileChange>[],
        final List<Object?> values => <GitFileChange>[
            for (final Object? value in values)
              _change(_asMap(value, path), path),
          ],
        _ => throw _unexpected(path),
      },
    );
  }

  GitFileChange _change(Map<String, Object?> map, String path) {
    final String? conflict = _optionalText(map, 'conflict', path);
    return GitFileChange(
      path: _text(map, 'path', path),
      oldPath: _optionalText(map, 'oldPath', path),
      staged: _changeType(_optionalText(map, 'staged', path), path),
      unstaged: _changeType(_optionalText(map, 'unstaged', path), path),
      conflict: conflict == null ? null : _conflictType(conflict, path),
    );
  }

  GitChangeType? _changeType(String? name, String path) => name == null
      ? null
      : GitChangeType.values.asNameMap()[name] ?? (throw _unexpected(path));

  GitConflictType _conflictType(String name, String path) => switch (name) {
        'BOTH_DELETED' => GitConflictType.bothDeleted,
        'ADDED_BY_US' => GitConflictType.addedByUs,
        'DELETED_BY_THEM' => GitConflictType.deletedByThem,
        'ADDED_BY_THEM' => GitConflictType.addedByThem,
        'DELETED_BY_US' => GitConflictType.deletedByUs,
        'BOTH_ADDED' => GitConflictType.bothAdded,
        'BOTH_MODIFIED' => GitConflictType.bothModified,
        _ => throw _unexpected(path),
      };

  @override
  GitStagingCapabilities get stagingCapabilities =>
      const GitStagingCapabilities(
        hunkStaging: false,
        hunkStagingReason:
            'The Git engine can only stage whole files. Staging single hunks '
            'is not supported.',
      );

  @override
  Future<void> stage(String path, List<String> files) async {
    await _invoke('stage', path, <String, Object?>{'files': files});
  }

  @override
  Future<void> unstage(String path, List<String> files) async {
    await _invoke('unstage', path, <String, Object?>{'files': files});
  }

  @override
  Future<void> stageAll(String path) async {
    await _invoke('stageAll', path);
  }

  @override
  Future<void> unstageAll(String path) async {
    await _invoke('unstageAll', path);
  }

  @override
  Future<GitCommit> commitAll(
    String path, {
    required String message,
    required GitIdentity identity,
  }) async {
    final Map<String, Object?> map = _asMap(
      await _invoke('commitAll', path, <String, Object?>{
        'message': message,
        'name': identity.name,
        'email': identity.email,
      }),
      path,
    );
    return GitCommit(
      id: _text(map, 'id', path),
      message: _text(map, 'message', path),
    );
  }

  static Future<Object?> _onEngineCall(MethodCall call) async {
    final Object? arguments = call.arguments;
    if (call.method != 'progress' || arguments is! Map<Object?, Object?>) {
      return null;
    }
    if (arguments['stage'] == 'cloning') {
      _cloneListeners[arguments['id']]?.call(
        GitCloneProgress(
          task: '${arguments['task']}',
          completed: arguments['done'] as int? ?? 0,
          total: arguments['total'] as int? ?? 0,
        ),
      );
      return null;
    }
    final GitStage? stage = GitStage.values.asNameMap()[arguments['stage']];
    if (stage != null) {
      _listeners[arguments['id']]?.call(GitProgress(stage));
    }
    return null;
  }

  Future<void> _cancel(String id) async {
    try {
      await channel.invokeMethod<void>('cancel', <String, Object?>{'id': id});
    } on PlatformException {
      // The operation finishes and its answer is thrown away.
    } on MissingPluginException {
      // Same: there is nothing to stop.
    }
  }

  GitRepositoryInfo _info(Map<String, Object?> map, String path) {
    final Object? remotes = map['remotes'];
    if (remotes is! List<Object?>) {
      throw _unexpected(path);
    }
    final bool detached = map['detached'] == true;
    return GitRepositoryInfo(
      identity: GitRepositoryIdentity(
        workTree: _text(map, 'workTree', path),
        gitDir: _text(map, 'gitDir', path),
      ),
      state: _state(_text(map, 'state', path), path),
      branch: detached ? null : _text(map, 'branch', path),
      headCommit: _optionalText(map, 'head', path),
      headSummary: _optionalText(map, 'headSummary', path),
      remotes: <GitRemote>[
        for (final Object? entry in remotes) _remote(_asMap(entry, path), path),
      ],
    );
  }

  GitRemote _remote(Map<String, Object?> map, String path) => GitRemote(
        name: _text(map, 'name', path),
        url: _optionalText(map, 'url', path),
        pushUrl: _optionalText(map, 'pushUrl', path),
      );

  /// The names are those of JGit's `RepositoryState`.
  GitRepositoryState _state(String name, String path) => switch (name) {
        'SAFE' => GitRepositoryState.clean,
        'MERGING' || 'MERGING_RESOLVED' => GitRepositoryState.merging,
        'REBASING' ||
        'REBASING_REBASING' ||
        'REBASING_MERGE' ||
        'REBASING_INTERACTIVE' =>
          GitRepositoryState.rebasing,
        'CHERRY_PICKING' ||
        'CHERRY_PICKING_RESOLVED' =>
          GitRepositoryState.cherryPicking,
        'REVERTING' || 'REVERTING_RESOLVED' => GitRepositoryState.reverting,
        'BISECTING' => GitRepositoryState.bisecting,
        'APPLY' => GitRepositoryState.applyingPatches,
        _ => throw _unexpected(path),
      };

  Future<Object?> _invoke(
    String method,
    String path, [
    Map<String, Object?> arguments = const <String, Object?>{},
  ]) async {
    try {
      return await channel.invokeMethod<Object?>(method, <String, Object?>{
        'path': path,
        ...arguments,
      });
    } on PlatformException catch (e) {
      throw _failure(e, path, signedIn: arguments.containsKey('secret'));
    } on MissingPluginException {
      throw UnsupportedOperationFailure(
        what: 'Local Git is only available in the Android app.',
        path: path,
      );
    }
  }

  AppFailure _failure(
    PlatformException e,
    String path, {
    required bool signedIn,
  }) {
    final String detail = redactRemoteUrl(e.message ?? e.code);
    return switch (e.code) {
      'notARepository' => NotARepositoryFailure(path: path, cause: e),
      'alreadyExists' => AlreadyExistsFailure(path: path, cause: e),
      'nothingToCommit' => NothingToCommitFailure(path: path, cause: e),
      'conflict' => MergeConflictFailure(path: path, cause: e),
      'locked' => RepositoryLockedFailure(path: path, cause: e),
      'permission' => PermissionDeniedFailure(path: path, cause: e),
      'invalidPath' => NotFoundFailure(path: path, cause: e),
      'corrupt' => CorruptRepositoryFailure(path: path, cause: e),
      'outsideWorkspace' => OutsideWorkspaceFailure(path: path, cause: e),
      'cancelled' => CancelledFailure(path: path),
      'network' => NetworkFailure(path: path, cause: e),
      'authRequired' => GitAuthRequiredFailure(path: path, cause: e),
      'storageFull' => StorageFullFailure(path: path, cause: e),
      'repositoryNotFound' => RepositoryNotFoundFailure(
          path: path,
          cause: e,
          signedIn: signedIn,
        ),
      'authRejected' => GitAuthRejectedFailure(path: path, cause: e),
      'authForbidden' => GitAccessDeniedFailure(path: path, cause: e),
      'pushRejected' => GitPushRejectedFailure(reason: detail, path: path),
      'nonFastForward' =>
        GitNonFastForwardFailure(reason: detail, path: path),
      'protectedBranch' =>
        GitProtectedBranchFailure(reason: detail, path: path),
      'dns' => GitDnsFailure(path: path, cause: e),
      'timeout' => GitTimeoutFailure(path: path, cause: e),
      'diverged' => GitDivergedFailure(path: path, cause: e),
      'noUpstream' => GitNoUpstreamFailure(path: path, cause: e),
      'notMerged' => GitBranchNotMergedFailure(path: path, cause: e),
      'currentBranch' => GitCurrentBranchFailure(path: path, cause: e),
      'uncommittedChanges' =>
        GitUncommittedChangesFailure(reason: detail, path: path),
      'remoteBranchMissing' =>
        GitRemoteBranchMissingFailure(path: path, cause: e),
      'pullConflict' => GitPullConflictFailure(path: path, cause: e),
      'dirtyWorktree' => GitDirtyWorktreeFailure(reason: detail, path: path),
      'missingIdentity' => InvalidNameFailure(reason: detail, path: path),
      'invalidArgument' => InvalidNameFailure(reason: detail, path: path),
      'invalidUrl' => InvalidNameFailure(reason: detail, path: path),
      'unsupported' => UnsupportedOperationFailure(what: detail, path: path),
      _ => UnknownFailure(detail: detail, path: path, cause: e),
    };
  }

  Map<String, Object?> _asMap(Object? value, String path) {
    if (value is Map<Object?, Object?>) {
      return <String, Object?>{
        for (final MapEntry<Object?, Object?> entry in value.entries)
          '${entry.key}': entry.value,
      };
    }
    throw _unexpected(path);
  }

  String _text(Map<String, Object?> map, String key, String path) {
    final Object? value = map[key];
    if (value is String) {
      return value;
    }
    throw _unexpected(path);
  }

  String? _optionalText(Map<String, Object?> map, String key, String path) =>
      map[key] == null ? null : _text(map, key, path);

  AppFailure _unexpected(String path) => UnknownFailure(
        detail: 'The Git engine sent an answer this app did not expect.',
        path: path,
      );
}

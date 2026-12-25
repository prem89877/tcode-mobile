/// [GitEngine] over the Android method channel (JGit, see `GitPlugin.kt`).
///
/// Anywhere without that channel (web, desktop, tests with no mock) reports
/// [UnsupportedOperationFailure].
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';
import 'package:pocket_code/services/git/git_clone.dart';
import 'package:pocket_code/services/git/git_engine.dart';

class ChannelGitEngine implements GitEngine, GitCloneEngine {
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
    cancellation?.throwIfCancelled(path: destination);
    final String id = 'clone-${++_lastId}';
    if (onProgress != null) {
      _cloneListeners[id] = onProgress;
      channel.setMethodCallHandler(_onEngineCall);
    }
    final Timer? poll = _watch(cancellation, id);
    try {
      // No cancel check after the answer: a clone that finished is on disk,
      // and saying otherwise would be untrue.
      await _invoke('clone', destination, <String, Object?>{
        'url': url,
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
    );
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
      throw _failure(e, path);
    } on MissingPluginException {
      throw UnsupportedOperationFailure(
        what: 'Local Git is only available in the Android app.',
        path: path,
      );
    }
  }

  AppFailure _failure(PlatformException e, String path) {
    final String detail = e.message ?? e.code;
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
      'repositoryNotFound' => RepositoryNotFoundFailure(path: path, cause: e),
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

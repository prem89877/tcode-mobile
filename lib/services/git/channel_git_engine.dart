/// [GitEngine] over the Android method channel (JGit, see `GitPlugin.kt`).
///
/// Anywhere without that channel (web, desktop, tests with no mock) reports
/// [UnsupportedOperationFailure].
library;

import 'package:flutter/services.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/git/git_engine.dart';

class ChannelGitEngine implements GitEngine {
  const ChannelGitEngine([
    this.channel = const MethodChannel('dev.tcode.mobile/git'),
  ]);

  final MethodChannel channel;

  @override
  Future<void> init(String path) async {
    await _invoke('init', path);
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

  AppFailure _unexpected(String path) => UnknownFailure(
        detail: 'The Git engine sent an answer this app did not expect.',
        path: path,
      );
}

/// Commits, diffs, history and reset: the models a viewer shows, the
/// [GitHistoryEngine] boundary, and its method channel implementation (see
/// `JGitHistory.kt`). Paths are real folders on this device.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/git/git_engine.dart';
import 'package:pocket_code/services/git/git_remote.dart';

/// No name and email are saved in the repository. Never filled in by the app.
class GitIdentityMissingFailure extends InvalidNameFailure {
  const GitIdentityMissingFailure({super.path})
      : super(reason: 'Set a name and email for this repository first.');

  @override
  String get message => 'Git identity is missing';
}

/// A hard reset was not confirmed, or the repository changed since it was.
class GitResetConfirmationFailure extends InvalidNameFailure {
  const GitResetConfirmationFailure({super.path})
      : super(reason: 'Review what will be lost and confirm the reset again.');

  @override
  String get message => 'The reset was not confirmed';
}

enum GitDiffChange { added, modified, deleted, renamed, copied, untracked }

enum GitDiffLineKind { context, added, removed }

@immutable
class GitDiffLine {
  const GitDiffLine({
    required this.kind,
    required this.text,
    this.oldLine,
    this.newLine,
    this.noNewline = false,
  });

  final GitDiffLineKind kind;

  /// Without the line feed. A carriage return is kept.
  final String text;
  final int? oldLine;
  final int? newLine;

  /// This is the last line of its file and has no line feed.
  final bool noNewline;
}

@immutable
class GitDiffHunk {
  const GitDiffHunk({
    required this.oldStart,
    required this.oldLines,
    required this.newStart,
    required this.newLines,
    required this.lines,
  });

  final int oldStart;
  final int oldLines;
  final int newStart;
  final int newLines;
  final List<GitDiffLine> lines;
}

/// One changed path, without its content.
@immutable
class GitChangedFile {
  const GitChangedFile({
    required this.path,
    required this.change,
    this.oldPath,
  });

  final String path;

  /// The source of a rename or copy.
  final String? oldPath;
  final GitDiffChange change;
}

@immutable
class GitFileDiff extends GitChangedFile {
  const GitFileDiff({
    required super.path,
    required super.change,
    super.oldPath,
    this.binary = false,
    this.tooLarge = false,
    this.truncated = false,
    this.lossyEncoding = false,
    this.newlineAtEndChanged = false,
    this.modeChanged = false,
    this.unsupported,
    this.hunks = const <GitDiffHunk>[],
  });

  final bool binary;

  /// Over the size limit, so the content was not loaded.
  final bool tooLarge;

  /// Some lines, or the ends of long lines, are left out.
  final bool truncated;

  /// The file is not valid UTF-8, so some characters may be shown wrongly.
  final bool lossyEncoding;
  final bool newlineAtEndChanged;
  final bool modeChanged;

  /// Why this file's changes cannot be shown, when they cannot.
  final String? unsupported;
  final List<GitDiffHunk> hunks;
}

@immutable
class GitDiff {
  const GitDiff({
    required this.files,
    this.truncated = false,
    this.conflicted = const <String>[],
  });

  final List<GitFileDiff> files;

  /// There are more changed files than are listed.
  final bool truncated;

  /// Conflicted paths. They have no diff here.
  final List<String> conflicted;
}

@immutable
class GitCommitInfo {
  const GitCommitInfo({
    required this.id,
    required this.parents,
    required this.authorName,
    required this.authorEmail,
    required this.authoredAt,
    required this.authorOffset,
    required this.committerName,
    required this.committerEmail,
    required this.committedAt,
    required this.summary,
    required this.message,
    this.files = const <GitChangedFile>[],
    this.filesTruncated = false,
  });

  final String id;

  /// In order. Empty for the first commit, two or more for a merge.
  final List<String> parents;
  final String authorName;
  final String authorEmail;

  /// UTC. Add [authorOffset] for the author's own clock.
  final DateTime authoredAt;
  final Duration authorOffset;
  final String committerName;
  final String committerEmail;
  final DateTime committedAt;
  final String summary;
  final String message;

  /// Against the first parent.
  final List<GitChangedFile> files;
  final bool filesTruncated;

  bool get isMerge => parents.length > 1;
}

@immutable
class GitLogPage {
  const GitLogPage({required this.commits, required this.hasMore});

  final List<GitCommitInfo> commits;
  final bool hasMore;
}

@immutable
class GitCommitDetails {
  const GitCommitDetails({required this.commit, required this.diff});

  final GitCommitInfo commit;
  final GitDiff diff;
}

enum GitResetMode {
  soft('Moves the branch only. Your files and staged changes are kept.'),
  mixed('Moves the branch and unstages everything. Your files are kept.'),
  hard('Moves the branch and overwrites your files. Uncommitted changes to '
      'tracked files are permanently lost.');

  const GitResetMode(this.consequence);

  final String consequence;
}

@immutable
class GitResetPreview {
  const GitResetPreview({
    required this.head,
    required this.target,
    required this.droppedCommits,
    required this.lostFiles,
    required this.blockedFiles,
    required this.token,
  });

  final String head;
  final String target;

  /// Commits that leave the branch (counted up to 1000).
  final int droppedCommits;

  /// Uncommitted files a hard reset would discard.
  final List<String> lostFiles;

  /// Untracked files in the way. While there are any, a hard reset is refused.
  final List<String> blockedFiles;

  /// Ties a confirmation to exactly this state.
  final String token;
}

abstract interface class GitHistoryEngine {
  /// The identity saved in this repository, or null when it has none.
  Future<GitIdentity?> identity(String path);

  Future<void> setIdentity(String path, GitIdentity identity);

  /// Commits what is staged. Amending is not offered.
  Future<GitCommit> commit(String path, String message);

  /// HEAD to index when [staged], otherwise index to work tree.
  Future<GitDiff> diff(String path, {required bool staged, String? file});

  Future<GitLogPage> log(String path, {int skip = 0, int limit = 30});

  Future<GitCommitDetails> show(String path, String commit);

  Future<GitResetPreview> resetPreview(String path, String target);

  /// [confirmed] is required for [GitResetMode.hard]: the preview the user
  /// agreed to.
  Future<void> reset(
    String path,
    String target,
    GitResetMode mode, {
    GitResetPreview? confirmed,
  });
}

class ChannelGitHistory implements GitHistoryEngine {
  const ChannelGitHistory([
    this.channel = const MethodChannel('dev.tcode.mobile/git'),
  ]);

  final MethodChannel channel;

  @override
  Future<GitIdentity?> identity(String path) async {
    final Map<Object?, Object?> map =
        _map(await _invoke('getIdentity', path), path);
    final Object? name = map['name'];
    final Object? email = map['email'];
    return name is String && email is String
        ? GitIdentity(name: name, email: email)
        : null;
  }

  @override
  Future<void> setIdentity(String path, GitIdentity identity) async {
    await _invoke('setIdentity', path, <String, Object?>{
      'name': identity.name,
      'email': identity.email,
    });
  }

  @override
  Future<GitCommit> commit(String path, String message) async {
    if (message.trim().isEmpty) {
      throw InvalidNameFailure(reason: 'Enter a commit message.', path: path);
    }
    final Map<Object?, Object?> map = _map(
      await _invoke('commit', path, <String, Object?>{'message': message}),
      path,
    );
    return GitCommit(
      id: _get<String>(map, 'id', path),
      message: _get<String>(map, 'message', path),
    );
  }

  @override
  Future<GitDiff> diff(
    String path, {
    required bool staged,
    String? file,
  }) async {
    return _diff(
      await _invoke('diff', path, <String, Object?>{
        'staged': staged,
        'file': file,
      }),
      path,
    );
  }

  @override
  Future<GitLogPage> log(String path, {int skip = 0, int limit = 30}) async {
    final Map<Object?, Object?> map = _map(
      await _invoke(
          'log', path, <String, Object?>{'skip': skip, 'limit': limit}),
      path,
    );
    return GitLogPage(
      commits: <GitCommitInfo>[
        for (final Object? c in _get<List<Object?>>(map, 'commits', path))
          _commit(c, path),
      ],
      hasMore: map['hasMore'] == true,
    );
  }

  @override
  Future<GitCommitDetails> show(String path, String commit) async {
    final Map<Object?, Object?> map = _map(
      await _invoke('show', path, <String, Object?>{'commit': commit}),
      path,
    );
    return GitCommitDetails(
      commit: _commit(map['commit'], path),
      diff: _diff(map['diff'], path),
    );
  }

  @override
  Future<GitResetPreview> resetPreview(String path, String target) async {
    final Map<Object?, Object?> map = _map(
      await _invoke('resetPreview', path, <String, Object?>{'target': target}),
      path,
    );
    return GitResetPreview(
      head: _get<String>(map, 'head', path),
      target: _get<String>(map, 'target', path),
      droppedCommits: _get<int>(map, 'droppedCommits', path),
      lostFiles: _strings(map, 'lostFiles', path),
      blockedFiles: _strings(map, 'blockedFiles', path),
      token: _get<String>(map, 'token', path),
    );
  }

  @override
  Future<void> reset(
    String path,
    String target,
    GitResetMode mode, {
    GitResetPreview? confirmed,
  }) async {
    if (mode == GitResetMode.hard && confirmed == null) {
      throw GitResetConfirmationFailure(path: path);
    }
    await _invoke('reset', path, <String, Object?>{
      // The confirmed commit, so that a moved name cannot change the target.
      'target': confirmed?.target ?? target,
      'mode': mode.name,
      'token': confirmed?.token,
    });
  }

  GitDiff _diff(Object? value, String path) {
    final Map<Object?, Object?> map = _map(value, path);
    return GitDiff(
      files: <GitFileDiff>[
        for (final Object? f in _get<List<Object?>>(map, 'files', path))
          _file(_map(f, path), path),
      ],
      truncated: map['truncated'] == true,
      conflicted: _strings(map, 'conflicted', path),
    );
  }

  GitFileDiff _file(Map<Object?, Object?> map, String path) => GitFileDiff(
        path: _get<String>(map, 'path', path),
        oldPath: map['oldPath'] as String?,
        change: _named(GitDiffChange.values, map['change'], path),
        binary: map['binary'] == true,
        tooLarge: map['tooLarge'] == true,
        truncated: map['truncated'] == true,
        lossyEncoding: map['lossyEncoding'] == true,
        newlineAtEndChanged: map['newlineAtEndChanged'] == true,
        modeChanged: map['modeChanged'] == true,
        unsupported: map['unsupported'] as String?,
        hunks: <GitDiffHunk>[
          for (final Object? h in _get<List<Object?>>(map, 'hunks', path))
            _hunk(_map(h, path), path),
        ],
      );

  GitDiffHunk _hunk(Map<Object?, Object?> map, String path) => GitDiffHunk(
        oldStart: _get<int>(map, 'oldStart', path),
        oldLines: _get<int>(map, 'oldLines', path),
        newStart: _get<int>(map, 'newStart', path),
        newLines: _get<int>(map, 'newLines', path),
        lines: <GitDiffLine>[
          for (final Object? l in _get<List<Object?>>(map, 'lines', path))
            _line(_map(l, path), path),
        ],
      );

  GitDiffLine _line(Map<Object?, Object?> map, String path) => GitDiffLine(
        kind: _named(GitDiffLineKind.values, map['kind'], path),
        text: _get<String>(map, 'text', path),
        oldLine: map['oldLine'] as int?,
        newLine: map['newLine'] as int?,
        noNewline: map['noNewline'] == true,
      );

  GitCommitInfo _commit(Object? value, String path) {
    final Map<Object?, Object?> map = _map(value, path);
    DateTime time(String key) => DateTime.fromMillisecondsSinceEpoch(
          _get<int>(map, key, path),
          isUtc: true,
        );
    return GitCommitInfo(
      id: _get<String>(map, 'id', path),
      parents: _strings(map, 'parents', path),
      authorName: _get<String>(map, 'authorName', path),
      authorEmail: _get<String>(map, 'authorEmail', path),
      authoredAt: time('time'),
      authorOffset: Duration(minutes: _get<int>(map, 'tzOffsetMinutes', path)),
      committerName: _get<String>(map, 'committerName', path),
      committerEmail: _get<String>(map, 'committerEmail', path),
      committedAt: time('commitTime'),
      summary: _get<String>(map, 'summary', path),
      message: _get<String>(map, 'message', path),
      files: <GitChangedFile>[
        for (final Object? f in _get<List<Object?>>(map, 'files', path))
          _changed(_map(f, path), path),
      ],
      filesTruncated: map['filesTruncated'] == true,
    );
  }

  GitChangedFile _changed(Map<Object?, Object?> map, String path) =>
      GitChangedFile(
        path: _get<String>(map, 'path', path),
        oldPath: map['oldPath'] as String?,
        change: _named(GitDiffChange.values, map['change'], path),
      );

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
    final String detail = redactRemoteUrl(e.message ?? e.code);
    return switch (e.code) {
      'missingIdentity' => GitIdentityMissingFailure(path: path),
      'confirmationRequired' => GitResetConfirmationFailure(path: path),
      'nothingToCommit' => NothingToCommitFailure(path: path, cause: e),
      'conflict' => MergeConflictFailure(path: path, cause: e),
      'notARepository' => NotARepositoryFailure(path: path, cause: e),
      'locked' => RepositoryLockedFailure(path: path, cause: e),
      'permission' => PermissionDeniedFailure(path: path, cause: e),
      'invalidPath' => NotFoundFailure(path: path, cause: e),
      'corrupt' => CorruptRepositoryFailure(path: path, cause: e),
      'invalidArgument' || 'resetBlocked' =>
        InvalidNameFailure(reason: detail, path: path),
      'unsupported' => UnsupportedOperationFailure(what: detail, path: path),
      _ => UnknownFailure(detail: detail, path: path, cause: e),
    };
  }

  Map<Object?, Object?> _map(Object? value, String path) =>
      value is Map<Object?, Object?> ? value : throw _unexpected(path);

  T _get<T>(Map<Object?, Object?> map, String key, String path) {
    final Object? value = map[key];
    return value is T ? value : throw _unexpected(path);
  }

  List<String> _strings(Map<Object?, Object?> map, String key, String path) =>
      _get<List<Object?>>(map, key, path).whereType<String>().toList();

  T _named<T extends Enum>(List<T> values, Object? name, String path) =>
      values.asNameMap()[name] ?? (throw _unexpected(path));

  AppFailure _unexpected(String path) => UnknownFailure(
        detail: 'The Git engine sent an answer this app did not expect.',
        path: path,
      );
}

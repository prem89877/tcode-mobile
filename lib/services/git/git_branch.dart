/// Local and remote-tracking branches: the UI-facing models, the engine
/// boundary, name checks and the service features call.
library;

import 'package:flutter/foundation.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';
import 'package:pocket_code/services/git/git_clone.dart';
import 'package:pocket_code/services/git/git_remote.dart';

@immutable
class GitLocalBranch {
  const GitLocalBranch({
    required this.name,
    required this.id,
    this.summary = '',
    this.isCurrent = false,
    this.isMerged = true,
    this.upstreamRemote,
    this.upstreamBranch,
    this.upstreamGone = false,
    this.ahead,
    this.behind,
  });

  final String name;

  /// The 40-character commit the branch points at.
  final String id;
  final String summary;
  final bool isCurrent;

  /// Reachable from HEAD or from its upstream, so deleting it loses nothing.
  final bool isMerged;

  final String? upstreamRemote;
  final String? upstreamBranch;

  /// An upstream is set but its tracking ref no longer exists.
  final bool upstreamGone;

  /// Commits compared with the upstream, as of the last fetch.
  final int? ahead;
  final int? behind;

  String? get upstream =>
      upstreamRemote == null ? null : '$upstreamRemote/$upstreamBranch';
}

/// `refs/remotes/<remote>/<branch>`: what the last fetch saw.
@immutable
class GitRemoteBranch {
  const GitRemoteBranch({
    required this.name,
    required this.remote,
    required this.branch,
    required this.id,
    this.summary = '',
  });

  /// `origin/main`.
  final String name;
  final String remote;
  final String branch;
  final String id;
  final String summary;
}

@immutable
class GitBranchList {
  const GitBranchList({
    this.current,
    this.head,
    this.local = const <GitLocalBranch>[],
    this.remote = const <GitRemoteBranch>[],
    this.remotes = const <String>[],
  });

  /// Null when HEAD is detached.
  final String? current;

  /// The commit HEAD points at, or null before the first commit.
  final String? head;

  final List<GitLocalBranch> local;
  final List<GitRemoteBranch> remote;

  /// Configured remote names.
  final List<String> remotes;

  bool get isDetached => current == null;
}

enum GitBranchUpdate { upToDate, fastForward }

abstract interface class GitBranchEngine {
  Future<GitBranchList> branches(String path);

  /// Creates [name] at [start] (a full commit id), or at HEAD.
  Future<void> createBranch(String path, String name,
      {String? start, bool checkout = false, bool keepChanges = false});

  /// Switches to the local branch [name]. Uncommitted changes are carried
  /// over only with [keepChanges]; nothing is ever overwritten.
  Future<void> checkoutBranch(String path, String name,
      {bool keepChanges = false});

  /// Detaches HEAD at the commit [id] (a full id), with the same safety rules
  /// as [checkoutBranch].
  Future<void> checkoutCommit(String path, String id,
      {bool keepChanges = false});

  /// Creates the local branch [name] tracking [remoteRef] (`origin/topic`).
  Future<void> trackBranch(String path, String remoteRef, String name,
      {bool checkout = true, bool keepChanges = false});

  Future<void> renameBranch(String path, String name, String newName);

  /// An unmerged branch is deleted only when [confirmedTip] is its commit.
  Future<void> deleteBranch(String path, String name, {String? confirmedTip});

  Future<void> setBranchUpstream(String path, String name, String remoteRef);

  Future<void> removeBranchUpstream(String path, String name);

  /// Fetches from [remote] and fast-forwards [branch], which must not be the
  /// current one.
  Future<GitBranchUpdate> updateBranch(
    String path,
    String remote,
    String branch, {
    GitCredential? credential,
    String? credentialHost,
    CancellationToken? cancellation,
    GitCloneProgressCallback? onProgress,
  });

  /// Fetches from [remote] and drops its tracking refs for branches that are
  /// gone there. Returns their names.
  Future<List<String>> pruneRemote(
    String path,
    String remote, {
    GitCredential? credential,
    String? credentialHost,
    CancellationToken? cancellation,
    GitCloneProgressCallback? onProgress,
  });
}

/// Why [name] cannot name a branch, or null when it can. These are Git's ref
/// naming rules.
String? branchNameProblem(String name) {
  if (name.isEmpty) {
    return 'Enter a name.';
  }
  final bool bad = name.startsWith('-') ||
      name.startsWith('+') ||
      name.startsWith('/') ||
      name.startsWith('refs/') ||
      name.endsWith('/') ||
      name.endsWith('.') ||
      name == 'HEAD' ||
      name == '@' ||
      name.contains('..') ||
      name.contains('//') ||
      name.contains('@{') ||
      RegExp(r'[\x00-\x20\x7f~^:?*\[\\]').hasMatch(name) ||
      name
          .split('/')
          .any((String part) => part.startsWith('.') || part.endsWith('.lock'));
  return bad ? 'Git does not allow that branch name.' : null;
}

class GitBranchService {
  const GitBranchService(
    this._engine,
    this._remotes, [
    this._credentials = const AnonymousGitCredentials(),
  ]);

  final GitBranchEngine _engine;
  final GitRemoteEngine _remotes;
  final GitCredentialSource _credentials;

  Future<GitBranchList> list(String path) => _engine.branches(path);

  Future<void> create(String path, String name,
      {String? start, bool checkout = false, bool keepChanges = false}) {
    _check(branchNameProblem(name));
    return _engine.createBranch(path, name,
        start: start, checkout: checkout, keepChanges: keepChanges);
  }

  Future<void> checkout(String path, String name, {bool keepChanges = false}) =>
      _engine.checkoutBranch(path, name, keepChanges: keepChanges);

  Future<void> checkoutCommit(String path, String id,
          {bool keepChanges = false}) =>
      _engine.checkoutCommit(path, id, keepChanges: keepChanges);

  Future<void> track(String path, String remoteRef, String name,
      {bool checkout = true, bool keepChanges = false}) {
    _check(branchNameProblem(name));
    return _engine.trackBranch(path, remoteRef, name,
        checkout: checkout, keepChanges: keepChanges);
  }

  Future<void> rename(String path, String name, String newName) {
    _check(branchNameProblem(newName));
    return _engine.renameBranch(path, name, newName);
  }

  Future<void> delete(String path, String name, {String? confirmedTip}) =>
      _engine.deleteBranch(path, name, confirmedTip: confirmedTip);

  Future<void> setUpstream(String path, String name, String remoteRef) =>
      _engine.setBranchUpstream(path, name, remoteRef);

  Future<void> removeUpstream(String path, String name) =>
      _engine.removeBranchUpstream(path, name);

  /// Fast-forwards a branch that is not checked out from its upstream.
  Future<GitBranchUpdate> update(
    String path,
    GitLocalBranch branch, {
    CancellationToken? cancellation,
    GitCloneProgressCallback? onProgress,
  }) async {
    final String? remote = branch.upstreamRemote;
    if (remote == null) {
      throw GitNoUpstreamFailure(path: path);
    }
    final (GitCredential? credential, String? host) =
        await _signIn(path, remote);
    cancellation?.throwIfCancelled(path: path);
    return _engine.updateBranch(
      path,
      remote,
      branch.name,
      credential: credential,
      credentialHost: host,
      cancellation: cancellation,
      onProgress: onProgress,
    );
  }

  Future<List<String>> prune(
    String path,
    String remote, {
    CancellationToken? cancellation,
    GitCloneProgressCallback? onProgress,
  }) async {
    final (GitCredential? credential, String? host) =
        await _signIn(path, remote);
    cancellation?.throwIfCancelled(path: path);
    return _engine.pruneRemote(
      path,
      remote,
      credential: credential,
      credentialHost: host,
      cancellation: cancellation,
      onProgress: onProgress,
    );
  }

  void _check(String? problem) {
    if (problem != null) {
      throw InvalidNameFailure(reason: problem);
    }
  }

  Future<(GitCredential?, String?)> _signIn(String path, String remote) async {
    final GitRemoteEntry? entry = (await _remotes.remotes(path))[remote];
    if (entry == null) {
      throw InvalidNameFailure(reason: 'Choose a remote first.', path: path);
    }
    if (entry.hasSignIn) {
      throw InvalidNameFailure(
        reason: 'Edit the address of "$remote" to remove the sign-in.',
        path: path,
      );
    }
    final Uri? uri = entry.url == null ? null : Uri.tryParse(entry.url!);
    if (uri == null || uri.host.isEmpty) {
      return (null, null);
    }
    final GitCredential? credential = await _credentials.credentialFor(uri);
    return (credential, credential == null ? null : uri.host);
  }
}

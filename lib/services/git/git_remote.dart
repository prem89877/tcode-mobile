/// Remotes, upstream selection, fetch, pull and push: the engine boundary, input
/// checks and the service features call.
///
/// A sign-in is asked for when an operation starts and handed to the engine
/// for that operation only. It is never part of an address.
library;

import 'package:flutter/foundation.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';
import 'package:pocket_code/services/git/git_clone.dart';

/// `user:token@` in front of a host.
final RegExp _userInfo =
    RegExp(r'''([A-Za-z][A-Za-z0-9+.-]*://)[^/\s?#'"]*@''');

/// Removes any sign-in from addresses inside [text].
String redactRemoteUrl(String text) =>
    text.replaceAllMapped(_userInfo, (Match match) => match[1]!);

@immutable
class GitRemoteEntry {
  const GitRemoteEntry({
    required this.name,
    this.url,
    this.pushUrl,
    this.hasSignIn = false,
    this.extraUrls = 0,
  });

  final String name;

  /// Never holds a sign-in.
  final String? url;

  /// Only set when pushing uses a different address.
  final String? pushUrl;

  /// The saved address has a user name or token in it and must be edited.
  final bool hasSignIn;

  /// Addresses beyond the first of each kind, set by another Git program.
  final int extraUrls;
}

@immutable
class GitRemoteList {
  const GitRemoteList({
    this.remotes = const <GitRemoteEntry>[],
    this.branch,
    this.upstream,
    this.pushDefault,
    this.defaultFetch,
    this.defaultPush,
  });

  final List<GitRemoteEntry> remotes;

  /// Null when HEAD is detached.
  final String? branch;

  /// The remote the current branch tracks.
  final String? upstream;

  /// The remote every push goes to, when one is set.
  final String? pushDefault;

  /// What fetch and push use when no remote is named.
  final String? defaultFetch;
  final String? defaultPush;

  GitRemoteEntry? operator [](String? name) {
    for (final GitRemoteEntry remote in remotes) {
      if (remote.name == name) {
        return remote;
      }
    }
    return null;
  }
}

@immutable
class GitPushResult {
  const GitPushResult({
    required this.branch,
    this.upToDate = false,
    this.localBranch,
    this.hasUpstream,
    this.upstreamFailed = false,
  });

  /// The branch on the remote.
  final String branch;
  final bool upToDate;

  /// The branch that was pushed.
  final String? localBranch;

  /// Whether [localBranch] already tracked something before the push.
  final bool? hasUpstream;

  /// The push worked but the upstream could not be saved.
  final bool upstreamFailed;
}

enum GitPullOutcome { upToDate, fastForward, merged }

@immutable
class GitPullResult {
  const GitPullResult({required this.outcome, required this.branch});

  final GitPullOutcome outcome;

  /// The branch on the remote.
  final String branch;
}

abstract interface class GitRemoteEngine {
  Future<GitRemoteList> remotes(String path);

  Future<void> addRemote(String path, String name, String url,
      {String? pushUrl});

  /// Replaces the addresses of [name]. A null [pushUrl] pushes to [url].
  Future<void> setRemoteUrl(String path, String name, String url,
      {String? pushUrl});

  Future<void> renameRemote(String path, String name, String newName);

  Future<void> removeRemote(String path, String name);

  /// Makes [branch] (default: current) track [remoteBranch] (default: same
  /// name) of [name].
  Future<void> setUpstream(String path, String name,
      {String? branch, String? remoteBranch});

  Future<void> setPushDefault(String path, String? name);

  /// [credential] is only ever sent to [credentialHost].
  Future<void> fetch(
    String path,
    String name, {
    GitCredential? credential,
    String? credentialHost,
    CancellationToken? cancellation,
    GitCloneProgressCallback? onProgress,
  });

  /// Fetches, then fast-forwards the current branch. Diverged histories are
  /// merged only with [allowMerge], and only without conflicts.
  Future<GitPullResult> pull(
    String path,
    String name, {
    String? remoteBranch,
    bool allowMerge = false,
    GitCredential? credential,
    String? credentialHost,
    CancellationToken? cancellation,
    GitCloneProgressCallback? onProgress,
  });

  /// Pushes [branch] (default: the current one), never by force.
  Future<GitPushResult> push(
    String path,
    String name, {
    GitCredential? credential,
    String? credentialHost,
    CancellationToken? cancellation,
    GitCloneProgressCallback? onProgress,
    String? branch,
    String? remoteBranch,
  });
}

/// Why [name] cannot name a remote, or null when it can.
String? remoteNameProblem(String name) {
  if (name.isEmpty) {
    return 'Enter a name.';
  }
  final bool bad = name.startsWith('-') ||
      name.startsWith('.') ||
      name.endsWith('.') ||
      name.endsWith('.lock') ||
      name.contains('..') ||
      name.contains('@{') ||
      RegExp(r'[\x00-\x20\x7f~^:?*\[\\/]').hasMatch(name);
  return bad ? 'Use a name like origin or upstream.' : null;
}

/// Why [url] cannot be saved as a remote address, or null when it can.
String? remoteUrlProblem(String url) {
  final String address = url.trim();
  final String? problem = cloneUrlProblem(address);
  if (problem != null) {
    return problem;
  }
  return RegExp(r'[?#\s]').hasMatch(address)
      ? 'Remove spaces, ? and # from the address.'
      : null;
}

class GitRemoteService {
  const GitRemoteService(
    this._engine, [
    this._credentials = const AnonymousGitCredentials(),
  ]);

  final GitRemoteEngine _engine;
  final GitCredentialSource _credentials;

  Future<GitRemoteList> list(String path) => _engine.remotes(path);

  Future<void> add(String path, String name, String url, {String? pushUrl}) {
    _check(remoteNameProblem(name));
    final (String fetch, String? push) = _addresses(url, pushUrl);
    return _engine.addRemote(path, name, fetch, pushUrl: push);
  }

  Future<void> setUrl(String path, String name, String url, {String? pushUrl}) {
    final (String fetch, String? push) = _addresses(url, pushUrl);
    return _engine.setRemoteUrl(path, name, fetch, pushUrl: push);
  }

  Future<void> rename(String path, String name, String newName) {
    _check(remoteNameProblem(newName));
    return _engine.renameRemote(path, name, newName);
  }

  Future<void> remove(String path, String name) =>
      _engine.removeRemote(path, name);

  Future<void> setUpstream(String path, String name) =>
      _engine.setUpstream(path, name);

  Future<void> setPushDefault(String path, String? name) =>
      _engine.setPushDefault(path, name);

  /// Fetches [remote], or the default one, and returns its name.
  Future<String> fetch(
    String path, {
    String? remote,
    CancellationToken? cancellation,
    GitCloneProgressCallback? onProgress,
  }) async {
    final GitRemoteList list = await _engine.remotes(path);
    final GitRemoteEntry entry = _pick(list, remote ?? list.defaultFetch, path);
    final (GitCredential? credential, String? host) = await _signIn(entry.url);
    cancellation?.throwIfCancelled(path: path);
    await _engine.fetch(
      path,
      entry.name,
      credential: credential,
      credentialHost: host,
      cancellation: cancellation,
      onProgress: onProgress,
    );
    return entry.name;
  }

  /// Pulls into the current branch from [remote], else its upstream.
  Future<GitPullResult> pull(
    String path, {
    String? remote,
    String? remoteBranch,
    bool allowMerge = false,
    CancellationToken? cancellation,
    GitCloneProgressCallback? onProgress,
  }) async {
    final GitRemoteList list = await _engine.remotes(path);
    final GitRemoteEntry entry =
        _pick(list, remote ?? list.upstream ?? list.defaultFetch, path);
    final (GitCredential? credential, String? host) = await _signIn(entry.url);
    cancellation?.throwIfCancelled(path: path);
    return _engine.pull(
      path,
      entry.name,
      remoteBranch: remoteBranch,
      allowMerge: allowMerge,
      credential: credential,
      credentialHost: host,
      cancellation: cancellation,
      onProgress: onProgress,
    );
  }

  /// Pushes the current branch to [remote], or the default one. A branch with
  /// no upstream starts tracking where it was pushed.
  Future<GitPushResult> push(
    String path, {
    String? remote,
    String? branch,
    String? remoteBranch,
    CancellationToken? cancellation,
    GitCloneProgressCallback? onProgress,
  }) async {
    final GitRemoteList list = await _engine.remotes(path);
    final GitRemoteEntry entry = _pick(list, remote ?? list.defaultPush, path);
    final (GitCredential? credential, String? host) =
        await _signIn(entry.pushUrl ?? entry.url);
    cancellation?.throwIfCancelled(path: path);
    final GitPushResult result = await _engine.push(
      path,
      entry.name,
      credential: credential,
      credentialHost: host,
      cancellation: cancellation,
      onProgress: onProgress,
      branch: branch,
      remoteBranch: remoteBranch,
    );
    final String? pushed = result.localBranch ?? branch ?? list.branch;
    final bool tracked = result.hasUpstream ?? list.upstream != null;
    if (!tracked && pushed != null) {
      try {
        await _engine.setUpstream(path, entry.name,
            branch: pushed, remoteBranch: result.branch);
      } on AppFailure {
        // The push happened; saying it failed would be untrue.
        return GitPushResult(
          branch: result.branch,
          upToDate: result.upToDate,
          localBranch: pushed,
          upstreamFailed: true,
        );
      }
    }
    return result;
  }

  (String, String?) _addresses(String url, String? pushUrl) {
    final String fetch = url.trim();
    final String push = pushUrl?.trim() ?? '';
    _check(remoteUrlProblem(fetch));
    if (push.isNotEmpty) {
      _check(remoteUrlProblem(push));
    }
    return (fetch, push.isEmpty ? null : push);
  }

  void _check(String? problem) {
    if (problem != null) {
      throw InvalidNameFailure(reason: problem);
    }
  }

  GitRemoteEntry _pick(GitRemoteList list, String? name, String path) {
    final GitRemoteEntry? entry = list[name];
    if (entry == null) {
      throw InvalidNameFailure(reason: 'Choose a remote first.', path: path);
    }
    if (entry.hasSignIn) {
      throw InvalidNameFailure(
        reason: 'Edit the address of "${entry.name}" to remove the sign-in.',
        path: path,
      );
    }
    return entry;
  }

  Future<(GitCredential?, String?)> _signIn(String? url) async {
    final Uri? uri = url == null ? null : Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) {
      return (null, null);
    }
    final GitCredential? credential = await _credentials.credentialFor(uri);
    return (credential, credential == null ? null : uri.host);
  }
}

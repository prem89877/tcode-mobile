/// Cloning: the engine boundary, input checks and the service features call.
///
/// Clones are made only inside the app's Projects folder, the one place that is
/// always a real directory Git can work in (docs/GIT_ENGINE.md).
library;

import 'package:flutter/foundation.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/data/models/file_node.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';
import 'package:pocket_code/services/filesystem/file_system_provider.dart';

/// A sign-in for one host. Never put in a URL, a file or a log.
@immutable
class GitCredential {
  const GitCredential({required this.username, required this.secret});

  final String username;
  final String secret;

  @override
  String toString() => 'GitCredential(redacted)';
}

/// Where the sign-in for a private repository comes from. The app's one is
/// `AccountGitCredentials`; without one every operation is anonymous.
abstract interface class GitCredentialSource {
  Future<GitCredential?> credentialFor(Uri remote);
}

class AnonymousGitCredentials implements GitCredentialSource {
  const AnonymousGitCredentials();

  @override
  Future<GitCredential?> credentialFor(Uri remote) async => null;
}

/// What the engine says it is doing. [total] is 0 when it does not know.
@immutable
class GitCloneProgress {
  const GitCloneProgress({
    required this.task,
    this.completed = 0,
    this.total = 0,
  });

  final String task;
  final int completed;
  final int total;
}

typedef GitCloneProgressCallback = void Function(GitCloneProgress progress);

abstract interface class GitCloneEngine {
  /// Clones [url] into [destination], which must be missing or empty.
  /// Leaves nothing behind when it fails or is cancelled.
  Future<void> clone(
    String url,
    String destination, {
    GitCredential? credential,
    CancellationToken? cancellation,
    GitCloneProgressCallback? onProgress,
  });
}

/// Why [url] cannot be cloned, or null when it can be tried.
String? cloneUrlProblem(String url) {
  final Uri? uri = Uri.tryParse(url.trim());
  if (uri == null || uri.scheme.toLowerCase() != 'https' || uri.host.isEmpty) {
    return 'Enter a full https:// repository address.';
  }
  if (uri.userInfo.isNotEmpty) {
    return 'Remove the user name or token from the address.';
  }
  if (uri.path.replaceAll('/', '').isEmpty) {
    return 'The address does not name a repository.';
  }
  return null;
}

/// The folder name Git would pick: the last part of the address without `.git`.
String suggestedFolderName(String url) {
  final List<String> parts = (Uri.tryParse(url.trim())?.pathSegments ?? const <String>[])
      .where((String part) => part.isNotEmpty)
      .toList();
  if (parts.isEmpty) {
    return '';
  }
  String name = parts.last;
  if (name.toLowerCase().endsWith('.git')) {
    name = name.substring(0, name.length - 4);
  }
  return destinationProblem(name) == null ? name : '';
}

/// Why [relative] cannot be a destination under Projects, or null when it can.
String? destinationProblem(String relative) {
  if (relative.trim().isEmpty) {
    return 'Enter a folder name.';
  }
  for (final String part in relative.split('/')) {
    if (part.trim().isEmpty || part != part.trim()) {
      return 'Folder names cannot be empty or start or end with a space.';
    }
    if (part.startsWith('.')) {
      return 'Folder names cannot start with a dot.';
    }
    if (part.contains(r'\') || part.codeUnits.any((int c) => c < 32)) {
      return 'That name has a character that cannot be used.';
    }
    if (part.length > 120) {
      return 'That name is too long.';
    }
  }
  return null;
}

class GitCloneService {
  const GitCloneService(
    this._engine, [
    this._credentials = const AnonymousGitCredentials(),
  ]);

  final GitCloneEngine _engine;
  final GitCredentialSource _credentials;

  /// Clones into [destination], a `/` separated path under [rootId], and
  /// returns the id of the new folder.
  Future<String> clone({
    required String url,
    required FileSystemProvider provider,
    required String rootId,
    required String destination,
    CancellationToken? cancellation,
    GitCloneProgressCallback? onProgress,
  }) async {
    final String address = url.trim();
    final String? urlProblem = cloneUrlProblem(address);
    if (urlProblem != null) {
      throw InvalidNameFailure(reason: urlProblem);
    }
    final String? nameProblem = destinationProblem(destination);
    if (nameProblem != null) {
      throw InvalidNameFailure(reason: nameProblem, path: destination);
    }
    final String target =
        destination.split('/').fold(rootId, provider.childId);
    if (await provider.exists(target)) {
      final FileSystemNode node = await provider.stat(target);
      if (node is! FolderNode || (await provider.list(target)).isNotEmpty) {
        throw AlreadyExistsFailure(path: destination);
      }
    }
    final GitCredential? credential =
        await _credentials.credentialFor(Uri.parse(address));
    cancellation?.throwIfCancelled(path: destination);
    await _engine.clone(
      address,
      target,
      credential: credential,
      cancellation: cancellation,
      onProgress: onProgress,
    );
    return target;
  }
}

/// The sign-in Git uses: the token already saved under Settings → Accounts.
library;

import 'package:pocket_code/data/repositories/credentials_repository.dart';
import 'package:pocket_code/services/git/git_clone.dart';
import 'package:pocket_code/services/repo/repo_source.dart';

/// Hands a saved personal access token to Git for its own host only.
///
/// The token is read from the secure store each time, so removing or
/// replacing it takes effect on the next operation.
class AccountGitCredentials implements GitCredentialSource {
  const AccountGitCredentials(this._repository);

  /// Null in builds with no network.
  final CredentialsRepository? _repository;

  static const Map<String, RepoHost> _hosts = <String, RepoHost>{
    'github.com': RepoHost.github,
    'gitlab.com': RepoHost.gitlab,
  };

  @override
  Future<GitCredential?> credentialFor(Uri remote) async {
    final RepoHost? host = _hosts[remote.host.toLowerCase()];
    final CredentialsRepository? repository = _repository;
    if (host == null ||
        repository == null ||
        !remote.isScheme('https') ||
        remote.userInfo.isNotEmpty ||
        (remote.hasPort && remote.port != 443)) {
      return null;
    }
    final String? token = await repository.tokenFor(host);
    if (token == null) {
      return null;
    }
    final Account? account = await repository.accountFor(host);
    return GitCredential(
      // Both hosts take the token as the password, whatever the name.
      username: account?.username ?? 'x-access-token',
      secret: token,
    );
  }
}

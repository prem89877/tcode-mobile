import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/data/models/workspace.dart';
import 'package:pocket_code/services/git/git_worktree.dart';

void main() {
  WorkspaceRoot root(String scheme, String id, {bool available = true}) =>
      WorkspaceRoot(
        providerScheme: scheme,
        rootId: id,
        name: 'p',
        available: available,
      );

  test('an app-storage folder is used directly', () {
    final GitWorktree result = resolveGitWorktree(root('io', '/data/p'));

    expect(result, isA<DirectWorktree>());
    expect((result as DirectWorktree).path, '/data/p');
  });

  test('a SAF folder needs a copy and is never turned into a path', () {
    expect(
      resolveGitWorktree(root('saf', 'content://x/tree/primary%3Ap')),
      isA<CopyRequiredWorktree>(),
    );
  });

  test('browser, relative and unreachable roots are unavailable', () {
    for (final WorkspaceRoot bad in <WorkspaceRoot>[
      root('web-fsa', 'p'),
      root('io', 'relative/folder'),
      root('io', '/data/p', available: false),
    ]) {
      expect(resolveGitWorktree(bad), isA<UnavailableWorktree>());
    }
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pocket_code/app/providers.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/features/git/presentation/git_diff_view.dart';
import 'package:pocket_code/services/git/git_history.dart';

/// Commits on the current branch, newest first. Tap one for its changes.
class GitHistoryScreen extends ConsumerStatefulWidget {
  const GitHistoryScreen({
    required this.path,
    this.embedded = false,
    super.key,
  });
  final String path;

  /// Only the list, for showing inside the Source Control tab.
  final bool embedded;

  @override
  ConsumerState<GitHistoryScreen> createState() => _GitHistoryScreenState();
}

class _GitHistoryScreenState extends ConsumerState<GitHistoryScreen> {
  final List<GitCommitInfo> _commits = <GitCommitInfo>[];
  bool _loading = false;
  bool _more = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_loading) {
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final GitLogPage page = await ref
          .read(gitHistoryEngineProvider)
          .log(widget.path, skip: _commits.length);
      _commits.addAll(page.commits);
      _more = page.hasMore;
    } on AppFailure catch (failure) {
      _error = '${failure.message}. ${failure.hint}';
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  void _open(GitCommitInfo commit) {
    final GitHistoryEngine engine = ref.read(gitHistoryEngineProvider);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => GitDiffScreen(
          title: commit.summary,
          load: () async => (await engine.show(widget.path, commit.id)).diff,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final Widget list = ListView(
      children: <Widget>[
        for (final GitCommitInfo c in _commits)
          ListTile(
            title: Text(c.summary),
            subtitle: Text(
              '${c.id.length > 7 ? c.id.substring(0, 7) : c.id} · '
              '${c.authorName} · '
              '${c.authoredAt.toLocal().toString().split('.').first}',
            ),
            onTap: () => _open(c),
          ),
        if (_error case final String error) ListTile(title: Text(error)),
        if (_loading)
          const Center(child: CircularProgressIndicator())
        else if (_more || _error != null)
          TextButton(onPressed: _load, child: const Text('Load more'))
        else if (_commits.isEmpty)
          const ListTile(title: Text('No commits yet.')),
      ],
    );
    return widget.embedded
        ? list
        : Scaffold(
            appBar: AppBar(title: const Text('History')),
            body: list,
          );
  }
}

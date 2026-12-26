import 'package:flutter/material.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/git/git_history.dart';

/// Shows a diff that is loaded when the screen opens.
class GitDiffScreen extends StatefulWidget {
  const GitDiffScreen({required this.title, required this.load, super.key});
  final String title;
  final Future<GitDiff> Function() load;

  @override
  State<GitDiffScreen> createState() => _GitDiffScreenState();
}

class _GitDiffScreenState extends State<GitDiffScreen> {
  late final Future<GitDiff> _diff = widget.load();

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.title)),
    body: FutureBuilder<GitDiff>(
      future: _diff,
      builder: (BuildContext context, AsyncSnapshot<GitDiff> snapshot) {
        final Object? error = snapshot.error;
        if (error != null) {
          return Center(
            child: Text(
              error is AppFailure
                  ? '${error.message}\n${error.hint}'
                  : 'The changes could not be read.',
              textAlign: TextAlign.center,
            ),
          );
        }
        final GitDiff? diff = snapshot.data;
        if (diff == null) {
          return const Center(child: CircularProgressIndicator());
        }
        return GitDiffView(diff: diff);
      },
    ),
  );
}

/// A unified diff, built lazily so that a large one stays responsive.
class GitDiffView extends StatelessWidget {
  const GitDiffView({required this.diff, super.key});
  final GitDiff diff;

  static String? _note(GitFileDiff file) =>
      file.unsupported ??
      (file.binary
          ? 'Binary file: no text diff.'
          : file.tooLarge
          ? 'Too large to show.'
          : file.truncated
          ? 'Some lines are left out.'
          : file.hunks.isEmpty
          ? 'No content changes.'
          : null);

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    // One entry per row: (text, background, bold).
    final List<(String, Color?, bool)> rows = <(String, Color?, bool)>[
      for (final GitFileDiff file in diff.files) ...<(String, Color?, bool)>[
        ('${file.path} (${file.change.name})', colors.surfaceContainer, true),
        if (_note(file) case final String note) (note, null, false),
        for (final GitDiffHunk hunk in file.hunks) ...<(String, Color?, bool)>[
          (
            '@@ -${hunk.oldStart},${hunk.oldLines} '
                '+${hunk.newStart},${hunk.newLines} @@',
            null,
            true,
          ),
          for (final GitDiffLine line in hunk.lines)
            switch (line.kind) {
              GitDiffLineKind.added => (
                '+ ${line.text}',
                Colors.green.withValues(alpha: 0.2),
                false,
              ),
              GitDiffLineKind.removed => (
                '- ${line.text}',
                Colors.red.withValues(alpha: 0.2),
                false,
              ),
              GitDiffLineKind.context => ('  ${line.text}', null, false),
            },
        ],
      ],
      if (diff.truncated) ('More files are not listed.', null, true),
    ];
    if (rows.isEmpty) {
      return const Center(child: Text('No changes to show.'));
    }
    return ListView.builder(
      itemCount: rows.length,
      itemBuilder: (BuildContext context, int i) => Container(
        color: rows[i].$2,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
        child: Text(
          rows[i].$1,
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: 12,
            fontWeight: rows[i].$3 ? FontWeight.bold : null,
          ),
        ),
      ),
    );
  }
}

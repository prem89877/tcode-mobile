import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/app/providers.dart';
import 'package:pocket_code/features/git/presentation/git_diff_view.dart';
import 'package:pocket_code/features/git/presentation/source_control/source_control_tab.dart';
import 'package:pocket_code/services/git/git_engine.dart';
import 'package:pocket_code/services/git/git_history.dart';

class _Engine implements GitEngine {
  _Engine(this.entries);

  final List<GitFileChange> entries;

  @override
  Future<GitStatus> status(String path) async =>
      GitStatus(branch: 'main', entries: entries);

  @override
  Future<void> stage(String path, List<String> files) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _History implements GitHistoryEngine {
  final List<String> messages = <String>[];

  @override
  Future<GitIdentity?> identity(String path) async =>
      const GitIdentity(name: 'T', email: 't@example.com');

  @override
  Future<GitCommit> commit(String path, String message) async {
    messages.add(message);
    return GitCommit(id: 'abc', message: message);
  }

  @override
  Future<GitDiff> diff(
    String path, {
    required bool staged,
    String? file,
  }) async => GitDiff(
    files: <GitFileDiff>[
      GitFileDiff(path: file!, change: GitDiffChange.modified, binary: true),
    ],
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _History history;

  Future<void> open(WidgetTester tester, List<GitFileChange> entries) async {
    history = _History();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gitEngineProvider.overrideWithValue(_Engine(entries)),
          gitHistoryEngineProvider.overrideWithValue(history),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: RepositoryView(target: (path: '/r', name: 'r', rootIndex: 0)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a clean tree shows the check', (WidgetTester tester) async {
    await open(tester, const <GitFileChange>[]);
    expect(find.text('Nothing to commit'), findsOneWidget);
    expect(find.text('main'), findsOneWidget);
  });

  testWidgets('no Not staged section when all is staged', (
    WidgetTester tester,
  ) async {
    await open(tester, const <GitFileChange>[
      GitFileChange(path: 'a.txt', staged: GitChangeType.added),
    ]);
    expect(find.text('Staged (1)'), findsOneWidget);
    expect(find.textContaining('Not staged'), findsNothing);
    expect(find.text('A'), findsOneWidget);
  });

  testWidgets('commits the staged files', (WidgetTester tester) async {
    await open(tester, const <GitFileChange>[
      GitFileChange(path: 'a.txt', staged: GitChangeType.modified),
    ]);
    final Finder commit = find.widgetWithText(FilledButton, 'Commit');
    expect(tester.widget<FilledButton>(commit).onPressed, isNull);
    await tester.enterText(find.byType(TextField), ' msg ');
    await tester.pump();
    await tester.tap(commit);
    await tester.pumpAndSettle();
    expect(history.messages, <String>['msg']);
  });

  testWidgets('a file opens its diff', (WidgetTester tester) async {
    await open(tester, const <GitFileChange>[
      GitFileChange(path: 'a.txt', staged: GitChangeType.modified),
    ]);
    await tester.tap(find.text('a.txt'));
    await tester.pumpAndSettle();
    expect(find.byType(GitDiffScreen), findsOneWidget);
  });

  testWidgets('conflicts block commit and stage all', (
    WidgetTester tester,
  ) async {
    await open(tester, const <GitFileChange>[
      GitFileChange(path: 'c.txt', conflict: GitConflictType.bothModified),
      GitFileChange(path: 'a.txt', staged: GitChangeType.modified),
      GitFileChange(path: 'w.txt', unstaged: GitChangeType.modified),
    ]);
    await tester.enterText(find.byType(TextField), 'msg');
    await tester.pump();
    expect(find.text('Resolve 1 conflicted file(s)'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Commit'))
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Stage all'))
          .onPressed,
      isNull,
    );
  });

  testWidgets('the sheet lists the repository actions', (
    WidgetTester tester,
  ) async {
    await open(tester, const <GitFileChange>[]);
    await tester.tap(find.byTooltip('Repository actions'));
    await tester.pumpAndSettle();
    for (final String label in <String>['Commit All', 'Push', 'Revert All']) {
      expect(find.text(label), findsOneWidget);
    }
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/app/providers.dart';
import 'package:pocket_code/features/git/presentation/git_diff_view.dart';
import 'package:pocket_code/features/git/presentation/git_source_control_screen.dart';
import 'package:pocket_code/services/git/git_engine.dart';
import 'package:pocket_code/services/git/git_history.dart';

class _Engine implements GitEngine {
  final List<String> calls = <String>[];
  List<GitFileChange> entries = const <GitFileChange>[
    GitFileChange(path: 'ready.txt', staged: GitChangeType.added),
    GitFileChange(path: 'work.txt', unstaged: GitChangeType.modified),
  ];

  @override
  Future<GitStatus> status(String path) async =>
      GitStatus(branch: 'main', entries: entries);

  @override
  Future<void> stage(String path, List<String> files) async =>
      calls.add('stage ${files.join()}');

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
  late _Engine engine;
  late _History history;

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gitEngineProvider.overrideWithValue(engine),
          gitHistoryEngineProvider.overrideWithValue(history),
        ],
        child: const MaterialApp(home: GitSourceControlScreen(path: '/r')),
      ),
    );
    await tester.pumpAndSettle();
  }

  setUp(() {
    engine = _Engine();
    history = _History();
  });

  testWidgets('lists both groups, stages and commits', (WidgetTester t) async {
    await open(t);
    expect(find.text('Staged Changes (1)'), findsOneWidget);
    expect(find.text('Changes (1)'), findsOneWidget);
    final Finder commit = find.widgetWithText(FilledButton, 'Commit');
    expect(t.widget<FilledButton>(commit).onPressed, isNull);

    await t.tap(find.byTooltip('Stage'));
    await t.pumpAndSettle();
    // The fake keeps the file unstaged: opening, the tap and the rescan stage it.
    expect(engine.calls, List<String>.filled(3, 'stage work.txt'));

    await t.enterText(find.byType(TextField), ' msg ');
    await t.pump();
    await t.tap(commit);
    await t.pumpAndSettle();
    expect(history.messages, <String>['msg']);
  });

  testWidgets('a file opens its diff', (WidgetTester t) async {
    await open(t);
    await t.tap(find.text('work.txt'));
    await t.pumpAndSettle();
    expect(find.byType(GitDiffView), findsOneWidget);
    expect(find.text('Binary file: no text diff.'), findsOneWidget);
  });

  testWidgets('conflicts block commit and stage all', (WidgetTester t) async {
    engine.entries = const <GitFileChange>[
      GitFileChange(path: 'c.txt', conflict: GitConflictType.bothModified),
      GitFileChange(path: 'ready.txt', staged: GitChangeType.added),
      GitFileChange(path: 'work.txt', unstaged: GitChangeType.modified),
    ];
    await open(t);
    await t.enterText(find.byType(TextField), 'msg');
    await t.pump();
    expect(t.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
    expect(
      t
          .widget<TextButton>(find.widgetWithText(TextButton, 'Stage all'))
          .onPressed,
      isNull,
    );
    expect(find.text('Resolve 1 conflicted file(s)'), findsOneWidget);
  });
}

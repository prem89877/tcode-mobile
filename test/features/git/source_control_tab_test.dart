import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/app/providers.dart';
import 'package:pocket_code/features/git/presentation/source_control/source_control_tab.dart';
import 'package:pocket_code/services/git/git_engine.dart';

class _Engine implements GitEngine {
  _Engine(this.entries);

  final List<GitFileChange> entries;

  @override
  Future<GitStatus> status(String path) async =>
      GitStatus(branch: 'main', entries: entries);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  Future<void> open(WidgetTester tester, List<GitFileChange> entries) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [gitEngineProvider.overrideWithValue(_Engine(entries))],
        child: const MaterialApp(
          home: Scaffold(
            body: RepositoryView(
              target: (path: '/r', name: 'r', rootIndex: 0),
            ),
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

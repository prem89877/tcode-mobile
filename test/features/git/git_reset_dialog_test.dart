import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/features/git/presentation/git_reset_dialog.dart';
import 'package:pocket_code/services/git/git_history.dart';

void main() {
  Future<void> show(
    WidgetTester tester, {
    List<String> blocked = const <String>[],
  }) =>
      tester.pumpWidget(MaterialApp(
        home: GitResetDialog(
          mode: GitResetMode.hard,
          preview: GitResetPreview(
            head: 'a' * 40,
            target: 'b' * 40,
            droppedCommits: 1,
            lostFiles: const <String>['work.txt'],
            blockedFiles: blocked,
            token: 't',
          ),
        ),
      ));

  VoidCallback? reset(WidgetTester tester) => tester
      .widget<FilledButton>(find.widgetWithText(FilledButton, 'Reset'))
      .onPressed;

  testWidgets('a hard reset lists losses and needs the box ticked',
      (WidgetTester tester) async {
    await show(tester);
    expect(find.text('work.txt'), findsOneWidget);
    expect(reset(tester), isNull);
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    expect(reset(tester), isNotNull);
  });

  testWidgets('untracked files in the way block it',
      (WidgetTester tester) async {
    await show(tester, blocked: <String>['mine.txt']);
    expect(find.text('mine.txt'), findsOneWidget);
    expect(find.byType(CheckboxListTile), findsNothing);
    expect(reset(tester), isNull);
  });
}

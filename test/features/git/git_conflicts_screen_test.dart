import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/app/providers.dart';
import 'package:pocket_code/features/git/presentation/git_conflicts_screen.dart';
import 'package:pocket_code/services/git/channel_git_engine.dart';
import 'package:pocket_code/services/git/git_conflict.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel('test/git_conflict');
  const ChannelGitEngine engine = ChannelGitEngine(channel);
  final List<MethodCall> calls = <MethodCall>[];

  Map<String, Object?> side(String text) =>
      <String, Object?>{'size': text.length, 'binary': false, 'text': text};

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      calls.add(call);
      return switch (call.method) {
        'conflictDetail' => <String, Object?>{
            'path': 'a.txt',
            'base': null,
            'ours': side('mine'),
            'theirs': <String, Object?>{'size': 9, 'binary': true},
            'workingExists': true,
            'canAccept': true,
          },
        'status' => <String, Object?>{
            'branch': 'main',
            'added': <Object?>[],
            'changed': <Object?>[],
            'modified': <Object?>[],
            'removed': <Object?>[],
            'missing': <Object?>[],
            'untracked': <Object?>[],
            'conflicting': <Object?>['a.txt'],
            'entries': <Object?>[
              <String, Object?>{'path': 'a.txt', 'conflict': 'BOTH_ADDED'},
            ],
          },
        _ => null,
      };
    });
  });

  test('a conflict is parsed with its missing and binary sides', () async {
    final GitConflictDetail detail =
        await engine.conflictDetail('/r', 'a.txt');
    expect(detail.base, isNull);
    expect(detail.ours?.text, 'mine');
    expect(detail.theirs?.text, isNull);
    expect(detail.isBinary, isTrue);
    expect(detail.canAccept, isTrue);
  });

  test('accepting a side sends the file and the side', () async {
    await engine.acceptSide('/r', 'a.txt', GitConflictSide.theirs);
    expect(calls.single.method, 'acceptSide');
    expect(calls.single.arguments,
        <String, Object?>{'path': '/r', 'file': 'a.txt', 'side': 'theirs'});
  });

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        gitEngineProvider.overrideWithValue(engine),
        gitConflictEngineProvider.overrideWithValue(engine),
      ],
      child: const MaterialApp(home: GitConflictsScreen(path: '/r')),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('a.txt'));
    await tester.pumpAndSettle();
  }

  testWidgets('no side is taken without confirmation', (
    WidgetTester tester,
  ) async {
    await pump(tester);
    await tester.tap(find.text('Use theirs'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(
        calls.where((MethodCall c) => c.method == 'acceptSide'), isEmpty);
  });

  testWidgets('mark resolved stages only that file', (
    WidgetTester tester,
  ) async {
    await pump(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Mark resolved'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Mark resolved').last);
    await tester.pumpAndSettle();
    final MethodCall stage =
        calls.singleWhere((MethodCall c) => c.method == 'stage');
    expect((stage.arguments as Map<Object?, Object?>)['files'],
        <Object?>['a.txt']);
  });
}

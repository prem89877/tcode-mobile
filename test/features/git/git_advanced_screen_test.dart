import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/app/providers.dart';
import 'package:pocket_code/features/git/presentation/git_advanced_screen.dart';
import 'package:pocket_code/services/git/channel_git_engine.dart';
import 'package:pocket_code/services/git/git_advanced.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel('test/git_advanced');
  const ChannelGitEngine engine = ChannelGitEngine(channel);
  final List<MethodCall> calls = <MethodCall>[];
  late String kind;

  setUp(() {
    calls.clear();
    kind = 'none';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      calls.add(call);
      return switch (call.method) {
        'operationState' => <String, Object?>{
            'kind': kind,
            'conflicts': <Object?>[],
            'message': 'Revert "x"',
          },
        'stashList' => <Object?>[
            <String, Object?>{
              'id': 'aaaaaaaaaa',
              'summary': 'work in progress',
              'author': 'a',
              'time': 0,
            },
          ],
        'pickableCommits' => <Object?>[
            <String, Object?>{
              'id': 'bbbbbbbbbb',
              'summary': 'on another branch',
              'author': 'b',
              'time': 0,
              'inHead': false,
              'parents': 1,
            },
          ],
        'cherryPick' => <String, Object?>{
            'outcome': 'conflicts',
            'conflicts': <Object?>['f'],
          },
        _ => null,
      };
    });
  });

  Iterable<MethodCall> named(String method) =>
      calls.where((MethodCall c) => c.method == method);

  test('results and state are parsed', () async {
    final GitApplyResult result = await engine.cherryPick('/r', 'b');
    expect(result.outcome, GitApplyOutcome.conflicts);
    expect(result.conflicts, <String>['f']);
    kind = 'revert';
    final GitOperationState state = await engine.operationState('/r');
    expect(state.kind, GitOperationKind.revert);
    expect(state.canContinue, isTrue);
    expect(state.canAbort, isTrue);
  });

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [gitAdvancedEngineProvider.overrideWithValue(engine)],
      child: const MaterialApp(home: GitAdvancedScreen(path: '/r')),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('drop and cherry-pick need confirmation', (
    WidgetTester tester,
  ) async {
    await pump(tester);
    await tester.tap(find.byTooltip('Stash actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Drop'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Cherry-pick'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(named('stashDrop'), isEmpty);
    expect(named('cherryPick'), isEmpty);
  });

  testWidgets('an operation in progress blocks starting another', (
    WidgetTester tester,
  ) async {
    kind = 'cherryPick';
    await pump(tester);
    expect(find.text('Cherry-pick in progress'), findsOneWidget);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Cherry-pick'))
          .onPressed,
      isNull,
    );
  });
}

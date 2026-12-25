import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/app/providers.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/features/git/presentation/git_branches_screen.dart';
import 'package:pocket_code/services/git/channel_git_engine.dart';
import 'package:pocket_code/services/git/git_branch.dart';
import 'package:pocket_code/services/git/git_merge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel('test/git_branch');
  const ChannelGitEngine engine = ChannelGitEngine(channel);
  const GitBranchService service = GitBranchService(engine, engine);
  final List<MethodCall> calls = <MethodCall>[];
  Object? Function(MethodCall call) answer = (_) => null;

  setUp(() {
    calls.clear();
    answer = (_) => null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      calls.add(call);
      return answer(call);
    });
  });

  Map<Object?, Object?> arguments(MethodCall call) =>
      call.arguments as Map<Object?, Object?>;

  Map<String, Object?> list({String? current = 'main'}) => <String, Object?>{
        'current': current,
        'head': 'a' * 40,
        'remotes': <Object?>['origin'],
        'local': <Object?>[
          <String, Object?>{
            'name': 'main',
            'id': 'a' * 40,
            'summary': 'base',
            'current': current == 'main',
            'merged': true,
            'upstreamRemote': 'origin',
            'upstreamBranch': 'main',
            'ahead': 2,
            'behind': 1,
          },
          <String, Object?>{
            'name': 'topic',
            'id': 'b' * 40,
            'summary': 'work',
            'merged': false,
          },
        ],
        'remote': <Object?>[
          <String, Object?>{
            'name': 'origin/main',
            'remote': 'origin',
            'branch': 'main',
            'id': 'a' * 40,
          },
        ],
      };

  test('the branch list is parsed, detached HEAD included', () async {
    answer = (_) => list(current: null);
    final GitBranchList result = await service.list('/r');
    expect(result.isDetached, isTrue);
    expect(result.local.any((GitLocalBranch b) => b.isCurrent), isFalse);
    expect(result.local.first.upstream, 'origin/main');
    expect(result.local.first.ahead, 2);
    expect(result.local.last.isMerged, isFalse);
    expect(result.remote.single.branch, 'main');
  });

  test('names follow the ref rules and never reach the engine', () {
    for (final String name in <String>[
      '',
      '-x',
      'a..b',
      'a b',
      'a~1',
      'a^',
      'a:b',
      'x.lock',
      '.hidden',
      'a/.b',
      'a//b',
      'end/',
      'end.',
      'a@{1}',
      'HEAD',
      'refs/heads/x',
    ]) {
      expect(branchNameProblem(name), isNotNull, reason: name);
      expect(() => service.create('/r', name),
          throwsA(isA<InvalidNameFailure>()));
    }
    expect(branchNameProblem('feature/new-thing_2'), isNull);
    expect(calls, isEmpty);
  });

  test('an upstream is required to update a branch', () async {
    await expectLater(
      service.update('/r', const GitLocalBranch(name: 'x', id: 'a')),
      throwsA(isA<GitNoUpstreamFailure>()),
    );
  });

  final Map<String, Matcher> failures = <String, Matcher>{
    'notMerged': isA<GitBranchNotMergedFailure>(),
    'currentBranch': isA<GitCurrentBranchFailure>(),
    'uncommittedChanges': isA<GitUncommittedChangesFailure>(),
    'dirtyWorktree': isA<GitDirtyWorktreeFailure>(),
    'alreadyExists': isA<AlreadyExistsFailure>(),
  };
  for (final MapEntry<String, Matcher> entry in failures.entries) {
    test('${entry.key} is a typed failure', () async {
      answer = (_) => throw PlatformException(code: entry.key, message: 'why');
      await expectLater(
          service.delete('/r', 'x'), throwsA(entry.value));
    });
  }

  Future<void> show(WidgetTester tester) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        gitBranchServiceProvider.overrideWithValue(service),
        gitMergeServiceProvider
            .overrideWithValue(const GitMergeService(engine)),
      ],
      child: const MaterialApp(
        home: GitBranchesScreen(path: '/r', name: 'demo'),
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('a detached HEAD is shown as such', (WidgetTester tester) async {
    answer = (_) => list(current: null);
    await show(tester);
    expect(find.text('Detached HEAD at aaaaaaa'), findsOneWidget);
    expect(find.textContaining('On branch'), findsNothing);
  });

  testWidgets('a merge in progress is shown, with no second merge',
      (WidgetTester tester) async {
    answer = (MethodCall call) => call.method == 'mergeState'
        ? <String, Object?>{
            'state': 'MERGING',
            'mergeHead': 'b' * 40,
            'conflicts': <Object?>['lib/a.dart'],
            'valid': true,
          }
        : list();
    await show(tester);
    expect(find.text('Merge in progress'), findsOneWidget);
    expect(find.textContaining('lib/a.dart'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Commit merge'))
          .onPressed,
      isNull,
    );
    await tester.tap(find.byTooltip('Actions for topic'));
    await tester.pumpAndSettle();
    expect(find.text('Merge into current'), findsNothing);
  });

  testWidgets('the current branch cannot be deleted',
      (WidgetTester tester) async {
    answer = (_) => list();
    await show(tester);
    await tester.tap(find.byTooltip('Actions for main'));
    await tester.pumpAndSettle();
    expect(find.text('Delete'), findsNothing);
    expect(find.text('Switch to'), findsNothing);
  });

  testWidgets('an unmerged branch is force deleted only after a warning',
      (WidgetTester tester) async {
    answer = (MethodCall call) {
      if (call.method == 'deleteBranch' &&
          arguments(call)['confirmedTip'] == null) {
        throw PlatformException(code: 'notMerged');
      }
      return call.method == 'branches' ? list() : null;
    };
    await show(tester);
    await tester.tap(find.byTooltip('Actions for topic'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    // The busy bar keeps animating behind the warning, so it never settles.
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Delete unmerged branch?'), findsOneWidget);
    expect(
      calls.where((MethodCall c) => c.method == 'deleteBranch'),
      hasLength(1),
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Delete anyway'));
    await tester.pumpAndSettle();
    final MethodCall forced =
        calls.lastWhere((MethodCall c) => c.method == 'deleteBranch');
    expect(arguments(forced)['confirmedTip'], 'b' * 40);
  });
}

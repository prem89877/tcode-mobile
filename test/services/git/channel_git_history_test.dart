import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/git/git_history.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel('test/git_history');
  const ChannelGitHistory history = ChannelGitHistory(channel);
  final List<MethodCall> calls = <MethodCall>[];
  Object? answer;
  PlatformException? error;

  setUp(() {
    calls.clear();
    answer = null;
    error = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      calls.add(call);
      if (error != null) {
        throw error!;
      }
      return answer;
    });
  });

  test('an empty message never reaches the engine', () async {
    await expectLater(
        history.commit('/r', '  \n'), throwsA(isA<InvalidNameFailure>()));
    expect(calls, isEmpty);
  });

  test('missing identity is typed, and none is invented', () async {
    answer = <String, Object?>{'name': null, 'email': null};
    expect(await history.identity('/r'), isNull);
    error = PlatformException(code: 'missingIdentity');
    await expectLater(
        history.commit('/r', 'm'), throwsA(isA<GitIdentityMissingFailure>()));
    expect((calls.last.arguments as Map<Object?, Object?>).keys,
        <String>['path', 'message']);
  });

  test('a diff is read into models', () async {
    answer = <String, Object?>{
      'files': <Object?>[
        <String, Object?>{
          'path': 'b.txt',
          'oldPath': 'a.txt',
          'change': 'renamed',
          'hunks': <Object?>[
            <String, Object?>{
              'oldStart': 1,
              'oldLines': 1,
              'newStart': 1,
              'newLines': 1,
              'lines': <Object?>[
                <String, Object?>{
                  'kind': 'added',
                  'text': 'नमस्ते\r',
                  'newLine': 1,
                },
              ],
            },
          ],
        },
      ],
      'conflicted': <Object?>[],
    };
    final GitDiff diff = await history.diff('/r', staged: true);
    expect(diff.files.single.change, GitDiffChange.renamed);
    expect(diff.files.single.oldPath, 'a.txt');
    expect(diff.files.single.hunks.single.lines.single.text, 'नमस्ते\r');
  });

  test('a hard reset needs a confirmed preview', () async {
    await expectLater(history.reset('/r', 'HEAD', GitResetMode.hard),
        throwsA(isA<GitResetConfirmationFailure>()));
    expect(calls, isEmpty);
    const GitResetPreview preview = GitResetPreview(
      head: 'h',
      target: 't',
      droppedCommits: 0,
      lostFiles: <String>[],
      blockedFiles: <String>[],
      token: 'k',
    );
    await history.reset('/r', 'HEAD', GitResetMode.hard, confirmed: preview);
    expect(calls.single.arguments, <String, Object?>{
      'path': '/r',
      'target': 't',
      'mode': 'hard',
      'token': 'k',
    });
  });
}

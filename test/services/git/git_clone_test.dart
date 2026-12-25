import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/features/git/application/git_project_copy.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';
import 'package:pocket_code/services/filesystem/io/io_file_system_provider.dart';
import 'package:pocket_code/services/git/channel_git_engine.dart';
import 'package:pocket_code/services/git/git_clone.dart';

class _Credentials implements GitCredentialSource {
  @override
  Future<GitCredential?> credentialFor(Uri remote) async =>
      const GitCredential(username: 'u', secret: 's3cret');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel('dev.tcode.mobile/git');
  const ChannelGitEngine engine = ChannelGitEngine();
  const IoFileSystemProvider files = IoFileSystemProvider();
  const String url = 'https://example.invalid/owner/repo.git';
  final List<MethodCall> calls = <MethodCall>[];
  late Directory root;

  void answer(Future<Object?> Function(MethodCall call) handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) {
      calls.add(call);
      return handler(call);
    });
  }

  setUp(() {
    calls.clear();
    root = Directory.systemTemp.createTempSync('git_clone_test_');
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    root.deleteSync(recursive: true);
  });

  Future<String> clone(
    String destination, {
    String address = url,
    GitCloneService service = const GitCloneService(engine),
  }) =>
      service.clone(
        url: address,
        provider: files,
        rootId: root.path,
        destination: destination,
      );

  test('only https addresses without credentials are accepted', () {
    expect(cloneUrlProblem(url), isNull);
    for (final String bad in <String>[
      '',
      'owner/repo',
      'http://example.invalid/a/b',
      'ssh://git@example.invalid/a/b',
      'file:///tmp/repo',
      'https://token@example.invalid/a/b',
      'https://example.invalid/',
    ]) {
      expect(cloneUrlProblem(bad), isNotNull, reason: bad);
    }
  });

  test('folder names are suggested and checked', () {
    expect(suggestedFolderName(url), 'repo');
    expect(suggestedFolderName('https://example.invalid/a/b/'), 'b');
    expect(destinationProblem('work/repo'), isNull);
    for (final String bad in <String>['', '..', 'a/../b', '/a', 'a//b', '.x']) {
      expect(destinationProblem(bad), isNotNull, reason: bad);
    }
  });

  test('clone sends no credential unless a source has one', () async {
    answer((MethodCall _) async => null);

    expect(await clone('repo'), '${root.path}/repo');
    expect(calls.single.method, 'clone');
    final Map<Object?, Object?> args =
        calls.single.arguments as Map<Object?, Object?>;
    expect(args['url'], url);
    expect(args.containsKey('secret'), isFalse);
    expect(args.containsKey('allowLocal'), isFalse);

    calls.clear();
    await clone('other', service: GitCloneService(engine, _Credentials()));
    final Map<Object?, Object?> signed =
        calls.single.arguments as Map<Object?, Object?>;
    expect(signed['secret'], 's3cret');
    expect(signed['url'], url);
  });

  test('a destination with content is never handed to the engine', () async {
    answer((MethodCall _) async => null);
    File('${root.path}/repo/keep.txt').createSync(recursive: true);
    File('${root.path}/file').createSync();

    await expectLater(clone('repo'), throwsA(isA<AlreadyExistsFailure>()));
    await expectLater(clone('file'), throwsA(isA<AlreadyExistsFailure>()));
    expect(calls, isEmpty);
    expect(File('${root.path}/repo/keep.txt').existsSync(), isTrue);

    Directory('${root.path}/empty').createSync();
    await clone('empty');
    expect(calls, hasLength(1));
  });

  test('a bad address never reaches the engine', () async {
    answer((MethodCall _) async => null);
    await expectLater(
      clone('repo', address: 'http://example.invalid/a'),
      throwsA(isA<InvalidNameFailure>()),
    );
    expect(calls, isEmpty);
  });

  test('channel codes become typed failures', () async {
    final Map<String, Matcher> cases = <String, Matcher>{
      'network': isA<NetworkFailure>(),
      'authRequired': isA<GitAuthRequiredFailure>(),
      'storageFull': isA<StorageFullFailure>(),
      'repositoryNotFound': isA<RepositoryNotFoundFailure>(),
      'alreadyExists': isA<AlreadyExistsFailure>(),
      'cancelled': isA<CancelledFailure>(),
    };
    for (final MapEntry<String, Matcher> entry in cases.entries) {
      answer((MethodCall _) async => throw PlatformException(code: entry.key));
      await expectLater(clone('repo'), throwsA(entry.value), reason: entry.key);
    }
  });

  test('a cancelled token stops before the engine starts', () async {
    answer((MethodCall _) async => null);
    final CancellationToken token = CancellationToken()..cancel();
    await expectLater(
      engine.clone(url, '${root.path}/repo', cancellation: token),
      throwsA(isA<CancelledFailure>()),
    );
    expect(calls, isEmpty);
  });

  test('copying a folder keeps nested and hidden files', () async {
    final Directory source = Directory('${root.path}/source')..createSync();
    File('${source.path}/src/deep/a.bin')
      ..createSync(recursive: true)
      ..writeAsBytesSync(Uint8List.fromList(<int>[0, 1, 255]));
    File('${source.path}/.env.example').writeAsStringSync('A=\n');
    Directory('${root.path}/projects').createSync();

    final String id = await copyFolderForGit(
      source: files,
      sourceId: source.path,
      target: files,
      parentId: '${root.path}/projects',
      name: 'copy',
    );

    expect(File('$id/src/deep/a.bin').readAsBytesSync(), <int>[0, 1, 255]);
    expect(File('$id/.env.example').readAsStringSync(), 'A=\n');
  });

  test('a cancelled copy leaves nothing behind', () async {
    final Directory source = Directory('${root.path}/source')..createSync();
    File('${source.path}/a.txt').writeAsStringSync('a');
    final Directory projects = Directory('${root.path}/projects')..createSync();

    await expectLater(
      copyFolderForGit(
        source: files,
        sourceId: source.path,
        target: files,
        parentId: projects.path,
        name: 'copy',
        cancellation: CancellationToken()..cancel(),
      ),
      throwsA(isA<CancelledFailure>()),
    );
    expect(projects.listSync(), isEmpty);
  });
}

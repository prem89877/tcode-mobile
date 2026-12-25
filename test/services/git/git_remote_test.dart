// Sign-ins, remote management, and the channel contract of fetch and push.
// Every token here is made up.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/data/repositories/credentials_repository.dart';
import 'package:pocket_code/features/git/application/account_git_credentials.dart';
import 'package:pocket_code/services/git/channel_git_engine.dart';
import 'package:pocket_code/services/git/git_clone.dart';
import 'package:pocket_code/services/git/git_remote.dart';
import 'package:pocket_code/services/repo/repo_source.dart';

const String _fake = 'fake-token-not-real';
const MethodChannel _channel = MethodChannel('test/git-remote');

class _MapStore implements SecretStore {
  final Map<String, String> values = <String, String>{};
  bool broken = false;

  @override
  Future<String?> read(String key) async =>
      broken ? throw StateError('keystore') : values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

Map<String, Object?> _remote(String name, String url,
        {String? pushUrl, bool hasSignIn = false}) =>
    <String, Object?>{
      'name': name,
      'url': url,
      'pushUrl': pushUrl,
      'hasSignIn': hasSignIn,
      'extraUrls': 0,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _MapStore store;
  late CredentialsRepository repository;
  late List<MethodCall> calls;
  late Map<String, Object?> listing;
  PlatformException? refusal;

  Future<void> signIn(RepoHost host, [String token = _fake]) =>
      repository.save(host, token: token, username: 'octo');

  GitRemoteService service() => GitRemoteService(
        const ChannelGitEngine(_channel),
        AccountGitCredentials(repository),
      );

  Map<Object?, Object?> argumentsOf(String method) => calls
      .singleWhere((MethodCall c) => c.method == method)
      .arguments as Map<Object?, Object?>;

  setUp(() {
    store = _MapStore();
    repository = CredentialsRepository(store);
    calls = <MethodCall>[];
    refusal = null;
    listing = <String, Object?>{
      'branch': 'main',
      'upstream': 'origin',
      'pushDefault': null,
      'defaultFetch': 'origin',
      'defaultPush': 'fork',
      'remotes': <Object?>[
        _remote('fork', 'https://gitlab.com/me/app.git'),
        _remote('origin', 'https://github.com/octo/app.git'),
      ],
    };
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (MethodCall call) async {
      calls.add(call);
      if (call.method == 'remotes') {
        return listing;
      }
      if (refusal != null) {
        throw refusal!;
      }
      return call.method == 'push'
          ? <String, Object?>{'branch': 'main', 'upToDate': false}
          : null;
    });
  });

  group('credential provider', () {
    Future<GitCredential?> ask(String url) =>
        AccountGitCredentials(repository).credentialFor(Uri.parse(url));

    test('answers for its own HTTPS host only', () async {
      await signIn(RepoHost.github);
      final GitCredential? found = await ask('https://github.com/o/r.git');
      expect(found?.secret, _fake);
      expect(found?.username, 'octo');
      for (final String url in <String>[
        'http://github.com/o/r',
        'https://github.com.evil.example/o/r',
        'https://api.github.com/o/r',
        'https://github.com:8443/o/r',
        'https://someone@github.com/o/r',
        'https://gitlab.com/o/r',
        'ssh://github.com/o/r',
      ]) {
        expect(await ask(url), isNull, reason: url);
      }
    });

    test('follows a replaced and a removed token', () async {
      await signIn(RepoHost.github);
      await signIn(RepoHost.github, 'fake-second-token');
      expect((await ask('https://github.com/o/r'))?.secret,
          'fake-second-token');
      await repository.remove(RepoHost.github);
      expect(await ask('https://github.com/o/r'), isNull);
      expect(store.values, isEmpty);
    });

    test('a broken secure store means anonymous', () async {
      await signIn(RepoHost.github);
      store.broken = true;
      expect(await ask('https://github.com/o/r'), isNull);
    });

    test('never prints the secret', () {
      const GitCredential credential =
          GitCredential(username: 'octo', secret: _fake);
      expect('$credential', isNot(contains(_fake)));
    });
  });

  group('validation and redaction', () {
    test('accepts HTTPS and refuses everything else', () {
      expect(remoteUrlProblem('https://github.com/o/r.git'), isNull);
      for (final String url in <String>[
        'http://github.com/o/r',
        'git://github.com/o/r',
        'ssh://git@github.com/o/r',
        'git@github.com:o/r.git',
        'file:///sdcard/r',
        'https://$_fake@github.com/o/r',
        'https://user:$_fake@github.com/o/r',
        'https://github.com/o/r?token=$_fake',
        'https://github.com/o/r#x',
        'https://github.com/o /r',
      ]) {
        expect(remoteUrlProblem(url), isNotNull, reason: url);
      }
    });

    test('remote names', () {
      expect(remoteNameProblem('origin'), isNull);
      expect(remoteNameProblem('up-stream_2'), isNull);
      for (final String name in <String>[
        '',
        '-x',
        '.x',
        'a b',
        'a/b',
        'a..b',
        'a.lock',
        'a:b',
      ]) {
        expect(remoteNameProblem(name), isNotNull, reason: name);
      }
    });

    test('strips sign-ins out of text', () {
      expect(
        redactRemoteUrl('https://u:$_fake@github.com/o/r: not authorized'),
        'https://github.com/o/r: not authorized',
      );
      expect(redactRemoteUrl('https://github.com/a@b'),
          'https://github.com/a@b');
    });
  });

  group('remote management', () {
    test('several remotes with their own push address', () async {
      (listing['remotes']! as List<Object?>).add(_remote(
        'mirror',
        'https://example.com/a.git',
        pushUrl: 'https://example.org/a.git',
      ));
      final GitRemoteList list = await service().list('/repo');
      expect(list.remotes.map((GitRemoteEntry r) => r.name),
          <String>['fork', 'origin', 'mirror']);
      expect(list['mirror']?.pushUrl, 'https://example.org/a.git');
      expect(list.upstream, 'origin');
    });

    test('add, edit, rename and remove send no sign-in', () async {
      await signIn(RepoHost.github);
      final GitRemoteService remotes = service();
      await remotes.add('/repo', 'up', 'https://github.com/a/b', pushUrl: ' ');
      await remotes.setUrl('/repo', 'up', 'https://github.com/a/c',
          pushUrl: 'https://github.com/a/d');
      await remotes.rename('/repo', 'up', 'upstream');
      await remotes.remove('/repo', 'upstream');
      await remotes.setPushDefault('/repo', null);
      expect(calls.map((MethodCall c) => c.method), <String>[
        'addRemote',
        'setRemoteUrl',
        'renameRemote',
        'removeRemote',
        'setPushDefault',
      ]);
      expect(argumentsOf('addRemote')['pushUrl'], isNull);
      for (final MethodCall call in calls) {
        expect('${call.arguments}', isNot(contains(_fake)));
      }
    });

    test('a bad address never reaches the engine', () {
      expect(
        () => service().add('/repo', 'x', 'https://$_fake@github.com/a/b'),
        throwsA(isA<InvalidNameFailure>()),
      );
      expect(calls, isEmpty);
    });
  });

  group('fetch and push', () {
    test('the token goes with the operation, bound to the host', () async {
      await signIn(RepoHost.github);
      expect(await service().fetch('/repo'), 'origin');
      final Map<Object?, Object?> sent = argumentsOf('fetch');
      expect(sent['secret'], _fake);
      expect(sent['credentialHost'], 'github.com');
      expect('${sent['name']}${sent['path']}', isNot(contains(_fake)));
    });

    test('push uses the default push remote and its own token', () async {
      await signIn(RepoHost.gitlab, 'fake-gitlab-token');
      await signIn(RepoHost.github);
      final GitPushResult result = await service().push('/repo');
      expect(result.branch, 'main');
      expect(argumentsOf('push')['name'], 'fork');
      expect(argumentsOf('push')['secret'], 'fake-gitlab-token');
      expect(calls.where((MethodCall c) => c.method == 'setUpstream'), isEmpty);
    });

    test('a push address on another host does not get the fetch token',
        () async {
      await signIn(RepoHost.github);
      listing['defaultPush'] = 'origin';
      listing['remotes'] = <Object?>[
        _remote('origin', 'https://github.com/o/r',
            pushUrl: 'https://elsewhere.example/o/r'),
      ];
      await service().push('/repo');
      expect(argumentsOf('push').containsKey('secret'), isFalse);
    });

    test('a first push sets the upstream', () async {
      listing['upstream'] = null;
      await service().push('/repo');
      expect(argumentsOf('setUpstream')['name'], 'fork');
    });

    test('a saved address with a sign-in is refused', () async {
      listing['remotes'] = <Object?>[
        _remote('origin', 'https://github.com/o/r', hasSignIn: true),
      ];
      await expectLater(
          service().fetch('/repo'), throwsA(isA<InvalidNameFailure>()));
      expect(calls.map((MethodCall c) => c.method), <String>['remotes']);
    });

    test('engine refusals become clear failures without the token', () async {
      final Map<String, Matcher> expected = <String, Matcher>{
        'authRequired': isA<GitAuthRequiredFailure>(),
        'authRejected': isA<GitAuthRejectedFailure>(),
        'authForbidden': isA<GitAccessDeniedFailure>(),
        'pushRejected': isA<GitPushRejectedFailure>(),
        'repositoryNotFound': isA<RepositoryNotFoundFailure>(),
      };
      for (final MapEntry<String, Matcher> entry in expected.entries) {
        refusal = PlatformException(
          code: entry.key,
          message: 'https://u:$_fake@github.com/o/r failed',
        );
        Object? error;
        try {
          await service().fetch('/repo');
        } on AppFailure catch (failure) {
          error = failure;
        }
        expect(error, entry.value, reason: entry.key);
        final AppFailure failure = error! as AppFailure;
        expect('${failure.message} ${failure.hint}', isNot(contains(_fake)));
      }
    });
  });
}

// Remotes, fetch, push and sign-ins on Android: Dart -> method channel -> JGit.
// The "server" is a small HTTP server on the device (debug builds only). Every
// token here is made up.
//
//   flutter test integration_test/git_remote_test.dart --flavor full -d <id>
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/git/channel_git_engine.dart';
import 'package:pocket_code/services/git/git_clone.dart';
import 'package:pocket_code/services/git/git_engine.dart';
import 'package:pocket_code/services/git/git_remote.dart';

const GitIdentity _identity =
    GitIdentity(name: 'Remote', email: 'remote@example.invalid');
const GitCredential _good =
    GitCredential(username: 'octo', secret: 'fake-token-good');
const GitCredential _bad =
    GitCredential(username: 'octo', secret: 'fake-token-expired');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const ChannelGitEngine engine =
      ChannelGitEngine(MethodChannel('dev.tcode.mobile/git'), true);
  late Directory folder;
  late String bare;
  late String work;
  late HttpServer server;

  /// The Host and Authorization headers of every request.
  late List<(String, String?)> seen;

  Future<void> commit(String repository, String file) async {
    File('$repository/$file').writeAsStringSync('$file\n');
    await engine.commitAll(repository, message: file, identity: _identity);
  }

  String head(String gitDir) =>
      File('$gitDir/refs/heads/main').readAsStringSync().trim();

  File config(String repository) => File('$repository/.git/config');

  void setUrl(String repository, String url) {
    final File file = config(repository);
    file.writeAsStringSync(file
        .readAsStringSync()
        .replaceFirst(RegExp('url = .*'), 'url = $url'));
  }

  /// A private repository over "dumb" HTTP: files of [bare] behind Basic auth.
  Future<void> serve(HttpRequest request) async {
    final String host = request.headers.value('host') ?? '';
    final String? auth = request.headers.value('authorization');
    seen.add((host, auth));
    final HttpResponse response = request.response;
    final String path = request.uri.path;
    final String expected =
        'Basic ${base64Encode(utf8.encode('${_good.username}:${_good.secret}'))}';
    if (path.startsWith('/moved/') && auth == expected) {
      // Signs in first, so a token carried across the redirect would show.
      response.statusCode = HttpStatus.movedTemporarily;
      response.headers.set(
        'location',
        'http://localhost:${server.port}/repo.git/info/refs?${request.uri.query}',
      );
    } else if (path.startsWith('/forbidden/')) {
      response.statusCode = HttpStatus.forbidden;
    } else if (auth != expected) {
      response.statusCode = HttpStatus.unauthorized;
      response.headers.set('www-authenticate', 'Basic realm="git"');
    } else if (path == '/repo.git/info/refs') {
      response.headers.contentType = ContentType.text;
      response.write('${head(bare)}\trefs/heads/main\n');
    } else {
      final File file = File('$bare${path.substring('/repo.git'.length)}');
      if (file.existsSync()) {
        response.add(file.readAsBytesSync());
      } else {
        response.statusCode = HttpStatus.notFound;
      }
    }
    await response.close();
  }

  setUp(() async {
    final Directory documents = await getApplicationDocumentsDirectory();
    folder = await documents.createTemp('git_remote_');
    final String source = '${folder.path}/source';
    Directory(source).createSync();
    await engine.init(source);
    await commit(source, 'a.txt');
    bare = '${folder.path}/origin.git';
    Directory('$source/.git').renameSync(bare);
    final File bareConfig = File('$bare/config');
    bareConfig.writeAsStringSync(
      bareConfig.readAsStringSync().replaceFirst('bare = false', 'bare = true'),
    );
    work = '${folder.path}/work';
    await engine.clone(bare, work);
    seen = <(String, String?)>[];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(serve);
  });

  tearDown(() async {
    await server.close(force: true);
    await folder.delete(recursive: true);
  });

  String private([String path = 'repo.git']) =>
      'http://127.0.0.1:${server.port}/$path';

  Future<void> fetch(GitCredential? credential) => engine.fetch(
        work,
        'origin',
        credential: credential,
        credentialHost: credential == null ? null : '127.0.0.1',
      );

  /// A repository with nothing in it whose `origin` is [url].
  Future<String> emptyWith(String url) async {
    final String path = '${folder.path}/empty';
    Directory(path).createSync();
    await engine.init(path);
    await engine.addRemote(path, 'origin', 'https://example.invalid/r.git');
    setUrl(path, url);
    return path;
  }

  testWidgets('a private repository is fetched with the token only',
      (_) async {
    final String empty = await emptyWith(private());
    await engine.fetch(empty, 'origin',
        credential: _good, credentialHost: '127.0.0.1');
    expect(
      File('$empty/.git/refs/remotes/origin/main').readAsStringSync().trim(),
      head(bare),
    );
    for (final FileSystemEntity entity
        in Directory(empty).listSync(recursive: true)) {
      if (entity is File) {
        final String text = latin1.decode(entity.readAsBytesSync());
        expect(text, isNot(contains(_good.secret)), reason: entity.path);
      }
    }
  });

  testWidgets('a missing, expired or insufficient token is explained',
      (_) async {
    setUrl(work, private());
    await expectLater(fetch(null), throwsA(isA<GitAuthRequiredFailure>()));
    await expectLater(fetch(_bad), throwsA(isA<GitAuthRejectedFailure>()));
    await expectLater(
      engine.push(work, 'origin'),
      throwsA(isA<GitAuthRequiredFailure>()),
    );
    setUrl(work, private('forbidden/repo.git'));
    await expectLater(fetch(_good), throwsA(isA<GitAccessDeniedFailure>()));
  });

  testWidgets('the token does not follow a redirect to another host',
      (_) async {
    setUrl(work, private('moved/repo.git'));
    await expectLater(fetch(_good), throwsA(isA<AppFailure>()));
    final Iterable<(String, String?)> elsewhere =
        seen.where(((String, String?) r) => r.$1.startsWith('localhost'));
    expect(elsewhere, isNotEmpty);
    expect(elsewhere.map(((String, String?) r) => r.$2), everyElement(isNull));
  });

  testWidgets('several remotes are added, renamed and removed', (_) async {
    await engine.addRemote(work, 'fork', 'https://example.invalid/f.git',
        pushUrl: 'https://example.invalid/p.git');
    await engine.setPushDefault(work, 'fork');
    await engine.renameRemote(work, 'fork', 'mine');
    GitRemoteList list = await engine.remotes(work);
    expect(list.remotes.map((GitRemoteEntry r) => r.name),
        <String>['mine', 'origin']);
    expect(list['mine']!.pushUrl, 'https://example.invalid/p.git');
    expect(list.pushDefault, 'mine');
    expect(list.defaultPush, 'mine');
    expect(list.defaultFetch, 'origin');
    await engine.setUpstream(work, 'mine');
    expect((await engine.remotes(work)).upstream, 'mine');
    await engine.setRemoteUrl(work, 'mine', 'https://example.invalid/n.git');
    expect((await engine.remotes(work))['mine']!.pushUrl, isNull);
    await engine.removeRemote(work, 'mine');
    list = await engine.remotes(work);
    expect(list.remotes.single.name, 'origin');
    expect(list.pushDefault, isNull);
    expect(list.upstream, isNull);
  });

  testWidgets('unsafe addresses are not saved or shown', (_) async {
    for (final String url in <String>[
      'https://u:fake-token@example.invalid/r.git',
      'ssh://git@example.invalid/r.git',
      'http://example.invalid/r.git',
      'https://example.invalid/r.git?token=fake',
    ]) {
      await expectLater(
        engine.addRemote(work, 'bad', url),
        throwsA(isA<AppFailure>()),
        reason: url,
      );
    }
    setUrl(work, 'https://u:fake-token@example.invalid/r.git');
    final GitRemoteEntry origin = (await engine.remotes(work))['origin']!;
    expect(origin.hasSignIn, isTrue);
    expect(origin.url, 'https://example.invalid/r.git');
    await expectLater(fetch(_good), throwsA(isA<AppFailure>()));
  });

  testWidgets('push sends the branch and never forces', (_) async {
    final String second = '${folder.path}/second';
    await engine.clone(bare, second);
    await commit(second, 'b.txt');
    final GitPushResult pushed = await engine.push(second, 'origin');
    expect(pushed.branch, 'main');
    expect(head(bare), head('$second/.git'));
    expect((await engine.push(second, 'origin')).upToDate, isTrue);

    await commit(work, 'c.txt');
    await expectLater(
      engine.push(work, 'origin'),
      throwsA(isA<GitPushRejectedFailure>()),
    );
    expect(head(bare), head('$second/.git'));
    await engine.fetch(work, 'origin');
    expect(
      File('$work/.git/refs/remotes/origin/main').readAsStringSync().trim(),
      head(bare),
    );
  });
}

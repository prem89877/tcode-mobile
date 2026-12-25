// The feasibility spike on a real Android runtime: Dart -> method channel ->
// JGit -> app-private storage. Run on an emulator or device:
//
//   flutter test integration_test/git_engine_test.dart --flavor full -d <id>
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/git/channel_git_engine.dart';
import 'package:pocket_code/services/git/git_engine.dart';

const GitIdentity _identity =
    GitIdentity(name: 'Spike', email: 'spike@example.invalid');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const GitEngine engine = ChannelGitEngine();
  late Directory folder;

  setUp(() async {
    final Directory documents = await getApplicationDocumentsDirectory();
    folder = await documents.createTemp('git_spike_');
  });

  tearDown(() async {
    await folder.delete(recursive: true);
  });

  void write(String path, String text) {
    File('${folder.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
  }

  Future<GitCommit> commit(String message) =>
      engine.commitAll(folder.path, message: message, identity: _identity);

  testWidgets('init, status and commit', (WidgetTester tester) async {
    await expectLater(
      engine.status(folder.path),
      throwsA(isA<NotARepositoryFailure>()),
    );

    write('a.txt', 'one\n');
    write('src/b.txt', 'two\n');
    write('.tcode/repo.json', '{}');
    await engine.init(folder.path);
    await expectLater(
      engine.init(folder.path),
      throwsA(isA<AlreadyExistsFailure>()),
    );

    GitStatus status = await engine.status(folder.path);
    expect(status.branch, 'main');
    expect(status.untracked, <String>['a.txt', 'src/b.txt']);

    final GitCommit first = await commit('First');
    expect(first.id, matches(RegExp(r'^[0-9a-f]{40}$')));
    expect((await engine.status(folder.path)).isClean, isTrue);
    expect(
      File('${folder.path}/.git/refs/heads/main').readAsStringSync().trim(),
      first.id,
    );
    await expectLater(
      commit('Empty'),
      throwsA(isA<NothingToCommitFailure>()),
    );

    write('a.txt', 'one, changed\n');
    File('${folder.path}/src/b.txt').deleteSync();
    status = await engine.status(folder.path);
    expect(status.modified, <String>['a.txt']);
    expect(status.missing, <String>['src/b.txt']);
    expect((await commit('Second')).id, isNot(first.id));
    expect((await engine.status(folder.path)).isClean, isTrue);
  });

  // A cloned repository keeps its history in pack files, which a repository
  // made by this app does not. This one was made and packed by real Git.
  testWidgets('reads a packed repository and commits on top', (
    WidgetTester tester,
  ) async {
    final Archive archive = TarDecoder().decodeBytes(
      const GZipDecoder().decodeBytes(
        base64.decode(_packedRepository.replaceAll('\n', '')),
      ),
    );
    for (final ArchiveFile entry in archive.files.where((f) => f.isFile)) {
      File('${folder.path}/${entry.name}')
        ..createSync(recursive: true)
        ..writeAsBytesSync(entry.content as List<int>);
    }
    Directory('${folder.path}/.git/refs/heads').createSync(recursive: true);

    expect((await engine.status(folder.path)).isClean, isTrue);

    write('n.txt', 'rewritten\n');
    expect((await engine.status(folder.path)).modified, <String>['n.txt']);
    await commit('On top of a pack');
    expect((await engine.status(folder.path)).isClean, isTrue);
  });

  testWidgets('a SAF URI is refused', (WidgetTester tester) async {
    await expectLater(
      engine.status('content://com.android.externalstorage.documents/tree/x'),
      throwsA(isA<UnsupportedOperationFailure>()),
    );
  });
}

/// A gzipped tar of a work tree and `.git`: two commits, one pack, packed refs.
const String _packedRepository = '''
H4sIAAAAAAACA+2YC0wTdxzHD7ACN92U+Jj4KmgFtcA9+8AXRaogMhQdzsei1/ZOiqUH16KtDbJG
pHM4X0FlGahQphinQlCQx0QUtDplQQVFFBEVeSzO+cDHEtlB3LJ0Ordkg7ndJ/neL//c/y6Xu3y/
/9//tL56gx74Z4FYRBjWXVnsK3tSBMA4CqMoIsYxFIBgSIQgAB8CeoB4nZ5g2EdhaPoP38Obzr+l
wCACoiAG4qAIFIMSUArCEAjDIIyAMArCGAjjICwCYTEIS0BYCiIQiMAgwPEfwXe5Wu8XLJcF9ab/
EdzO/zAMYZz/ewKGpPz57EHnF0USKp1fDKHWcvb+n/lfSWsp9fJe8z8CIfb+F2E45/+eYLGSZsiP
QVeGjKV1aj3NGCmaiSH0K0lGp6a1/Cl8CHSl1BoyhlaR7EjPxJOgq4JgugYUodGxIw29nNBo2BCJ
j1URelL3y7TF8TqSYe+tJWK6Zs8AXUk2XjRdFwYYfNXalYRGreLCpvf9H0soV5Aqn65loDf8D2Ni
O/8juJhb/3uEMfyuj9/96fmr1Poof34sSWpIFZ+K12iMPi8HOprRswWEMIJExKhSgkskKIWLFZRU
ohQjkIpClCSBIbiUUEgUCpzrKN4q/6u1KtLQe/0/AsP26z8OiTn/9wRBIRHT2eLIymGFzyHlhO1h
u3+pAPACANya/ADAnP2bS0SXGpI3DYkyV+S7OczpUz9ltlfugSqAp/31T9L8CLmcLcMAmG0ePBKF
WWjCGcG50NRR0JnbHqpWM+RZJjM1xLl0TLl/Olwg2BRQ2rh2C2fF3vM/rYgmlXpddx/QffDBRYQK
gsSIGFOKIDEpgRElpRCJCVgqkkpVkITdnysUGEr4ds3+M/7HXu9/GIXt+n8EYXsCzv89wRzZ9NCX
/u+bNsqQ/vnmMNoKDZI/eTG4YSZ6p27AWgx1nzd1ekCYOeh81fvTLwRsDbmW9KB9on/Egvy0/GL/
1eHFxc+zBo077u7Jy0ytueCxPZW6k7Y7x2Mk6Zb25dk8s3uL0LctJy4GPTFhBg9vX1R74nAqI3Qd
zLPGnYv2Havrd3az4WLJRZ7z05kPTU+PTWsIKjyUSCzb2L92hHfjF8RcpzPzbvxwJLIz7urO+vZj
lTfGLZm2AU2/O7DqFnRL/uz7xNVJobamCy2eU/Oa0k2tqdu3UnvvUAnBS0ODU07evvotUyqSpTtT
j7WHKBni1sFMHTunecHljMcuKS/6R1oq8x4cvGgpFGSUl13Z6PnIw0dRVbR4dvMWympI0rZXbh58
7PFCz2bVlJwRNz/ab8lNOViYlPbw8ovxUc6mS5XN3gl0rIUJ1t+vWNmYOzxoyHWsxBRRdvpmhvCz
O02ChJyti4a26x55CVzo+gdezydZdhk73Z1af3JNADr4G+a2uZppQ7qpvHTtwsJsb/zDcmH1Baz6
EiKohKorrgnH1x3HaoSCmgpMiuPV3j7VNtvkuhOIT51BKfRTpioVEduKLOIdgSGZ+/KsaoMiSWcm
I41BwRHmedt2hKgLwj8IyV5vzJNF7V66aFZyeLKOUu0JNR5bk1mSt2bW0TXareEbV1HFshy6yCqf
kanOnGkMHrUjMNnafnvMBlD4zLhvCVA4FHpa4GRI55WXOwB8l4rcxL2Zlqx7ZWnrk6i8Ye/usKxT
5MbdPFW+dujo8Z6jT5U5azIdDekoBkEoPNd2ceI+b+Ioc+jAUqH1RxvlcQrYXl8wtW147U4n4BvP
fnt+N7exs9R0d/31FKwysGpPbo3fwM7RTKoTUJHc/x3VJ33ZyejOZf0AR5uDT+QBgNGfcm5x+65g
9TB1hsuA0MP+XJb3Rv6rVW9uHN+Q/wiKQnb5D4tEKJf/PUGnPlz5Mv/tcfgLcvyb5MTpjerD6a0Q
z059/83qc9Br8rpPpy0oSzvNvyFsC1y4P+XIew9LimwlWeOHzD+v6puYPbRzfqXLq7Zz0du+yqjO
XlnKa26QV7X5ZXnZdp181R7xCmPSWcOuXZXf21aeP+BZaPTpzWLF2KyTHZPAJ7raZkK258RStyON
rW1jiEj2mfqxkbCXVTgrEysPNmpMr1r5D1DtUSObnNY0yHfGtax3/tqsr6/lVnYODg4ODo7X8zOs
g1g+ACgAAA==
''';

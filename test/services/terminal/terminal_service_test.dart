import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/services/terminal/terminal_service.dart';

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('terminal');
    File('${dir.path}/a b.txt').writeAsStringSync('one\ntwo\n');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<(String, String, int)> run(String line) async {
    final TerminalProcess p = await startCommand(dir.path, line);
    final StringBuffer out = StringBuffer();
    final StringBuffer err = StringBuffer();
    p.output.listen(((String, bool) c) => (c.$2 ? err : out).write(c.$1));
    final int code = await p.exitCode;
    return (out.toString(), err.toString(), code);
  }

  test('arguments are split without any expansion', () {
    expect(splitCommand('grep "a b" \'\$HOME\' x;y *'), <String>[
      'grep',
      'a b',
      r'$HOME',
      'x;y',
      '*',
    ]);
    expect(() => splitCommand('cat "x'), throwsA(isA<TerminalRejected>()));
  });

  test('streams stdout and reports the exit code', () async {
    final (String out, String _, int code) = await run('cat "a b.txt"');
    expect(out, 'one\ntwo\n');
    expect(code, 0);
  });

  test('reports stderr and a failing exit code', () async {
    final (String _, String err, int code) = await run('cat missing');
    expect(err, isNotEmpty);
    expect(code, isNot(0));
  });

  test('cancel stops a long-running command', () async {
    final TerminalProcess p = await startCommand(dir.path, 'tail -f "a b.txt"');
    p.output.listen((_) {});
    p.cancel();
    expect(await p.exitCode.timeout(const Duration(seconds: 10)), isNot(0));
  });

  test('refuses other programs, git and paths outside the project', () async {
    Link('${dir.path}/out').createSync('/etc');
    for (final String line in <String>[
      'rm x',
      'sh -c ls',
      'git status',
      'cat /etc/hosts',
      'cat ../x',
      'cat out/hosts',
      'grep -f/etc/hosts x',
      'grep -R x .',
      'ls -L',
    ]) {
      await expectLater(
        startCommand(dir.path, line),
        throwsA(isA<TerminalRejected>()),
        reason: line,
      );
    }
    await expectLater(
      startCommand('${dir.path}/nope', 'ls'),
      throwsA(isA<TerminalRejected>()),
    );
  });

  test('output is bounded and secrets are hidden', () {
    final BoundedOutput out = BoundedOutput(limit: 80)
      ..add('old\n' * 50)
      ..add('https://user:pw@host/r ghp_abcdefghijklmnopqrstuvwx\n');
    expect(out.truncated, isTrue);
    expect(out.text.length, lessThanOrEqualTo(80));
    expect(out.text, contains('https://***@host/r ***'));
  });
}

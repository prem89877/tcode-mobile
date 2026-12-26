import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:pocket_code/services/terminal/terminal_service.dart';

const bool terminalSupported = true;

class TerminalProcess {
  TerminalProcess._(this._process, this.output, this.exitCode);
  final Process _process;

  /// Text and whether it came from stderr.
  final Stream<(String, bool)> output;

  /// Completes after the process exits and both streams are drained.
  final Future<int> exitCode;

  void cancel() => _process.kill(ProcessSignal.sigkill);
}

Future<TerminalProcess> startCommand(String root, String line) async {
  final List<String> argv = splitCommand(line);
  if (argv.isEmpty) {
    throw const TerminalRejected('Type a command.');
  }
  checkCommand(argv);

  final Directory dir = Directory(root);
  if (!dir.existsSync()) {
    throw const TerminalRejected('The project folder is not available.');
  }
  final String base = dir.resolveSymbolicLinksSync();
  // A symlink inside the project must not lead out of it.
  for (final String arg in argv.skip(1)) {
    final String path = '$base/$arg';
    if (arg.startsWith('-') ||
        FileSystemEntity.typeSync(path) == FileSystemEntityType.notFound) {
      continue;
    }
    final String real = File(path).resolveSymbolicLinksSync();
    if (real != base && !real.startsWith('$base/')) {
      throw TerminalRejected('Only paths inside the project: $arg');
    }
  }

  final String program = <String>['/system/bin', '/usr/bin', '/bin']
      .map((String d) => '$d/${argv.first}')
      .firstWhere(
        (String p) => File(p).existsSync(),
        orElse: () => throw TerminalRejected(
          '"${argv.first}" is not available on this device.',
        ),
      );
  final Process process = await Process.start(
    program,
    argv.sublist(1),
    workingDirectory: base,
    includeParentEnvironment: false,
  );
  // No input is offered, so a command waiting on stdin ends at once.
  unawaited(process.stdin.close().catchError((Object _) {}));

  final StreamController<(String, bool)> out =
      StreamController<(String, bool)>();
  Future<void> pipe(Stream<List<int>> from, bool isError) => from
      .transform(const Utf8Decoder(allowMalformed: true))
      .forEach((String s) => out.add((s, isError)));
  final Future<void> drained = Future.wait(<Future<void>>[
    pipe(process.stdout, false),
    pipe(process.stderr, true),
  ]).whenComplete(out.close);
  final Future<int> code = drained.then((_) => process.exitCode);
  return TerminalProcess._(process, out.stream, code);
}

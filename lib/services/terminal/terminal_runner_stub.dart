import 'package:pocket_code/services/terminal/terminal_service.dart';

/// Platforms without processes (web).
const bool terminalSupported = false;

class TerminalProcess {
  Stream<(String, bool)> get output => const Stream<(String, bool)>.empty();
  Future<int> get exitCode => Future<int>.value(1);
  void cancel() {}
}

Future<TerminalProcess> startCommand(String root, String line) async =>
    throw const TerminalRejected('The terminal is not available here.');

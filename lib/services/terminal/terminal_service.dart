/// The integrated terminal's rules. There is no shell: a line is split into
/// arguments and one allow-listed, read-only program is started directly.
library;

export 'terminal_runner_stub.dart'
    if (dart.library.io) 'terminal_runner_io.dart';

/// Programs the terminal may start. None of them can write or run others.
const Set<String> terminalCommands = <String>{
  'cat',
  'grep',
  'head',
  'ls',
  'tail',
  'wc',
};

class TerminalRejected implements Exception {
  const TerminalRejected(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Splits on spaces, honouring single and double quotes. Nothing is expanded:
/// `$`, `*`, `;` and `|` are ordinary characters.
List<String> splitCommand(String line) {
  final List<String> out = <String>[];
  final StringBuffer word = StringBuffer();
  String? quote;
  bool started = false;
  for (int i = 0; i < line.length; i++) {
    final String c = line[i];
    if (quote != null) {
      if (c == quote) {
        quote = null;
      } else {
        word.write(c);
      }
    } else if (c == '"' || c == "'") {
      quote = c;
      started = true;
    } else if (c == ' ' || c == '\t') {
      if (started) {
        out.add(word.toString());
        word.clear();
        started = false;
      }
    } else {
      word.write(c);
      started = true;
    }
  }
  if (quote != null) {
    throw const TerminalRejected('Unclosed quote.');
  }
  if (started) {
    out.add(word.toString());
  }
  return out;
}

/// Rejects anything outside the allow-list or pointing outside the project.
void checkCommand(List<String> argv) {
  final String name = argv.first;
  if (name == 'git') {
    throw const TerminalRejected(
      'There is no Git command line in this app. Use the Git screens '
      '(Git branches and the other Git commands) instead.',
    );
  }
  if (!terminalCommands.contains(name)) {
    throw TerminalRejected(
      '"$name" is not available. Available: ${terminalCommands.join(', ')}.',
    );
  }
  for (final String arg in argv.skip(1)) {
    if (arg.startsWith('-')) {
      // Attached paths (-f/x, --file=../x) and symlink-following recursion.
      final bool follows =
          (name == 'grep' &&
              (arg == '--dereference-recursive' ||
                  (!arg.startsWith('--') && arg.contains('R')))) ||
          (name == 'ls' &&
              (arg.startsWith('--dereference') ||
                  (!arg.startsWith('--') &&
                      (arg.contains('L') || arg.contains('H')))));
      if (arg.contains('/') || arg.contains('..') || follows) {
        throw TerminalRejected('Option not allowed: $arg');
      }
    } else if (arg.startsWith('/') || arg.split('/').contains('..')) {
      throw TerminalRejected('Only paths inside the project: $arg');
    }
  }
}

final RegExp _secrets = RegExp(
  r'(gh[pousr]_[A-Za-z0-9]{16,}|github_pat_[A-Za-z0-9_]{20,}|'
  r'glpat-[A-Za-z0-9_\-]{16,})|(?<=://)[^/\s@]+(?=@)',
);

String redactSecrets(String text) => text.replaceAll(_secrets, '***');

/// Keeps only the newest [limit] characters of a command's output.
class BoundedOutput {
  BoundedOutput({this.limit = 100000});
  final int limit;
  String _text = '';
  bool truncated = false;

  void add(String chunk) {
    _text += chunk;
    if (_text.length > limit) {
      // Cut at a line break so a token is never shown half-redacted.
      final int from = _text.length - limit;
      final int line = _text.indexOf('\n', from);
      _text = line < 0 ? '' : _text.substring(line + 1);
      truncated = true;
    }
  }

  String get text => redactSecrets(_text);
}

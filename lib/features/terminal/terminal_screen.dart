import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pocket_code/features/tabs/application/tabs_controller.dart';
import 'package:pocket_code/features/workspace/application/workspace_controller.dart';
import 'package:pocket_code/services/git/git_worktree.dart';
import 'package:pocket_code/services/terminal/terminal_service.dart';

/// Opens the terminal in the folder holding the active tab.
Future<void> runTerminal(BuildContext context, WidgetRef ref) async {
  void toast(String message) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
  final OpenWorkspace? open = ref.read(workspaceProvider);
  final int rootIndex = ref.read(tabsProvider).active?.rootIndex ?? 0;
  final LiveRoot? root = open?.rootAt(rootIndex);
  if (root == null) {
    toast('Open a project first.');
    return;
  }
  if (!terminalSupported) {
    toast('The terminal is not available here.');
    return;
  }
  switch (resolveGitWorktree(root.root)) {
    case DirectWorktree(:final String path):
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => TerminalScreen(path: path)),
      );
    case CopyRequiredWorktree(:final String reason):
      toast(reason);
    case UnavailableWorktree(:final String reason):
      toast(reason);
  }
}

class TerminalScreen extends StatefulWidget {
  const TerminalScreen({required this.path, super.key});
  final String path;

  @override
  State<TerminalScreen> createState() => _TerminalScreenState();
}

class _TerminalScreenState extends State<TerminalScreen> {
  final TextEditingController _input = TextEditingController();
  BoundedOutput _out = BoundedOutput();
  BoundedOutput _err = BoundedOutput();
  TerminalProcess? _process;
  Timer? _repaint;
  bool _running = false;
  String _status = 'Read-only commands. No shell, pipes or wildcards.';
  String _last = '';

  @override
  void dispose() {
    _process?.cancel();
    _repaint?.cancel();
    _input.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    final String line = _input.text.trim();
    if (_running || line.isEmpty) {
      return;
    }
    setState(() {
      _running = true;
      _last = line;
      _status = 'Running';
      _out = BoundedOutput();
      _err = BoundedOutput();
    });
    String status;
    try {
      final TerminalProcess process = await startCommand(widget.path, line);
      if (!mounted) {
        process.cancel();
        return;
      }
      setState(() => _process = process);
      process.output.listen(((String, bool) chunk) {
        (chunk.$2 ? _err : _out).add(chunk.$1);
        // Repaint at most ten times a second.
        _repaint ??= Timer(const Duration(milliseconds: 100), () {
          _repaint = null;
          if (mounted) {
            setState(() {});
          }
        });
      });
      status = 'Exit code ${await process.exitCode}';
    } on TerminalRejected catch (e) {
      status = e.message;
    } on Exception catch (e) {
      status = redactSecrets('Could not run: $e');
    }
    if (mounted) {
      setState(() {
        _process = null;
        _running = false;
        _status = status;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    const TextStyle mono = TextStyle(fontFamily: 'monospace', fontSize: 13);
    return Scaffold(
      appBar: AppBar(title: const Text('Terminal')),
      body: SafeArea(
        child: Column(
          children: <Widget>[
            Expanded(
              child: SingleChildScrollView(
                reverse: true,
                padding: const EdgeInsets.all(12),
                child: Align(
                  alignment: Alignment.topLeft,
                  child: SelectableText.rich(
                    TextSpan(
                      style: mono,
                      children: <TextSpan>[
                        if (_last.isNotEmpty)
                          TextSpan(text: '\$ ${redactSecrets(_last)}\n'),
                        if (_out.truncated || _err.truncated)
                          const TextSpan(text: '[older output dropped]\n'),
                        TextSpan(text: _out.text),
                        TextSpan(
                          text: _err.text,
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(_status, style: theme.textTheme.bodySmall),
            ),
            Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      controller: _input,
                      style: mono,
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: InputDecoration(
                        hintText: terminalCommands.join(', '),
                      ),
                      onSubmitted: (_) => _run(),
                    ),
                  ),
                  _running
                      ? IconButton(
                          tooltip: 'Stop',
                          icon: const Icon(Icons.stop),
                          onPressed: () => _process?.cancel(),
                        )
                      : IconButton(
                          tooltip: 'Run',
                          icon: const Icon(Icons.play_arrow),
                          onPressed: _run,
                        ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

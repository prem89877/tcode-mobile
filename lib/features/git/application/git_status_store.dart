/// The status of one repository, kept fresh for a Source Control view.
///
/// It rescans when a file is saved, when the explorer changes or sees a change
/// in a folder, and after its own index operations. Typing never causes a scan.
/// Scans are debounced, never overlap, and run off the UI thread.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pocket_code/app/providers.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/data/models/open_tab.dart';
import 'package:pocket_code/features/tabs/application/tabs_controller.dart';
import 'package:pocket_code/features/tabs/application/tabs_state.dart';
import 'package:pocket_code/services/git/git_engine.dart';

@immutable
class GitStatusState {
  const GitStatusState({this.status, this.failure, this.isLoading = false});

  /// The last status that could be read.
  final GitStatus? status;
  final AppFailure? failure;
  final bool isLoading;
}

class GitStatusStore extends ValueNotifier<GitStatusState> {
  GitStatusStore(
    this._engine,
    this.workTree, {
    this.delay = const Duration(milliseconds: 400),
  }) : super(const GitStatusState());

  final GitEngine _engine;
  final String workTree;
  final Duration delay;

  Timer? _timer;
  Future<void>? _running;
  bool _again = false;
  bool _disposed = false;

  /// Something may have changed: scan soon.
  void invalidate() {
    if (_disposed) {
      return;
    }
    _timer?.cancel();
    _timer = Timer(delay, () => unawaited(refresh()));
  }

  /// Scans now. A request during a scan causes exactly one more.
  Future<void> refresh() {
    _timer?.cancel();
    if (_disposed) {
      return Future<void>.value();
    }
    final Future<void>? running = _running;
    if (running != null) {
      _again = true;
      return running;
    }
    return _running = _scan();
  }

  Future<void> _scan() async {
    try {
      do {
        _again = false;
        _emit(GitStatusState(status: value.status, isLoading: true));
        try {
          _emit(GitStatusState(status: await _engine.status(workTree)));
        } on AppFailure catch (failure) {
          _emit(GitStatusState(status: value.status, failure: failure));
        }
      } while (_again && !_disposed);
    } finally {
      _running = null;
    }
  }

  void _emit(GitStatusState next) {
    if (!_disposed) {
      value = next;
    }
  }

  Future<void> stage(GitFileChange change) =>
      _mutate(() => _engine.stage(workTree, <String>[change.path]));

  /// A rename is unstaged on both sides.
  Future<void> unstage(GitFileChange change) => _mutate(
        () => _engine.unstage(workTree, <String>[
          change.path,
          if (change.staged == GitChangeType.renamed && change.oldPath != null)
            change.oldPath!,
        ]),
      );

  Future<void> stageAll() => _mutate(() => _engine.stageAll(workTree));

  Future<void> unstageAll() => _mutate(() => _engine.unstageAll(workTree));

  Future<void> _mutate(Future<void> Function() operation) async {
    try {
      await operation();
    } finally {
      await refresh();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}

/// True when a tab was saved, reloaded or changed on disk. Typing only changes
/// the buffer, so the saved text stays the same object.
bool savedFilesChanged(TabsState previous, TabsState next) {
  final Map<String, OpenTab> before = <String, OpenTab>{
    for (final OpenTab tab in previous.tabs) tab.key: tab,
  };
  return next.tabs.any((OpenTab tab) {
    final OpenTab? old = before[tab.key];
    return old != null &&
        (!identical(old.savedText, tab.savedText) ||
            old.externallyChanged != tab.externallyChanged);
  });
}

/// Lives only while something watches it, so nothing is scanned otherwise.
final gitStatusProvider = Provider.autoDispose.family<GitStatusStore, String>(
  (Ref ref, String workTree) {
    final GitStatusStore store =
        GitStatusStore(ref.watch(gitEngineProvider), workTree);
    final ValueNotifier<int> revision = ref.watch(worktreeRevisionProvider);
    revision.addListener(store.invalidate);
    ref.listen<TabsState>(tabsProvider, (TabsState? previous, TabsState next) {
      if (previous != null && savedFilesChanged(previous, next)) {
        store.invalidate();
      }
    });
    ref.onDispose(() {
      revision.removeListener(store.invalidate);
      store.dispose();
    });
    unawaited(store.refresh());
    return store;
  },
);

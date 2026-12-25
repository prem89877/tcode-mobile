/// The "Clone repository" and "Initialize Git repository" actions: their
/// dialogs, progress, and opening the result as a workspace.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pocket_code/app/providers.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/features/explorer/presentation/progress_dialog.dart';
import 'package:pocket_code/features/git/application/git_project_copy.dart';
import 'package:pocket_code/features/tabs/application/tabs_controller.dart';
import 'package:pocket_code/features/workspace/application/workspace_controller.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';
import 'package:pocket_code/services/filesystem/provider_factory.dart';
import 'package:pocket_code/services/git/git_clone.dart';
import 'package:pocket_code/services/git/git_engine.dart';
import 'package:pocket_code/services/git/git_worktree.dart';

typedef _Done = ({String? id, AppFailure? failure});
typedef _CloneRequest = ({String url, String folder});

/// Everything read from `ref` and `context` before the first await: the screen
/// that started an action can be gone by the time it finishes.
class _Session {
  _Session(BuildContext context, WidgetRef ref)
      : messenger = ScaffoldMessenger.of(context),
        workspace = ref.read(workspaceProvider.notifier),
        tabs = ref.read(tabsProvider.notifier),
        engine = ref.read(gitEngineProvider),
        cloner = ref.read(gitCloneServiceProvider),
        hasUnsaved = ref.read(tabsProvider).anyDirty;

  final ScaffoldMessengerState messenger;
  final WorkspaceController workspace;
  final TabsController tabs;
  final GitEngine engine;
  final GitCloneService cloner;
  final bool hasUnsaved;

  void toast(String message) {
    if (messenger.mounted) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  void report(AppFailure failure) => failure is CancelledFailure
      ? toast('Cancelled. Nothing was kept.')
      : toast('${failure.message}. ${failure.hint}');

  /// Opening another folder closes the tabs, so unsaved work blocks it.
  bool blockedByUnsaved() {
    if (hasUnsaved) {
      toast('Save or close your unsaved files first.');
    }
    return hasUnsaved;
  }

  void open(PickedRoot projects, String id) {
    tabs.closeAll(force: true);
    workspace.openFolder(
      PickedRoot(
        provider: projects.provider,
        rootId: id,
        displayName: projects.provider.nameOf(id),
      ),
    );
  }
}

/// Runs [action] behind the progress dialog. The dialog only closes when the
/// action returns, so nothing may be thrown out of it.
Future<_Done?> _guarded(
  BuildContext context,
  String title,
  Future<String> Function(ProgressCallback, CancellationToken) action,
) {
  return runWithProgress<_Done>(
    context,
    title: title,
    cancelOnDispose: true,
    action: (ProgressCallback onProgress, CancellationToken token) async {
      try {
        return (id: await action(onProgress, token), failure: null);
      } on AppFailure catch (failure) {
        return (id: null, failure: failure);
      } on Object catch (error) {
        return (
          id: null,
          failure: UnknownFailure(detail: '$error', cause: error),
        );
      }
    },
  );
}

Future<void> runGitClone(BuildContext context, WidgetRef ref) async {
  final _Session session = _Session(context, ref);
  if (session.blockedByUnsaved()) {
    return;
  }
  String url = '';
  String folder = '';
  String? error;
  while (true) {
    if (!context.mounted) {
      return;
    }
    final _CloneRequest? request = await showDialog<_CloneRequest>(
      context: context,
      builder: (_) => _CloneDialog(url: url, folder: folder, error: error),
    );
    if (request == null || !context.mounted) {
      return;
    }
    url = request.url;
    folder = request.folder;
    final PickedRoot projects = await openProjectsFolder();
    if (!context.mounted) {
      return;
    }
    final _Done? done = await _guarded(
      context,
      'Cloning $folder',
      (ProgressCallback onProgress, CancellationToken token) =>
          session.cloner.clone(
        url: url,
        provider: projects.provider,
        rootId: projects.rootId,
        destination: folder,
        cancellation: token,
        onProgress: (GitCloneProgress progress) => onProgress(
          FileOperationProgress(
            completed: progress.completed,
            total: progress.total,
            currentPath: folder,
            stage: progress.task,
            detail: progress.total > 0
                ? '${progress.completed} of ${progress.total}'
                : null,
          ),
        ),
      ),
    );
    if (done == null) {
      return;
    }
    final String? id = done.id;
    if (id != null) {
      session.open(projects, id);
      session.toast('Cloned $folder');
      return;
    }
    final AppFailure failure = done.failure!;
    if (failure is! AlreadyExistsFailure) {
      session.report(failure);
      return;
    }
    error = '"$folder" already has files in it. Choose another name.';
  }
}

Future<void> runGitInit(BuildContext context, WidgetRef ref) async {
  final _Session session = _Session(context, ref);
  final OpenWorkspace? open = ref.read(workspaceProvider);
  final LiveRoot? root = open?.rootAt(ref.read(tabsProvider).active?.rootIndex ?? 0);
  final PickedRoot projects = await openProjectsFolder();
  if (!context.mounted) {
    return;
  }
  // The Projects folder holds every project, so it never becomes one.
  if (root == null || root.root.rootId == projects.rootId) {
    await _initNewProject(context, session, projects);
    return;
  }
  switch (resolveGitWorktree(root.root)) {
    case DirectWorktree(:final String path):
      if (!await _confirm(
        context,
        title: 'Initialize a Git repository?',
        body: 'A .git folder is added to "${root.root.name}". Your files are '
            'not changed and nothing is committed.',
        action: 'Initialize',
      )) {
        return;
      }
      try {
        await session.engine.init(path);
        session.toast('Git repository created in ${root.root.name}');
      } on AppFailure catch (failure) {
        session.report(failure);
      }
    case CopyRequiredWorktree(:final String reason):
      await _copyAndInit(context, session, projects, root, reason);
    case UnavailableWorktree(:final String reason):
      session.toast(reason);
  }
}

Future<void> _initNewProject(
  BuildContext context,
  _Session session,
  PickedRoot projects,
) async {
  if (session.blockedByUnsaved()) {
    return;
  }
  final String? name = await showDialog<String>(
    context: context,
    builder: (_) => const _NameDialog(),
  );
  if (name == null) {
    return;
  }
  try {
    final String id =
        (await projects.provider.createFolder(projects.rootId, name)).id;
    try {
      await session.engine.init(id);
    } on AppFailure {
      await projects.provider.delete(id).catchError((Object _) {});
      rethrow;
    }
    session.open(projects, id);
    session.toast('Git repository created in $name');
  } on AppFailure catch (failure) {
    session.report(failure);
  }
}

Future<void> _copyAndInit(
  BuildContext context,
  _Session session,
  PickedRoot projects,
  LiveRoot root,
  String reason,
) async {
  if (session.blockedByUnsaved()) {
    return;
  }
  if (!await _confirm(
    context,
    title: 'Make a local Git copy?',
    body: '$reason\n\n"${root.root.name}" is copied into the app\'s Projects '
        'folder and Git is set up there. The original folder is not changed '
        'and the two are never synced. Uninstalling the app deletes the copy.',
    action: 'Copy',
  )) {
    return;
  }
  if (!context.mounted) {
    return;
  }
  final _Done? done = await _guarded(
    context,
    'Copying ${root.root.name}',
    (ProgressCallback onProgress, CancellationToken token) async {
      final String id = await copyFolderForGit(
        source: root.provider,
        sourceId: root.root.rootId,
        target: projects.provider,
        parentId: projects.rootId,
        name: root.root.name,
        cancellation: token,
        onProgress: onProgress,
      );
      // A folder that came with its own .git is opened as it is.
      if (!await projects.provider
          .exists(projects.provider.childId(id, '.git'))) {
        await session.engine.init(id);
      }
      return id;
    },
  );
  if (done == null) {
    return;
  }
  final String? id = done.id;
  if (id == null) {
    session.report(done.failure!);
    return;
  }
  session.open(projects, id);
  session.toast('Opened the local Git copy');
}

Future<bool> _confirm(
  BuildContext context, {
  required String title,
  required String body,
  required String action,
}) async {
  return await showDialog<bool>(
        context: context,
        builder: (BuildContext context) => AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(child: Text(body)),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;
}

class _CloneDialog extends StatefulWidget {
  const _CloneDialog({required this.url, required this.folder, this.error});

  final String url;
  final String folder;
  final String? error;

  @override
  State<_CloneDialog> createState() => _CloneDialogState();
}

class _CloneDialogState extends State<_CloneDialog> {
  late final TextEditingController _url =
      TextEditingController(text: widget.url);
  late final TextEditingController _folder =
      TextEditingController(text: widget.folder);
  String? _urlError;
  late String? _folderError = widget.error;

  /// The folder name follows the address until the user types their own.
  late bool _named = widget.folder.isNotEmpty;

  @override
  void dispose() {
    _url.dispose();
    _folder.dispose();
    super.dispose();
  }

  void _submit() {
    final String url = _url.text.trim();
    final String folder = _folder.text.trim();
    setState(() {
      _urlError = cloneUrlProblem(url);
      _folderError = destinationProblem(folder);
    });
    if (_urlError == null && _folderError == null) {
      Navigator.of(context).pop((url: url, folder: folder));
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Clone a repository'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            TextField(
              controller: _url,
              autofocus: true,
              keyboardType: TextInputType.url,
              onChanged: (String value) {
                if (!_named) {
                  _folder.text = suggestedFolderName(value);
                }
              },
              decoration: InputDecoration(
                labelText: 'HTTPS address',
                hintText: 'https://github.com/owner/name.git',
                errorText: _urlError,
                errorMaxLines: 3,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _folder,
              onChanged: (_) => _named = true,
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: 'Folder in Projects',
                errorText: _folderError,
                errorMaxLines: 3,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'The full history is downloaded. A private repository on '
              'GitHub or GitLab uses the token saved under Settings, '
              'Accounts. Submodules and LFS files are not fetched.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Clone')),
      ],
    );
  }
}

class _NameDialog extends StatefulWidget {
  const _NameDialog();

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  final TextEditingController _name = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    final String name = _name.text.trim();
    final String? problem = name.contains('/')
        ? 'Enter a single folder name.'
        : destinationProblem(name);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('New Git repository'),
      content: TextField(
        controller: _name,
        autofocus: true,
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(
          labelText: 'Folder name in Projects',
          errorText: _error,
          errorMaxLines: 3,
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Create')),
      ],
    );
  }
}

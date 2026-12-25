/// "Export Complete Project" as a command, and from the explorer's menu.
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/app/providers.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/data/models/file_node.dart';
import 'package:pocket_code/data/models/workspace.dart';
import 'package:pocket_code/features/commands/application/shell_commands.dart';
import 'package:pocket_code/features/explorer/presentation/explorer_menus.dart';
import 'package:pocket_code/features/explorer/presentation/explorer_panel.dart';
import 'package:pocket_code/features/workspace/application/project_export.dart';
import 'package:pocket_code/features/workspace/application/project_export_root.dart';
import 'package:pocket_code/features/workspace/application/workspace_controller.dart';
import 'package:pocket_code/features/workspace/presentation/project_export_action.dart';
import 'package:pocket_code/services/archive/project_zip.dart';
import 'package:pocket_code/services/commands/command.dart';
import 'package:pocket_code/services/commands/command_registry.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';

import '../../support/fake_file_system.dart';
import '../../support/harness.dart';

const String _id = 'workspace.exportProject';
const String _label = 'Export Complete Project';

FakeFileSystemProvider _project() => FakeFileSystemProvider()
  ..seed(<String, String>{
    '/workspace/README.md': '# Project',
    '/workspace/lib/main.dart': 'void main() {}',
  });

/// Records what the command asked for instead of zipping and delivering.
class _Spy {
  _Spy({
    this.skipped = const <ProjectZipSkip>[],
    this.outcome = const ProjectZipShared(),
    this.failure,
  });

  final List<ProjectZipSkip> skipped;
  final ProjectZipOutcome outcome;
  final AppFailure? failure;
  final List<String> exportedRootIds = <String>[];
  final List<String> delivered = <String>[];

  List<Override> get overrides => <Override>[
        projectZipExporterProvider.overrideWithValue(
          (
            ProjectExportRoot root, {
            ProgressCallback? onProgress,
            CancellationToken? token,
          }) async {
            exportedRootIds.add(root.rootId);
            return ProjectZipResult(
              bytes: Uint8List(0),
              fileCount: 2,
              folderCount: 1,
              totalBytes: 0,
              excluded: const <String>['.git'],
              skipped: skipped,
            );
          },
        ),
        projectZipDeliveryProvider.overrideWithValue(
          ({required String name, required Uint8List bytes}) async {
            delivered.add(name);
            final AppFailure? error = failure;
            if (error != null) {
              throw error;
            }
            return outcome;
          },
        ),
      ];
}

/// The explorer with the real command catalogue registered behind it, the way
/// the shell does it.
Future<CommandRegistry> _pump(
  WidgetTester tester, {
  required OpenWorkspace? workspace,
  List<Override> overrides = const <Override>[],
}) async {
  Future<void> nothing() async {}
  late CommandRegistry registry;
  bool registered = false;

  await pumpInApp(
    tester,
    Scaffold(
      body: Consumer(
        builder: (BuildContext context, WidgetRef ref, _) {
          registry = ref.read(commandRegistryProvider);
          if (!registered) {
            registered = true;
            registry.registerAll(
              buildShellCommands(
                ref,
                ShellCommandHooks(
                  openSettings: nothing,
                  toggleExplorer: nothing,
                  goToLine: nothing,
                  closeWorkspace: nothing,
                  closeActiveTab: nothing,
                  quickOpen: nothing,
                  showOutline: nothing,
                  searchWorkspace: nothing,
                  formatDocument: nothing,
                  runDocument: nothing,
                  jumpToMatchingBracket: nothing,
                  insertSnippet: nothing,
                  compareWithSaved: nothing,
                  showFileHistory: nothing,
                  proposeChanges: nothing,
                  exportProject: () => runProjectExport(context, ref),
                  cloneRepository: () async {},
                  initRepository: () async {},
                  manageRemotes: () async {},
                  manageBranches: () async {},
                ),
              ),
            );
          }
          return ExplorerPanel(
            onOpenFile: (FileNode _, int _) {},
            onCloseFolder: () {},
            onFindInFolder: (FolderNode _, int _) {},
          );
        },
      ),
    ),
    overrides: <Override>[
      workspaceProvider
          .overrideWith(() => FixedWorkspaceController(workspace)),
      ...overrides,
    ],
  );
  await tester.pumpAndSettle();
  return registry;
}

Future<void> _chooseFromMenu(WidgetTester tester) async {
  await tester.tap(find.byTooltip('More'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(_label));
  await tester.pumpAndSettle();
}

Future<void> _export(WidgetTester tester, _Spy spy) async {
  await _pump(
    tester,
    workspace: workspaceFor(_project()),
    overrides: spy.overrides,
  );
  await _chooseFromMenu(tester);
}

void main() {
  testWidgets('is enabled and in the palette with a root open', (
    WidgetTester tester,
  ) async {
    final CommandRegistry registry = await _pump(
      tester,
      workspace: workspaceFor(_project()),
    );

    expect(registry[_id]!.enabled, isTrue);
    expect(registry[_id]!.title, _label);
    expect(
      registry.forSurface(CommandSurface.palette).map((Command c) => c.id),
      contains(_id),
    );
  });

  testWidgets('is disabled without a root', (WidgetTester tester) async {
    final CommandRegistry registry = await _pump(tester, workspace: null);

    expect(registry[_id]!.enabled, isFalse);
    expect(await registry.run(_id), isFalse);
  });

  testWidgets('is disabled when the root is unavailable', (
    WidgetTester tester,
  ) async {
    final FakeFileSystemProvider provider = _project();
    const WorkspaceRoot root = WorkspaceRoot(
      providerScheme: 'fake',
      rootId: '/workspace',
      name: 'workspace',
      displayPath: '/workspace',
      available: false,
    );
    final CommandRegistry registry = await _pump(
      tester,
      workspace: OpenWorkspace(
        workspace: Workspace.singleRoot(root),
        roots: <LiveRoot>[LiveRoot(root: root, provider: provider)],
      ),
    );

    expect(registry[_id]!.enabled, isFalse);
  });

  testWidgets('exports the whole root even after a child folder was tapped', (
    WidgetTester tester,
  ) async {
    final _Spy spy = _Spy();
    await _pump(
      tester,
      workspace: workspaceFor(_project()),
      overrides: spy.overrides,
    );

    await tester.tap(find.text('lib'));
    await tester.pumpAndSettle();
    await _chooseFromMenu(tester);

    expect(spy.exportedRootIds, <String>['/workspace']);
    expect(spy.delivered, <String>['workspace.zip']);
    expect(find.text('Left out of the ZIP: .git'), findsOneWidget);
  });

  testWidgets('says where a saved archive went', (WidgetTester tester) async {
    await _export(
      tester,
      _Spy(outcome: const ProjectZipSaved('workspace (1).zip')),
    );

    expect(
      find.text('Saved workspace (1).zip. Left out of the ZIP: .git'),
      findsOneWidget,
    );
  });

  testWidgets('treats a dismissed picker as a cancellation, not an error', (
    WidgetTester tester,
  ) async {
    await _export(tester, _Spy(outcome: const ProjectZipSaveCancelled()));

    expect(find.text('Export cancelled'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.textContaining('Left out'), findsNothing);
  });

  testWidgets('reports a full device', (WidgetTester tester) async {
    await _export(tester, _Spy(failure: const StorageFullFailure()));

    expect(find.textContaining('Not enough storage space'), findsOneWidget);
  });

  testWidgets('asks before delivering an incomplete archive', (
    WidgetTester tester,
  ) async {
    final _Spy spy = _Spy(
      skipped: const <ProjectZipSkip>[
        ProjectZipSkip('lib/locked.bin', ProjectZipSkipReason.unreadable),
      ],
    );
    await _export(tester, spy);
    expect(find.textContaining('lib/locked.bin'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(spy.delivered, isEmpty);
  });

  test('the default exporter zips the complete root', () async {
    final ProviderContainer container = ProviderContainer();
    addTearDown(container.dispose);

    final ProjectExportRoot root = await resolveProjectExportRoot(
      workspace: workspaceFor(_project()),
    );
    final ProjectZipResult result =
        await container.read(projectZipExporterProvider)(root);

    expect(result.fileCount, 2);
    expect(result.folderCount, 1);
  });

  test('the archive is named after the root, safely', () {
    expect(projectZipFileName('demo'), 'demo.zip');
    expect(projectZipFileName('My Project'), 'My Project.zip');
    expect(projectZipFileName('a/b:c'), 'a_b_c.zip');
    expect(projectZipFileName('..'), 'project.zip');
  });

  test('folder export is still its own, unchanged menu action', () {
    final List<String> labels = ExplorerMenus.forFolder(canPaste: false)
        .map((entry) => entry.label)
        .toList();

    expect(labels, contains('Export as ZIP'));
    expect(labels, isNot(contains(_label)));
  });
}

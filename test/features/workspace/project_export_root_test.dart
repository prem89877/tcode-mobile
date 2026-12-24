/// Which folder a complete-project export starts from.
library;

import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/data/models/file_node.dart';
import 'package:pocket_code/data/models/workspace.dart';
import 'package:pocket_code/features/workspace/application/project_export_root.dart';
import 'package:pocket_code/features/workspace/application/workspace_controller.dart';
import 'package:pocket_code/services/archive/zip_service.dart';
import 'package:pocket_code/services/filesystem/provider_factory.dart';

import '../../support/fake_file_system.dart';

FakeFileSystemProvider seeded() => FakeFileSystemProvider()
  ..seed(<String, String>{
    '/w/main.dart': 'void main() {}',
    '/w/lib/src/deep/util.dart': 'class Util {}',
    '/w/lib/empty/': '',
    '/other/readme.md': '# other',
  });

LiveRoot liveRoot(
  FakeFileSystemProvider provider,
  String rootId, {
  String name = 'project',
  bool available = true,
}) {
  return LiveRoot(
    root: WorkspaceRoot(
      providerScheme: provider.schemeId,
      rootId: rootId,
      name: name,
      available: available,
    ),
    provider: provider,
  );
}

OpenWorkspace workspaceOf(List<LiveRoot> roots) => OpenWorkspace(
      workspace: Workspace(
        roots: roots.map((LiveRoot r) => r.root).toList(),
      ),
      roots: roots,
    );

Future<Set<String>> exportedPaths(ProjectExportRoot root) async {
  final Uint8List bytes = await const ZipService()
      .export(provider: root.provider, folderId: root.rootId);
  return ZipDecoder()
      .decodeBytes(bytes)
      .files
      .map((ArchiveFile f) => f.name)
      .toSet();
}

/// Hands out SAF-like ids that carry no folder structure at all, so anything
/// that tried to work out a name or a parent by splitting one would fail.
class OpaqueIdProvider extends FakeFileSystemProvider {
  static const String rootUri =
      'content://docs/tree/primary%3ACode/document/primary%3ACode';

  final Map<String, String> _paths = <String, String>{rootUri: '/w'};

  String _idFor(String path) {
    for (final MapEntry<String, String> entry in _paths.entries) {
      if (entry.value == path) {
        return entry.key;
      }
    }
    final String id =
        'content://docs/tree/primary%3ACode/document/doc%3A${_paths.length}';
    _paths[id] = path;
    return id;
  }

  String _pathFor(String id) =>
      _paths[id] ?? (throw NotFoundFailure(path: id));

  @override
  Future<List<FileSystemNode>> list(String folderId) async {
    final List<FileSystemNode> nodes = await super.list(_pathFor(folderId));
    return nodes.map((FileSystemNode node) {
      final String id = _idFor(node.id);
      return node is FolderNode
          ? FolderNode(id: id, name: node.name, displayPath: node.name)
          : FileNode(id: id, name: node.name, displayPath: node.name);
    }).toList();
  }

  @override
  Future<Uint8List> readBytes(String id) => super.readBytes(_pathFor(id));

  @override
  String childId(String parentId, String name) =>
      throw StateError('export must not build ids');

  @override
  String? parentOf(String id) => throw StateError('export must not walk up');
}

void main() {
  group('resolveProjectExportRoot', () {
    test('selects the workspace root, not a folder inside it', () async {
      final ProjectExportRoot root = await resolveProjectExportRoot(
        workspace: workspaceOf(<LiveRoot>[liveRoot(seeded(), '/w')]),
        activeTabRootIndex: 0,
      );

      expect(root.rootId, '/w');
      expect(root.rootIndex, 0);
      expect(root.name, 'project');
    });

    test('keeps nested paths relative to the root', () async {
      final ProjectExportRoot root = await resolveProjectExportRoot(
        workspace: workspaceOf(<LiveRoot>[liveRoot(seeded(), '/w')]),
      );

      final Set<String> paths = await exportedPaths(root);

      expect(
        paths,
        containsAll(<String>[
          'main.dart',
          'lib/src/deep/util.dart',
          'lib/empty/',
        ]),
      );
      expect(
        paths.where((String path) => path.startsWith('w/')),
        isEmpty,
        reason: 'no artificial parent folder',
      );
    });

    test('takes the active file’s root in a multi-root workspace', () async {
      final FakeFileSystemProvider fs = seeded();

      final ProjectExportRoot root = await resolveProjectExportRoot(
        workspace: workspaceOf(<LiveRoot>[
          liveRoot(fs, '/w'),
          liveRoot(fs, '/other', name: 'other'),
        ]),
        activeTabRootIndex: 1,
      );

      expect(root.rootId, '/other');
      expect(
        await exportedPaths(root),
        <String>{'readme.md'},
        reason: 'unrelated roots are never combined',
      );
    });

    test('an explicit choice wins over the active file', () async {
      final FakeFileSystemProvider fs = seeded();

      final ProjectExportRoot root = await resolveProjectExportRoot(
        workspace: workspaceOf(<LiveRoot>[
          liveRoot(fs, '/w'),
          liveRoot(fs, '/other'),
        ]),
        requestedRootIndex: 0,
        activeTabRootIndex: 1,
      );

      expect(root.rootId, '/w');
    });

    test('refuses to guess between several roots', () async {
      final FakeFileSystemProvider fs = seeded();

      await expectLater(
        resolveProjectExportRoot(
          workspace: workspaceOf(<LiveRoot>[
            liveRoot(fs, '/w'),
            liveRoot(fs, '/other'),
          ]),
        ),
        throwsA(isA<UnsupportedOperationFailure>()),
      );
    });

    test('fails when nothing is open', () async {
      await expectLater(
        resolveProjectExportRoot(workspace: null),
        throwsA(isA<UnsupportedOperationFailure>()),
      );
    });

    test('fails for a root index that does not exist', () async {
      await expectLater(
        resolveProjectExportRoot(
          workspace: workspaceOf(<LiveRoot>[liveRoot(seeded(), '/w')]),
          requestedRootIndex: 3,
        ),
        throwsA(isA<NotFoundFailure>()),
      );
    });

    test('fails for a root that has been deleted', () async {
      await expectLater(
        resolveProjectExportRoot(
          workspace: workspaceOf(<LiveRoot>[liveRoot(seeded(), '/gone')]),
        ),
        throwsA(isA<NotFoundFailure>()),
      );
    });

    test('reports revoked access as lost workspace access', () async {
      final FakeFileSystemProvider fs = seeded()..denyList.add('/w');

      await expectLater(
        resolveProjectExportRoot(
          workspace: workspaceOf(<LiveRoot>[liveRoot(fs, '/w')]),
        ),
        throwsA(isA<WorkspaceAccessLostFailure>()),
      );
    });

    test('fails for a root already marked unavailable', () async {
      await expectLater(
        resolveProjectExportRoot(
          workspace: workspaceOf(<LiveRoot>[
            liveRoot(seeded(), '/w', available: false),
          ]),
        ),
        throwsA(isA<WorkspaceAccessLostFailure>()),
      );
    });

    test('works with opaque SAF-like ids', () async {
      final OpaqueIdProvider fs = OpaqueIdProvider()
        ..seed(<String, String>{'/w/lib/src/app.dart': 'class App {}'});

      final ProjectExportRoot root = await resolveProjectExportRoot(
        workspace: workspaceOf(<LiveRoot>[
          liveRoot(fs, OpaqueIdProvider.rootUri, name: 'Code'),
        ]),
      );

      expect(root.rootId, OpaqueIdProvider.rootUri);
      expect(await exportedPaths(root), contains('lib/src/app.dart'));
    });
  });

  group('projectExportRootResolverProvider', () {
    test('resolves the open workspace', () async {
      final ProviderContainer container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(workspaceProvider.notifier).openFolder(
            PickedRoot(provider: seeded(), rootId: '/w', displayName: 'w'),
          );

      final ProjectExportRoot root =
          await container.read(projectExportRootResolverProvider)();

      expect(root.rootId, '/w');
      expect(root.name, 'w');
    });
  });
}

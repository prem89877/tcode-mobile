/// Web: compression on the only thread there is.
library;

import 'dart:typed_data';

import 'package:pocket_code/services/archive/project_zip_writer.dart';

Future<ProjectZipSink> createProjectZipSink() async => _InlineZipSink();

class _InlineZipSink implements ProjectZipSink {
  ProjectZipWriter? _writer = ProjectZipWriter();

  @override
  Future<void> addDirectory(String path) async => _writer!.addDirectory(path);

  @override
  Future<void> addFile(String path, Uint8List bytes) async =>
      _writer!.addFile(path, bytes);

  @override
  Future<Uint8List> finish() async => _writer!.finish();

  @override
  Future<void> close() async => _writer = null;
}

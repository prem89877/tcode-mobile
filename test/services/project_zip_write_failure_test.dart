/// What the user is told when the temporary archive cannot be written.
///
/// A full disk cannot be produced in a unit test, so the mapping from the
/// operating system's error code is checked on its own.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/archive/project_zip_sink_isolate.dart';

void main() {
  test('ENOSPC is reported as a full device', () {
    expect(projectZipWriteFailure(28), isA<StorageFullFailure>());
  });

  test('other write errors are not reported as a full device', () {
    for (final int? code in <int?>[null, 5, 13]) {
      expect(
        projectZipWriteFailure(code),
        isA<UnknownFailure>(),
        reason: 'error code $code',
      );
    }
  });
}

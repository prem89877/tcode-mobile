/// Picks where project ZIP compression runs.
///
/// Native platforms use a background isolate. The browser has none, so it
/// encodes inline and relies on the walk yielding between entries.
library;

export 'project_zip_sink_inline.dart'
    if (dart.library.io) 'project_zip_sink_isolate.dart';

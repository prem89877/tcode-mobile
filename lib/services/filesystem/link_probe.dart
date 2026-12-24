/// An optional ability of a provider whose storage has symbolic links.
///
/// A link can point outside the folder it sits in, so a recursive operation
/// that must stay inside one root has to ask before it follows an entry.
/// Providers without links (SAF, the browser) simply do not implement this.
library;

abstract interface class LinkProbe {
  /// Whether [id] is itself a symbolic link. Never follows it.
  Future<bool> isLink(String id);
}

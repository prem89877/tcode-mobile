import 'package:flutter/material.dart';

/// Holds the Source Control tab until the repository view moves into it.
class SourceControlEntry extends StatelessWidget {
  const SourceControlEntry({required this.onOpen, super.key});

  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: OutlinedButton.icon(
        onPressed: onOpen,
        icon: const Icon(Icons.call_split),
        label: const Text('Open Source Control'),
      ),
    );
  }
}

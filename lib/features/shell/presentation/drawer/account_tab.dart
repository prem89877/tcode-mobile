import 'package:flutter/material.dart';
import 'package:pocket_code/features/accounts/presentation/accounts_screen.dart';

/// Settings, then the signed-in hosts.
class AccountTab extends StatelessWidget {
  const AccountTab({required this.onSettings, super.key});

  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: <Widget>[
        ListTile(
          leading: const Icon(Icons.settings_outlined),
          title: const Text('Settings'),
          onTap: onSettings,
        ),
        const Divider(height: 1),
        const Expanded(child: AccountsBody()),
      ],
    );
  }
}

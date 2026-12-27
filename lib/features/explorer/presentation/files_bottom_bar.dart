import 'package:flutter/material.dart';
import 'package:pocket_code/core/constants/sizes.dart';
import 'package:pocket_code/core/theme/app_color_tokens.dart';

/// "New File | New Folder", fixed under the tree.
class FilesBottomBar extends StatelessWidget {
  const FilesBottomBar({
    required this.onNewFile,
    required this.onNewFolder,
    super.key,
  });

  /// Null while no folder is open.
  final VoidCallback? onNewFile;
  final VoidCallback? onNewFolder;

  Widget _button(IconData icon, String label, VoidCallback? onPressed) =>
      Expanded(
        child: TextButton.icon(
          onPressed: onPressed,
          style: TextButton.styleFrom(shape: const RoundedRectangleBorder()),
          icon: Icon(icon, size: 20),
          label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final AppColorTokens tokens = Theme.of(context)
        .extension<AppColorTokens>()!;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: tokens.border)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: AppSizes.primaryTouchTarget,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _button(Icons.note_add_outlined, 'New File', onNewFile),
              VerticalDivider(width: 1, color: tokens.border),
              _button(
                Icons.create_new_folder_outlined,
                'New Folder',
                onNewFolder,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/core/theme/app_theme.dart';
import 'package:pocket_code/features/shell/presentation/drawer/drawer_state.dart';
import 'package:pocket_code/features/shell/presentation/drawer/side_drawer.dart';

void main() {
  testWidgets('starts on Files and builds a page only when visited', (
    WidgetTester tester,
  ) async {
    final Set<DrawerTab> built = <DrawerTab>{};
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: SideDrawer(
              pageBuilder: (DrawerTab tab) {
                built.add(tab);
                return Text('page ${tab.name}');
              },
            ),
          ),
        ),
      ),
    );
    expect(find.text('page files'), findsOneWidget);
    expect(built, <DrawerTab>{DrawerTab.files});

    await tester.tap(find.byTooltip('Source Control'));
    await tester.pump();
    expect(find.text('page sourceControl'), findsOneWidget);
    expect(find.text('page files'), findsNothing);
  });
}

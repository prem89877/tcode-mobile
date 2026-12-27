import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The tabs of the side drawer, in display order.
enum DrawerTab { projects, files, search, sourceControl, account }

class DrawerTabController extends Notifier<DrawerTab> {
  @override
  DrawerTab build() => DrawerTab.files;

  void select(DrawerTab tab) => state = tab;
}

final NotifierProvider<DrawerTabController, DrawerTab> drawerTabProvider =
    NotifierProvider<DrawerTabController, DrawerTab>(DrawerTabController.new);

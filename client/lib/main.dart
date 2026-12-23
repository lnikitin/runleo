import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'platform.dart';
import 'reminders.dart';
import 'store.dart';
import 'ui/app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final store = await Store.open();
  final openTask = ValueNotifier<String?>(null);
  Desktop? desktop;
  if (Platform.isWindows) {
    desktop = Desktop(store);
    await desktop.init();
  }
  final reminders = Reminders(store, onOpen: (id) {
    openTask.value = null;
    openTask.value = id;
    desktop?.show();
  });
  runApp(RunLeoApp(store: store, reminders: reminders, openTask: openTask));
  unawaited(store.sync());
  try {
    await reminders.init();
    if (Platform.isAndroid) await startBackgroundSync();
  } catch (e) {
    debugPrint('Напоминания недоступны: $e');
  }
}

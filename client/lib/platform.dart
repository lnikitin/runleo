import 'dart:io';
import 'dart:ui' show Size;

import 'package:tray_manager/legacy.dart';
import 'package:window_manager/window_manager.dart';
import 'package:workmanager/workmanager.dart';

import 'reminders.dart';
import 'store.dart';

/// Android: раз в 15 минут забирает изменения, чтобы сработали напоминания с других устройств.
@pragma('vm:entry-point')
void backgroundMain() {
  Workmanager().executeTask((_, _) async {
    final store = await Store.open();
    if (!store.signedIn) return true;
    await store.sync();
    // Открытое приложение успело записать свои правки — его версия важнее.
    if (await store.changedOnDisk()) return true;
    await store.save();
    final reminders = Reminders(store);
    await reminders.init(background: true);
    await reminders.refresh();
    return true;
  });
}

Future<void> startBackgroundSync() async {
  await Workmanager().initialize(backgroundMain);
  await Workmanager().registerPeriodicTask('sync', 'sync',
      frequency: const Duration(minutes: 15),
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep);
}

/// Windows: значок в области уведомлений; закрытие окна прячет его, а не завершает программу.
class Desktop with TrayListener, WindowListener {
  Desktop(this.store);
  final Store store;

  static const _runKey = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';

  Future<void> init() async {
    await windowManager.ensureInitialized();
    await windowManager.setMinimumSize(const Size(380, 500));
    await windowManager.setPreventClose(true);
    windowManager.addListener(this);
    trayManager.addListener(this);
    await trayManager.setIcon('assets/tray.ico');
    await trayManager.setToolTip('RunLeo');
    await trayManager.setContextMenu(Menu(items: [
      MenuItem(key: 'open', label: 'Открыть RunLeo'),
      MenuItem.separator(),
      MenuItem(key: 'quit', label: 'Выход'),
    ]));
  }

  Future<void> show() async {
    await windowManager.show();
    await windowManager.focus();
  }

  @override
  void onWindowClose() async {
    await store.save();
    await windowManager.hide();
  }

  @override
  void onWindowFocus() => store.sync();

  @override
  void onTrayIconMouseDown() => show();

  @override
  void onTrayIconRightMouseDown() => trayManager.popUpContextMenu();

  @override
  void onTrayMenuItemClick(MenuItem menuItem) async {
    if (menuItem.key == 'open') await show();
    if (menuItem.key == 'quit') {
      await store.save();
      await trayManager.destroy();
      exit(0);
    }
  }

  static Future<bool> autostart() async =>
      (await Process.run('reg', ['query', _runKey, '/v', 'RunLeo'])).exitCode == 0;

  static Future<void> setAutostart(bool on) => Process.run(
      'reg',
      on
          ? ['add', _runKey, '/v', 'RunLeo', '/t', 'REG_SZ', '/d', '"${Platform.resolvedExecutable}" --minimized', '/f']
          : ['delete', _runKey, '/v', 'RunLeo', '/f']);
}

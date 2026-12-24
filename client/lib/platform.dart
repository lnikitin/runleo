import 'dart:io';
import 'dart:ui' show Size;

import 'package:tray_manager/legacy.dart';
import 'package:window_manager/legacy.dart';
import 'package:workmanager/workmanager.dart';

import 'i18n.dart';
import 'reminders.dart';
import 'store.dart';

/// Android: pulls changes every 15 minutes so that reminders set on other devices fire.
@pragma('vm:entry-point')
void backgroundMain() {
  Workmanager().executeTask((_, _) async {
    final store = await Store.open();
    print('RLDBG bgmain signedIn=${store.signedIn} tasks=${store.tasks.length}');
    if (!store.signedIn) return true;
    await store.sync();
    // The open app has saved its own edits in the meantime, so its version wins.
    final ch = await store.changedOnDisk();
    print('RLDBG bgmain changed=$ch');
    if (ch) return true;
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

/// Windows: tray icon; closing the window hides it instead of quitting the app.
class Desktop with TrayListener, WindowListener {
  Desktop(this.store);
  final Store store;
  String? _menuLanguage;

  static const _runKey = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';

  Future<void> init() async {
    await windowManager.ensureInitialized();
    await windowManager.setMinimumSize(const Size(380, 500));
    await windowManager.setPreventClose(true);
    windowManager.addListener(this);
    trayManager.addListener(this);
    await trayManager.setIcon('assets/tray.ico');
    await trayManager.setToolTip('RunLeo');
    await _updateMenu();
    store.addListener(_updateMenu);
  }

  /// Rebuilds the tray menu when the interface language changes.
  Future<void> _updateMenu() async {
    if (_menuLanguage == language) return;
    _menuLanguage = language;
    await trayManager.setContextMenu(Menu(items: [
      MenuItem(key: 'open', label: tr('Open RunLeo')),
      MenuItem.separator(),
      MenuItem(key: 'quit', label: tr('Quit')),
    ]));
  }

  Future<void> show() => focus();

  static Future<void> focus() async {
    if (!Platform.isWindows) return;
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

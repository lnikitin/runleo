import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;

import 'i18n.dart';
import 'store.dart';

/// Reminders. On Android the system shows them on schedule, even when the app is closed.
/// On Windows the app itself shows them while it stays in the tray.
class Reminders {
  Reminders(this.store, {this.onOpen});

  final Store store;
  final void Function(String taskId)? onOpen;
  final _plugin = FlutterLocalNotificationsPlugin();
  final Map<int, int> _scheduled = {};

  /// Android 14+: false until the user allows reminders at the exact time. Without it the system may delay them.
  static final exactAllowed = ValueNotifier<bool>(true);
  bool _bg = false;
  Timer? _timer;
  bool _ready = false, _busy = false, _repeat = false;

  NotificationDetails get _details => NotificationDetails(
    android: AndroidNotificationDetails('reminders', tr('Reminders'),
        channelDescription: tr('Task reminders'),
        importance: Importance.max,
        priority: Priority.high,
        category: AndroidNotificationCategory.reminder),
  );

  /// Stable 31-bit notification id for a task.
  static int idFor(String taskId) {
    var h = 0x811c9dc5;
    for (final c in taskId.codeUnits) {
      h = ((h ^ c) * 0x01000193) & 0xffffffff;
    }
    return h & 0x7fffffff;
  }

  Future<void> init({bool background = false}) async {
    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('ic_notification'),
        windows: WindowsInitializationSettings(
            appName: 'RunLeo', appUserModelId: 'LNikitin.RunLeo', guid: '5a1c8a52-9c0e-4a0c-8f43-7d6c2b1f9e30'),
      ),
      onDidReceiveNotificationResponse: (r) => _open(r.payload),
    );
    _bg = background;
    _ready = true;
    if (background) return;
    if (Platform.isAndroid) {
      final launch = await _plugin.getNotificationAppLaunchDetails();
      if (launch?.didNotificationLaunchApp ?? false) _open(launch!.notificationResponse?.payload);
    }
    store.addListener(_changed);
    _changed();
  }

  void _open(String? id) {
    if (id != null && id.isNotEmpty) onOpen?.call(id);
  }

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  Future<void> requestPermission() async => _android?.requestNotificationsPermission();

  /// Opens the system page where the user allows exact reminders.
  Future<void> requestExactTime() async {
    await _android?.requestExactAlarmsPermission();
    await refresh();
  }

  void _changed() {
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 700), refresh);
  }

  Future<void> refresh() async {
    if (!_ready) return;
    if (_busy) {
      _repeat = true;
      return;
    }
    _busy = true;
    try {
      Platform.isAndroid ? await _refreshAndroid() : await _refreshDesktop();
    } catch (e) {
      store.settings['reminder_error'] = '$e';
      debugPrint('RLDBG error $e');
      // A notification failure must not get in the way of the list.
    } finally {
      _busy = false;
      if (_repeat) {
        _repeat = false;
        _changed();
      }
    }
  }

  Iterable<Task> get _active => store.tasks.where((t) => !t.done && t.reminder != null);

  Future<void> _refreshAndroid() async {
    final now = DateTime.now();
    final exact = await _android?.canScheduleExactNotifications() ?? true;
    exactAllowed.value = exact;
    debugPrint('RLDBG refresh bg=$_bg exact=$exact tasks=${store.tasks.length} active=${_active.length}');
    final wanted = _active.where((t) => t.reminder!.isAfter(now)).toList()
      ..sort((a, b) => a.reminder!.compareTo(b.reminder!));
    final next = {for (final t in wanted.take(200)) idFor(t.id): t};
    // A reminder that is due right now may still be on its way to the screen. Cancelling it here would lose it.
    final firing = {
      for (final t in _active)
        if (!t.reminder!.isAfter(now) && now.difference(t.reminder!) < const Duration(minutes: 10)) idFor(t.id)
    };
    for (final p in await _plugin.pendingNotificationRequests()) {
      if (!next.containsKey(p.id) && !firing.contains(p.id)) debugPrint('RLDBG cancel bg=$_bg ${p.id}');
      if (!next.containsKey(p.id) && !firing.contains(p.id)) await _plugin.cancel(id: p.id);
    }
    for (final e in next.entries) {
      final t = e.value;
      final key = Object.hash(t.reminder, t.title, exact);
      if (_scheduled[e.key] == key) continue;
      await _plugin.zonedSchedule(
        id: e.key,
        title: t.title,
        body: store.list(t.listId)?.name,
        payload: t.id,
        scheduledDate: tz.TZDateTime.from(t.reminder!, tz.UTC),
        notificationDetails: _details,
        androidScheduleMode: exact ? AndroidScheduleMode.exactAllowWhileIdle : AndroidScheduleMode.inexactAllowWhileIdle,
      );
      _scheduled[e.key] = key;
      debugPrint('RLDBG scheduled bg=$_bg ${e.key}');
    }
    _scheduled.removeWhere((id, _) => !next.containsKey(id));
  }

  Future<void> _refreshDesktop() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final since = store.settings['reminders_until'] as int? ?? now;
    var changed = store.settings['reminders_until'] == null;
    var nearest = now + const Duration(minutes: 1).inMilliseconds;
    for (final t in _active) {
      final at = t.reminder!.millisecondsSinceEpoch;
      if (at > since && at <= now) {
        changed = true;
        try {
          await _plugin.show(
              id: idFor(t.id),
              title: t.title,
              body: store.list(t.listId)?.name,
              payload: t.id,
              notificationDetails: _details);
          store.settings.remove('reminder_error');
        } catch (e) {
          store.settings['reminder_error'] = '$e'; // visible in the data file when troubleshooting
        }
      } else if (at > now && at < nearest) {
        nearest = at;
      }
    }
    store.settings['reminders_until'] = now;
    if (changed) await store.save();
    // At least once a minute: timers can lag after the computer wakes from sleep.
    _timer?.cancel();
    _timer = Timer(Duration(milliseconds: nearest - now + 50), refresh);
  }

  Future<void> dismiss(String taskId) async {
    if (_ready && Platform.isAndroid) await _plugin.cancel(id: idFor(taskId));
  }
}

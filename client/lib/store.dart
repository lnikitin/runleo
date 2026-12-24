import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'i18n.dart';
import 'recurrence.dart';

typedef Json = Map<String, dynamic>;

const tables = ['groups', 'lists', 'tasks', 'steps', 'views'];
const _uuid = Uuid();
const _nextNs = 'b3c1a7de-52a4-4c0e-8a52-3f7f5a0c9e14';

abstract class Entity {
  Entity(this.m);
  final Json m;
  String get id => m['id'] as String;
  double get position => (m['position'] as num? ?? 0).toDouble();
  int get createdAt => (m['created_at'] as num? ?? 0).toInt();
  bool flag(String k) => m[k] == true;
}

class Group extends Entity {
  Group(super.m);
  String get name => m['name'] as String? ?? '';
}

class TaskList extends Entity {
  TaskList(super.m);

  /// The default list cannot be renamed, so its name follows the interface language.
  String get name => isDefault ? tr('Tasks') : m['name'] as String? ?? '';
  String? get groupId => m['group_id'] as String?;
  String? get color => m['color'] as String?;
  String? get sortBy => m['sort_by'] as String?;
  bool get showCompleted => m['show_completed'] != false;
  bool get isDefault => flag('is_default');
}

class Task extends Entity {
  Task(super.m);
  String get listId => m['list_id'] as String;
  String get title => m['title'] as String? ?? '';
  String get note => m['note'] as String? ?? '';
  bool get done => flag('is_completed');
  int get completedAt => (m['completed_at'] as num? ?? 0).toInt();
  bool get important => flag('is_important');
  String? get myDay => m['my_day'] as String?;
  DateTime? get due => m['due_date'] == null ? null : parseDate(m['due_date'] as String);
  DateTime? get reminder =>
      m['reminder_at'] == null ? null : DateTime.fromMillisecondsSinceEpoch((m['reminder_at'] as num).toInt());
  Recurrence? get recurrence => Recurrence.parse(m['recurrence'] as String?);
}

class TaskStep extends Entity {
  TaskStep(super.m);
  String get taskId => m['task_id'] as String;
  String get title => m['title'] as String? ?? '';
  bool get done => flag('is_completed');
}

class ApiException implements Exception {
  ApiException(this.message, [this.status = 0]);
  final String message;
  final int status;
  @override
  String toString() => message;
}

/// Local copy of the data. The app always works with it; the server is only needed for syncing.
class Store extends ChangeNotifier {
  Store(this._file, {http.Client? client}) : _http = client ?? http.Client();

  final File _file;
  final http.Client _http;

  Map<String, Map<String, Json>> _rows = {for (final t in tables) t: {}};
  final Map<String, Set<String>> _dirty = {for (final t in tables) t: {}};
  int _rev = 0;
  String server = '', username = '', token = '';
  Json settings = {};

  bool syncing = false;
  String? syncError;
  DateTime? _stamp;
  Timer? _saveTimer, _syncTimer;
  Future<void> _writing = Future.value();

  bool get signedIn => token.isNotEmpty;
  bool get hasAccount => username.isNotEmpty;
  int get pending => _dirty.values.fold(0, (a, s) => a + s.length);

  static Future<Store> open() async {
    final dir = await getApplicationSupportDirectory();
    final store = Store(File('${dir.path}${Platform.pathSeparator}runleo.json'));
    await store.load();
    return store;
  }

  // ---------- File ----------

  Future<void> load() async {
    setLanguage(settings['lang']);
    for (final f in [_file, File('${_file.path}.bak')]) {
      if (!await f.exists()) continue;
      try {
        final d = jsonDecode(await f.readAsString()) as Json;
        _rows = {
          for (final t in tables) t: {for (final r in d['rows'][t] as List? ?? const []) r['id'] as String: Json.from(r as Map)}
        };
        for (final t in tables) {
          _dirty[t]!
            ..clear()
            ..addAll([for (final id in d['dirty'][t] as List? ?? const []) id as String]);
        }
        _rev = d['rev'] as int;
        server = d['server'] as String;
        username = d['username'] as String;
        token = d['token'] as String;
        settings = Json.from(d['settings'] as Map);
        setLanguage(settings['lang']);
        _stamp = await _file.exists() ? await _file.lastModified() : null;
        return;
      } catch (_) {
        // The file is damaged (a power cut, for example), so try the previous copy.
      }
    }
  }

  /// Another process (Android background sync or the app itself) has changed the file.
  Future<bool> changedOnDisk() async =>
      _stamp != null && (!await _file.exists() || await _file.lastModified() != _stamp);

  Future<void> save() {
    _saveTimer?.cancel();
    _saveTimer = null;
    final text = jsonEncode({
      'rows': {for (final t in tables) t: _rows[t]!.values.toList()},
      'dirty': {for (final t in tables) t: _dirty[t]!.toList()},
      'rev': _rev,
      'server': server,
      'username': username,
      'token': token,
      'settings': settings,
    });
    return _writing = _writing.catchError((_) {}).then((_) async {
      final tmp = File('${_file.path}.tmp');
      await tmp.writeAsString(text, flush: true);
      if (await _file.exists()) await _file.copy('${_file.path}.bak');
      await tmp.rename(_file.path);
      _stamp = await _file.lastModified();
    });
  }

  void _touch() {
    notifyListeners();
    _saveTimer ??= Timer(const Duration(milliseconds: 400), save);
    if (signedIn) {
      _syncTimer?.cancel();
      _syncTimer = Timer(const Duration(milliseconds: 1500), sync);
    }
  }

  void setSetting(String key, Object? value) {
    settings[key] = value;
    if (key == 'lang') setLanguage(value);
    notifyListeners();
    save();
  }

  // ---------- Server ----------

  static String normalizeServer(String s) {
    s = s.trim().replaceAll(RegExp(r'/+$'), '');
    return s.contains('://') ? s : 'https://$s';
  }

  Future<Json> _post(String base, String path, Json body, {String auth = ''}) async {
    final http.Response r;
    try {
      r = await _http
          .post(Uri.parse('$base/api/$path'),
              headers: {'Content-Type': 'application/json', if (auth.isNotEmpty) 'Authorization': 'Bearer $auth'},
              body: jsonEncode(body))
          .timeout(const Duration(seconds: 60));
    } catch (_) {
      throw ApiException(tr('Cannot reach the server'));
    }
    Json data = {};
    try {
      data = jsonDecode(utf8.decode(r.bodyBytes)) as Json;
    } catch (_) {
      throw ApiException(tr('There is no RunLeo server at this address'), r.statusCode);
    }
    if (r.statusCode != 200) {
      throw ApiException(
          switch (r.statusCode) {
            401 => switch (path) {
                'login' => tr('Wrong username or password'),
                'oauth/token' => tr('Sign-in failed. Please try again.'),
                _ => tr('Sign-in required'),
              },
            413 => tr('Your account has reached its limit. Delete tasks you no longer need.'),
            429 => path == 'login'
                ? tr('Too many attempts, try again in 15 minutes')
                : tr('Too many requests. Try again later.'),
            _ => tr('Error {0}', [r.statusCode]),
          },
          r.statusCode);
    }
    return data;
  }

  Future<void> login(String address, String user, String password, String device) async {
    final base = normalizeServer(address);
    await _signedIn(base, await _post(base, 'login', {'username': user, 'password': password, 'device_name': device}));
  }

  /// Sign-in methods the server offers besides a password (google, microsoft) and whether it has terms to accept.
  Future<({List<String> providers, bool terms})> authOptions(String address) async {
    final http.Response r;
    try {
      r = await _http.get(Uri.parse('${normalizeServer(address)}/api/auth')).timeout(const Duration(seconds: 20));
    } catch (_) {
      throw ApiException(tr('Cannot reach the server'));
    }
    try {
      final data = jsonDecode(utf8.decode(r.bodyBytes)) as Json;
      // Servers before version 1.1 do not have this address and accept only passwords.
      if (r.statusCode == 404 && data['detail'] == 'Not Found') return (providers: const <String>[], terms: false);
      final terms = data['terms'] == true;
      settings['terms'] = terms;
      return (providers: [for (final p in data['providers'] as List) p as String], terms: terms);
    } catch (_) {
      throw ApiException(tr('There is no RunLeo server at this address'), r.statusCode);
    }
  }

  /// Finishes a Google or Microsoft sign-in with the one-time code from the browser.
  Future<void> exchangeCode(String base, String code, String verifier, String device) async => _signedIn(
      base, await _post(base, 'oauth/token', {'code': code, 'verifier': verifier, 'device_name': device}));

  Future<void> _signedIn(String base, Json r) async {
    if (hasAccount && (r['username'] != username || base != server)) _wipe();
    server = base;
    username = r['username'] as String;
    token = r['token'] as String;
    syncError = null;
    await save();
    notifyListeners();
    await sync();
  }

  Future<void> logout() async {
    final (s, t) = (server, token);
    _wipe();
    await save();
    notifyListeners();
    if (t.isNotEmpty) await _post(s, 'logout', {}, auth: t).then((_) {}, onError: (_) {});
  }

  /// Signs out this and every other device.
  Future<void> logoutEverywhere() async {
    await _post(server, 'logout/all', {}, auth: token);
    _wipe();
    await save();
    notifyListeners();
  }

  /// Deletes the account with all tasks from the server and from this device.
  Future<void> deleteAccount() async {
    await _post(server, 'account/delete', {}, auth: token);
    _wipe();
    await save();
    notifyListeners();
  }

  void _wipe() {
    for (final t in tables) {
      _rows[t]!.clear();
      _dirty[t]!.clear();
    }
    _rev = 0;
    username = token = '';
    syncError = null;
  }

  Future<void> sync() async {
    if (!signedIn || syncing) return;
    _syncTimer?.cancel();
    syncing = true;
    notifyListeners();
    final usedToken = token;
    var again = false;
    try {
      final sent = {
        for (final t in tables)
          t: [
            for (final id in _dirty[t]!)
              if (_rows[t]![id] != null) Json.from(_rows[t]![id]!)
          ]
      };
      final r = await _post(server, 'sync', {'since': _rev, 'changes': sent}, auth: usedToken);
      if (token != usedToken) return; // signed out in the meantime
      for (final t in tables) {
        for (final s in sent[t]!) {
          if (_rows[t]![s['id']]?['updated_at'] == s['updated_at']) _dirty[t]!.remove(s['id']);
        }
        for (final x in r['changes'][t] as List? ?? const []) {
          final row = Json.from(x as Map);
          final id = row['id'] as String;
          final mine = _rows[t]![id];
          if (_dirty[t]!.contains(id) && mine != null && (mine['updated_at'] as int) > (row['updated_at'] as int)) {
            continue;
          }
          _dirty[t]!.remove(id);
          if (row['deleted'] == true) {
            _rows[t]!.remove(id);
          } else {
            _rows[t]![id] = row;
          }
        }
      }
      _rev = r['rev'] as int;
      if (r['reset'] == true) {
        // The server was restored from an old backup: send it everything this device has.
        for (final t in tables) {
          _dirty[t]!.addAll(_rows[t]!.keys);
        }
      }
      again = pending > 0;
      syncError = null;
      _saveTimer ??= Timer(const Duration(milliseconds: 400), save);
    } on ApiException catch (e) {
      if (e.status == 401 && token == usedToken) token = '';
      syncError = e.message;
    } finally {
      syncing = false;
      notifyListeners();
    }
    if (again) _syncTimer = Timer(const Duration(milliseconds: 500), sync);
  }

  // ---------- Reading ----------

  Iterable<Json> _live(String t) => _rows[t]!.values.where((r) => r['deleted'] != true);
  static int _byPosition(Entity a, Entity b) {
    final c = a.position.compareTo(b.position);
    return c != 0 ? c : a.id.compareTo(b.id);
  }

  List<Group> get groups => _live('groups').map(Group.new).toList()..sort(_byPosition);
  List<TaskList> get lists => _live('lists').map(TaskList.new).toList()..sort(_byPosition);
  List<Task> get tasks => _live('tasks').map(Task.new).toList()..sort(_byPosition);
  List<TaskStep> stepsOf(String taskId) =>
      _live('steps').where((s) => s['task_id'] == taskId).map(TaskStep.new).toList()..sort(_byPosition);

  /// All steps grouped by task, collected in one pass for the lists.
  Map<String, List<TaskStep>> get stepsByTask {
    final out = <String, List<TaskStep>>{};
    for (final s in _live('steps')) {
      (out[s['task_id'] as String] ??= []).add(TaskStep(s));
    }
    return out;
  }

  Json? _get(String t, String id) {
    final r = _rows[t]![id];
    return r == null || r['deleted'] == true ? null : r;
  }

  Task? task(String id) => _get('tasks', id) == null ? null : Task(_get('tasks', id)!);
  TaskList? list(String id) => _get('lists', id) == null ? null : TaskList(_get('lists', id)!);
  TaskList? get defaultList => lists.where((l) => l.isDefault).firstOrNull;

  /// My Day, Important and the other built-in views get the same id on every device.
  String _viewId(String kind) => _uuid.v5(_nextNs, '${defaultList?.id}/$kind');
  String? viewColor(String kind) => _get('views', _viewId(kind))?['color'] as String?;

  // ---------- Editing ----------

  void setViewColor(String kind, String? color) {
    _write('views', _viewId(kind), {'kind': kind, 'color': color, 'deleted': false});
    _touch();
  }

  void _write(String t, String id, Json fields) {
    final old = _rows[t]![id];
    final now = DateTime.now().millisecondsSinceEpoch;
    final before = old?['updated_at'] as int? ?? 0;
    // A new edit is always later than the previous one, even if the device clock is behind.
    _rows[t]![id] = {...?old, ...fields, 'id': id, 'updated_at': now > before ? now : before + 1};
    _dirty[t]!.add(id);
  }

  void edit(String table, String id, Json fields) {
    if (_get(table, id) == null) return;
    _write(table, id, fields);
    _touch();
  }

  double _top(Iterable<Entity> xs) => xs.fold<double>(1, (m, e) => e.position < m ? e.position : m) - 1;
  double _bottom(Iterable<Entity> xs) => xs.fold<double>(0, (m, e) => e.position > m ? e.position : m) + 1;

  String _add(String table, Json fields) {
    final id = _uuid.v4();
    _write(table, id, {'created_at': DateTime.now().millisecondsSinceEpoch, 'deleted': false, ...fields});
    _touch();
    return id;
  }

  String addGroup(String name) => _add('groups', {'name': name, 'position': _bottom(groups)});

  String addList(String name, {String? groupId}) =>
      _add('lists', {'name': name, 'group_id': groupId, 'position': _bottom(lists), 'show_completed': true});

  String addTask(String title,
      {String? listId, bool important = false, bool myDay = false, DateTime? due, DateTime? reminder, Recurrence? rule}) {
    if (rule != null) due ??= dayOf(DateTime.now());
    return _add('tasks', {
      'list_id': listId ?? defaultList!.id,
      'title': title,
      'note': '',
      'is_completed': false,
      'is_important': important,
      'my_day': myDay ? isoDate(DateTime.now()) : null,
      'due_date': due == null ? null : isoDate(due),
      'reminder_at': reminder?.millisecondsSinceEpoch,
      'recurrence': rule?.anchored(due!).encode(),
      'position': _top(tasks),
    });
  }

  String addStep(String taskId, String title) =>
      _add('steps', {'task_id': taskId, 'title': title, 'is_completed': false, 'position': _bottom(stepsOf(taskId))});

  void setRecurrence(Task t, Recurrence? rule) {
    final due = t.due ?? dayOf(DateTime.now());
    edit('tasks', t.id, {
      'recurrence': rule?.anchored(due).encode(),
      if (rule != null) 'due_date': isoDate(due),
    });
  }

  void setDue(Task t, DateTime? due) {
    final r = t.recurrence;
    edit('tasks', t.id, {
      'due_date': due == null ? null : isoDate(due),
      // No recurrence without a due date; a new due date supplies the day of the month.
      'recurrence': due == null || r == null
          ? null
          : Recurrence(r.freq, interval: r.interval, days: r.days).anchored(due).encode(),
    });
  }

  void setDone(Task t, bool done, {DateTime? now}) {
    now ??= DateTime.now();
    final rule = t.recurrence;
    _write('tasks', t.id, {
      'is_completed': done,
      'completed_at': done ? now.millisecondsSinceEpoch : null,
      if (done && rule != null) 'recurrence': null,
    });
    if (done && rule != null) {
      final due = t.due ?? dayOf(now);
      final next = rule.next(due, now);
      // Same id on every device: completing the task twice offline creates no duplicate.
      final id = _uuid.v5(_nextNs, '${t.id}/${isoDate(next)}');
      if (!_rows['tasks']!.containsKey(id)) {
        final reminder = t.reminder;
        _write('tasks', id, {
          ...t.m,
          'is_completed': false,
          'completed_at': null,
          'my_day': null,
          'due_date': isoDate(next),
          'reminder_at': reminder == null ? null : addDays(reminder, daysBetween(due, next)).millisecondsSinceEpoch,
          'recurrence': rule.anchored(due).encode(),
          'created_at': now.millisecondsSinceEpoch,
        });
        for (final s in stepsOf(t.id)) {
          _write('steps', _uuid.v5(_nextNs, '$id/${s.id}'), {...s.m, 'task_id': id, 'is_completed': false});
        }
      }
    }
    _touch();
  }

  void deleteTask(String id) => edit('tasks', id, {'deleted': true});

  void restoreTask(Task t) {
    _write('tasks', t.id, {...t.m, 'deleted': false});
    _touch();
  }

  void deleteList(String id) {
    for (final t in tasks.where((t) => t.listId == id)) {
      _write('tasks', t.id, {'deleted': true});
    }
    edit('lists', id, {'deleted': true});
  }

  void deleteGroup(String id) {
    for (final l in lists.where((l) => l.groupId == id)) {
      _write('lists', l.id, {'group_id': null});
    }
    edit('groups', id, {'deleted': true});
  }

  /// Moves item [index] to position [to] in the displayed order.
  void reorder(String table, List<Entity> shown, int index, int to) {
    final ordered = [...shown];
    ordered.insert(to, ordered.removeAt(index));
    final prev = to > 0 ? ordered[to - 1].position : null;
    final next = to + 1 < ordered.length ? ordered[to + 1].position : null;
    if (prev != null && next != null && next - prev < 1e-6) {
      for (var i = 0; i < ordered.length; i++) {
        _write(table, ordered[i].id, {'position': i.toDouble()});
      }
    } else {
      final p = prev == null ? (next ?? 0) - 1 : (next == null ? prev + 1 : (prev + next) / 2);
      _write(table, ordered[to].id, {'position': p});
    }
    _touch();
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _syncTimer?.cancel();
    _http.close();
    super.dispose();
  }
}

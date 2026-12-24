import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:runleo/i18n.dart';
import 'package:runleo/recurrence.dart';
import 'package:runleo/sso.dart';
import 'package:runleo/store.dart';
import 'package:runleo/ui/app.dart';
import 'package:runleo/ui/common.dart';
import 'package:runleo/ui/themes.dart';

/// Simplified server that follows the same rules as the real one.
class FakeServer {
  final rows = {for (final t in tables) t: <String, Json>{}};
  final revs = <String, int>{};
  int rev = 1;
  bool offline = false;
  List<String> providers = ['google', 'microsoft'];
  bool terms = false;
  final calls = <String>[];
  FakeServer() {
    rows['lists']!['d'] = {'id': 'd', 'name': 'Задачи', 'is_default': true, 'updated_at': 1, 'position': 0, 'deleted': false};
    revs['lists/d'] = 1;
  }
  http.Client get client => MockClient((r) async {
        if (offline) throw const SocketException('offline');
        Object out = {};
        calls.add(r.url.path);
        if (r.url.path.endsWith('auth')) return http.Response(jsonEncode({'providers': providers, 'terms': terms}), 200);
        final b = jsonDecode(r.body) as Json;
        if (r.url.path.endsWith('login')) out = {'token': 't', 'username': b['username']};
        if (r.url.path.endsWith('sync')) {
          for (final t in tables) {
            for (final x in b['changes'][t] as List) {
              final id = x['id'] as String;
              if ((rows[t]![id]?['updated_at'] as int? ?? -1) >= (x['updated_at'] as int)) continue;
              rows[t]![id] = Json.from(x as Map);
              revs['$t/$id'] = ++rev;
            }
          }
          out = {
            'rev': rev,
            'reset': false,
            'changes': {
              for (final t in tables)
                t: [for (final e in rows[t]!.entries) if (revs['$t/${e.key}']! > (b['since'] as int)) e.value]
            }
          };
        }
        return http.Response.bytes(utf8.encode(jsonEncode(out)), 200);
      });
}

/// The first frame starts the animation, the second one finishes it.
Future<void> settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(seconds: 1));
  await t.pump();
}

int _n = 0;
Future<Store> device(FakeServer s) async {
  final f = File('${Directory.systemTemp.createTempSync().path}/d${_n++}.json');
  final store = Store(f, client: s.client);
  await store.login('http://x', 'lev', 'p', 'test');
  return store;
}

void main() {
  setUpAll(() async => initializeDateFormatting());

  test('recurrence', () {
    final today = DateTime(2026, 1, 1);
    DateTime n(Recurrence r, DateTime d) => r.next(d, today);
    const m = Recurrence('monthly', day: 31);
    expect(n(m, DateTime(2026, 1, 31)), DateTime(2026, 2, 28));
    expect(n(m, DateTime(2026, 2, 28)), DateTime(2026, 3, 31));
    expect(n(const Recurrence('yearly', day: 29), DateTime(2028, 2, 29)), DateTime(2029, 2, 28));
    const wd = Recurrence('weekly', days: [1, 2, 3, 4, 5]);
    expect(n(wd, DateTime(2026, 1, 2)), DateTime(2026, 1, 5)); // Friday → Monday
    expect(n(const Recurrence('weekly', interval: 2, days: [1]), DateTime(2026, 1, 5)), DateTime(2026, 1, 19));
    expect(n(const Recurrence('daily'), DateTime(2025, 6, 1)), today); // overdue: no earlier than today
  });

  test('every interface text is translated', () {
    final used = <String>{};
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (f.path.endsWith('i18n.dart')) continue;
      final source = f.readAsStringSync();
      expect(source, isNot(matches(RegExp("[А-Яа-яЁё]"))), reason: f.path);
      used.addAll(RegExp(r"\btr\(\s*'([^']*)'").allMatches(source).map((m) => m[1]!));
    }
    expect(used, isNotEmpty);
    used.addAll(listThemes.values.map((x) => x.name));
    expect(used.difference(translations.keys.toSet()), isEmpty);
    List<String> slots(String s) => RegExp(r'\{\d\}').allMatches(s).map((m) => m[0]!).toList()..sort();
    for (final e in translations.entries) {
      expect(slots(e.value.$1), slots(e.key), reason: e.key);
      expect(slots(e.value.$2), slots(e.key), reason: e.key);
    }
  });

  test('themes of lists and built-in views reach other devices', () async {
    final server = FakeServer();
    final a = await device(server), b = await device(server);
    a.setViewColor('myday', 'uzbekistan');
    await Future<void>.delayed(const Duration(milliseconds: 5));
    b.setViewColor('myday', 'russia'); // the same row on both devices, the later choice wins
    final list = a.addList('Дом');
    a.edit('lists', list, {'color': 'light_blue'});
    await a.sync();
    await b.sync();
    await a.sync();
    expect(a.viewColor('myday'), 'russia');
    expect(b.viewColor('myday'), 'russia');
    expect(b.viewColor('planned'), isNull);
    expect(b.list(list)!.color, 'light_blue');
    a.setViewColor('myday', null);
    await a.sync();
    await b.sync();
    expect(b.viewColor('myday'), isNull);
    expect(server.rows['views'], hasLength(1));
  });

  test('data of a version without themes is kept', () async {
    final file = File('${Directory.systemTemp.createTempSync().path}/old.json');
    final old = Store(file, client: FakeServer().client);
    await old.login('http://x', 'lev', 'p', 'test');
    old.addTask('Старая задача');
    await old.save();
    final data = jsonDecode(file.readAsStringSync()) as Json;
    (data['rows'] as Map).remove('views');
    (data['dirty'] as Map).remove('views');
    file.writeAsStringSync(jsonEncode(data));
    final s = Store(file, client: FakeServer().client);
    await s.load();
    expect(s.tasks.single.title, 'Старая задача');
    expect(s.pending, 1);
  });

  test('sync between devices and offline work', () async {
    final server = FakeServer();
    final a = await device(server), b = await device(server);
    server.offline = true;
    final id = a.addTask('Купить билеты');
    a.addStep(id, 'Паспорт');
    await a.sync();
    expect(a.syncError, isNotNull);
    expect(a.pending, 2);
    server.offline = false;
    await a.sync();
    await b.sync();
    expect(a.pending, 0);
    expect(b.task(id)!.title, 'Купить билеты');
    expect(b.stepsOf(id).single.title, 'Паспорт');
    b.deleteTask(id);
    await b.sync();
    await a.sync();
    expect(a.task(id), isNull);
    a.dispose();
    b.dispose();
  });

  test('recurring task completed on two devices creates one next task', () async {
    final server = FakeServer();
    final a = await device(server), b = await device(server);
    final now = DateTime(2026, 3, 1, 12);
    final id = a.addTask('Аренда', due: DateTime(2026, 3, 1), reminder: DateTime(2026, 3, 1, 9), rule: const Recurrence('monthly'));
    await a.sync();
    await b.sync();
    a.setDone(a.task(id)!, true, now: now);
    b.setDone(b.task(id)!, true, now: now);
    await a.sync();
    await b.sync();
    await a.sync();
    for (final s in [a, b]) {
      final open = s.tasks.where((t) => !t.done).single;
      expect(open.due, DateTime(2026, 4, 1));
      expect(open.reminder, DateTime(2026, 4, 1, 9));
    }
    a.dispose();
    b.dispose();
  });

  test('sync with the real server', () async {
    HttpOverrides.global = null; // the Flutter test environment blocks the network
    final url = Platform.environment['RUNLEO_TEST_SERVER']!;
    Future<Store> real() async {
      final s = Store(File('${Directory.systemTemp.createTempSync().path}/r.json'), client: http.Client());
      await s.login(url, 'test', 'test-password', 'test');
      expect(s.syncError, isNull);
      return s;
    }

    final a = await real(), b = await real();
    final list = a.addList('Дом');
    final id = a.addTask('Кран', listId: list, due: DateTime(2026, 5, 1), rule: const Recurrence('monthly'));
    a.addStep(id, 'Купить прокладку');
    a.reorder('lists', a.lists, 0, 1);
    await a.sync();
    expect(a.syncError, isNull);
    expect(a.pending, 0);
    await b.sync();
    expect(b.list(list)!.name, 'Дом');
    expect(b.task(id)!.recurrence!.day, 1);
    expect(b.stepsOf(id).single.title, 'Купить прокладку');
    b.deleteList(list);
    await b.sync();
    await a.sync();
    expect(a.list(list), isNull);
    expect(a.task(id), isNull);
    await expectLater(a.login(url, 'test', 'wrong', 'x'), throwsA(isA<ApiException>()));
    a.dispose();
    b.dispose();
  }, skip: Platform.environment['RUNLEO_TEST_SERVER'] == null);

  test('Google sign-in through a browser and the real server', () async {
    HttpOverrides.global = null;
    final url = Platform.environment['RUNLEO_TEST_SSO_SERVER']!;
    final s = Store(File('${Directory.systemTemp.createTempSync().path}/o.json'), client: http.Client());
    expect((await s.authOptions(url)).providers, ['google']);
    String? page;
    // Stands in for the browser: follows redirects and keeps cookies.
    Future<bool> browser(Uri uri) async {
      () async {
        final client = HttpClient();
        final cookies = <Cookie>[];
        for (var i = 0; i < 6; i++) {
          final request = await client.getUrl(uri)
            ..followRedirects = false
            ..cookies.addAll(cookies);
          final r = await request.close();
          cookies.addAll(r.cookies.where((c) => c.value.isNotEmpty));
          page = await utf8.decodeStream(r);
          if (r.statusCode != 302 && r.statusCode != 307) break;
          uri = uri.resolve(r.headers.value('location')!);
        }
        client.close();
      }();
      return true;
    }

    expect(await Sso(s, openBrowser: browser).signIn(url, 'google'), isTrue);
    expect(s.username, 'anna@example.com');
    expect(s.syncError, isNull);
    expect(s.defaultList, isNotNull);
    expect(page, contains('RunLeo'));

    final cancelled = Sso(s, openBrowser: (_) async => true);
    final result = cancelled.signIn(url, 'google');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await cancelled.cancel();
    expect(await result, isFalse);
    await s.deleteAccount();
    expect(s.hasAccount, isFalse);
    expect(s.tasks, isEmpty);
    s.dispose();
  }, skip: Platform.environment['RUNLEO_TEST_SSO_SERVER'] == null);

  test('data survives a restart and a damaged file', () async {
    final f = File('${Directory.systemTemp.createTempSync().path}/s.json');
    final a = Store(f, client: FakeServer().client);
    await a.login('x', 'lev', 'p', 'test');
    final id = a.addTask('Задача');
    await a.save();
    await a.save();
    f.writeAsStringSync('{"rows"');
    final b = Store(f);
    await b.load();
    expect(b.task(id)!.title, 'Задача');
    expect(b.pending, 1);
    expect(b.server, 'https://x');
    a.dispose();
    b.dispose();
  });

  group('ui', () {
    setUpAll(() async {
      final root = Platform.environment['FLUTTER_ROOT'];
      for (final (family, file) in [('Roboto', 'Roboto-Regular.ttf'), ('MaterialIcons', 'MaterialIcons-Regular.otf')]) {
        final f = File('$root/bin/cache/artifacts/material_fonts/$file');
        if (f.existsSync()) {
          await (FontLoader(family)..addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())))).load();
        }
      }
    });

    Future<Store> seeded(WidgetTester t) async => (await t.runAsync(() async {
          final s = await device(FakeServer());
          s.setSetting('lang', 'ru');
          final g = s.addGroup('Личное');
          final home = s.addList('Дом', groupId: g);
          s.addList('Поездка в Ташкент');
          final now = dayOf(DateTime.now());
          s.addTask('Оплатить аренду', listId: home, due: addDays(now, -1), rule: const Recurrence('monthly'), myDay: true);
          final id = s.addTask('Подготовить презентацию', important: true, myDay: true, due: now);
          s.addStep(id, 'Собрать цифры');
          s.addStep(id, 'Согласовать структуру');
          s.edit('steps', s.stepsOf(id).first.id, {'is_completed': true});
          s.edit('tasks', id, {'note': 'Показать в понедельник'});
          final d = s.addTask('Записаться к врачу', myDay: true);
          s.setDone(s.task(d)!, true);
          await s.sync();
          return s;
        }))!;

    Future<void> pump(WidgetTester t, Store s, Size size) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(RepaintBoundary(child: RunLeoApp(store: s)));
      await settle(t);
    }

    /// Pictures are decoded outside the test clock.
    Future<void> pictures(WidgetTester t) async {
      await t.runAsync(() async {
        for (final e in find.byType(Image).evaluate().toList()) {
          await precacheImage((e.widget as Image).image, e);
        }
      });
      await settle(t);
    }

    Future<void> shot(String name) async {
      if (Platform.environment['SHOTS'] == null) return;
      await expectLater(find.byType(RunLeoApp), matchesGoldenFile('shots/$name.png'));
    }

    Future<void> finish(WidgetTester t, Store s) async {
      await t.pumpWidget(const SizedBox());
      s.dispose();
    }

    testWidgets('Windows', (t) async {
      final s = await seeded(t);
      await pump(t, s, const Size(1280, 760));
      await t.tap(find.text('Подготовить презентацию'));
      await settle(t);
      expect(find.text('Показать в понедельник'), findsOneWidget);
      await shot('desktop');
      await t.enterText(find.widgetWithText(TextField, 'Добавить задачу'), 'Новая задача');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await settle(t);
      expect(s.tasks.any((x) => x.title == 'Новая задача' && x.myDay != null), isTrue);
      for (final v in ['Важно', 'Запланировано', 'Все', 'Завершённые', 'Дом', 'Задачи']) {
        await t.tap(find.text(v).first);
        await settle(t);
        expect(t.takeException(), isNull, reason: v);
        if (v == 'Запланировано') await shot('planned');
      }
      s.setSetting('theme', 'dark');
      for (var i = 0; i < 4; i++) {
        await settle(t); // the theme and nested text styles animate one after another
      }
      final title = t.renderObject<RenderParagraph>(find.text('Новая задача'));
      expect(title.text.style!.color!.computeLuminance(), greaterThan(.5));
      await shot('dark');
      await finish(t, s);
    });

    testWidgets('phone', (t) async {
      final s = await seeded(t);
      await pump(t, s, const Size(390, 800));
      await shot('phone_menu');
      await t.tap(find.text('Мой день'));
      await settle(t);
      await shot('phone_list');
      await t.tap(find.text('Подготовить презентацию'));
      await settle(t);
      await shot('phone_task');
      await t.tap(find.text('Повтор'));
      await settle(t);
      await t.tap(find.text('Еженедельно'));
      await settle(t);
      expect(s.tasks.firstWhere((x) => x.title == 'Подготовить презентацию').recurrence!.freq, 'weekly');
      await finish(t, s);
    });

    testWidgets('themes', (t) async {
      final s = await seeded(t);
      await pump(t, s, const Size(390, 800));
      await t.tap(find.text('Мой день'));
      await settle(t);
      await t.tap(find.byTooltip('Тема'));
      await settle(t);
      await pictures(t);
      expect(find.text('Тема для «Мой день»'), findsOneWidget);
      await t.tap(find.byTooltip('Филиппины'));
      await settle(t);
      await pictures(t);
      expect(s.viewColor('myday'), 'philippines');
      await shot('theme_picker');
      Navigator.of(t.element(find.text('Картинки'))).pop();
      await settle(t);
      final drawn = [for (final e in listThemes.entries) if (e.value.picture != null) e.key];
      expect(drawn, hasLength(10));
      for (final key in [...drawn, 'light_teal']) {
        s.setViewColor('myday', key);
        await settle(t);
        await pictures(t);
        expect(t.takeException(), isNull, reason: key);
        await shot('theme_$key');
      }
      s.setSetting('theme', 'dark');
      for (final key in ['russia', 'light_teal']) {
        s.setViewColor('myday', key);
        for (var i = 0; i < 4; i++) {
          await settle(t);
        }
        await pictures(t);
        await shot('theme_${key}_dark');
      }
      s.setSetting('theme', 'light');
      // The panel opens at the chosen picture, even a far one.
      s.setViewColor('myday', 'desert');
      await settle(t);
      await t.tap(find.byTooltip('Тема'));
      await settle(t);
      await pictures(t);
      expect(t.getRect(find.byTooltip('Пустыня')).right, lessThanOrEqualTo(390));
      await shot('theme_picker_far');
      Navigator.of(t.element(find.text('Картинки'))).pop();
      await settle(t);
      t.view.physicalSize = const Size(1280, 760);
      await settle(t);
      for (final key in drawn) {
        s.setViewColor('myday', key);
        await settle(t);
        await pictures(t);
        expect(t.takeException(), isNull, reason: key);
        await shot('theme_${key}_desktop');
      }
      for (final (key, view) in [('philippines', 'Мой день'), ('uzbekistan', 'Запланировано'), ('russia', 'Важно')]) {
        s.setViewColor({'Мой день': 'myday', 'Запланировано': 'planned', 'Важно': 'important'}[view]!, key);
        await t.tap(find.text(view).first);
        await settle(t);
        await pictures(t);
        expect(t.takeException(), isNull, reason: key);
      }
      for (final x in s.tasks.toList()) {
        s.edit('tasks', x.id, {'is_important': false});
      }
      await settle(t);
      await shot('theme_empty_desktop');
      await t.tap(find.text('Дом'));
      await settle(t);
      await t.tap(find.byTooltip('Параметры списка'));
      await settle(t);
      await t.tap(find.text('Тема'));
      await settle(t);
      await pictures(t);
      for (final e in listThemes.entries) {
        expect(t.getRect(find.byTooltip(tr(e.value.name))).right, lessThan(1280), reason: e.key); // all fit without scrolling
      }
      await t.tap(find.byTooltip('Светло-розовый'));
      await settle(t);
      await shot('theme_picker_desktop');
      expect(s.lists.firstWhere((l) => l.name == 'Дом').color, 'light_pink');
      Navigator.of(t.element(find.text('Картинки'))).pop();
      await settle(t);
      await finish(t, s);
    });

    testWidgets('language is switched in the settings', (t) async {
      final s = await seeded(t);
      await pump(t, s, const Size(390, 800));
      await t.tap(find.byTooltip('Настройки'));
      await settle(t);
      for (final (from, to, title) in [
        ('Русский', 'O‘zbekcha', 'Sozlamalar'),
        ('O‘zbekcha', 'English', 'Settings'),
        ('English', 'Русский', 'Настройки'),
      ]) {
        await t.tap(find.text(from));
        await settle(t);
        await t.tap(find.text(to).last);
        await settle(t);
        expect(find.text(title), findsOneWidget);
        await shot('settings_${s.settings['lang']}');
      }
      expect(s.defaultList!.name, 'Задачи');
      await finish(t, s);
    });

    for (final lang in ['en', 'uz']) {
      for (final (name, size) in [('desktop', const Size(1280, 760)), ('phone', const Size(360, 740))]) {
        testWidgets('$lang $name', (t) async {
          final s = await seeded(t);
          s.setSetting('lang', lang);
          await pump(t, s, size);
          if (name == 'phone') await shot('${lang}_phone_menu');
          for (final view in ['Planned', 'Important', 'All', 'Completed', 'Tasks', 'My Day']) {
            await t.tap(find.text(tr(view)).first);
            await settle(t);
            expect(t.takeException(), isNull, reason: view);
            if (name == 'phone' && view != 'My Day') {
              await t.tap(find.byTooltip(tr('Back')));
              await settle(t);
            }
          }
          await t.tap(find.text('Подготовить презентацию'));
          await settle(t);
          await shot('${lang}_$name');
          await t.tap(find.text(tr('Repeat')));
          await settle(t);
          await shot('${lang}_${name}_repeat');
          await t.tap(find.text(tr('Custom')));
          await settle(t);
          expect(find.text(weekdayShort(1)), findsOneWidget);
          await t.tap(find.text(tr('Cancel')));
          await settle(t);
          await t.tap(find.text(tr('Remind me')));
          await settle(t);
          await t.tap(find.text(tr('Pick a date and time')));
          await settle(t);
          expect(t.takeException(), isNull);
          await finish(t, s);
        });
      }
    }

    testWidgets('public service: sign-in without a server address', (t) async {
      final server = FakeServer()..terms = true;
      final s = Store(File('${Directory.systemTemp.createTempSync().path}/p.json'), client: server.client);
      s.setSetting('lang', 'ru');
      t.view.physicalSize = const Size(360, 740);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(Scope(
          store: s, child: const MaterialApp(home: LoginScreen(defaultServer: 'https://todo.example.com'))));
      await settle(t);
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Войти через Google'), findsOneWidget);
      expect(find.text('Политика конфиденциальности'), findsOneWidget);
      if (Platform.environment['SHOTS'] != null) {
        await expectLater(find.byType(LoginScreen), matchesGoldenFile('shots/login_public.png'));
      }
      await t.tap(find.text('Другой сервер'));
      await settle(t);
      expect(find.byType(TextField), findsOneWidget);
      expect(t.takeException(), isNull);
      await finish(t, s);
    });

    testWidgets('account is deleted from the settings', (t) async {
      final server = FakeServer();
      final s = (await t.runAsync(() async {
        final s = Store(File('${Directory.systemTemp.createTempSync().path}/x.json'), client: server.client);
        await s.login('http://x', 'lev', 'p', 'test');
        s.settings['terms'] = true;
        s.setSetting('lang', 'ru');
        return s;
      }))!;
      await pump(t, s, const Size(390, 800));
      await t.tap(find.byTooltip('Настройки'));
      await settle(t);
      await shot('settings_account');
      await t.tap(find.text('Удалить учётную запись'));
      await settle(t);
      await t.tap(find.text('Отмена'));
      await settle(t);
      expect(s.hasAccount, isTrue);
      await t.tap(find.text('Удалить учётную запись'));
      await settle(t);
      await t.runAsync(() async {
        await t.tap(find.text('Удалить'));
        await Future<void>.delayed(const Duration(milliseconds: 500));
      });
      await settle(t);
      expect(server.calls, contains('/api/account/delete'));
      expect(s.hasAccount, isFalse);
      await finish(t, s);
    });

    for (final lang in ['en', 'ru']) {
      testWidgets('store screenshots $lang', skip: Platform.environment['SHOTS'] == null, (t) async {
        final en = lang == 'en';
        final s = (await t.runAsync(() async {
          final s = await device(FakeServer());
          s.username = 'Alex';
          s.setSetting('lang', lang);
          final now = dayOf(DateTime.now());
          final home = s.addGroup(en ? 'Home' : 'Дом');
          final shopping = s.addList(en ? 'Shopping' : 'Покупки', groupId: home);
          final repairs = s.addList(en ? 'Renovation' : 'Ремонт', groupId: home);
          final trip = s.addList(en ? 'Trip to the sea' : 'Поездка к морю');
          final books = s.addList(en ? 'Books to read' : 'Что почитать');
          s.edit('lists', shopping, {'color': 'orange'});
          s.edit('lists', repairs, {'color': 'grey'});
          s.edit('lists', trip, {'color': 'blue'});
          s.edit('lists', books, {'color': 'purple'});
          s.addTask(en ? 'A history of the lighthouse' : 'История маяков', listId: books);
          s.addTask(en ? 'Choose tiles' : 'Выбрать плитку', listId: repairs, due: addDays(now, 12));
          s.addTask(en ? 'Buy sunscreen' : 'Купить солнцезащитный крем', listId: trip, due: addDays(now, 4));
          s.addTask(en ? 'Print the tickets' : 'Распечатать билеты', listId: trip, due: addDays(now, 1), important: true);
          final d = s.addTask(en ? 'Water the plants' : 'Полить цветы', myDay: true);
          s.setDone(s.task(d)!, true);
          s.addTask(en ? 'Call grandma' : 'Позвонить бабушке', myDay: true, due: now, rule: const Recurrence('weekly'));
          s.addTask(en ? 'Fruit and bread' : 'Фрукты и хлеб', listId: shopping, myDay: true);
          s.addTask(en ? 'Morning run' : 'Утренняя пробежка', myDay: true, due: now, rule: const Recurrence('weekly', days: [1, 3, 5]));
          final id = s.addTask(en ? 'Book a hotel' : 'Забронировать гостиницу',
              listId: trip, myDay: true, important: true, due: now, reminder: DateTime(now.year, now.month, now.day, 23, 30));
          for (final (n, x) in (en
                  ? ['Compare three options', 'Check the reviews', 'Ask about breakfast']
                  : ['Сравнить три варианта', 'Прочитать отзывы', 'Спросить про завтрак'])
              .indexed) {
            final step = s.addStep(id, x);
            if (n == 0) s.edit('steps', step, {'is_completed': true});
          }
          s.edit('tasks', id, {'note': en ? 'Close to the beach, with a quiet room.' : 'Рядом с пляжем, номер потише.'});
          await s.sync();
          return s;
        }))!;
        await pump(t, s, const Size(405, 720));
        Future<void> save(String name) async {
          await settle(t);
          final boundary = t.renderObject<RenderRepaintBoundary>(find.byType(RepaintBoundary).first);
          await t.runAsync(() async {
            final image = await boundary.toImage(pixelRatio: 1080 / 405);
            final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
            final file = File('test/shots/store/$lang/$name.png')..createSync(recursive: true);
            file.writeAsBytesSync(bytes!.buffer.asUint8List());
          });
        }

        await save('4');
        await t.tap(find.text(tr('My Day')));
        await save('1');
        await t.tap(find.text(en ? 'Book a hotel' : 'Забронировать гостиницу'));
        await save('2');
        await t.tap(find.byTooltip(tr('Back')).last);
        await settle(t);
        await t.tap(find.byTooltip(tr('Back')));
        await settle(t);
        await t.tap(find.text(tr('Planned')));
        await save('3');
        s.setSetting('theme', 'dark');
        for (var i = 0; i < 4; i++) {
          await settle(t);
        }
        await save('5');
        expect(t.takeException(), isNull);
        await finish(t, s);
      });
    }

    testWidgets('sign-in', (t) async {
      final server = FakeServer();
      final s = Store(File('${Directory.systemTemp.createTempSync().path}/l.json'), client: server.client);
      s.setSetting('lang', 'ru');
      await pump(t, s, const Size(390, 800));
      await shot('login');
      await t.enterText(find.byType(TextField), 'todo.example.com');
      await t.tap(find.text('Продолжить'));
      await settle(t);
      expect(find.text('Войти через Google'), findsOneWidget);
      expect(find.text('Войти через Microsoft'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      await shot('login_methods');
      await t.tap(find.text('Войти с паролем'));
      await settle(t);
      expect(find.byType(TextField), findsNWidgets(2));
      await shot('login_password');
      // A server without Google and Microsoft goes straight to the password.
      server.providers = [];
      await t.tap(find.text('Изменить'));
      await settle(t);
      await t.tap(find.text('Продолжить'));
      await settle(t);
      expect(find.text('Войти через Google'), findsNothing);
      expect(find.text('Войти'), findsOneWidget);
      await finish(t, s);
    });
  });
}

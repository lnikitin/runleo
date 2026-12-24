import 'dart:async';
import 'dart:io';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../platform.dart';
import '../reminders.dart';
import '../store.dart';
import 'common.dart';
import 'details.dart';
import 'sidebar.dart';
import 'tasks.dart';

class RunLeoApp extends StatelessWidget {
  const RunLeoApp({super.key, required this.store, this.reminders, this.openTask});
  final Store store;
  final Reminders? reminders;
  final ValueNotifier<String?>? openTask;

  ThemeData _theme(Brightness b) {
    final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF0F766E), brightness: b);
    return ThemeData(
      colorScheme: scheme,
      fontFamily: Platform.isWindows ? 'Segoe UI' : null,
      inputDecorationTheme: const InputDecorationTheme(border: OutlineInputBorder()),
    );
  }

  @override
  Widget build(BuildContext context) => Scope(
        store: store,
        child: ListenableBuilder(
          listenable: store,
          builder: (_, _) => MaterialApp(
            title: 'RunLeo',
            debugShowCheckedModeBanner: false,
            locale: const Locale('ru'),
            supportedLocales: const [Locale('ru')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: _theme(Brightness.light),
            darkTheme: _theme(Brightness.dark),
            themeMode: switch (store.settings['theme']) {
              'light' => ThemeMode.light,
              'dark' => ThemeMode.dark,
              _ => ThemeMode.system,
            },
            home: !store.hasAccount
                ? const LoginScreen()
                : store.defaultList == null
                    ? const _FirstSync()
                    : Home(reminders: reminders, openTask: openTask),
          ),
        ),
      );
}

class _FirstSync extends StatelessWidget {
  const _FirstSync();
  @override
  Widget build(BuildContext context) {
    final store = Scope.of(context);
    return Scaffold(
      body: Center(
        child: Column(mainAxisSize: MainAxisSize.min, spacing: 16, children: [
          if (store.syncError == null) const CircularProgressIndicator() else Text(store.syncError!),
          if (store.syncError != null) FilledButton(onPressed: store.sync, child: const Text('Повторить')),
          if (store.syncError != null) TextButton(onPressed: store.logout, child: const Text('Выйти')),
        ]),
      ),
    );
  }
}

class Home extends StatefulWidget {
  const Home({super.key, this.reminders, this.openTask});
  final Reminders? reminders;
  final ValueNotifier<String?>? openTask;
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with WidgetsBindingObserver {
  ViewRef view = const ViewRef('myday');
  bool showList = false; // on a narrow screen: a list is open rather than the menu
  bool searching = false;
  String? task;
  Timer? poll;
  String day = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.openTask?.addListener(_openFromNotification);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _openFromNotification();
      widget.reminders?.requestPermission();
    });
    poll = Timer.periodic(const Duration(seconds: 30), (_) {
      final store = Scope.read(context);
      store.sync();
      final now = DateFormat('yMd').format(DateTime.now());
      if (now != day) setState(() => day = now); // a new day has started
    });
  }

  @override
  void dispose() {
    poll?.cancel();
    widget.openTask?.removeListener(_openFromNotification);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _openFromNotification() {
    final t = widget.openTask?.value == null ? null : Scope.read(context).task(widget.openTask!.value!);
    if (t == null) return;
    setState(() {
      view = ViewRef('list', t.listId);
      showList = true;
      searching = false;
      task = t.id;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final store = Scope.read(context);
    if (state == AppLifecycleState.resumed) {
      store.sync();
      setState(() {});
    } else if (state == AppLifecycleState.paused) {
      store.save();
      store.sync();
    }
  }

  void _back() => setState(() {
        if (task != null) {
          task = null;
        } else {
          showList = searching = false;
        }
      });

  void _open(String id) => setState(() => task = id == task && MediaQuery.sizeOf(context).width >= 720 ? null : id);

  @override
  Widget build(BuildContext context) {
    final store = Scope.of(context);
    final width = MediaQuery.sizeOf(context).width;
    final narrow = width < 720;
    if (view.kind == 'list' && store.list(view.listId!) == null) view = const ViewRef('myday');
    final current = task != null && store.task(task!) != null ? task : null;
    void toMenu() => setState(() {
          task = null;
          showList = false;
          view = const ViewRef('myday');
        });

    final side = Sidebar(
      selected: narrow || searching ? null : view,
      onSelect: (v) => setState(() {
        view = v;
        showList = true;
        searching = false;
        task = null;
      }),
      onSearch: () => setState(() {
        searching = true;
        task = null;
      }),
    );
    final main = searching
        ? SearchPane(onOpen: _open, selected: current, onClose: () => setState(() => searching = false))
        : TasksPane(
            view: view, onOpen: _open, selected: narrow ? null : current, onBack: narrow ? _back : null, onClosed: toMenu);

    final Widget body;
    if (narrow) {
      final inner = showList || searching;
      body = PopScope(
        canPop: !inner && current == null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _back();
        },
        child: Stack(children: [
          Positioned.fill(child: inner ? main : side),
          if (current != null)
            Positioned.fill(
                child: DetailsPane(
                    key: ValueKey(current),
                    taskId: current,
                    fullScreen: true,
                    onClose: () => setState(() => task = null))),
        ]),
      );
    } else {
      final details = current == null
          ? null
          : DetailsPane(key: ValueKey(current), taskId: current, onClose: () => setState(() => task = null));
      final overlay = width < 1000;
      body = Row(children: [
        SizedBox(width: 280, child: side),
        Expanded(
          child: Stack(children: [
            Positioned.fill(child: main),
            if (details != null && overlay)
              Positioned(top: 0, bottom: 0, right: 0, width: 360, child: Material(elevation: 12, child: details)),
          ]),
        ),
        if (details != null && !overlay) SizedBox(width: 360, child: details),
      ]);
    }
    return Shortcuts(
      shortcuts: const {newTaskShortcut: NewTaskIntent()},
      child: Actions(
        actions: {
          NewTaskIntent: CallbackAction<NewTaskIntent>(onInvoke: (_) => AddTaskBar.focus.requestFocus()),
        },
        child: Focus(autofocus: true, child: Scaffold(body: body)),
      ),
    );
  }
}

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  TextEditingController? _server, _user;
  final password = TextEditingController();
  String? error;
  bool busy = false;

  Future<void> submit() async {
    if (busy || _server!.text.trim().isEmpty) return;
    setState(() {
      busy = true;
      error = null;
    });
    final store = Scope.read(context);
    try {
      await store.login(_server!.text, _user!.text.trim(), password.text, Platform.localHostname);
      if (mounted && Navigator.canPop(context)) Navigator.pop(context);
    } on ApiException catch (e) {
      if (mounted) setState(() => error = e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = Scope.read(context);
    _server ??= TextEditingController(text: store.server);
    _user ??= TextEditingController(text: store.username);
    return Scaffold(
      appBar: Navigator.canPop(context) ? AppBar() : null,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 14, children: [
              const Text('RunLeo', style: TextStyle(fontSize: 32, fontWeight: FontWeight.w700)),
              const Text('Войдите на свой сервер'),
              TextField(
                  controller: _server,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: const InputDecoration(
                      labelText: 'Адрес сервера', hintText: 'http://192.168.1.10:8080')),
              TextField(
                  controller: _user,
                  autocorrect: false,
                  decoration: const InputDecoration(labelText: 'Имя пользователя')),
              TextField(
                  controller: password,
                  obscureText: true,
                  onSubmitted: (_) => submit(),
                  decoration: const InputDecoration(labelText: 'Пароль')),
              if (error != null) Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              FilledButton(
                  onPressed: busy ? null : submit,
                  child: Padding(
                      padding: const EdgeInsets.all(12), child: Text(busy ? 'Подключение…' : 'Войти'))),
            ]),
          ),
        ),
      ),
    );
  }
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool? autostart;

  @override
  void initState() {
    super.initState();
    if (Platform.isWindows) Desktop.autostart().then((v) => mounted ? setState(() => autostart = v) : null);
  }

  @override
  Widget build(BuildContext context) {
    final store = Scope.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Настройки')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(padding: const EdgeInsets.all(16), children: [
            ListTile(title: Text(store.username), subtitle: Text(store.server), leading: const Icon(Icons.dns_outlined)),
            ListTile(
              leading: const Icon(Icons.brightness_6_outlined),
              title: const Text('Тема'),
              trailing: DropdownButton<String>(
                value: store.settings['theme'] as String? ?? 'system',
                items: const [
                  DropdownMenuItem(value: 'system', child: Text('Как в системе')),
                  DropdownMenuItem(value: 'light', child: Text('Светлая')),
                  DropdownMenuItem(value: 'dark', child: Text('Тёмная')),
                ],
                onChanged: (v) => store.setSetting('theme', v),
              ),
            ),
            if (autostart != null)
              SwitchListTile(
                secondary: const Icon(Icons.power_settings_new),
                title: const Text('Запускать вместе с Windows'),
                subtitle: const Text('Напоминания приходят, пока RunLeo работает, в том числе свёрнутым в трей'),
                value: autostart!,
                onChanged: (v) async {
                  await Desktop.setAutostart(v);
                  final now = await Desktop.autostart();
                  if (mounted) setState(() => autostart = now);
                },
              ),
            ListTile(
              leading: const Icon(Icons.logout),
              title: const Text('Выйти'),
              onTap: () async {
                final n = store.pending;
                final ok = await confirm(
                    context,
                    'Выйти?',
                    n == 0
                        ? 'Данные останутся на сервере.'
                        : 'Не отправлено изменений: $n. При выходе они будут потеряны.',
                    'Выйти');
                if (!ok || !context.mounted) return;
                Navigator.pop(context);
                await store.logout();
              },
            ),
          ]),
        ),
      ),
    );
  }
}

import 'dart:async';
import 'dart:io';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../i18n.dart';
import '../platform.dart';
import '../reminders.dart';
import '../sso.dart';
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
            // British English: weeks start on Monday and time is shown in the 24-hour format.
            locale: language == 'en' ? const Locale('en', 'GB') : Locale(language),
            supportedLocales: const [Locale('ru'), Locale('en', 'GB'), Locale('uz')],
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
          if (store.syncError != null) FilledButton(onPressed: store.sync, child: Text(tr('Try again'))),
          if (store.syncError != null) TextButton(onPressed: store.logout, child: Text(tr('Sign out'))),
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
      widget.reminders?.reschedule();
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
      onAllowExactTime: widget.reminders?.requestExactTime,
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

/// Address of the public service, set when the app is built. Empty in builds for self-hosting.
const publicServer = String.fromEnvironment('RUNLEO_SERVER');

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, this.sso, this.defaultServer = publicServer});
  final Sso? sso;
  final String defaultServer;
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> with WidgetsBindingObserver {
  late final Store store = Scope.read(context);
  late final Sso sso = widget.sso ?? Sso(store);
  late final server = TextEditingController(
      text: store.server.isEmpty ? widget.defaultServer : store.server);
  late final user = TextEditingController(text: store.username);
  final password = TextEditingController();

  /// Sign-in methods of the chosen server; null while the address is being entered.
  List<String>? providers;
  bool withPassword = false, busy = false, inBrowser = false, terms = false;
  String? error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (server.text.isNotEmpty) await connect();
      await resume();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (!Platform.isAndroid) sso.cancel();
    for (final c in [server, user, password]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) resume();
  }

  /// Runs [action], which returns true once the user is signed in.
  Future<void> run(Future<bool> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    var done = false;
    try {
      done = await action();
    } on ApiException catch (e) {
      error = e.message;
      inBrowser = false;
    } catch (_) {
      error = tr('Sign-in failed. Please try again.');
      inBrowser = false;
    }
    if (!mounted) return;
    setState(() => busy = false);
    if (done && Navigator.canPop(context)) Navigator.pop(context);
  }

  Future<void> connect() => run(() async {
        if (server.text.trim().isEmpty) return false;
        final options = await store.authOptions(server.text);
        if (mounted) {
          setState(() {
            providers = options.providers;
            terms = options.terms;
            withPassword = options.providers.isEmpty;
          });
        }
        return false;
      });

  Future<void> signIn() => run(() async {
        await store.login(server.text, user.text.trim(), password.text, Platform.localHostname);
        return true;
      });

  Future<void> openBrowser(String provider) async {
    setState(() => inBrowser = true);
    await run(() async {
      final done = await sso.signIn(server.text, provider);
      if (!Platform.isAndroid && mounted) {
        setState(() => inBrowser = false);
        if (done) await Desktop.focus();
      }
      return done;
    });
  }

  Future<void> resume() async {
    if (!Platform.isAndroid || busy) return;
    await run(() async {
      final done = await sso.resume();
      if (done) inBrowser = false;
      return done;
    });
  }

  Future<void> cancel() async {
    await sso.cancel();
    if (mounted) setState(() => inBrowser = false);
  }

  Widget _button(String label, VoidCallback onPressed, {bool filled = true}) {
    final child = Padding(padding: const EdgeInsets.all(12), child: Text(label, textAlign: TextAlign.center));
    return filled
        ? FilledButton(onPressed: busy ? null : onPressed, child: child)
        : OutlinedButton(onPressed: busy ? null : onPressed, child: child);
  }

  List<Widget> _address() => [
        Text(tr('Sign in to your server')),
        TextField(
            controller: server,
            keyboardType: TextInputType.url,
            autocorrect: false,
            onSubmitted: (_) => connect(),
            decoration: InputDecoration(labelText: tr('Server address'), hintText: 'todo.example.com')),
        _button(busy ? tr('Connecting…') : tr('Continue'), connect),
      ];

  /// The app was built for a public service and is about to sign in to it.
  bool get _onPublicServer =>
      widget.defaultServer.isNotEmpty &&
      Store.normalizeServer(server.text) == Store.normalizeServer(widget.defaultServer);

  void _changeServer() => setState(() {
        if (_onPublicServer) server.clear();
        providers = null;
        error = null;
      });

  List<Widget> _methods(List<String> providers) => [
        if (_onPublicServer)
          Text(tr('Sign in to sync your tasks between devices'))
        else
          Row(children: [
          Expanded(child: Text(Store.normalizeServer(server.text), overflow: TextOverflow.ellipsis)),
          TextButton(
              onPressed: busy ? null : _changeServer,
              child: Text(tr('Change'))),
        ]),
        if (providers.contains('google')) _button(tr('Continue with Google'), () => openBrowser('google')),
        if (providers.contains('microsoft')) _button(tr('Continue with Microsoft'), () => openBrowser('microsoft')),
        if (providers.contains('apple')) _button(tr('Continue with Apple'), () => openBrowser('apple')),
        if (withPassword) ...[
          TextField(
              controller: user,
              autocorrect: false,
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(labelText: tr('Username'))),
          TextField(
              controller: password,
              obscureText: true,
              onSubmitted: (_) => signIn(),
              decoration: InputDecoration(labelText: tr('Password'))),
          _button(busy ? tr('Connecting…') : tr('Sign in'), signIn, filled: providers.isEmpty),
        ] else
          TextButton(
              onPressed: busy ? null : () => setState(() => withPassword = true),
              child: Text(tr('Sign in with a password'))),
        if (terms) ...[
          Text(tr('By signing in, you accept the terms of service and the privacy policy.'),
              textAlign: TextAlign.center, style: const TextStyle(fontSize: 13)),
          Wrap(alignment: WrapAlignment.center, children: [
            TextButton(
                onPressed: () => openPage(Store.normalizeServer(server.text), 'terms'),
                child: Text(tr('Terms of service'))),
            TextButton(
                onPressed: () => openPage(Store.normalizeServer(server.text), 'privacy'),
                child: Text(tr('Privacy policy'))),
          ]),
        ],
        if (_onPublicServer)
          TextButton(onPressed: busy ? null : _changeServer, child: Text(tr('Use another server'))),
      ];

  @override
  Widget build(BuildContext context) {
    Scope.of(context); // rebuild when the language changes
    final providers = this.providers;
    return Scaffold(
      appBar: Navigator.canPop(context) ? AppBar() : null,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 14, children: [
              const Text('RunLeo', style: TextStyle(fontSize: 32, fontWeight: FontWeight.w700)),
              if (inBrowser) ...[
                Text(tr('Finish signing in in the browser, then return here.')),
                OutlinedButton(
                    onPressed: cancel,
                    child: Padding(padding: const EdgeInsets.all(12), child: Text(tr('Cancel')))),
              ] else if (providers == null && busy && _onPublicServer)
                const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
              else
                ...(providers == null ? _address() : _methods(providers)),
              if (error != null) Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              const Center(child: LanguagePicker()),
            ]),
          ),
        ),
      ),
    );
  }
}

class LanguagePicker extends StatelessWidget {
  const LanguagePicker({super.key});

  @override
  Widget build(BuildContext context) {
    final store = Scope.of(context);
    final current = store.settings['lang'];
    return DropdownButton<String>(
      value: languages.containsKey(current) ? current as String : 'system',
      items: [
        DropdownMenuItem(value: 'system', child: Text(tr('Same as system'))),
        for (final e in languages.entries) DropdownMenuItem(value: e.key, child: Text(e.value)),
      ],
      onChanged: (v) => store.setSetting('lang', v),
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

  /// Asks for confirmation, then runs [action], which signs the user out.
  Future<void> _leave(String title, String text, String button, Future<void> Function() action) async {
    if (!await confirm(context, title, text, button)) return;
    try {
      await action();
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  void initState() {
    super.initState();
    if (Platform.isWindows) Desktop.autostart().then((v) => mounted ? setState(() => autostart = v) : null);
  }

  @override
  Widget build(BuildContext context) {
    final store = Scope.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(tr('Settings'))),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(padding: const EdgeInsets.all(16), children: [
            ListTile(title: Text(store.username), subtitle: Text(store.server), leading: const Icon(Icons.dns_outlined)),
            ListTile(
              leading: const Icon(Icons.language),
              title: Text(tr('Language')),
              trailing: const LanguagePicker(),
            ),
            ListTile(
              leading: const Icon(Icons.brightness_6_outlined),
              title: Text(tr('Theme')),
              trailing: DropdownButton<String>(
                value: store.settings['theme'] as String? ?? 'system',
                items: [
                  DropdownMenuItem(value: 'system', child: Text(tr('Same as system'))),
                  DropdownMenuItem(value: 'light', child: Text(tr('Light'))),
                  DropdownMenuItem(value: 'dark', child: Text(tr('Dark'))),
                ],
                onChanged: (v) => store.setSetting('theme', v),
              ),
            ),
            if (autostart != null)
              SwitchListTile(
                secondary: const Icon(Icons.power_settings_new),
                title: Text(tr('Start with Windows')),
                subtitle: Text(tr('Reminders arrive while RunLeo is running, even minimized to the tray')),
                value: autostart!,
                onChanged: (v) async {
                  await Desktop.setAutostart(v);
                  final now = await Desktop.autostart();
                  if (mounted) setState(() => autostart = now);
                },
              ),
            ListTile(
              leading: const Icon(Icons.logout),
              title: Text(tr('Sign out')),
              onTap: () async {
                final n = store.pending;
                final ok = await confirm(
                    context,
                    tr('Sign out?'),
                    n == 0
                        ? tr('Your data stays on the server.')
                        : tr('Changes not sent yet: {0}. They will be lost if you sign out.', [n]),
                    tr('Sign out'));
                if (!ok || !context.mounted) return;
                Navigator.pop(context);
                await store.logout();
              },
            ),
            if (store.signedIn) ...[
              ListTile(
                leading: const Icon(Icons.phonelink_erase),
                title: Text(tr('Sign out on all devices')),
                onTap: () => _leave(tr('Sign out on all devices?'),
                    tr('You will need to sign in again everywhere. Changes that a device has not sent yet will be lost.'),
                    tr('Sign out'), store.logoutEverywhere),
              ),
              if (store.settings['terms'] == true)
                ListTile(
                  leading: const Icon(Icons.shield_outlined),
                  title: Text(tr('Privacy policy')),
                  onTap: () => openPage(store.server, 'privacy'),
                ),
              ListTile(
                leading: Icon(Icons.delete_forever_outlined, color: Theme.of(context).colorScheme.error),
                title: Text(tr('Delete account'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
                onTap: () => _leave(tr('Delete account?'),
                    tr('Your account and all your lists and tasks will be deleted permanently. This cannot be undone.'),
                    tr('Delete'), store.deleteAccount),
              ),
            ],
          ]),
        ),
      ),
    );
  }
}

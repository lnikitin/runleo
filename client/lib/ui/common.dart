import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../i18n.dart';
import '../recurrence.dart';
import '../store.dart';
import 'themes.dart';

/// Gives every part of the UI access to the data.
class Scope extends InheritedNotifier<Store> {
  const Scope({super.key, required Store store, required super.child}) : super(notifier: store);
  static Store of(BuildContext c) => c.dependOnInheritedWidgetOfExactType<Scope>()!.notifier!;
  static Store read(BuildContext c) => c.getInheritedWidgetOfExactType<Scope>()!.notifier!;
}

/// What the main area shows: a smart list or a regular one (listId).
class ViewRef {
  const ViewRef(this.kind, [this.listId]);
  final String kind; // myday | important | planned | all | completed | list
  final String? listId;

  @override
  bool operator ==(Object other) => other is ViewRef && other.kind == kind && other.listId == listId;
  @override
  int get hashCode => Object.hash(kind, listId);

  String title(Store s) => kind == 'list' ? (s.list(listId!)?.name ?? '') : tr(smartViews[kind]!.$1);
  String? themeKey(Store s) => kind == 'list' ? s.list(listId!)?.color : s.viewColor(kind);
  void setTheme(Store s, String? key) =>
      kind == 'list' ? s.edit('lists', listId!, {'color': key}) : s.setViewColor(kind, key);
  ListTheme defaultTheme() => kind == 'list' ? listThemes['teal']! : ListTheme('Default', smartViews[kind]!.$3);

  /// A theme from a newer version of the app looks like the default one here.
  ListTheme theme(Store s) => listThemes[themeKey(s)] ?? defaultTheme();
}

const smartViews = <String, (String, IconData, Color)>{
  'myday': ('My Day', Icons.wb_sunny_outlined, Color(0xFF3E6A8A)),
  'important': ('Important', Icons.star_border_rounded, Color(0xFFA34A6B)),
  'planned': ('Planned', Icons.calendar_month_outlined, Color(0xFF2F7A68)),
  'all': ('All', Icons.all_inclusive_rounded, Color(0xFF94513F)),
  'completed': ('Completed', Icons.check_circle_outline_rounded, Color(0xFF5B6673)),
};

String capitalize(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

String formatDate(DateTime d) {
  final n = daysBetween(DateTime.now(), d);
  if (n == 0) return tr('Today');
  if (n == 1) return tr('Tomorrow');
  if (n == -1) return tr('Yesterday');
  return capitalize(DateFormat('E, ${d.year == DateTime.now().year ? dayMonth : dayMonthYear}', language).format(d));
}

String formatTime(DateTime d) => DateFormat('HH:mm').format(d);

DateTime nextMonday(DateTime d) => addDays(dayOf(d), 8 - d.weekday);

Future<String?> askText(BuildContext context, String title, {String initial = '', String? action}) {
  final c = TextEditingController(text: initial)
    ..selection = TextSelection(baseOffset: 0, extentOffset: initial.length);
  return showDialog<String>(
    context: context,
    builder: (ctx) {
      void done() {
        if (c.text.trim().isNotEmpty) Navigator.pop(ctx, c.text.trim());
      }

      return AlertDialog(
        title: Text(title),
        content: SizedBox(width: 360, child: TextField(
                controller: c,
                autofocus: true,
                inputFormatters: [LengthLimitingTextInputFormatter(maxName)],
                 onSubmitted: (_) => done())),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Cancel'))),
          FilledButton(onPressed: done, child: Text(action ?? tr('Save'))),
        ],
      );
    },
  );
}

Future<bool> confirm(BuildContext context, String title, String text, String action) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
          FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(action)),
        ],
      ),
    ) ??
    false;

/// Longest texts the server stores.
const maxTitle = 1000, maxNote = 100000, maxName = 200;

/// Opens a page of the RunLeo server in the browser.
Future<void> openPage(String server, String path) =>
    launchUrl(Uri.parse('$server/$path'), mode: LaunchMode.externalApplication);

typedef Choice = (IconData, String, String?, VoidCallback);

List<PopupMenuEntry<VoidCallback>> menuItems(List<Choice?> choices) => [
      for (final c in choices)
        if (c == null)
          const PopupMenuDivider()
        else
          PopupMenuItem(
            value: c.$4,
            child: Row(children: [
              Icon(c.$1, size: 20),
              const SizedBox(width: 12),
              Expanded(child: Text(c.$2)),
              if (c.$3 != null)
                Padding(
                    padding: const EdgeInsets.only(left: 16),
                    child: Text(c.$3!, style: const TextStyle(fontSize: 12, color: Colors.grey))),
            ]),
          )
    ];

class ChoiceMenu extends StatelessWidget {
  const ChoiceMenu({super.key, required this.choices, required this.child, this.tooltip = ''});
  final List<Choice?> Function() choices;
  final Widget child;
  final String tooltip;

  @override
  Widget build(BuildContext context) => PopupMenuButton<VoidCallback>(
        tooltip: tooltip,
        constraints: const BoxConstraints(minWidth: 240, maxWidth: 340),
        itemBuilder: (_) => menuItems(choices()),
        onSelected: (f) => f(),
        child: child,
      );
}

Future<DateTime?> pickDate(BuildContext context, DateTime? initial) => showDatePicker(
    context: context,
    initialDate: initial ?? DateTime.now(),
    firstDate: DateTime(2000),
    lastDate: DateTime(2100));

List<Choice?> dueChoices(BuildContext context, DateTime? current, ValueChanged<DateTime?> set) {
  final now = dayOf(DateTime.now());
  String wd(DateTime d) => weekdayShort(d.weekday);
  return [
    (Icons.today_outlined, tr('Today'), wd(now), () => set(now)),
    (Icons.event_outlined, tr('Tomorrow'), wd(addDays(now, 1)), () => set(addDays(now, 1))),
    (Icons.next_week_outlined, tr('Next week'), weekdayShort(1), () => set(nextMonday(now))),
    null,
    (Icons.edit_calendar_outlined, tr('Pick a date'), null, () async {
      final d = await pickDate(context, current);
      if (d != null) set(d);
    }),
    if (current != null) (Icons.delete_outline, tr('Remove due date'), null, () => set(null)),
  ];
}

List<Choice?> reminderChoices(BuildContext context, DateTime? current, ValueChanged<DateTime?> set) {
  final now = DateTime.now();
  final later = DateTime(now.year, now.month, now.day, now.hour + 3);
  final tomorrow = DateTime(now.year, now.month, now.day + 1, 9);
  final monday = nextMonday(now).add(const Duration(hours: 9));
  return [
    if (later.day == now.day) (Icons.schedule, tr('Later today'), formatTime(later), () => set(later)),
    (Icons.arrow_circle_right_outlined, tr('Tomorrow'), '${weekdayShort(tomorrow.weekday)}, 09:00', () => set(tomorrow)),
    (Icons.next_week_outlined, tr('Next week'), '${weekdayShort(1)}, 09:00', () => set(monday)),
    null,
    (Icons.edit_calendar_outlined, tr('Pick a date and time'), null, () async {
      final d = await pickDate(context, current);
      if (d == null || !context.mounted) return;
      final t = await showTimePicker(
          context: context, initialTime: TimeOfDay.fromDateTime(current ?? DateTime(2000, 1, 1, now.hour + 1)));
      if (t != null) set(DateTime(d.year, d.month, d.day, t.hour, t.minute));
    }),
    if (current != null) (Icons.delete_outline, tr('Remove reminder'), null, () => set(null)),
  ];
}

List<Choice?> repeatChoices(BuildContext context, Recurrence? current, ValueChanged<Recurrence?> set) => [
      (Icons.today_outlined, tr('Daily'), null, () => set(const Recurrence('daily'))),
      (Icons.work_outline, tr('Weekdays'), null, () => set(const Recurrence('weekly', days: [1, 2, 3, 4, 5]))),
      (Icons.view_week_outlined, tr('Weekly'), null, () => set(const Recurrence('weekly'))),
      (Icons.calendar_view_month_outlined, tr('Monthly'), null, () => set(const Recurrence('monthly'))),
      (Icons.event_repeat_outlined, tr('Yearly'), null, () => set(const Recurrence('yearly'))),
      null,
      (Icons.tune, tr('Custom'), null, () async {
        final r = await showDialog<Recurrence>(context: context, builder: (_) => _RepeatDialog(current));
        if (r != null) set(r);
      }),
      if (current != null) (Icons.delete_outline, tr('Do not repeat'), null, () => set(null)),
    ];

class _RepeatDialog extends StatefulWidget {
  const _RepeatDialog(this.initial);
  final Recurrence? initial;
  @override
  State<_RepeatDialog> createState() => _RepeatDialogState();
}

class _RepeatDialogState extends State<_RepeatDialog> {
  late String freq = widget.initial?.freq ?? 'weekly';
  late final interval = TextEditingController(text: '${widget.initial?.interval ?? 1}');
  late final days = {...?widget.initial?.days};

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(tr('Repeat every')),
        content: SizedBox(
          width: 360,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              SizedBox(width: 72, child: TextField(controller: interval, keyboardType: TextInputType.number)),
              const SizedBox(width: 16),
              Expanded(
                child: DropdownButton<String>(
                  isExpanded: true,
                  value: freq,
                  items: [
                    DropdownMenuItem(value: 'daily', child: Text(tr('days'))),
                    DropdownMenuItem(value: 'weekly', child: Text(tr('weeks'))),
                    DropdownMenuItem(value: 'monthly', child: Text(tr('months'))),
                    DropdownMenuItem(value: 'yearly', child: Text(tr('years'))),
                  ],
                  onChanged: (v) => setState(() => freq = v!),
                ),
              ),
            ]),
            if (freq == 'weekly')
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Wrap(spacing: 6, runSpacing: 6, children: [
                  for (var d = 1; d <= 7; d++)
                    FilterChip(
                      showCheckmark: false,
                      label: Text(weekdayShort(d)),
                      selected: days.contains(d),
                      onSelected: (on) => setState(() => on ? days.add(d) : days.remove(d)),
                    ),
                ]),
              ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
          FilledButton(
            onPressed: () => Navigator.pop(
                context,
                Recurrence(freq,
                    interval: (int.tryParse(interval.text) ?? 1).clamp(1, 999),
                    days: freq == 'weekly' ? (days.toList()..sort()) : const [])),
            child: Text(tr('Save')),
          ),
        ],
      );
}

class DoneButton extends StatelessWidget {
  const DoneButton({super.key, required this.done, required this.color, required this.onTap, this.size = 24});
  final bool done;
  final Color color;
  final VoidCallback onTap;
  final double size;

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: done ? tr('Mark as not completed') : tr('Mark as completed'),
        onPressed: onTap,
        icon: Icon(done ? Icons.check_circle_rounded : Icons.circle_outlined, size: size, color: color),
      );
}

void toggleDone(BuildContext context, Task t) => Scope.read(context).setDone(t, !t.done);

void removeTask(BuildContext context, Task t) {
  final store = Scope.read(context);
  final messenger = ScaffoldMessenger.of(context);
  store.deleteTask(t.id);
  messenger
    ..clearSnackBars()
    ..showSnackBar(SnackBar(
      behavior: SnackBarBehavior.floating,
      width: MediaQuery.sizeOf(context).width > 500 ? 420 : null,
      duration: const Duration(seconds: 5),
      persist: false,
      content: Text(tr('Task deleted')),
      action: SnackBarAction(label: tr('Undo'), onPressed: () => store.restoreTask(t)),
    ));
}

List<Choice?> moveChoices(BuildContext context, Task t) {
  final store = Scope.read(context);
  return [
    for (final l in store.lists)
      if (l.id != t.listId)
        (l.isDefault ? Icons.home_outlined : Icons.list, l.name, null, () => store.edit('tasks', t.id, {'list_id': l.id})),
  ];
}

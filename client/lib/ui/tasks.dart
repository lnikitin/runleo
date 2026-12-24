import 'dart:io';

import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../i18n.dart';
import '../recurrence.dart';
import '../store.dart';
import 'common.dart';
import 'themes.dart';

bool get isDesktop => !Platform.isAndroid;

class TasksPane extends StatelessWidget {
  const TasksPane({super.key, required this.view, required this.onOpen, this.selected, this.onBack, this.onClosed});
  final ViewRef view;
  final ValueChanged<String> onOpen;
  final String? selected;
  final VoidCallback? onBack;
  final VoidCallback? onClosed;

  List<Task> _tasks(Store s) {
    final today = isoDate(DateTime.now());
    return s.tasks
        .where((t) => switch (view.kind) {
              'myday' => t.myDay == today,
              'important' => t.important && !t.done,
              'planned' => t.due != null && !t.done,
              'all' => true,
              'completed' => t.done,
              _ => t.listId == view.listId,
            })
        .toList();
  }

  static int _sort(String? by, Task a, Task b) {
    int nulls(Comparable<dynamic>? x, Comparable<dynamic>? y) =>
        x == null ? (y == null ? 0 : 1) : (y == null ? -1 : x.compareTo(y));
    return switch (by) {
      'important' => (b.important ? 1 : 0) - (a.important ? 1 : 0),
      'due' => nulls(a.due, b.due),
      'my_day' => nulls(b.myDay, a.myDay),
      'title' => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
      'created' => b.createdAt.compareTo(a.createdAt),
      _ => 0,
    };
  }

  /// Section title for lists that are split into sections.
  String? _section(Store s, Task t) {
    if (view.kind == 'all') return s.list(t.listId)?.name ?? '';
    if (view.kind == 'completed') return formatDate(DateTime.fromMillisecondsSinceEpoch(t.completedAt));
    if (view.kind != 'planned') return null;
    final n = daysBetween(DateTime.now(), t.due!);
    if (n < 0) return tr('Earlier');
    if (n == 0) return tr('Today');
    if (n == 1) return tr('Tomorrow');
    return n < 7 ? tr('Next 7 days') : tr('Later');
  }

  @override
  Widget build(BuildContext context) {
    final store = Scope.of(context);
    final list = view.kind == 'list' ? store.list(view.listId!) : null;
    final theme = view.theme(store);
    final brightness = Theme.of(context).brightness;
    final foreground = theme.foreground(brightness);
    final all = _tasks(store);
    final open = all.where((t) => !t.done).toList();
    final done = all.where((t) => t.done).toList()..sort((a, b) => b.completedAt.compareTo(a.completedAt));
    final sortBy = list?.sortBy;
    if (sortBy != null) open.sort((a, b) => _comparePos(_sort(sortBy, a, b), a, b));
    if (view.kind == 'planned') open.sort((a, b) => _comparePos(a.due!.compareTo(b.due!), a, b));
    if (view.kind == 'all') {
      final order = {for (final (i, l) in store.lists.indexed) l.id: i};
      open.sort((a, b) => _comparePos((order[a.listId] ?? 0).compareTo(order[b.listId] ?? 0), a, b));
    }
    final steps = store.stepsByTask;
    Widget tile(Task t, {Key? key}) => TaskTile(
        key: key, task: t, steps: steps[t.id] ?? const [], view: view, color: theme.accent,
        selected: t.id == selected, onOpen: onOpen);

    List<Widget> sectioned(List<Task> tasks) {
      final out = <Widget>[];
      String? last;
      for (final t in tasks) {
        final s = _section(store, t);
        if (s != last && s != null) out.add(_SectionTitle(s));
        last = s;
        out.add(tile(t, key: ValueKey(t.id)));
      }
      return out;
    }

    final grouped = const {'planned', 'all', 'completed'}.contains(view.kind);
    final canDrag = !grouped && sortBy == null;
    final showDone = view.kind == 'myday' || view.kind == 'all' || (list?.showCompleted ?? false);

    return Backdrop(
      theme: theme,
      brightness: brightness,
      child: SafeArea(
        child: Column(children: [
          _Header(view: view, list: list, onBack: onBack, onClosed: onClosed),
          if (sortBy != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 12, 4),
              child: Row(children: [
                Expanded(
                    child: Text(tr('Sorted: {0}', [inPhrase(tr(sortNames[sortBy]!))]),
                        style: TextStyle(color: foreground))),
                IconButton(
                    tooltip: tr('Clear sorting'),
                    color: foreground,
                    iconSize: 18,
                    onPressed: () => store.edit('lists', list!.id, {'sort_by': null}),
                    icon: const Icon(Icons.close)),
              ]),
            ),
          Expanded(
            child: CustomScrollView(slivers: [
              if (all.isEmpty) SliverFillRemaining(hasScrollBody: false, child: _Empty(view)),
              if (canDrag)
                SliverReorderableList(
                  itemCount: open.length,
                  onReorderItem: (from, to) => store.reorder('tasks', open, from, to),
                  proxyDecorator: (child, _, _) => Material(color: Colors.transparent, elevation: 6, child: child),
                  itemBuilder: (_, i) => isDesktop
                      ? ReorderableDragStartListener(key: ValueKey(open[i].id), index: i, child: tile(open[i]))
                      : ReorderableDelayedDragStartListener(key: ValueKey(open[i].id), index: i, child: tile(open[i])),
                )
              else
                SliverList.list(children: sectioned(view.kind == 'completed' ? done : open)),
              if (showDone && done.isNotEmpty) ...[
                SliverToBoxAdapter(child: _DoneHeader(count: done.length)),
                if (store.settings['done_open'] != false)
                  SliverList.builder(
                      itemCount: done.length, itemBuilder: (_, i) => tile(done[i], key: ValueKey(done[i].id))),
              ],
              const SliverToBoxAdapter(child: SizedBox(height: 24)),
            ]),
          ),
          if (view.kind != 'completed') AddTaskBar(key: ValueKey(view), view: view),
        ]),
      ),
    );
  }

  static int _comparePos(int c, Task a, Task b) => c != 0 ? c : a.position.compareTo(b.position);
}

const sortNames = {
  'important': 'By importance',
  'due': 'By due date',
  'my_day': 'Added to My Day',
  'title': 'Alphabetically',
  'created': 'By creation date',
};

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;
  @override
  Widget build(BuildContext context) {
    final back = Backdrop.of(context);
    final title = Text(text, style: TextStyle(color: back.foreground, fontWeight: FontWeight.w600));
    if (back.plate == null) return Padding(padding: const EdgeInsets.fromLTRB(24, 14, 24, 6), child: title);
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 10, 16, 4),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(color: back.plate, borderRadius: BorderRadius.circular(6)),
        child: title,
      ),
    );
  }
}

class _DoneHeader extends StatelessWidget {
  const _DoneHeader({required this.count});
  final int count;
  @override
  Widget build(BuildContext context) {
    final store = Scope.of(context);
    final open = store.settings['done_open'] != false;
    final back = Backdrop.of(context);
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
        child: FilledButton.tonalIcon(
          style: FilledButton.styleFrom(
              backgroundColor: back.plate ?? back.foreground.withValues(alpha: .16), foregroundColor: back.foreground),
          onPressed: () => store.setSetting('done_open', !open),
          icon: Icon(open ? Icons.expand_more : Icons.chevron_right),
          label: Text('${tr('Completed')}  $count'),
        ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty(this.view);
  final ViewRef view;
  @override
  Widget build(BuildContext context) {
    final (title, text) = switch (view.kind) {
      'myday' => (tr('Plan your day'), tr('Add the tasks you want to work on today. Tomorrow the list starts fresh.')),
      'important' => (tr('No important tasks'), tr('Star a task and it will appear here.')),
      'planned' => (tr('Nothing planned'), tr('Tasks with a due date appear here.')),
      'completed' => (tr('Nothing completed yet'), tr('Completed tasks appear here.')),
      _ => (tr('The list is empty'), tr('Add your first task in the field below.')),
    };
    final back = Backdrop.of(context);
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 320),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: back.plate, borderRadius: BorderRadius.circular(12)),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(title, style: TextStyle(color: back.foreground, fontSize: 18, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          Text(text, textAlign: TextAlign.center, style: TextStyle(color: back.foreground)),
        ]),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.view, this.list, this.onBack, this.onClosed});
  final ViewRef view;
  final TaskList? list;
  final VoidCallback? onBack, onClosed;

  @override
  Widget build(BuildContext context) {
    final store = Scope.of(context);
    final l = list;
    final foreground = Backdrop.of(context).foreground;
    return Padding(
      padding: EdgeInsets.fromLTRB(onBack == null ? 24 : 4, 12, 12, 8),
      child: IconTheme(
        data: IconThemeData(color: foreground),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (onBack != null)
            IconButton(tooltip: tr('Back'), onPressed: onBack, icon: Icon(Icons.arrow_back, color: foreground)),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(view.title(store),
                  style: TextStyle(color: foreground, fontSize: 28, height: 1.4, fontWeight: FontWeight.w600)),
              if (view.kind == 'myday')
                Text(capitalize(DateFormat('EEEE, $dayMonth', language).format(DateTime.now())),
                    style: TextStyle(color: foreground)),
            ]),
          ),
          if (view.kind == 'myday')
            IconButton(
                tooltip: tr('Suggestions'),
                onPressed: () => showSuggestions(context),
                icon: Icon(Icons.lightbulb_outline, color: foreground)),
          if (l == null)
            IconButton(
                tooltip: tr('Theme'),
                onPressed: () => chooseTheme(context, view),
                icon: Icon(Icons.palette_outlined, color: foreground))
          else ...[
            ChoiceMenu(
              tooltip: tr('Sort'),
              choices: () => [
                for (final e in sortNames.entries)
                  (l.sortBy == e.key ? Icons.check : Icons.sort, tr(e.value), null,
                      () => store.edit('lists', l.id, {'sort_by': e.key})),
                if (l.sortBy != null)
                  (Icons.close, tr('Custom order'), null, () => store.edit('lists', l.id, {'sort_by': null})),
              ],
              child: const Padding(padding: EdgeInsets.all(8), child: Icon(Icons.swap_vert)),
            ),
            ChoiceMenu(
              tooltip: tr('List options'),
              choices: () => listChoices(context, l, onDeleted: onClosed),
              child: const Padding(padding: EdgeInsets.all(8), child: Icon(Icons.more_horiz)),
            ),
          ],
        ]),
      ),
    );
  }
}

List<Choice?> listChoices(BuildContext context, TaskList l, {VoidCallback? onDeleted}) {
  final store = Scope.read(context);
  return [
    if (!l.isDefault)
      (Icons.edit_outlined, tr('Rename'), null, () async {
        final n = await askText(context, tr('List name'), initial: l.name);
        if (n != null) store.edit('lists', l.id, {'name': n});
      }),
    (Icons.palette_outlined, tr('Theme'), null, () => chooseTheme(context, ViewRef('list', l.id))),
    (l.showCompleted ? Icons.visibility_off_outlined : Icons.visibility_outlined,
        l.showCompleted ? tr('Hide completed') : tr('Show completed'), null,
        () => store.edit('lists', l.id, {'show_completed': !l.showCompleted})),
    if (!l.isDefault && store.groups.isNotEmpty) ...[
      null,
      for (final g in store.groups)
        if (g.id != l.groupId)
          (Icons.drive_file_move_outline, tr('Move to group “{0}”', [g.name]), null,
              () => store.edit('lists', l.id, {'group_id': g.id})),
      if (l.groupId != null)
        (Icons.output, tr('Remove from group'), null, () => store.edit('lists', l.id, {'group_id': null})),
    ],
    if (!l.isDefault) ...[
      null,
      (Icons.delete_outline, tr('Delete list'), null, () async {
        if (await confirm(context, tr('Delete list?'), tr('“{0}” and all its tasks will be deleted permanently.', [l.name]), tr('Delete'))) {
          onDeleted?.call();
          store.deleteList(l.id);
        }
      }),
    ],
  ];
}

void showSuggestions(BuildContext context) {
  final store = Scope.read(context);
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    constraints: BoxConstraints(maxWidth: 560, maxHeight: MediaQuery.sizeOf(context).height * .7),
    builder: (ctx) => ListenableBuilder(
      listenable: store,
      builder: (ctx, _) {
        final now = DateTime.now();
        final today = isoDate(now);
        final open = store.tasks.where((t) => !t.done && t.myDay != today).toList();
        final due = open.where((t) => t.due != null && daysBetween(now, t.due!) <= 0).toList();
        final earlier = open.where((t) => t.myDay != null && !due.contains(t)).toList()
          ..sort((a, b) => b.myDay!.compareTo(a.myDay!));
        final recent = open.where((t) => !due.contains(t) && !earlier.contains(t)).toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
        List<Widget> section(String title, Iterable<Task> ts) => [
              if (ts.isNotEmpty)
                Padding(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
                    child: Text(title, style: const TextStyle(fontWeight: FontWeight.w600))),
              for (final t in ts)
                ListTile(
                  title: Text(t.title),
                  subtitle: Text([store.list(t.listId)?.name ?? '', if (t.due != null) formatDate(t.due!)].join(' · ')),
                  trailing: IconButton(
                      tooltip: tr('Add to My Day'),
                      icon: const Icon(Icons.add),
                      onPressed: () => store.edit('tasks', t.id, {'my_day': today})),
                ),
            ];
        return ListView(shrinkWrap: true, children: [
          if (open.isEmpty)
            Padding(padding: const EdgeInsets.all(32), child: Text(tr('No suggestions'), textAlign: TextAlign.center)),
          ...section(tr('Due today or earlier'), due),
          ...section(tr('Not finished on previous days'), earlier.take(10)),
          ...section(tr('Recently added'), recent.take(10)),
          const SizedBox(height: 20),
        ]);
      },
    ),
  );
}

class TaskTile extends StatelessWidget {
  const TaskTile(
      {super.key, required this.task, required this.steps, required this.view, required this.color,
      required this.selected, required this.onOpen});
  final Task task;
  final List<TaskStep> steps;
  final ViewRef view;
  final Color color;
  final bool selected;
  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context) {
    final store = Scope.of(context);
    final scheme = Theme.of(context).colorScheme;
    final t = task;
    final today = isoDate(DateTime.now());
    final due = t.due;
    final overdue = !t.done && due != null && daysBetween(DateTime.now(), due) < 0;
    final accent = Theme.of(context).brightness == Brightness.dark ? Color.lerp(color, Colors.white, .45)! : color;
    final meta = <(IconData?, String, bool)>[
      if (view.kind != 'myday' && t.myDay == today) (Icons.wb_sunny_outlined, tr('My Day'), false),
      if (view.kind != 'list' && view.kind != 'all') (null, store.list(t.listId)?.name ?? '', false),
      if (steps.isNotEmpty) (null, tr('{0} of {1}', [steps.where((s) => s.done).length, steps.length]), false),
      if (due != null) (Icons.calendar_today_outlined, formatDate(due), overdue),
      if (t.recurrence != null) (Icons.repeat, '', overdue),
      if (t.reminder != null && !t.done)
        (Icons.notifications_none, '${daysBetween(DateTime.now(), t.reminder!) == 0 ? '' : '${formatDate(t.reminder!)}, '}${formatTime(t.reminder!)}', false),
      if (t.note.isNotEmpty) (Icons.sticky_note_2_outlined, tr('Note'), false),
    ];
    final muted = scheme.onSurfaceVariant;

    final body = Padding(
      padding: const EdgeInsets.fromLTRB(12, 1, 12, 1),
      child: Material(
        color: selected ? Color.alphaBlend(accent.withValues(alpha: .16), scheme.surface) : scheme.surface,
        borderRadius: BorderRadius.circular(6),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => onOpen(t.id),
          onSecondaryTapUp: (d) => _menu(context, d.globalPosition),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 54),
            child: Row(children: [
              DoneButton(done: t.done, color: accent, onTap: () => toggleDone(context, t)),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(t.title,
                        style: TextStyle(
                            fontSize: 15,
                            color: t.done ? muted : null,
                            decoration: t.done ? TextDecoration.lineThrough : null)),
                    if (meta.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Wrap(spacing: 10, runSpacing: 2, children: [
                          for (final (icon, text, red) in meta)
                            Row(mainAxisSize: MainAxisSize.min, children: [
                              if (icon != null) Icon(icon, size: 13, color: red ? scheme.error : muted),
                              if (icon != null && text.isNotEmpty) const SizedBox(width: 4),
                              Flexible(
                                  child: Text(text,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 12, color: red ? scheme.error : muted))),
                            ]),
                        ]),
                      ),
                  ]),
                ),
              ),
              IconButton(
                tooltip: t.important ? tr('Remove importance') : tr('Mark as important'),
                onPressed: () => store.edit('tasks', t.id, {'is_important': !t.important}),
                icon: Icon(t.important ? Icons.star_rounded : Icons.star_border_rounded, color: accent),
              ),
            ]),
          ),
        ),
      ),
    );
    if (isDesktop) return body;
    return Dismissible(
      key: ValueKey('swipe-${t.id}'),
      background: _swipe(Alignment.centerLeft, Icons.wb_sunny_outlined, const Color(0xFF3E6A8A)),
      secondaryBackground: _swipe(Alignment.centerRight, Icons.delete_outline, scheme.error),
      confirmDismiss: (d) async {
        if (d == DismissDirection.endToStart) return true;
        store.edit('tasks', t.id, {'my_day': t.myDay == today ? null : today});
        return false;
      },
      onDismissed: (_) => removeTask(context, t),
      child: body,
    );
  }

  Widget _swipe(Alignment a, IconData icon, Color c) => Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 1),
      padding: const EdgeInsets.symmetric(horizontal: 20),
      alignment: a,
      decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(6)),
      child: Icon(icon, color: Colors.white));

  Future<void> _menu(BuildContext context, Offset at) async {
    final store = Scope.read(context);
    final t = task;
    final today = isoDate(DateTime.now());
    final now = dayOf(DateTime.now());
    final pos = RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy);
    final f = await showMenu<VoidCallback>(
      context: context,
      position: pos,
      items: menuItems([
        (Icons.wb_sunny_outlined, t.myDay == today ? tr('Remove from My Day') : tr('Add to My Day'), null,
            () => store.edit('tasks', t.id, {'my_day': t.myDay == today ? null : today})),
        (Icons.star_border_rounded, t.important ? tr('Remove importance') : tr('Mark as important'), null,
            () => store.edit('tasks', t.id, {'is_important': !t.important})),
        (Icons.check_circle_outline, t.done ? tr('Mark as not completed') : tr('Mark as completed'), null, () => toggleDone(context, t)),
        null,
        (Icons.today_outlined, tr('Due today'), null, () => store.setDue(t, now)),
        (Icons.event_outlined, tr('Due tomorrow'), null, () => store.setDue(t, addDays(now, 1))),
        if (t.due != null) (Icons.event_busy_outlined, tr('Remove due date'), null, () => store.setDue(t, null)),
        null,
        (Icons.drive_file_move_outline, tr('Move to…'), null, () async {
          final g = await showMenu<VoidCallback>(
              context: context, position: pos, items: menuItems(moveChoices(context, t)));
          g?.call();
        }),
        (Icons.delete_outline, tr('Delete task'), null, () => removeTask(context, t)),
      ]),
    );
    f?.call();
  }
}

class AddTaskBar extends StatefulWidget {
  const AddTaskBar({super.key, required this.view});
  final ViewRef view;
  static final focus = FocusNode();
  @override
  State<AddTaskBar> createState() => _AddTaskBarState();
}

class _AddTaskBarState extends State<AddTaskBar> {
  final text = TextEditingController();
  DateTime? due, reminder;
  Recurrence? rule;

  void submit() {
    final title = text.text.trim();
    if (title.isEmpty) return;
    final k = widget.view.kind;
    Scope.read(context).addTask(title,
        listId: widget.view.listId,
        important: k == 'important',
        myDay: k == 'myday',
        due: due ?? (k == 'planned' ? dayOf(DateTime.now()) : null),
        reminder: reminder,
        rule: rule);
    text.clear();
    setState(() => due = reminder = rule = null);
    AddTaskBar.focus.requestFocus();
  }

  Widget option(IconData icon, String tip, String? value, List<Choice?> Function() choices) {
    final scheme = Theme.of(context).colorScheme;
    return ChoiceMenu(
      tooltip: tip,
      choices: choices,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 20, color: value == null ? scheme.onSurfaceVariant : scheme.primary),
          if (value != null)
            Padding(
                padding: const EdgeInsets.only(left: 6),
                child: Text(value, style: TextStyle(fontSize: 12, color: scheme.primary))),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final options = Wrap(children: [
      option(Icons.calendar_today_outlined, tr('Due date'), due == null ? null : formatDate(due!),
          () => dueChoices(context, due, (d) => setState(() => due = d))),
      option(Icons.notifications_none, tr('Reminder'),
          reminder == null ? null : '${formatDate(reminder!)}, ${formatTime(reminder!)}',
          () => reminderChoices(context, reminder, (d) => setState(() => reminder = d))),
      option(Icons.repeat, tr('Repeat'), rule?.label,
          () => repeatChoices(context, rule, (r) => setState(() => rule = r))),
    ]);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
      child: Material(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(6),
        child: ListenableBuilder(
          listenable: text,
          builder: (_, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(
              controller: text,
              focusNode: AddTaskBar.focus,
              inputFormatters: [LengthLimitingTextInputFormatter(maxTitle)],
              textCapitalization: TextCapitalization.sentences,
              textInputAction: TextInputAction.done,
              onEditingComplete: submit,
              decoration: InputDecoration(
                border: InputBorder.none,
                hintText: tr('Add a task'),
                contentPadding: const EdgeInsets.symmetric(vertical: 16),
                prefixIcon: const Icon(Icons.add),
                suffixIcon: text.text.trim().isEmpty
                    ? null
                    : IconButton(tooltip: tr('Add'), onPressed: submit, icon: const Icon(Icons.arrow_upward)),
              ),
            ),
            if (text.text.isNotEmpty) Padding(padding: const EdgeInsets.fromLTRB(6, 0, 6, 6), child: options),
          ]),
        ),
      ),
    );
  }
}

class SearchPane extends StatefulWidget {
  const SearchPane({super.key, required this.onOpen, required this.onClose, this.selected});
  final ValueChanged<String> onOpen;
  final VoidCallback onClose;
  final String? selected;
  @override
  State<SearchPane> createState() => _SearchPaneState();
}

class _SearchPaneState extends State<SearchPane> {
  String q = '';
  @override
  Widget build(BuildContext context) {
    final store = Scope.of(context);
    final steps = store.stepsByTask;
    final needle = q.trim().toLowerCase();
    final found = needle.isEmpty
        ? <Task>[]
        : store.tasks
            .where((t) =>
                t.title.toLowerCase().contains(needle) ||
                t.note.toLowerCase().contains(needle) ||
                (steps[t.id] ?? []).any((s) => s.title.toLowerCase().contains(needle)))
            .toList();
    found.sort((a, b) => (a.done ? 1 : 0) - (b.done ? 1 : 0));
    const view = ViewRef('completed');
    return ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      child: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              autofocus: true,
              onChanged: (v) => setState(() => q = v),
              decoration: InputDecoration(
                filled: true,
                fillColor: Theme.of(context).colorScheme.surface,
                hintText: tr('Search tasks, steps and notes'),
                prefixIcon: const Icon(Icons.search),
                suffixIcon:
                    IconButton(tooltip: tr('Close search'), onPressed: widget.onClose, icon: const Icon(Icons.close)),
              ),
            ),
          ),
          Expanded(
            child: needle.isNotEmpty && found.isEmpty
                ? Center(child: Text(tr('Nothing found')))
                : ListView.builder(
                    itemCount: found.length,
                    itemBuilder: (_, i) => TaskTile(
                        key: ValueKey(found[i].id),
                        task: found[i],
                        steps: steps[found[i].id] ?? const [],
                        view: view,
                        color: listThemes['teal']!.accent,
                        selected: found[i].id == widget.selected,
                        onOpen: widget.onOpen)),
          ),
        ]),
      ),
    );
  }
}

/// Ctrl+N: new task.
class NewTaskIntent extends Intent {
  const NewTaskIntent();
}

const newTaskShortcut = SingleActivator(LogicalKeyboardKey.keyN, control: true);

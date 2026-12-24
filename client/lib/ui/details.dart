import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../i18n.dart';
import '../recurrence.dart';
import '../store.dart';
import 'common.dart';

class DetailsPane extends StatelessWidget {
  const DetailsPane({super.key, required this.taskId, required this.onClose, this.fullScreen = false});
  final String taskId;
  final VoidCallback onClose;
  final bool fullScreen;

  @override
  Widget build(BuildContext context) {
    final store = Scope.of(context);
    final t = store.task(taskId);
    final scheme = Theme.of(context).colorScheme;
    if (t == null) return ColoredBox(color: scheme.surfaceContainerHigh);
    final today = isoDate(DateTime.now());
    final inDay = t.myDay == today;
    final due = t.due, reminder = t.reminder, rule = t.recurrence;
    final overdue = due != null && !t.done && daysBetween(DateTime.now(), due) < 0;
    final created = DateTime.fromMillisecondsSinceEpoch(t.createdAt);

    Widget card(List<Widget> children) => Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
          child: Material(
              color: scheme.surface,
              borderRadius: BorderRadius.circular(6),
              clipBehavior: Clip.antiAlias,
              child: Column(children: children)),
        );
    Widget row(IconData icon, String text, {bool on = false, bool red = false, String? sub, VoidCallback? clear}) {
      final c = red ? scheme.error : (on ? scheme.primary : scheme.onSurfaceVariant);
      return ListTile(
        leading: Icon(icon, color: c),
        title: Text(text, style: TextStyle(color: c, fontSize: 14)),
        subtitle: sub == null ? null : Text(sub, style: const TextStyle(fontSize: 12)),
        trailing: clear == null
            ? null
            : IconButton(tooltip: tr('Remove'), iconSize: 18, onPressed: clear, icon: const Icon(Icons.close)),
      );
    }

    return Material(
      color: scheme.surfaceContainerHigh,
      child: SafeArea(
        child: Column(children: [
          Row(children: [
            if (fullScreen) IconButton(tooltip: tr('Back'), onPressed: onClose, icon: const Icon(Icons.arrow_back)),
            Expanded(
              child: Align(
                alignment: fullScreen ? Alignment.centerLeft : const Alignment(-.95, 0),
                child: ChoiceMenu(
                  tooltip: tr('Move to another list'),
                  choices: () => moveChoices(context, t),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Flexible(child: Text(store.list(t.listId)?.name ?? '', overflow: TextOverflow.ellipsis)),
                      const Icon(Icons.arrow_drop_down),
                    ]),
                  ),
                ),
              ),
            ),
            if (!fullScreen) IconButton(tooltip: tr('Close'), onPressed: onClose, icon: const Icon(Icons.close)),
          ]),
          Expanded(
            child: ListView(padding: const EdgeInsets.only(top: 4), children: [
              card([
                Row(children: [
                  DoneButton(done: t.done, color: scheme.primary, onTap: () => toggleDone(context, t)),
                  Expanded(
                    child: SyncedField(
                      key: ValueKey('title-${t.id}'),
                      value: t.title,
                      required: true,
                      style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                          decoration: t.done ? TextDecoration.lineThrough : null),
                      onChanged: (v) => store.edit('tasks', t.id, {'title': v}),
                    ),
                  ),
                  IconButton(
                    tooltip: tr('Important'),
                    onPressed: () => store.edit('tasks', t.id, {'is_important': !t.important}),
                    icon: Icon(t.important ? Icons.star_rounded : Icons.star_border_rounded, color: scheme.primary),
                  ),
                ]),
                for (final s in store.stepsOf(t.id)) _StepRow(key: ValueKey(s.id), step: s),
                _AddStep(key: ValueKey('add-${t.id}'), taskId: t.id),
              ]),
              card([
                InkWell(
                  onTap: () => store.edit('tasks', t.id, {'my_day': inDay ? null : today}),
                  child: row(Icons.wb_sunny_outlined, inDay ? tr('Added to My Day') : tr('Add to My Day'),
                      on: inDay, clear: inDay ? () => store.edit('tasks', t.id, {'my_day': null}) : null),
                ),
              ]),
              card([
                ChoiceMenu(
                  choices: () => reminderChoices(context, reminder,
                      (d) => store.edit('tasks', t.id, {'reminder_at': d?.millisecondsSinceEpoch})),
                  child: row(Icons.notifications_none,
                      reminder == null ? tr('Remind me') : tr('Remind me at {0}', [formatTime(reminder)]),
                      sub: reminder == null ? null : formatDate(reminder),
                      on: reminder != null,
                      clear: reminder == null ? null : () => store.edit('tasks', t.id, {'reminder_at': null})),
                ),
                const Divider(height: 1),
                ChoiceMenu(
                  choices: () => dueChoices(context, due, (d) => store.setDue(t, d)),
                  child: row(Icons.calendar_today_outlined, due == null ? tr('Add due date') : tr('Due: {0}', [inPhrase(formatDate(due))]),
                      on: due != null, red: overdue, clear: due == null ? null : () => store.setDue(t, null)),
                ),
                const Divider(height: 1),
                ChoiceMenu(
                  choices: () => repeatChoices(context, rule, (r) => store.setRecurrence(t, r)),
                  child: row(Icons.repeat, rule?.label ?? tr('Repeat'),
                      on: rule != null, clear: rule == null ? null : () => store.setRecurrence(t, null)),
                ),
              ]),
              card([
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: SyncedField(
                    key: ValueKey('note-${t.id}'),
                    value: t.note,
                    hint: tr('Add note'),
                    minLines: 4,
                    multiline: true,
                    onChanged: (v) => store.edit('tasks', t.id, {'note': v}),
                  ),
                ),
              ]),
            ]),
          ),
          const Divider(height: 1),
          Row(children: [
            const SizedBox(width: 48),
            Expanded(
              child: Text(
                t.done
                    ? tr('Completed: {0}', [inPhrase(formatDate(DateTime.fromMillisecondsSinceEpoch(t.completedAt)))])
                    : tr('Created: {0}', [DateFormat(dayMonthYear, language).format(created)]),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ),
            IconButton(
              tooltip: tr('Delete task'),
              onPressed: () {
                removeTask(context, t);
                onClose();
              },
              icon: const Icon(Icons.delete_outline),
            ),
          ]),
        ]),
      ),
    );
  }
}

/// Text field that picks up edits from other devices without interrupting typing.
class SyncedField extends StatefulWidget {
  const SyncedField(
      {super.key, required this.value, required this.onChanged, this.style, this.hint, this.minLines,
      this.multiline = false, this.required = false});
  final String value;
  final ValueChanged<String> onChanged;
  final TextStyle? style;
  final String? hint;
  final int? minLines;
  final bool multiline, required;
  @override
  State<SyncedField> createState() => _SyncedFieldState();
}

class _SyncedFieldState extends State<SyncedField> {
  late final text = TextEditingController(text: widget.value);
  late final FocusNode focus = FocusNode()
    ..addListener(() {
      if (!focus.hasFocus && text.text != widget.value) text.text = widget.value;
    });

  @override
  void didUpdateWidget(SyncedField old) {
    super.didUpdateWidget(old);
    if (!focus.hasFocus && text.text != widget.value) text.text = widget.value;
  }

  @override
  void dispose() {
    text.dispose();
    focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
        controller: text,
        focusNode: focus,
        style: widget.style,
        minLines: widget.minLines,
        maxLines: null,
        inputFormatters: [LengthLimitingTextInputFormatter(widget.multiline ? maxNote : maxTitle)],
        keyboardType: widget.multiline ? TextInputType.multiline : TextInputType.text,
        textInputAction: widget.multiline ? TextInputAction.newline : TextInputAction.done,
        onSubmitted: widget.multiline ? null : (_) => focus.unfocus(),
        decoration: InputDecoration(border: InputBorder.none, hintText: widget.hint),
        onChanged: (v) {
          if (!widget.required) return widget.onChanged(v);
          if (v.trim().isNotEmpty) widget.onChanged(v.trim());
        },
      );
}

class _StepRow extends StatelessWidget {
  const _StepRow({super.key, required this.step});
  final TaskStep step;
  @override
  Widget build(BuildContext context) {
    final store = Scope.read(context);
    final s = step;
    return Row(children: [
      DoneButton(
          done: s.done,
          size: 20,
          color: Theme.of(context).colorScheme.primary,
          onTap: () => store.edit('steps', s.id, {'is_completed': !s.done})),
      Expanded(
        child: SyncedField(
            value: s.title,
            required: true,
            style: TextStyle(fontSize: 14, decoration: s.done ? TextDecoration.lineThrough : null),
            onChanged: (v) => store.edit('steps', s.id, {'title': v})),
      ),
      ChoiceMenu(
        tooltip: tr('Step actions'),
        choices: () => [
          (Icons.add, tr('Turn into a task'), null, () {
            store.addTask(s.title, listId: store.task(s.taskId)?.listId);
            store.edit('steps', s.id, {'deleted': true});
          }),
          (Icons.delete_outline, tr('Delete step'), null, () => store.edit('steps', s.id, {'deleted': true})),
        ],
        child: const Padding(padding: EdgeInsets.all(12), child: Icon(Icons.more_vert, size: 18)),
      ),
    ]);
  }
}

class _AddStep extends StatefulWidget {
  const _AddStep({super.key, required this.taskId});
  final String taskId;
  @override
  State<_AddStep> createState() => _AddStepState();
}

class _AddStepState extends State<_AddStep> {
  final text = TextEditingController();
  void submit() {
    final v = text.text.trim();
    if (v.isEmpty) return;
    Scope.read(context).addStep(widget.taskId, v);
    text.clear();
  }

  @override
  Widget build(BuildContext context) => TextField(
        controller: text,
        inputFormatters: [LengthLimitingTextInputFormatter(maxTitle)],
        onEditingComplete: submit,
        style: const TextStyle(fontSize: 14),
        decoration: InputDecoration(
            border: InputBorder.none,
            prefixIcon: const Icon(Icons.add, size: 20),
            hintText: tr('Add step'),
            contentPadding: const EdgeInsets.symmetric(vertical: 14)),
      );
}

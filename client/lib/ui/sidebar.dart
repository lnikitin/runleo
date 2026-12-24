import 'package:material_ui/material_ui.dart';

import '../i18n.dart';
import '../recurrence.dart';
import '../reminders.dart';
import '../store.dart';
import 'app.dart';
import 'common.dart';
import 'tasks.dart';

class Sidebar extends StatelessWidget {
  const Sidebar({super.key, required this.selected, required this.onSelect, required this.onSearch, this.onAllowExactTime});
  final ViewRef? selected;
  final ValueChanged<ViewRef> onSelect;
  final VoidCallback onSearch;
  final VoidCallback? onAllowExactTime;

  @override
  Widget build(BuildContext context) {
    final store = Scope.of(context);
    final scheme = Theme.of(context).colorScheme;
    final open = store.tasks.where((t) => !t.done).toList();
    final today = isoDate(DateTime.now());
    final perList = <String, int>{};
    for (final t in open) {
      perList[t.listId] = (perList[t.listId] ?? 0) + 1;
    }
    final counts = {
      'myday': open.where((t) => t.myDay == today).length,
      'important': open.where((t) => t.important).length,
      'planned': open.where((t) => t.due != null).length,
      'all': open.length,
    };
    final lists = store.lists;
    final groups = store.groups;
    final groupIds = {for (final g in groups) g.id};

    Widget listTile(TaskList l, {bool indent = false}) => _Item(
          icon: l.isDefault ? Icons.home_outlined : Icons.list_rounded,
          color: ViewRef('list', l.id).theme(store).accent,
          title: l.name,
          count: perList[l.id] ?? 0,
          indent: indent,
          selected: selected == ViewRef('list', l.id),
          onTap: () => onSelect(ViewRef('list', l.id)),
          menu: () => listChoices(context, l),
        );
    Widget reorderable(List<TaskList> ls, {bool indent = false}) => ReorderableListView(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          buildDefaultDragHandles: false,
          onReorderItem: (from, to) => store.reorder('lists', ls, from, to),
          children: [
            for (final (i, l) in ls.indexed)
              isDesktop
                  ? ReorderableDragStartListener(key: ValueKey(l.id), index: i, child: listTile(l, indent: indent))
                  : ReorderableDelayedDragStartListener(
                      key: ValueKey(l.id), index: i, child: listTile(l, indent: indent)),
          ],
        );

    return Material(
      color: scheme.surfaceContainerLow,
      child: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
            child: Row(children: [
              CircleAvatar(
                  radius: 16,
                  backgroundColor: scheme.primary,
                  child: Text(store.username.characters.first.toUpperCase(),
                      style: TextStyle(color: scheme.onPrimary, fontSize: 14))),
              const SizedBox(width: 10),
              Expanded(
                  child: Text(store.username,
                      overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
              IconButton(tooltip: tr('Search'), onPressed: onSearch, icon: const Icon(Icons.search)),
              IconButton(
                  tooltip: tr('Settings'),
                  onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const SettingsScreen())),
                  icon: const Icon(Icons.settings_outlined)),
            ]),
          ),
          Expanded(
            child: ListView(padding: const EdgeInsets.symmetric(horizontal: 8), children: [
              for (final e in smartViews.entries)
                _Item(
                    icon: e.value.$2,
                    color: ViewRef(e.key).theme(store).accent,
                    title: tr(e.value.$1),
                    count: counts[e.key] ?? 0,
                    selected: selected == ViewRef(e.key),
                    onTap: () => onSelect(ViewRef(e.key))),
              for (final l in lists.where((l) => l.isDefault)) listTile(l),
              const Divider(),
              reorderable(lists.where((l) => !l.isDefault && !groupIds.contains(l.groupId)).toList()),
              for (final g in groups) ...[
                _GroupHeader(group: g),
                if (store.settings['group_${g.id}'] != false)
                  reorderable(lists.where((l) => l.groupId == g.id).toList(), indent: true),
              ],
            ]),
          ),
          _ExactTimeHint(onAllow: onAllowExactTime),
          const _SyncStatus(),
          Row(children: [
            Expanded(
              child: TextButton.icon(
                style: TextButton.styleFrom(alignment: Alignment.centerLeft, padding: const EdgeInsets.all(18)),
                onPressed: () async {
                  final n = await askText(context, tr('New list'), action: tr('Create'));
                  if (n != null) onSelect(ViewRef('list', store.addList(n)));
                },
                icon: const Icon(Icons.add),
                label: Text(tr('Create list')),
              ),
            ),
            IconButton(
              tooltip: tr('Create group'),
              onPressed: () async {
                final n = await askText(context, tr('New group'), action: tr('Create'));
                if (n != null) store.addGroup(n);
              },
              icon: const Icon(Icons.create_new_folder_outlined),
            ),
            const SizedBox(width: 8),
          ]),
        ]),
      ),
    );
  }
}

/// Shown while there are reminders that Android may deliver late.
class _ExactTimeHint extends StatelessWidget {
  const _ExactTimeHint({this.onAllow});
  final VoidCallback? onAllow;

  @override
  Widget build(BuildContext context) {
    final store = Scope.of(context);
    return ValueListenableBuilder(
      valueListenable: Reminders.exactAllowed,
      builder: (context, allowed, _) {
        final now = DateTime.now();
        if (allowed ||
            store.settings['exact_hint'] == false ||
            !store.tasks.any((t) => !t.done && (t.reminder?.isAfter(now) ?? false))) {
          return const SizedBox.shrink();
        }
        return ListTile(
          dense: true,
          leading: const Icon(Icons.alarm),
          title: Text(tr('Reminders may be late')),
          subtitle: Text(tr('Tap to allow reminders at the exact time')),
          trailing: IconButton(
              tooltip: tr('Close'),
              onPressed: () => store.setSetting('exact_hint', false),
              icon: const Icon(Icons.close, size: 18)),
          onTap: onAllow,
        );
      },
    );
  }
}

class _SyncStatus extends StatelessWidget {
  const _SyncStatus();
  @override
  Widget build(BuildContext context) {
    final store = Scope.of(context);
    if (store.signedIn && store.syncError == null) return const SizedBox.shrink();
    return ListTile(
      dense: true,
      leading: const Icon(Icons.cloud_off_outlined),
      title: Text(store.signedIn ? store.syncError! : tr('Sign in again to sync')),
      subtitle: store.pending == 0 ? null : Text(tr('Waiting to be sent: {0}', [store.pending])),
      onTap: store.signedIn
          ? store.sync
          : () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const LoginScreen())),
    );
  }
}

class _GroupHeader extends StatelessWidget {
  const _GroupHeader({required this.group});
  final Group group;
  @override
  Widget build(BuildContext context) {
    final store = Scope.of(context);
    final key = 'group_${group.id}';
    final open = store.settings[key] != false;
    return _Item(
      icon: open ? Icons.expand_more : Icons.chevron_right,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
      title: group.name,
      bold: true,
      onTap: () => store.setSetting(key, !open),
      menu: () => [
        (Icons.add, tr('New list in group'), null, () async {
          final n = await askText(context, tr('New list'), action: tr('Create'));
          if (n != null) store.addList(n, groupId: group.id);
        }),
        (Icons.edit_outlined, tr('Rename'), null, () async {
          final n = await askText(context, tr('Group name'), initial: group.name);
          if (n != null) store.edit('groups', group.id, {'name': n});
        }),
        (Icons.folder_off_outlined, tr('Ungroup'), null, () => store.deleteGroup(group.id)),
      ],
    );
  }
}

class _Item extends StatelessWidget {
  const _Item(
      {required this.icon, required this.color, required this.title, required this.onTap, this.count = 0,
      this.selected = false, this.indent = false, this.bold = false, this.menu});
  final IconData icon;
  final Color color;
  final String title;
  final int count;
  final bool selected, indent, bold;
  final VoidCallback onTap;
  final List<Choice?> Function()? menu;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final c = Theme.of(context).brightness == Brightness.dark ? Color.lerp(color, Colors.white, .45)! : color;
    return Material(
      color: selected ? scheme.surfaceContainerHighest : Colors.transparent,
      borderRadius: BorderRadius.circular(6),
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: onTap,
        onSecondaryTapUp: menu == null
            ? null
            : (d) async {
                final p = d.globalPosition;
                final f = await showMenu<VoidCallback>(
                    context: context,
                    position: RelativeRect.fromLTRB(p.dx, p.dy, p.dx, p.dy),
                    items: menuItems(menu!()));
                f?.call();
              },
        child: Padding(
          padding: EdgeInsets.fromLTRB(indent ? 28 : 12, 0, 4, 0),
          child: SizedBox(
            height: isDesktop ? 40 : 48,
            child: Row(children: [
              Icon(icon, size: 20, color: c),
              const SizedBox(width: 14),
              Expanded(
                  child: Text(title,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontWeight: selected || bold ? FontWeight.w600 : null))),
              if (count > 0)
                Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Text('$count', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant))),
              if (bold && menu != null)
                ChoiceMenu(
                    tooltip: tr('Group options'),
                    choices: menu!,
                    child: const Padding(padding: EdgeInsets.all(8), child: Icon(Icons.more_horiz, size: 18))),
            ]),
          ),
        ),
      ),
    );
  }
}

import type { Item } from "../app.ts";
import { shows } from "../core/choices.ts";
import type { Day } from "../core/day.ts";
import { ApiError } from "../core/api.ts";
import type { Database } from "../core/database.ts";
import { type List, type View, listOf } from "../core/entities.ts";
import { open } from "../core/queries.ts";
import { photoKey, small, themeOf } from "../themes.ts";
import { problem, tr, viewName } from "../words.ts";
import { type IconName, Icon, IconButton, useApp, useDrag } from "./parts.tsx";

/** The views above the lists. What is assigned to the user appears with the first shared list. */
export const builtIn = (db: Database, now: Day): [View, IconName][] => ([["myday", "my-day"], ["important", "star"], ["planned", "calendar"], ["assigned", "person"], ["all", "all"], ["completed", "completed"]] as [View, IconName][]).filter(([v]) => (v !== "assigned" || db.shared.size) && shows(db, v, now));

export function Sidebar({ under }: { under: string }) {
  const app = useApp(), { db, state } = app, home = db.defaultList, groups = db.groups;
  const groupOf = (l: List): string | null => (groups.some((g) => g.id === l.group) ? l.group : null);
  const lists = db.lists.filter((l) => !l.isDefault), inOrder = [...lists.filter((l) => !groupOf(l)), ...groups.flatMap((g) => lists.filter((l) => groupOf(l) === g.id))];
  const drag = useDrag((from, to) => {
    const [item, target] = [inOrder[from], inOrder[to]], group = groupOf(target), shown = lists.filter((l) => l.id === item.id || groupOf(l) === group);
    app.edit((d) => {
      d.edit("lists", item.id, { group_id: group });
      d.reorder("lists", shown, shown.findIndex((l) => l.id === item.id), shown.findIndex((l) => l.id === target.id));
    });
  });

  const row = (view: View, icon: IconName | null, inGroup = false) => {
    const id = listOf(view), theme = themeOf(view, db), count = view === "completed" ? 0 : open(db, view, state.today).length, chosen = state.view === view && !state.search && !state.lists;
    const place = icon ? -1 : inOrder.findIndex((l) => l.id === id), list = id === null || icon ? null : db.list(id);
    return (
      <li key={view}>
        <a href={`#/${encodeURIComponent(view)}`} class={`side${chosen ? " chosen" : ""}${inGroup ? " inner" : ""}${icon ? "" : drag.mark(place)}${id && under === id ? " under" : ""}`} aria-current={chosen ? "page" : undefined}
          data-list={id ?? undefined} data-place={icon ? undefined : place} draggable={false} onPointerDown={icon ? undefined : (e) => drag.start(e as PointerEvent, place)}
          onClick={(e) => (e.preventDefault(), app.show(view))} onContextMenu={list ? (e) => (e.preventDefault(), app.menu({ x: e.clientX, y: e.clientY }, menuOf(list))) : undefined}>
          {icon ? <span class="tinted" style={{ "--tint": theme.tint }}><Icon name={icon} /></span>
            : <span class="cover" style={{ backgroundColor: theme.light ?? theme.tint, backgroundImage: theme.picture && !db.settings[photoKey(view)] ? `url("${small(theme.id)}")` : undefined }} />}
          <span class="name">{viewName(view, db)}</span>{id && db.sharedList(id) && <span class="shared" title={tr("Shared list")}><Icon name="people" size={16} /></span>}{count > 0 && <span class="count">{count}</span>}
        </a>
      </li>
    );
  };

  const menuOf = (l: List): Item[] => [
    { title: tr("Rename"), icon: "edit", act: () => app.name(tr("List name"), l.name, (name) => app.edit((d) => d.edit("lists", l.id, { name }))) },
    ...(groups.length ? [{ title: tr("Move to group"), icon: "folder", items: [
      ...groups.map((g) => ({ title: g.name, checked: g.id === l.group, act: () => app.edit((d) => d.edit("lists", l.id, { group_id: g.id })) })),
      ...(groupOf(l) ? [{ line: true, title: "" }, { title: tr("Remove from group"), act: () => app.edit((d) => d.edit("lists", l.id, { group_id: null })) }] : []),
    ] }] : []),
    { title: db.sharedList(l.id) ? tr("Members") : tr("Share list"), icon: "people", act: () => app.openShare(l.id) },
    { line: true, title: "" }, db.sharedList(l.id) && !db.owns(l.id) ? { title: tr("Leave list"), icon: "sign-out", danger: true, act: () => app.leaveList(l.id) } : { title: tr("Delete list"), icon: "delete", danger: true, act: () => app.deleteList(l.id) },
  ];

  // Another version of this page may already be there: then the notice above says so.
  const outdated = app.error instanceof ApiError && (app.error.problem === "oldApp" || (app.error.problem === "moved" && !app.newAddress)), old = !!app.safe.token && (outdated || (!app.error && db.isBehind));
  const error = !app.safe.token ? tr("Sign in again to sync") : outdated ? tr("Update the app to keep syncing") : app.error ? problem(app.error)
    : db.isBehind ? tr("Some tasks were changed in a newer version of Asterleo. Update the app to see the changes.") : app.syncer.code ? tr("Save the recovery code: without it you may lose your tasks") : "";
  const act = (): void => {
    if (!app.safe.token) app.syncNow();
    else if (app.newAddress) location.assign(app.newAddress);
    else if (old) state.update ? state.update() : location.reload();
    else if (app.error) app.syncNow();
    else app.update({ panel: "code" });
  };

  return (
    <nav class="sidebar" aria-label={tr("Lists")}>
      <div class="search">
        <Icon name="search" size={16} />
        <input type="search" value={state.search} placeholder={tr("Search")} aria-label={tr("Search")} id="search" enterkeyhint="search"
          onInput={(e) => app.update({ search: e.currentTarget.value, task: "" })} onKeyDown={(e) => e.key === "Escape" && (app.update({ search: "" }), e.currentTarget.blur())} />
        {state.search && <IconButton icon="close" size={12} title={tr("Clear")} onClick={() => app.update({ search: "" })} />}
      </div>
      <div class="lists" data-places>
        <ul>{builtIn(db, state.today).map(([v, icon]) => row(v, icon))}{home && row(`list:${home.id}`, "home")}</ul>
        <ul>{lists.filter((l) => !groupOf(l)).map((l) => row(`list:${l.id}`, null))}</ul>
        {groups.map((g) => {
          const name = `group_${g.id}`, isOpen = db.settings[name] !== false;
          const items: Item[] = [
            { title: tr("Rename"), icon: "edit", act: () => app.name(tr("Group name"), g.name, (n) => app.edit((d) => d.edit("groups", g.id, { name: n }))) },
            { title: tr("New list in group"), icon: "add", act: () => app.newList(g.id) }, { title: tr("Ungroup"), icon: "folder", act: () => app.edit((d) => d.deleteGroup(g.id)) },
          ];
          return (
            <section key={g.id}>
              <button type="button" class="side group" aria-expanded={isOpen} onClick={() => app.edit((d) => d.set(name, !isOpen))} onContextMenu={(e) => (e.preventDefault(), app.menu({ x: e.clientX, y: e.clientY }, items))}>
                <Icon name={isOpen ? "chevron" : "chevron-right"} size={16} /><span class="name">{g.name}</span>
              </button>
              {isOpen && <ul>{lists.filter((l) => l.group === g.id).map((l) => row(`list:${l.id}`, null, true))}</ul>}
            </section>
          );
        })}
      </div>
      {state.update && <button type="button" class="notice" onClick={state.update}><Icon name="sync" /><span>{tr("A new version is ready")}<small>{tr("Update")}</small></span></button>}
      {state.full && <p class="notice"><Icon name="offline" /><span>{tr("The browser has no room left for your tasks. Free some space.")}</span></p>}
      {error && <button type="button" class="notice" onClick={act}><Icon name={old ? "sync" : app.newAddress ? "open" : app.error || !app.safe.token ? "offline" : "key"} /><span>{error}{app.error && db.pending > 0 ? <small>{tr("Waiting to be sent: {0}", db.pending)}</small> : null}{app.newAddress ? <small class="act">{tr("Use the new address")}</small> : old ? <small class="act">{tr("Update")}</small> : null}</span></button>}
      <footer>
        <button type="button" class="new-list" onClick={() => app.newList()}><Icon name="add" />{tr("New list")}</button>
        <IconButton icon="folder-add" title={tr("Create group")} onClick={() => app.name(tr("New group"), "", (name) => app.edit((d) => d.addGroup(name)))} />
        <IconButton icon="settings" title={tr("Settings")} onClick={() => app.openSettings()} />
      </footer>
    </nav>
  );
}

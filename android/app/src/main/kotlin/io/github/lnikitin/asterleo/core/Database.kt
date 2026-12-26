package io.github.lnikitin.asterleo.core

import java.time.LocalDate
import java.util.EnumMap
import java.util.concurrent.atomic.AtomicReferenceArray
import kotlinx.serialization.json.JsonElement

typealias Changes = Map<Table, List<Row>>

/** Names a row on this device. */
data class RowId(val table: Table, val id: String)

/** An answer of the server, see rust/server/src/sync.rs. */
class Reply(
    val cursor: String, val more: Boolean = false, val reset: Boolean = false, val now: Long = 0,
    /** The last revision that the device may have seen before the server was restored from a copy. */
    val copy: Long = 0,
    /** Revisions of the rows that are stored now. */
    val accepted: Map<RowId, Long> = emptyMap(),
    /** Rows with their revision in `rev`. */
    val items: List<Pair<Table, Row>> = emptyList(),
    val rejected: Set<RowId> = emptySet(),
    /** Names and revisions of rows that cannot be read. */
    val damaged: Map<String, Long> = emptyMap(),
    val digest: String? = null,
)

/**
 * Local copy of the data with the rules for editing and merging. The app always works with it; the server is only needed
 * for syncing. server/tools/asterleo.py and ios/Core have the same rules: change them together, tests/rules.json checks that they agree.
 *
 * The screens read a database that no longer changes: every edit is made on a [copy].
 */
class Database private constructor(
    private val tables: EnumMap<Table, HashMap<String, Entity>>,
    private val marks: EnumMap<Table, HashSet<String>>,
) {
    constructor() : this(EnumMap(Table::class.java), EnumMap(Table::class.java)) {
        for (t in Table.entries) {
            tables[t] = HashMap()
            marks[t] = HashSet()
        }
    }

    /** How far this device has read the changes on the server. */
    var cursor = ""; private set
    val revision get() = cursor.substringBefore('.').toLongOrNull() ?: 0
    /** How far the clock of the server is ahead of this device, in milliseconds. */
    var clock = 0L; private set
    /** Rows that the server does not accept, with the time of their last edit. They are tried again after the next edit or start. */
    private var refused: Map<RowId, Long> = emptyMap()
    /** Rows on the server that are not kept here, by their names there: forgotten deletions and what cannot be read. */
    private var others: Map<String, Long> = emptyMap()
    var server = ""; private set
    var username = ""; private set
    /** The device token. Empty when the user has to sign in again; the data stays. */
    var token = ""; private set
    /** Settings of this device only. */
    var settings: Row = emptyMap(); private set

    /** The clock of the device. */
    internal var time: () -> Long = System::currentTimeMillis

    /** There is something to save. */
    internal var touched = false
    private val sorted = AtomicReferenceArray<List<Entity>?>(Table.entries.size)

    val hasAccount get() = username.isNotEmpty()
    val signedIn get() = token.isNotEmpty()
    val pending get() = marks.values.sumOf { it.size }
    val refusedCount get() = refused.size

    fun copy(): Database {
        val db = Database(EnumMap(tables.mapValues { HashMap(it.value) }), EnumMap(marks.mapValues { HashSet(it.value) }))
        db.cursor = cursor
        db.clock = clock
        db.refused = refused
        db.others = others
        db.server = server
        db.username = username
        db.token = token
        db.settings = settings
        db.time = time
        for (i in 0 until sorted.length()) db.sorted[i] = sorted[i]
        return db
    }

    // File. The first version of the app, which was made with Flutter, had the same one except for what the sync keeps.

    fun encode(): String = json(mapOf(
        "rows" to tables.entries.associate { (t, rows) -> t.key to rows.values.map { it.row } },
        "dirty" to marks.entries.associate { (t, ids) -> t.key to ids },
        "format" to FORMAT, "cursor" to cursor, "others" to others, "clock" to clock, "server" to server, "username" to username, "token" to token, "settings" to settings,
    )).toString()

    // Account

    fun signedIn(server: String, username: String, token: String) {
        if (hasAccount && (server != this.server || username != this.username)) signOut()
        this.server = server
        this.username = username
        this.token = token
        touched = true
    }

    /** The server no longer accepts the token. */
    fun expire() {
        token = ""
        touched = true
    }

    /** Forgets the user but keeps the server address and the settings of the device. */
    fun signOut() {
        tables.values.forEach { it.clear() }
        marks.values.forEach { it.clear() }
        for (i in 0 until sorted.length()) sorted[i] = null
        cursor = ""
        refused = emptyMap()
        others = emptyMap()
        username = ""
        token = ""
        touched = true
    }

    fun set(key: String, value: Any?) {
        val v = value?.let(::json)
        if (settings[key] == v) return
        settings = if (v == null) settings - key else settings + (key to v)
        touched = true
    }

    // Sync

    private fun waiting() = marks.flatMap { (t, ids) -> ids.mapNotNull { id -> tables[t]!![id]?.takeIf { refused[RowId(t, id)] != it.updated }?.let { t to it } } }

    /** Whether there is something to send. */
    val isWaiting get() = marks.any { (t, ids) -> ids.any { id -> tables[t]!![id]?.let { refused[RowId(t, id)] != it.updated } == true } }

    /** Rows to send, at most [limit]. A list goes after its tasks: otherwise the other devices would think that they are to be kept. */
    fun outgoing(limit: Int = 300, size: Int = 1_000_000): Changes {
        var room = size
        return waiting().sortedBy { (t, e) -> if (t == Table.LISTS && e.deleted) Table.entries.size else t.ordinal }.take(limit)
            .takeWhile { (_, e) -> (room > 0).also { room -= 300 + ((e as? TaskItem)?.note?.length ?: 0) * 2 } }
            .groupBy({ it.first }, { it.second.row })
    }

    /** Takes in the answer of the server to [sent]. */
    fun merge(reply: Reply, sent: Changes) {
        touched = true
        // The server was restored from a copy: every row is compared anew, and what it lacks is sent again.
        if (reply.reset) startOver()
        val kept = refused.toMutableMap()
        for ((t, rows) in sent) for (before in rows) {
            val id = before["id"].string!!
            val rev = reply.accepted[RowId(t, id)]
            val now = tables[t]!![id]?.row
            if (RowId(t, id) in reply.rejected) kept[RowId(t, id)] = before["updated_at"].long ?: 0
            if (rev == null || now == null) continue
            kept -= RowId(t, id)
            val known = now - "base" + row("rev" to rev)
            put(t, id, t.make(when {
                now["updated_at"] == before["updated_at"] -> known.wire() + row("rev" to rev).also { marks[t]!!.remove(id) }
                // The note that has just been accepted is what the next edit started from.
                "note" in now && now.version != before.version -> known + row("base" to before.noteBase())
                else -> known
            }))
        }
        for ((t, remote) in reply.items) {
            val id = remote["id"].string!!
            val local = tables[t]!![id]?.row
            if (local != null && local.rev >= remote.rev) continue
            kept -= RowId(t, id)
            val edited = id in marks[t]!! // here and not sent yet, or not compared yet
            // Later versions never have earlier stamps. If this one has, the server has given out an old version as a new one.
            val old = !edited && local != null && (remote["updated_at"].long ?: 0) < (local["updated_at"].long ?: 0)
            if (local != null && (edited || old)) {
                val merged = mergeRows(local, remote, linear = !old && local.rev > 0, copied = old || local.rev < 0 && remote.rev <= reply.copy)
                if (merged.wire() != remote.wire()) {
                    marks[t]!!.add(id)
                    put(t, id, t.make(merged))
                    continue
                }
            }
            marks[t]!!.remove(id)
            put(t, id, t.make(remote))
        }
        refused = kept
        cursor = reply.cursor
    }

    /** Takes notice of the names in the answer that say nothing about the row. If a damaged row is here, it is sent again. */
    fun merge(reply: Reply, sent: Changes, keys: Keys) {
        merge(reply, sent)
        if (others.isNotEmpty()) others = others - reply.items.map { (t, r) -> keys.name(t, r["id"].string!!) }.toSet()
        if (reply.damaged.isEmpty()) return
        val here = tables.flatMap { (t, rows) -> rows.keys.map { keys.name(t, it) to RowId(t, it) } }.toMap()
        for ((name, rev) in reply.damaged) {
            val (t, id) = here[name] ?: continue
            put(t, id, t.make(tables[t]!![id]!!.row + row("rev" to rev)))
            marks[t]!!.add(id)
        }
        others = others + reply.damaged.filterKeys { it !in here }
    }

    /**
     * Sets the clock by the server, which looked at its own at some moment between [asked] and now. Nobody knows when, so a
     * slow answer changes nothing as long as the difference known so far is possible.
     */
    fun setClock(server: Long, asked: Long) {
        val now = time()
        val there = minOf(server, LATEST)
        val ahead = clock.coerceIn(there - now, there - minOf(asked, now))
        if (ahead == clock) return
        clock = ahead
        touched = true
    }

    /** After everything has been read. Gives the same result on every device that does it. */
    fun settle() {
        val home = defaultList?.id ?: Identifiers.named("default list").also {
            write(Table.LISTS, it, row("name" to "Tasks", "is_default" to true, "deleted" to false, "position" to 0.0, "show_completed" to true, "created_at" to 0))
        }
        for (t in tasks) {
            val old = tables[Table.LISTS]!![t.listId]
            if (old != null && !old.deleted) continue
            // The list was deleted on one device while another one added or edited a task in it.
            put(Table.TASKS, t.id, TaskItem(t.row.with("list_id", home, maxOf(t.row.stamp("list_id"), old?.updated ?: 0) + 1)))
            marks[Table.TASKS]!!.add(t.id)
            touched = true
        }
    }

    /** Checksum of the names and revisions, the same as on the server when both have the same data. */
    fun digest(keys: Keys): String {
        val all = others.entries.map { "${it.key}/${it.value}" } +
            tables.flatMap { (t, rows) -> rows.values.filter { it.row.rev > 0 }.map { "${keys.name(t, it.id)}/${it.row.rev}" } }
        return all.sumOf { line -> sha256(line.toByteArray()).take(8).fold(0L) { n, b -> n shl 8 or (b.toLong() and 255) } }.toULong().toString(16).padStart(16, '0')
    }

    /** Compares every row with the server anew. */
    fun startOver() {
        for ((t, rows) in tables) {
            marks[t]!!.addAll(rows.keys)
            for ((id, e) in rows.toList()) put(t, id, t.make(e.row + row("rev" to if (e.row.rev == 0L) 0 else -1)))
        }
        others = emptyMap()
        cursor = ""
        touched = true
    }

    /** Old deletions do not have to take up space on every device. */
    fun forgetDeletions(keys: Keys) {
        val oldest = time() - KEEP_DELETED
        for ((t, rows) in tables) for (e in rows.values.filter { it.deleted && it.updated < oldest && it.id !in marks[t]!! }) {
            others = others + (keys.name(t, e.id) to e.row.rev)
            rows.remove(e.id)
            touched = true
        }
    }

    private fun put(t: Table, id: String, e: Entity) {
        tables[t]!![id] = e
        sorted[t.ordinal] = null
    }

    // Reading

    @Suppress("UNCHECKED_CAST")
    private fun <E : Entity> all(t: Table): List<E> =
        (sorted[t.ordinal] ?: tables[t]!!.values.filterNot { it.deleted }.sortedWith(Entity.order).also { sorted[t.ordinal] = it }) as List<E>

    private inline fun <reified E : Entity> live(t: Table, id: String): E? = tables[t]!![id]?.takeUnless { it.deleted } as E?

    val groups: List<ListGroup> get() = all(Table.GROUPS)
    val lists: List<TaskList> get() = all(Table.LISTS)
    val tasks: List<TaskItem> get() = all(Table.TASKS)
    val steps: List<Step> get() = all(Table.STEPS)
    internal fun row(t: Table, id: String) = tables[t]!![id]?.row
    fun steps(task: String) = steps.filter { it.taskId == task }
    fun task(id: String): TaskItem? = live(Table.TASKS, id)
    fun list(id: String): TaskList? = live(Table.LISTS, id)
    fun group(id: String): ListGroup? = live(Table.GROUPS, id)
    val defaultList get() = lists.find { it.isDefault }

    /** Built-in views get the same id on every device. */
    private fun viewId(kind: String) = Identifiers.named("${defaultList?.id ?: "null"}/$kind")

    /** Key of the theme, the same as in the other apps. */
    fun theme(view: ViewRef): String? =
        if (view is ViewRef.Of) list(view.list)?.color else live<ViewSettings>(Table.VIEWS, viewId(view.kind))?.color

    // Editing

    private fun write(t: Table, id: String, fields: Row) {
        val old = tables[t]!![id]
        // A new edit is always later than the previous one, even if the device clock is behind.
        put(t, id, t.make(old?.row.orEmpty().edited(id, fields, maxOf(time() + clock, (old?.updated ?: 0) + 1))))
        marks[t]!!.add(id)
        touched = true
    }

    private fun add(t: Table, vararg fields: Pair<String, Any?>) = add(t, Identifiers.random(), row(*fields))

    internal fun add(t: Table, id: String, fields: Row): String {
        write(t, id, row("created_at" to time(), "deleted" to false) + fields)
        return id
    }

    /** Fields that belong together are given together, even if some of them stay the same. */
    fun edit(t: Table, id: String, vararg fields: Pair<String, Any?>) {
        val old = live<Entity>(t, id)?.row ?: return
        val new = row(*fields)
        if (new.any { (k, v) -> (old[k] ?: json(null)) != v }) write(t, id, new)
    }

    fun setTheme(view: ViewRef, key: String?) {
        if (view is ViewRef.Of) edit(Table.LISTS, view.list, "color" to key)
        else write(Table.VIEWS, viewId(view.kind), row("kind" to view.kind, "color" to key, "deleted" to false))
    }

    private fun top(xs: List<Entity>) = xs.fold(1.0) { p, x -> minOf(p, x.position) } - 1
    private fun bottom(xs: List<Entity>) = xs.fold(0.0) { p, x -> maxOf(p, x.position) } + 1

    fun addGroup(name: String) = add(Table.GROUPS, "name" to name, "position" to bottom(groups))

    fun addList(name: String, group: String? = null) =
        add(Table.LISTS, "name" to name, "group_id" to group, "position" to bottom(lists), "show_completed" to true)

    /** Returns null until the first sync has brought the default list. */
    fun addTask(
        title: String, list: String? = null, important: Boolean = false, myDay: Boolean = false, due: LocalDate? = null,
        reminder: Long? = null, recurrence: Recurrence? = null, today: LocalDate = LocalDate.now(),
    ): String? {
        val listId = list ?: defaultList?.id ?: return null
        val day = due ?: today.takeIf { recurrence != null }
        return add(
            Table.TASKS, "list_id" to listId, "title" to title, "note" to "", "is_completed" to false, "is_important" to important,
            "my_day" to if (myDay) "$today" else null, "due_date" to day?.toString(), "reminder_at" to reminder,
            "recurrence" to day?.let { recurrence?.anchored(it)?.encoded }, "position" to top(tasks),
        )
    }

    fun addStep(title: String, task: String) =
        add(Table.STEPS, "task_id" to task, "title" to title, "is_completed" to false, "position" to bottom(steps(task)))

    /** [from] is the text that the user started from. Another one may have come since then. */
    fun setNote(id: String, text: String, from: String) {
        val old = task(id)?.note ?: return
        val new = mergeText(from, old, text).take(MAX_NOTE)
        if (new != old) write(Table.TASKS, id, row("note" to new))
    }

    fun setMyDay(id: String, on: Boolean, today: LocalDate = LocalDate.now()) =
        edit(Table.TASKS, id, "my_day" to if (on) "$today" else null)

    fun setReminder(id: String, at: Long?) = edit(Table.TASKS, id, "reminder_at" to at)

    fun setRecurrence(id: String, rule: Recurrence?, today: LocalDate = LocalDate.now()) {
        val due = (task(id) ?: return).due ?: today
        if (rule == null) edit(Table.TASKS, id, "recurrence" to null)
        else edit(Table.TASKS, id, "recurrence" to rule.anchored(due).encoded, "due_date" to "$due")
    }

    fun setDue(id: String, due: LocalDate?) {
        val t = task(id) ?: return
        // No recurrence without a due date; a new due date supplies the day of the month.
        edit(Table.TASKS, id, "due_date" to due?.toString(), "recurrence" to due?.let { t.recurrence?.withoutDay()?.anchored(it)?.encoded })
    }

    fun setDone(id: String, done: Boolean, now: Long = time()) {
        val t = task(id)?.takeIf { it.isDone != done } ?: return
        val rule = t.recurrence.takeIf { done }
        val fields = row("is_completed" to done, "completed_at" to if (done) now else null)
        write(Table.TASKS, id, if (rule == null) fields else fields + row("recurrence" to null))
        if (rule == null) return
        val today = now.day()
        val due = t.due ?: today
        val next = rule.next(due, today)
        // Same id on every device: completing the task twice offline creates no duplicate.
        val nextId = Identifiers.named("$id/$next")
        if (nextId in tables[Table.TASKS]!!) return
        write(Table.TASKS, nextId, t.row + row(
            "is_completed" to false, "completed_at" to null, "my_day" to null, "due_date" to "$next",
            "reminder_at" to t.reminder?.plusDays(next.toEpochDay() - due.toEpochDay()),
            "recurrence" to rule.anchored(due).encoded, "created_at" to now,
        ))
        // The note goes on from here: if another device has made the same task, the two notes have a common past.
        val new = tables[Table.TASKS]!![nextId]!!.row
        put(Table.TASKS, nextId, TaskItem(pack(nextId, new.fields, new.stamps + ("note" to t.row.stamp("note")), t.row["was"].array.orEmpty().mapNotNull { it.string })))
        for (s in steps(id)) write(Table.STEPS, Identifiers.named("$nextId/${s.id}"), s.row + row("task_id" to nextId, "is_completed" to false))
    }

    fun delete(t: Table, id: String) = edit(t, id, "deleted" to true)

    fun restore(task: TaskItem) = write(Table.TASKS, task.id, task.row + row("deleted" to false))

    fun deleteList(id: String) {
        for (t in tasks) if (t.listId == id) delete(Table.TASKS, t.id)
        delete(Table.LISTS, id)
    }

    /** The lists of the group stay. */
    fun deleteGroup(id: String) {
        for (l in lists) if (l.groupId == id) edit(Table.LISTS, l.id, "group_id" to null)
        delete(Table.GROUPS, id)
    }

    /**
     * Adds what another app had. The rows have the same id at every import and the time of their last change there. What
     * has been deleted here stays deleted, unless the user asks to [restore] it.
     */
    fun bring(data: Changes, restore: Boolean = false): Brought {
        var (added, changed, same, deleted) = IntArray(4).toList()
        for (t in listOf(Table.LISTS, Table.TASKS, Table.STEPS)) for (new in data[t].orEmpty()) {
            val id = new["id"].string!!
            val old = tables[t]!![id]
            val count = if (t == Table.TASKS) 1 else 0
            val whole = row("deleted" to false, "todo" to importMarks(t, new)) + new
            if (old == null) {
                put(t, id, t.make(whole))
                marks[t]!!.add(id)
                touched = true
                added += count
            } else if (old.deleted) {
                if (restore) write(t, id, whole)
                if (restore) added += count else deleted += count
            } else {
                val fields = imported(t, old.row, new)
                if (fields.isNotEmpty()) write(t, id, fields)
                if ((fields - "todo").isEmpty()) same += count else changed += count
            }
        }
        return Brought(added, changed, same, deleted)
    }

    /** Moves an item to position [to] in the displayed order, counted without the item itself. */
    fun reorder(t: Table, shown: List<Entity>, from: Int, to: Int) {
        val order = shown.toMutableList()
        val item = order.removeAt(from)
        order.add(to, item)
        val previous = order.getOrNull(to - 1)?.position
        val next = order.getOrNull(to + 1)?.position
        if (previous != null && next != null && next - previous < 1e-6) {
            order.forEachIndexed { i, x -> write(t, x.id, row("position" to i.toDouble())) }
            return
        }
        val position = when {
            previous == null -> (next ?: 0.0) - 1
            next == null -> previous + 1
            else -> (previous + next) / 2
        }
        write(t, item.id, row("position" to position))
    }

    companion object {
        /** The latest time that a server may name, the year 2100: the stamps stay numbers that every app can count with. */
        private const val LATEST = 4_102_444_800_000L
        private const val KEEP_DELETED = 60 * 24 * 3600_000L
        private const val FORMAT = 3L

        /** Null if the file is damaged. */
        fun decode(text: String): Database? {
            val o = parseObject(text) ?: return null
            val rows = o["rows"].obj ?: return null
            val db = Database()
            val current = o["format"].long == FORMAT
            for (t in Table.entries) {
                o["dirty"].obj?.get(t.key).array.orEmpty().mapNotNullTo(db.marks[t]!!, JsonElement::string)
                rows[t.key].array.orEmpty().mapNotNull { it.obj }.map { t.make(if (current) it else it - "base") }.forEach { db.tables[t]!![it.id] = it }
            }
            db.cursor = o["cursor"].string.orEmpty()
            db.others = o["others"].obj.orEmpty().mapValues { it.value.long ?: 0 }
            // The versions before the encryption counted the changes in another way.
            if (!current) db.startOver()
            db.clock = o["clock"].long ?: 0
            db.server = o["server"].string.orEmpty()
            db.username = o["username"].string.orEmpty()
            db.token = o["token"].string.orEmpty()
            db.settings = o["settings"].obj.orEmpty()
            return db
        }
    }
}

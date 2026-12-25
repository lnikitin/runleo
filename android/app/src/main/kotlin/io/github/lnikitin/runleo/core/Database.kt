package io.github.lnikitin.runleo.core

import java.time.LocalDate
import java.util.EnumMap
import java.util.concurrent.atomic.AtomicReferenceArray
import kotlinx.serialization.json.JsonElement

typealias Changes = Map<Table, List<Row>>

/** An answer of the server, see server/app/sync.py. */
class Reply(
    val cursor: String, val more: Boolean = false, val reset: Boolean = false, val changes: Row = emptyMap(),
    /** Ids of the rows that the server has not accepted. */
    val rejected: Set<String> = emptySet(),
    val now: Long = 0, val digest: String? = null,
)

/**
 * Local copy of the data with the rules for editing and merging. The app always works with it; the server is only needed
 * for syncing. ios/Core has the same rules: change them together, tests/rules.json checks that they agree.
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
    private var refused: Map<String, Long> = emptyMap()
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
        db.server = server
        db.username = username
        db.token = token
        db.settings = settings
        db.time = time
        for (i in 0 until sorted.length()) db.sorted[i] = sorted[i]
        return db
    }

    // File. The format is the same as in the first version of the app, which was made with Flutter.

    fun encode(): String = json(mapOf(
        "rows" to tables.entries.associate { (t, rows) -> t.key to rows.values.map { it.row } },
        "dirty" to marks.entries.associate { (t, ids) -> t.key to ids },
        "cursor" to cursor, "clock" to clock, "server" to server, "username" to username, "token" to token, "settings" to settings,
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

    /** Rows to send, at most [limit]. A list is deleted after its tasks: otherwise the server would think they are to be kept. */
    fun outgoing(limit: Int = 300, size: Int = 1_000_000): Changes {
        val waiting = marks.flatMap { (t, ids) -> ids.mapNotNull { id -> tables[t]!![id]?.takeIf { refused[id] != it.updated }?.let { t to it } } }
            .sortedBy { (t, e) -> if (t == Table.LISTS && e.deleted) Table.entries.size else t.ordinal }
        var room = size
        return waiting.take(limit).takeWhile { (_, e) -> (room > 0).also { room -= 300 + ((e as? TaskItem)?.note?.length ?: 0) * if ("base" in e.row) 3 else 1 } }
            .groupBy({ it.first }, { it.second.row })
    }

    /** Takes in the answer of the server to [sent]. */
    fun merge(reply: Reply, sent: Changes) {
        touched = true
        // The server was restored from a copy: every row is compared anew, and what it lacks is sent again.
        if (reply.reset) {
            for (t in Table.entries) marks[t]!!.addAll(tables[t]!!.keys)
            for ((id, t) in tables[Table.TASKS]!!.toList()) put(Table.TASKS, id, TaskItem(t.row + row("base" to t.row["base"].obj.orEmpty() + row("lost" to true))))
        }
        val kept = refused.toMutableMap()
        for (t in Table.entries) {
            val rows = tables[t]!!
            val dirty = marks[t]!!
            val asked = sent[t].orEmpty().associateBy { it["id"].string }
            val answered = HashSet<String>()
            for (new in reply.changes[t.key].array.orEmpty().mapNotNull { it.obj }) {
                val remote = t.make(new)
                val id = remote.id
                val local = rows[id]
                val before = asked[id]
                answered.add(id)
                kept.remove(id)
                if (local == null || id !in dirty || before != null && before["updated_at"].long == local.updated) {
                    dirty.remove(id)
                    put(t, id, remote)
                    continue
                }
                // Edited again while the request was on its way, or not sent yet.
                var merged = mergeRows(local.row, new)
                if (merged === new) dirty.remove(id)
                else merged["base"].obj?.let { base ->
                    val latest = row("server" to new["note"], "at" to new.stamp("note"))
                    // The note that has just been accepted is what the next edit started from.
                    if (before != null && "base" in before) merged = merged + row("base" to row("note" to before["note"]) + latest)
                    else if ("note" in base && "lost" !in base) merged = merged + row("base" to base + latest)
                }
                put(t, id, if (merged === new) remote else t.make(merged))
            }
            for ((id, r) in asked) if (id != null && (id in reply.rejected || id !in answered)) kept[id] = r["updated_at"].long ?: 0
        }
        refused = kept
        cursor = reply.cursor
    }

    /** Sets the clock by the server. */
    fun setClock(server: Long) {
        // A second of difference is the road, not the clock.
        val ahead = (server - time()).takeIf { it !in -1000..1000 } ?: 0
        if (ahead / 1000 != clock / 1000) {
            clock = ahead
            touched = true
        }
    }

    /** Checksum of all rows, the same as on the server when both have the same data. */
    fun digest(): String = Table.entries.sumOf { t -> tables[t]!!.values.sumOf { if (it.deleted) 0L else it.row.digest(t) } }.toULong().toString(16).padStart(16, '0')

    /** Compares every row with the server anew. */
    fun startOver() {
        for (t in Table.entries) marks[t]!!.addAll(tables[t]!!.keys)
        cursor = ""
        touched = true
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

    /** @param more what is stored in the row beside its fields */
    private fun write(t: Table, id: String, fields: Row, more: Row = emptyMap()) {
        val old = tables[t]!![id]
        // A new edit is always later than the previous one, even if the device clock is behind.
        put(t, id, t.make(old?.row.orEmpty().edited(fields, maxOf(time() + clock, (old?.updated ?: 0) + 1)) + row("id" to id) + more))
        marks[t]!!.add(id)
        touched = true
    }

    private fun add(t: Table, vararg fields: Pair<String, Any?>) = add(t, Identifiers.random(), row(*fields))

    internal fun add(t: Table, id: String, fields: Row): String {
        // The first answer of the server may get lost, and then it has to be known that the task began without a note.
        write(t, id, row("created_at" to time(), "deleted" to false) + fields, if (t == Table.TASKS) row("base" to row("note" to "")) else emptyMap())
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

    /** [from] is the text that the user started from. The server uses it to join edits made on two devices at once. */
    fun setNote(id: String, text: String, from: String) {
        val old = task(id) ?: return
        if (old.note == text) return
        val base = row("note" to from, "at" to old.row.stamp("note")) + if (old.note == from) emptyMap() else row("server" to old.note)
        write(Table.TASKS, id, row("note" to text), if ("base" in old.row) emptyMap() else row("base" to base))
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
        ), row("base" to row("own" to true)))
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
        private const val KEEP_DELETED = 60 * 24 * 3600_000L

        /** Null if the file is damaged. */
        fun decode(text: String): Database? {
            val o = parseObject(text) ?: return null
            val rows = o["rows"].obj ?: return null
            val db = Database()
            for (t in Table.entries) {
                val dirty = db.marks[t]!!
                o["dirty"].obj?.get(t.key).array.orEmpty().mapNotNullTo(dirty, JsonElement::string)
                val oldest = System.currentTimeMillis() - KEEP_DELETED
                rows[t.key].array.orEmpty().mapNotNull { it.obj }.map(t.make)
                    .filter { !it.deleted || it.id in dirty || it.updated > oldest }.forEach { db.tables[t]!![it.id] = it }
            }
            db.cursor = o["cursor"].string.orEmpty()
            db.clock = o["clock"].long ?: 0
            db.server = o["server"].string.orEmpty()
            db.username = o["username"].string.orEmpty()
            db.token = o["token"].string.orEmpty()
            db.settings = o["settings"].obj.orEmpty()
            return db
        }
    }
}

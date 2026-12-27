package io.github.lnikitin.asterleo.core

import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull

/*
 * Shared lists. Each one is a store of its own with a secret of its own, and here is how the rows of the account and those of
 * the shared lists make one whole: the screens see one set of lists and tasks and do not have to know where a row is.
 * server/tools/asterleo.py has the same rules and explains them.
 */

/** Where a list is and how it looks is a matter of taste, so these fields of a shared list are in the account of each member. */
internal val PLACE = setOf("position", "group_id", "color", "sort_by", "show_completed")

/** The same with these fields of a task. */
internal val PERSONAL = setOf("my_day", "is_important", "reminder_at")
private val MOVABLE = listOf(Table.LISTS, Table.TASKS, Table.STEPS)

internal val JsonElement.isSet get() = this !is JsonNull && bool != false

/** @property locked there is another secret, and it could not be opened: the user needs a new link. What has been edited stays here until then. */
class SharedList internal constructor(internal val store: RowStore, internal val keys: Keys, val locked: Boolean = false) {
    internal fun copy(keys: Keys = this.keys, locked: Boolean = this.locked) = SharedList(store.copy(), keys, locked)
    internal fun encode(): Row = store.encode() + row("secret" to keys.secret.hex(), "locked" to locked)

    internal companion object {
        fun decode(o: Row): SharedList? {
            val secret = unhex(o["secret"].string.orEmpty())?.takeIf { it.size == 16 } ?: return null
            return SharedList(RowStore.decode(o, Table.SHARED) ?: return null, Keys(secret), o["locked"].bool == true)
        }
    }
}

class Person(val id: String, val name: String, /** See [tones] */ val tone: Int = 0)

/** The rows of the account and of the shared lists. A null place is the account. */
sealed class SharedLists(internal var main: RowStore, shared: Map<String, SharedList>) {
    /** By their ids, in an order that does not depend on when they came */
    var shared: Map<String, SharedList> = shared.toSortedMap()
        internal set

    /** Edits of rows that have moved into a shared list on another device in the meantime. They follow the row. */
    internal var moving: Map<RowId, Row> = emptyMap()

    /** How far the clock of the server is ahead of this device, in milliseconds. */
    var clock = 0L
        internal set

    /** The clock of the device. */
    internal var time: () -> Long = System::currentTimeMillis

    internal val stores get() = listOf(main) + shared.values.map { it.store }
    internal fun store(place: String?): RowStore? = if (place == null) main else shared[place]?.store
    protected abstract fun changed(t: Table)
    protected fun listen() = stores.forEach { it.changed = ::changed }

    internal fun write(place: String?, t: Table, id: String, fields: Row) { store(place)?.write(t, id, fields, time() + clock) }

    // What the screens show

    /** The shared list where this row is; null if it is a row of the account. */
    fun place(t: Table, id: String): String? = when {
        t == Table.LISTS -> sharedList(id)
        main.live(t, id) != null -> null
        else -> shared.entries.find { it.value.store.live(t, id) != null }?.key
    }

    /** The list itself if it is a shared one */
    fun sharedList(id: String): String? = id.takeIf { main.live(Table.LISTS, id) == null && it in shared }

    private fun listRow(id: String): Row {
        val mine = main.row(Table.SPACES, id).orEmpty()
        // Its deletion by a member does not count: they leave it instead.
        return row("id" to id, "name" to shared[id]!!.store.row(Table.LISTS, id)?.get("name").string.orEmpty()) + PLACE.associateWith { mine[it] ?: JsonNull }
    }

    private fun taskRow(list: String, task: Row): Row {
        val own = main.live(Table.OWN, task["id"].string!!)?.row
        return task + row("list_id" to list, "my_day" to own?.get("my_day"), "is_important" to (own?.get("is_important").bool == true), "reminder_at" to own?.get("reminder_at"))
    }

    /** Nobody can put a row in the place of one of the account. */
    protected fun sharedRows(t: Table): List<Row> {
        if (t == Table.LISTS) return shared.keys.filter { main.live(t, it) == null }.map(::listRow)
        val seen = HashSet<String>()
        return shared.flatMap { (list, s) -> s.store.allLive(t).filter { main.live(t, it.id) == null && seen.add(it.id) }.map { if (t == Table.TASKS) taskRow(list, it.row) else it.row } }
    }

    /** A row as the screens see it */
    protected fun seen(t: Table, id: String): Row? {
        main.live(t, id)?.let { return it.row }
        if (t == Table.LISTS) return if (id in shared) listRow(id) else null
        val list = place(t, id) ?: return null
        val row = shared[list]!!.store.live(t, id)!!.row
        return if (t == Table.TASKS) taskRow(list, row) else row
    }

    /** The user's own name among the members, as the server knows it */
    fun member(list: String) = main.row(Table.SPACES, list)?.get("member").string.orEmpty()
    fun owns(list: String) = main.row(Table.SPACES, list)?.get("owner").bool == true

    /** How the user is called in shared lists */
    val ownName: String get() = shared.firstNotNullOfOrNull { (list, s) -> s.store.row(Table.PEOPLE, member(list))?.get("name").string?.ifEmpty { null } }.orEmpty()
    fun setOwnName(list: String, name: String) = write(list, Table.PEOPLE, member(list), row("name" to name))

    /** Members with the names that they have given themselves */
    fun people(list: String): List<Person> =
        shared[list]?.store?.allLive(Table.PEOPLE).orEmpty().let { all -> all.zip(tones(all.map { it.id })) { r, tone -> Person(r.id, r.row["name"].string.orEmpty(), tone) } }.sortedWith(compareBy({ it.name.lowercase() }, { it.id }))

    // Editing

    /** An edit of a list, a task or a step, wherever it is */
    internal fun apply(t: Table, id: String, fields: Row) {
        var new = fields
        val to = new["list_id"].string
        if (t == Table.TASKS && to != null && sharedList(to) != place(t, id)) {
            moveTask(id, to)
            new = new - "list_id"
        }
        val list = place(t, id)
        if (list == null) {
            if (new.isNotEmpty()) write(null, t, id, new)
            return
        }
        val (personal, common) = new.split(when (t) { Table.TASKS -> PERSONAL; Table.LISTS -> PLACE; else -> emptySet() })
        if (personal.isNotEmpty()) if (t == Table.TASKS) write(null, Table.OWN, id, personal + row("deleted" to false)) else write(null, Table.SPACES, id, personal)
        if (common.isNotEmpty()) write(list, t, id, common)
    }

    // Moving between the account and shared lists

    /**
     * A row leaves its old place only after it has arrived at the new one. Otherwise it would be nowhere if this device broke
     * down in between.
     */
    protected fun isHeld(place: String?, t: Table, id: String): Boolean {
        val here = store(place)
        return t in MOVABLE && here?.entity(t, id)?.deleted == true && stores.any { it !== here && it.isMarked(t, id) && it.live(t, id) != null }
    }

    /** Puts a row into another store, with the times of its fields and the history of its note. */
    internal fun bringIn(target: String?, t: Table, from: Row, fields: Row = emptyMap()) {
        val store = store(target) ?: return
        val whole = from.without(setOf("moved")) + row("deleted" to false)
        val id = whole["id"].string!!
        val old = store.entity(t, id)
        val now = time() + clock
        when {
            old == null -> store.put(t, whole.edited(id, fields + row("deleted" to false), maxOf(now, (whole["updated_at"].long ?: 0) + 1)))
            !old.deleted -> followRow(target, t, whole) // another device has brought it already
            else -> store.write(t, id, whole + fields + if ("moved" in old.row) row("moved" to null) else emptyMap(), now)
        }
    }

    /** My Day, the star and the reminder of a task that goes into a shared list, with the times when they were set */
    private fun keepOwn(task: Row) {
        val id = task["id"].string!!
        if (main.entity(Table.OWN, id) != null) write(null, Table.OWN, id, PERSONAL.associateWith { task[it] ?: JsonNull } + row("deleted" to false))
        else if (PERSONAL.any { task[it]?.isSet == true }) main.put(Table.OWN, task.only(PERSONAL))
    }

    /** Moves a task with its steps into the list of another store. */
    internal fun moveTask(id: String, list: String) {
        val from = place(Table.TASKS, id)
        val to = sharedList(list)
        val source = store(from)!!
        var task = source.row(Table.TASKS, id) ?: return
        val gone = row("deleted" to true) + if (from == null && to != null) row("moved" to to) else emptyMap()
        if (from == null) {
            keepOwn(task)
            task = task.without(PERSONAL)
        } else if (to == null) {
            task = taskRow(from, task)
            if (main.live(Table.OWN, id) != null) write(null, Table.OWN, id, row("deleted" to true))
        }
        bringIn(to, Table.TASKS, task, row("list_id" to list))
        write(from, Table.TASKS, id, gone)
        for (step in source.allLive(Table.STEPS).filter { (it as Step).taskId == id }) {
            bringIn(to, Table.STEPS, step.row)
            write(from, Table.STEPS, step.id, gone)
        }
    }

    /**
     * Edits that lose against the move of their row: those made here, and those that others have sent before this device sent the
     * move. Call it before the answer is taken in, and [followMoves] after that.
     */
    protected fun late(reply: Reply): List<Pair<Table, Row>> =
        MOVABLE.flatMap { t -> main.marked(t).mapNotNull { id -> main.live(t, id)?.let { t to it.row } } } +
            reply.items.filter { (t, r) -> t in MOVABLE && !r.deleted && !main.row(t, r["id"].string!!)?.get("moved").string.isNullOrEmpty() }

    protected fun followMoves(late: List<Pair<Table, Row>>) {
        // An edit from the server counts instead of the one that was made here.
        for ((at, edit) in late.associate { (t, r) -> RowId(t, r["id"].string!!) to r }) {
            val now = main.row(at.table, at.id) ?: continue
            if (!now.deleted || now["moved"].string.isNullOrEmpty()) continue
            moving = moving + (at to (moving[at]?.let { mergeRows(it, edit + row("rev" to 0), linear = false, copied = false) } ?: edit))
        }
    }

    private fun isReady(list: String) = shared[list]?.store?.isReady == true

    /** What another device has edited or added here without knowing yet that the list is shared goes there, too. */
    internal fun joinLate() {
        if (shared.isEmpty() && moving.isEmpty()) return
        for (t in MOVABLE) for (e in main.allLive(t).filter { it.row["moved"].string.orEmpty() in shared }) {
            moving = moving + (RowId(t, e.id) to e.row) // an edit that is later than the move has brought it back
            write(null, t, e.id, row("deleted" to true))
        }
        for (e in main.allLive(Table.TASKS)) {
            val to = main.entity(Table.LISTS, (e as TaskItem).listId)?.takeIf { it.deleted }?.row?.get("moved").string
            if (to != null && isReady(to)) moveTask(e.id, to)
        }
        for (e in main.allLive(Table.STEPS)) {
            val to = main.entity(Table.TASKS, (e as Step).taskId)?.takeIf { it.deleted }?.row?.get("moved").string
            if (to == null || !isReady(to)) continue
            bringIn(to, Table.STEPS, e.row)
            write(null, Table.STEPS, e.id, row("deleted" to true, "moved" to to))
        }
        for ((at, edit) in moving) {
            val to = main.row(at.table, at.id)?.get("moved").string.orEmpty()
            if (isReady(to)) followRow(to, at.table, edit)
            if (!isReady(to) && main.live(Table.SPACES, to) != null) continue
            moving = moving - at
            changed(at.table)
        }
    }

    /** Joins an edit that was made in the old place with the row in the new one. */
    private fun followRow(target: String?, t: Table, whole: Row) {
        val edit = if (t == Table.LISTS) whole.only(setOf("name")) else whole
        val id = edit["id"].string!!
        val personal = if (target == null) emptySet() else PERSONAL
        val there = store(target)?.row(t, id)
            ?: return bringIn(target, t, edit.without(personal), if (t == Table.TASKS && target != null) row("list_id" to target) else emptyMap())
        if (t == Table.TASKS && target != null) {
            val own = main.row(Table.OWN, id)
            if (own == null) keepOwn(edit)
            else mergeRows(edit.only(PERSONAL), own + row("rev" to own.rev), linear = false, copied = false).let { if (it.wire() != own.wire()) main.put(Table.OWN, it) }
        }
        val local = edit.without(personal + setOf("moved", "list_id", "deleted")) + edit.filterKeys { it == "base" }
        val merged = mergeRows(local, there + row("rev" to there.rev), linear = false, copied = false) + there.filterKeys { it == "base" }
        if (merged.wire() != there.wire()) store(target)!!.put(t, merged)
    }

    /** When a repeating task is finished, by whomever, the star and the reminder go on with the next one. */
    internal fun follow(list: String) {
        val store = shared[list]?.store ?: return
        for (e in store.allLive(Table.TASKS)) {
            val from = e.row["from"].string ?: continue
            val old = store.entity(Table.TASKS, from) as TaskItem? ?: continue
            val mine = main.live(Table.OWN, from)?.row ?: continue
            val star = mine["is_important"].bool == true
            val at = mine["reminder_at"].long?.takeIf { it != 0L }
            if (main.entity(Table.OWN, e.id) != null || !old.isDone || !star && at == null) continue
            val (due, before) = (e as TaskItem).due to old.due
            val days = if (due != null && before != null) due.toEpochDay() - before.toEpochDay() else 0
            write(null, Table.OWN, e.id, row("my_day" to null, "is_important" to star, "reminder_at" to at?.let { it + days * 86_400_000 }, "deleted" to false))
        }
    }

    // Sharing

    private fun replace(list: String, s: SharedList?) {
        shared = (if (s == null) shared - list else shared + (list to s)).toSortedMap()
        listen()
        MOVABLE.forEach(::changed)
    }

    /** Everything goes to the server anew, sealed with another secret. */
    private fun renew(list: String, secret: ByteArray) {
        val s = shared[list] ?: return
        replace(list, s.copy(Keys(secret), locked = false).also { it.store.startOver() })
    }

    internal fun lock(list: String, locked: Boolean) { shared[list]?.let { if (it.locked != locked) replace(list, it.copy(locked = locked)) } }

    /** The list is a shared one from now on, or it has got another secret. */
    internal fun enter(list: String, secret: ByteArray, about: Row) {
        val first = if (main.entity(Table.SPACES, list) == null) row("created_at" to time()) else emptyMap()
        write(null, Table.SPACES, list, first + about + row("deleted" to false, "done" to false, "secret" to secret.hex()))
        if (list in shared) renew(list, secret) // with a new link: what has not been sent yet goes with the new secret
        else replace(list, SharedList(RowStore(Table.SHARED), Keys(secret)))
    }

    internal fun newSecret(list: String, secret: ByteArray, epoch: Long) {
        val mine = main.row(Table.SPACES, list)
        if (mine != null && mine["secret"].string != secret.hex()) write(null, Table.SPACES, list, row("secret" to secret.hex(), "epoch" to epoch))
        renew(list, secret)
    }

    /** Other devices of the user may have joined, left or got a new secret. */
    internal fun openSpaces() {
        for (e in main.all(Table.SPACES).sortedBy { it.id }) {
            val s = shared[e.id]
            val secret = unhex(e.row["secret"].string.orEmpty())?.takeIf { it.size == 16 }
            if (e.deleted) {
                if (s == null) continue
                for (t in listOf(Table.TASKS, Table.STEPS)) for (r in s.store.marked(t).mapNotNull { s.store.live(t, it) }) {
                    if (main.live(t, r.id) != null) followRow(null, t, r.row) // sharing was stopped: the list is in the account again
                }
                replace(e.id, null)
            } else if (secret != null && s == null) replace(e.id, SharedList(RowStore(Table.SHARED), Keys(secret)))
            else if (secret != null && !secret.contentEquals(s!!.keys.secret)) renew(e.id, secret)
        }
    }

    /** The list is not here any more. [done]: the server knows it. */
    internal fun forget(list: String, done: Boolean) {
        val s = shared[list] ?: return
        for (own in main.allLive(Table.OWN)) if (s.store.entity(Table.TASKS, own.id) != null) write(null, Table.OWN, own.id, row("deleted" to true))
        write(null, Table.SPACES, list, row("deleted" to true, "done" to done))
        replace(list, null)
    }

    /**
     * Whether the message of the server says that there is something to fetch: `rev` is the last change of the account, and
     * `spaces` has those of the shared lists, 0 for one that is not there any more.
     */
    internal fun isNews(message: Row): Boolean = (message["rev"].long ?: 0) > main.revision ||
        message["spaces"].obj.orEmpty().any { (id, rev) -> shared[id]?.let { rev.long == 0L || (rev.long ?: 0) > it.store.revision } == true }
}

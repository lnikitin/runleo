package io.github.lnikitin.asterleo.core

import java.time.LocalDate
import java.util.concurrent.atomic.AtomicReferenceArray

/**
 * Local copy of the data with the rules for editing and merging. The app always works with it; the server is only needed
 * for syncing. server/tools/asterleo.py and ios/Core have the same rules: change them together, tests/rules.json checks that they agree.
 *
 * The screens read a database that no longer changes: every edit is made on a [copy].
 */
class Database internal constructor(main: RowStore, shared: Map<String, SharedList>) : SharedLists(main, shared) {
    constructor() : this(RowStore(Table.ACCOUNT), emptyMap())

    var server = ""; private set
    var username = ""; private set
    /** The device token. Empty when the user has to sign in again; the data stays. */
    var token = ""; private set
    /** Settings of this device only. */
    var settings: Row = emptyMap(); private set

    /** Files that are not on the server yet */
    var uploads: List<Upload> = emptyList(); private set
    /** Room for files on the server, as far as it is known */
    var room: Room? = null; private set

    /** There is something to save. */
    internal var touched = false
    private val sorted = AtomicReferenceArray<List<Entity>?>(Table.entries.size)

    init {
        listen()
    }

    override fun changed(t: Table) {
        touched = true
        // Which list of the screens is made of this table, too
        sorted[when (t) { Table.SPACES -> Table.LISTS; Table.OWN -> Table.TASKS; else -> t }.ordinal] = null
    }

    val hasAccount get() = username.isNotEmpty()
    val signedIn get() = token.isNotEmpty()
    /** Edits that the server does not have yet */
    val pending get() = stores.sumOf { it.pending } + uploads.count { it.state == Upload.State.WAITING && it.problem == null }
    /** Another device has a newer app. */
    val isBehind get() = stores.any { it.isBehind }
    val refusedCount get() = stores.sumOf { it.refusedCount }

    fun copy(): Database {
        val db = Database(main.copy(), shared.mapValues { it.value.copy() })
        db.moving = moving
        db.clock = clock
        db.server = server
        db.username = username
        db.token = token
        db.settings = settings
        db.uploads = uploads
        db.room = room
        db.time = time
        for (i in 0 until sorted.length()) db.sorted[i] = sorted[i]
        return db
    }

    // File. The first version of the app, which was made with Flutter, had the same one except for what the sync keeps.

    fun encode(): String = json(main.encode() + row(
        "shared" to shared.mapValues { it.value.encode() }, "moving" to moving.map { (at, row) -> listOf(at.table.key, row) },
        "format" to FORMAT, "clock" to clock, "server" to server, "username" to username, "token" to token, "settings" to settings,
        "uploads" to uploads.map { it.row() }, "room" to room?.row(),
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

    /** The account is at another address from now on. */
    internal fun moved(server: String) {
        this.server = server
        touched = true
    }

    /** Forgets the user but keeps the server address and the settings of the device. */
    fun signOut() {
        main = RowStore(Table.ACCOUNT)
        shared = emptyMap()
        moving = emptyMap()
        listen()
        for (t in Table.entries) changed(t)
        username = ""
        token = ""
        uploads = emptyList()
        room = null
        touched = true
    }

    fun set(key: String, value: Any?) {
        val v = value?.let(::json)
        if (settings[key] == v) return
        settings = if (v == null) settings - key else settings + (key to v)
        touched = true
    }

    // Sync. A null place is the account.

    /** Whether there is something to send or to read. */
    fun isWaiting(place: String?) = store(place)?.isWaiting { t, id -> isHeld(place, t, id) } == true
    fun outgoing(place: String?): Changes = store(place)?.outgoing { t, id -> isHeld(place, t, id) }.orEmpty()

    /** Takes in the answer of the server to [sent]. */
    fun merge(place: String?, reply: Reply, sent: Changes, keys: Keys) {
        val late = if (place == null) late(reply) else emptyList()
        store(place)?.merge(reply, sent, keys)
        if (place == null) set("ends", reply.ends.ifEmpty { null })
        touched = true
        followMoves(late)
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
        joinLate()
        val home = defaultList?.id ?: Identifiers.named("default list").also {
            write(null, Table.LISTS, it, row("name" to "Tasks", "is_default" to true, "deleted" to false, "position" to 0.0, "show_completed" to true, "created_at" to 0))
        }
        for (e in main.allLive(Table.TASKS)) {
            val t = e as TaskItem
            val old = main.entity(Table.LISTS, t.listId)
            // Or the list is shared, and the task follows it as soon as it is here.
            if (old != null && (!old.deleted || main.live(Table.SPACES, old.row["moved"].string.orEmpty()) != null)) continue
            // The list was deleted on one device while another one added or edited a task in it.
            main.put(Table.TASKS, t.row.with("list_id", home, maxOf(t.row.stamp("list_id"), old?.updated ?: 0) + 1))
        }
    }

    // Reading

    @Suppress("UNCHECKED_CAST")
    private fun <E : Entity> all(t: Table): List<E> =
        (sorted[t.ordinal] ?: (main.allLive(t) + sharedRows(t).map(t.make)).sortedWith(Entity.order).also { sorted[t.ordinal] = it }) as List<E>

    private inline fun <reified E : Entity> live(t: Table, id: String): E? = (main.live(t, id) ?: seen(t, id)?.let(t.make)) as E?

    val groups: List<ListGroup> get() = all(Table.GROUPS)
    val lists: List<TaskList> get() = all(Table.LISTS)
    val tasks: List<TaskItem> get() = all(Table.TASKS)
    val steps: List<Step> get() = all(Table.STEPS)
    fun steps(task: String) = steps.filter { it.taskId == task }
    fun task(id: String): TaskItem? = live(Table.TASKS, id)
    fun list(id: String): TaskList? = live(Table.LISTS, id)
    fun group(id: String): ListGroup? = live(Table.GROUPS, id)
    val defaultList get() = lists.find { it.isDefault && main.live(Table.LISTS, it.id) != null }

    /** Built-in views get the same id on every device. */
    internal fun viewId(kind: String) = Identifiers.named("${defaultList?.id ?: "null"}/$kind")

    /** Key of the theme, the same as in the other apps. */
    fun theme(view: ViewRef): String? =
        if (view is ViewRef.Of) list(view.list)?.color else live<ViewSettings>(Table.VIEWS, viewId(view.kind))?.color

    // Editing

    private fun add(t: Table, vararg fields: Pair<String, Any?>) = add(null, t, Identifiers.random(), row(*fields))

    internal fun add(place: String?, t: Table, id: String, fields: Row): String {
        write(place, t, id, row("created_at" to time(), "deleted" to false) + fields)
        return id
    }

    /** A new task in the list [list], which may be a shared one */
    internal fun putTask(id: String, list: String, fields: Row): String {
        val place = sharedList(list)
        val (personal, common) = (row("title" to "", "note" to "", "position" to 0.0, "is_completed" to false) + fields).split(if (place == null) emptySet() else PERSONAL)
        add(place, Table.TASKS, id, row("list_id" to list) + common)
        if (personal.values.any { it.isSet }) write(null, Table.OWN, id, personal + row("deleted" to false))
        return id
    }

    internal fun putStep(id: String, task: String, fields: Row) = add(place(Table.TASKS, task), Table.STEPS, id, fields + row("task_id" to task))

    /** Fields that belong together are given together, even if some of them stay the same. */
    fun edit(t: Table, id: String, vararg fields: Pair<String, Any?>) {
        val old = live<Entity>(t, id)?.row ?: return
        val new = row(*fields)
        if (new.any { (k, v) -> (old[k] ?: json(null)) != v }) apply(t, id, new)
    }

    fun setTheme(view: ViewRef, key: String?) {
        if (view is ViewRef.Of) edit(Table.LISTS, view.list, "color" to key)
        else write(null, Table.VIEWS, viewId(view.kind), row("kind" to view.kind, "color" to key, "deleted" to false))
    }

    internal fun top(xs: List<Entity>) = xs.fold(1.0) { p, x -> minOf(p, x.position) } - 1
    private fun bottom(xs: List<Entity>) = xs.fold(0.0) { p, x -> maxOf(p, x.position) } + 1

    fun addGroup(name: String) = add(Table.GROUPS, "name" to name, "position" to bottom(groups))

    fun addList(name: String, group: String? = null) =
        add(Table.LISTS, "name" to name, "group_id" to group, "position" to bottom(lists), "show_completed" to true)

    /** Returns null until the first sync has brought the default list. */
    fun addTask(
        title: String, list: String? = null, important: Boolean = false, myDay: Boolean = false, due: LocalDate? = null,
        reminder: Long? = null, recurrence: Recurrence? = null, today: LocalDate = LocalDate.now(),
        /** A member of the list, if it is shared */
        assignee: String? = null,
    ): String? {
        val listId = list ?: defaultList?.id ?: return null
        val day = due ?: today.takeIf { recurrence != null }
        val me = sharedList(listId)?.let(::member)
        return putTask(Identifiers.random(), listId, row(
            "title" to title, "note" to "", "is_completed" to false, "is_important" to important,
            "my_day" to if (myDay) "$today" else null, "due_date" to day?.toString(), "reminder_at" to reminder,
            "recurrence" to day?.let { recurrence?.anchored(it)?.encoded }, "position" to if (chosen(Choice.NEW_BELOW)) bottom(tasks) else top(tasks),
        ) + (if (assignee == null) emptyMap() else row("assigned_to" to assignee, "assigned_by" to me)) + if (me == null) emptyMap() else row("created_by" to me))
    }

    /** Only for a task in a shared list */
    fun assign(id: String, member: String?) = edit(Table.TASKS, id, "assigned_to" to member, "assigned_by" to place(Table.TASKS, id)?.let(::member))

    fun addStep(title: String, task: String) =
        putStep(Identifiers.random(), task, row("title" to title, "is_completed" to false, "position" to bottom(steps(task))))

    /** [from] is the text that the user started from. Another one may have come since then. */
    fun setNote(id: String, text: String, from: String) {
        val old = task(id)?.note ?: return
        val new = mergeText(from, old, text).take(MAX_NOTE)
        if (new != old) write(place(Table.TASKS, id), Table.TASKS, id, row("note" to new))
    }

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
        if (rule == null) return finish(id, done, now)
        val today = now.day()
        val due = t.due ?: today
        val next = rule.next(due, today)
        // Same id on every device: completing the task twice offline creates no duplicate.
        finish(id, done, now, Identifiers.named("$id/$next"), row(
            "is_completed" to false, "completed_at" to null, "my_day" to null, "due_date" to "$next",
            "reminder_at" to t.reminder?.plusDays(next.toEpochDay() - due.toEpochDay()),
            "recurrence" to rule.anchored(due).encoded, "created_at" to now,
        ))
    }

    /** Ticks a task off. If it repeats, the next one is [nextId] with these [fields]. */
    internal fun finish(id: String, done: Boolean, now: Long, nextId: String? = null, fields: Row = emptyMap()) {
        val place = place(Table.TASKS, id)
        val store = store(place) ?: return
        val old = store.live(Table.TASKS, id)?.row ?: return
        write(place, Table.TASKS, id, row("is_completed" to done, "completed_at" to if (done) now else null) + (if (nextId == null) emptyMap() else row("recurrence" to null)) +
            if (place == null) emptyMap() else row("completed_by" to if (done) member(place) else null))
        if (nextId == null) return
        if (store.entity(Table.TASKS, nextId) == null) {
            // The reminder and the star of a shared task are a matter of each member, see [follow].
            write(place, Table.TASKS, nextId, old + if (place == null) fields else fields - PERSONAL + row("from" to id, "completed_by" to null))
            // The note goes on from here: if another device has made the same task, the two notes have a common past.
            val new = store.row(Table.TASKS, nextId)!!
            store.put(Table.TASKS, pack(nextId, new.fields, new.stamps + ("note" to old.stamp("note")), old["was"].array.orEmpty().mapNotNull { it.string }))
            for (s in store.allLive(Table.STEPS)) if ((s as Step).taskId == id) write(place, Table.STEPS, Identifiers.named("$nextId/${s.id}"), s.row + row("task_id" to nextId, "is_completed" to false))
        }
        if (place != null) follow(place)
    }

    // Files. See [Attachments] for what happens to their content.

    /** Whether the server keeps files. Until it has said so, nobody knows. */
    val allowsFiles get() = (room?.limit ?: 0) > 0

    internal fun changeRoom(new: Room) {
        val old = room
        if (old != null && (new.used < old.used || new.limit > old.limit)) uploads = uploads.map { if (it.problem == NoRoom.FULL) it.copy(problem = null) else it }
        room = new
        touched = true
    }

    /** Files of this task that are still on their way */
    fun uploads(task: String) = uploads.filter { it.task == task && it.state == Upload.State.WAITING }

    /** Why a file of this size may not be added to the task */
    fun checkFile(task: String, size: Long): NoRoom? {
        val room = room ?: return null
        val own = task(task)?.files.orEmpty().map { it.size } + uploads(task).map { it.file.size }
        return when {
            size > room.file -> NoRoom.LARGE
            own.sum() + size > room.task || own.size >= 100 -> NoRoom.TASK
            room.used + uploads.filter { it.state == Upload.State.WAITING }.sumOf { it.file.length } + size > room.limit -> NoRoom.FULL
            else -> null
        }
    }

    /** The task has this file, or has had it, or it is on its way. */
    internal fun knowsFile(task: String, id: String) = uploads.any { it.file.id == id } || main.entity(Table.TASKS, task)?.row?.containsKey(FILE + id) == true

    internal fun addUpload(task: String, file: Attachment) {
        val last = (task(task)?.files.orEmpty() + uploads(task).map { it.file }).maxOfOrNull { it.at } ?: 0
        uploads = uploads + Upload(task, file.copy(at = maxOf(time(), last + 1)))
        touched = true
    }

    internal fun setUpload(id: String, change: (Upload) -> Upload) {
        uploads = uploads.map { if (it.file.id == id) change(it) else it }
        touched = true
    }

    internal fun dropUpload(id: String) {
        uploads = uploads.filter { it.file.id != id }
        touched = true
    }

    /** Everything of the file is on the server. */
    internal fun arrived(id: String) {
        val u = uploads.find { it.file.id == id && it.state == Upload.State.WAITING } ?: return
        val there = task(u.task) != null
        setUpload(id) { it.copy(state = if (there) Upload.State.SENT else Upload.State.CANCELLED) }
        if (there) apply(Table.TASKS, u.task, row(FILE + id to u.file.row()))
    }

    /** The user wants to try again to send it. */
    fun retryFile(id: String) = setUpload(id) { it.copy(problem = null) }

    fun removeFile(task: String, id: String) {
        if (uploads.any { it.file.id == id && it.state == Upload.State.WAITING }) setUpload(id) { it.copy(state = Upload.State.CANCELLED) }
        else if (task(task)?.files.orEmpty().any { it.id == id }) apply(Table.TASKS, task, row(FILE + id to null))
    }

    /** The next one that something can be done about */
    internal fun nextUpload(): Upload? = uploads.find { u ->
        when (u.state) {
            Upload.State.WAITING -> u.problem == null || task(u.task) == null
            Upload.State.SENT -> store(place(Table.TASKS, u.task))?.isMarked(Table.TASKS, u.task) != true
            Upload.State.CANCELLED -> true
        }
    }

    fun delete(t: Table, id: String) = edit(t, id, "deleted" to true)

    fun restore(task: TaskItem) {
        val place = sharedList(task.listId)
        write(place, Table.TASKS, task.id, (if (place == null) task.row else task.row - PERSONAL) + row("deleted" to false))
    }

    /** A list of the account. A shared one is left instead, see [Sharing]. */
    fun deleteList(id: String) {
        if (sharedList(id) != null) return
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
            val old = main.entity(t, id)
            val count = if (t == Table.TASKS) 1 else 0
            val whole = row("deleted" to false, "todo" to importMarks(t, new)) + new
            if (place(t, id) != null) {
                same += count // it is in a shared list now, and what happens to it there is up to the members
            } else if (old == null) {
                main.put(t, whole)
                added += count
            } else if (old.deleted) {
                if (restore) write(null, t, id, whole)
                if (restore) added += count else deleted += count
            } else {
                val fields = imported(t, old.row, new)
                if (fields.isNotEmpty()) write(null, t, id, fields)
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
            order.forEachIndexed { i, x -> apply(t, x.id, row("position" to i.toDouble())) }
            return
        }
        val position = when {
            previous == null -> (next ?: 0.0) - 1
            next == null -> previous + 1
            else -> (previous + next) / 2
        }
        apply(t, item.id, row("position" to position))
    }

    companion object {
        /** The latest time that a server may name, the year 2100: the stamps stay numbers that every app can count with. */
        private const val LATEST = 4_102_444_800_000L
        private const val FORMAT = 3L

        /** Null if the file is damaged. */
        fun decode(text: String): Database? {
            val o = parseObject(text) ?: return null
            val shared = o["shared"].obj.orEmpty().mapNotNull { (id, s) -> SharedList.decode(s.obj.orEmpty())?.let { id to it } }.toMap()
            val db = Database(RowStore.decode(o, Table.ACCOUNT, o["format"].long == FORMAT) ?: return null, shared)
            db.moving = o["moving"].array.orEmpty().mapNotNull { x ->
                val row = x.array?.getOrNull(1).obj ?: return@mapNotNull null
                Table.entries.find { it.key == x.array!![0].string }?.let { RowId(it, row["id"].string.orEmpty()) to row }
            }.toMap()
            db.clock = o["clock"].long ?: 0
            db.server = o["server"].string.orEmpty()
            db.username = o["username"].string.orEmpty()
            db.token = o["token"].string.orEmpty()
            db.settings = o["settings"].obj.orEmpty()
            db.uploads = o["uploads"].array.orEmpty().mapNotNull { it.obj?.let(Upload::parse) }
            db.room = o["room"].obj?.let(Room::parse)
            return db
        }
    }
}

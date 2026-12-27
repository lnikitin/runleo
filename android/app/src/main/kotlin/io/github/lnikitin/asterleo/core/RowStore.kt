package io.github.lnikitin.asterleo.core

import java.util.EnumMap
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
    /** The same for rows that only a newer app can read. */
    val newer: Map<String, Long> = emptyMap(),
    val digest: String? = null,
    /** The last day on which the server speaks this protocol, or nothing */
    val ends: String = "",
)

/** The rows that are encrypted with one key, and what a device has to know about them for the sync: those of the account or those of a shared list. */
internal class RowStore private constructor(
    private val kinds: List<Table>, private val tables: EnumMap<Table, HashMap<String, Entity>>, private val marks: EnumMap<Table, HashSet<String>>,
) {
    constructor(kinds: List<Table>) : this(kinds, EnumMap(Table::class.java), EnumMap(Table::class.java)) {
        for (t in kinds) {
            tables[t] = HashMap()
            marks[t] = HashSet()
        }
    }

    /** How far this device has read the changes on the server. */
    var cursor = ""; private set
    val revision get() = cursor.substringBefore('.').toLongOrNull() ?: 0
    /** It reads from the beginning: first it finds out what the server has, then it sends only what the server lacks. */
    private var reading = true
    /** Rows that the server does not accept, with the time of their last edit. They are tried again after the next edit or start. */
    private var refused: Map<RowId, Long> = emptyMap()
    /** Rows on the server that are not kept here, by their names there: forgotten deletions and what cannot be read. */
    private var others: Map<String, Long> = emptyMap()
    /**
     * Names of rows that a newer app has written, and which of the rows here they are. Nothing is sent over them: what is here is
     * older, and nobody knows what would be lost.
     */
    private var newer: Map<String, RowId?> = emptyMap()

    /** Hears which table has changed. */
    var changed: (Table) -> Unit = {}

    val pending get() = marks.values.sumOf { it.size }
    val refusedCount get() = refused.size
    /** Another device has a newer app. */
    val isBehind get() = newer.isNotEmpty()
    /** Everything has been read at least once. */
    val isReady get() = cursor.isNotEmpty() && !reading

    fun copy(): RowStore {
        val s = RowStore(kinds, EnumMap(tables.mapValues { HashMap(it.value) }), EnumMap(marks.mapValues { HashSet(it.value) }))
        s.cursor = cursor
        s.reading = reading
        s.refused = refused
        s.others = others
        s.newer = newer
        return s
    }

    fun entity(t: Table, id: String): Entity? = tables[t]?.get(id)
    fun row(t: Table, id: String): Row? = entity(t, id)?.row
    fun live(t: Table, id: String): Entity? = entity(t, id)?.takeUnless { it.deleted }
    fun all(t: Table): List<Entity> = tables[t]?.values.orEmpty().toList()
    fun allLive(t: Table): List<Entity> = all(t).filterNot { it.deleted }
    fun isMarked(t: Table, id: String) = marks[t]?.contains(id) == true
    fun marked(t: Table): List<String> = marks[t].orEmpty().toList()

    /** As it is, without sending it */
    fun keep(t: Table, id: String, e: Entity) {
        tables[t]!![id] = e
        changed(t)
    }

    /** As it is, to be sent */
    fun put(t: Table, row: Row) {
        val id = row["id"].string!!
        marks[t]!!.add(id)
        keep(t, id, t.make(row))
    }

    /** [now] by the clock of the server */
    fun write(t: Table, id: String, fields: Row, now: Long) {
        val old = entity(t, id)
        // A new edit is always later than the previous one, even if the device clock is behind.
        put(t, old?.row.orEmpty().edited(id, fields, maxOf(now, (old?.updated ?: 0) + 1)))
    }

    // File

    fun encode(): Row = row(
        "rows" to tables.entries.associate { (t, rows) -> t.key to rows.values.map { it.row } }, "dirty" to marks.entries.associate { (t, ids) -> t.key to ids },
        "cursor" to cursor, "reading" to reading, "others" to others,
        "newer" to newer.mapValues { (_, row) -> row?.let { listOf(it.table.key, it.id) } },
    )

    // Sync. [held] are rows that have to wait.

    private fun mayGo(t: Table, e: Entity) = RowId(t, e.id).let { refused[it] != e.updated && (newer.isEmpty() || it !in newer.values) }

    private fun waiting(held: (Table, String) -> Boolean) = marks.flatMap { (t, ids) -> ids.mapNotNull { id -> tables[t]!![id]?.takeIf { mayGo(t, it) && !held(t, id) }?.let { t to it } } }

    /** Whether there is something to send or to read. */
    fun isWaiting(held: (Table, String) -> Boolean) = cursor.isEmpty() || marks.any { (t, ids) -> ids.any { id -> tables[t]!![id]?.let { mayGo(t, it) && !held(t, id) } == true } }

    /** Rows to send, at most [limit]. A list goes after its tasks: otherwise the other devices would think that they are to be kept. */
    fun outgoing(limit: Int = 300, size: Int = 1_000_000, held: (Table, String) -> Boolean): Changes {
        if (reading || cursor.isEmpty()) return emptyMap()
        var room = size
        return waiting(held).sortedBy { (t, e) -> if (t == Table.LISTS && e.deleted) Table.entries.size else t.ordinal }.take(limit)
            .takeWhile { (_, e) -> (room > 0).also { room -= 300 + ((e as? TaskItem)?.note?.length ?: 0) * 2 } }
            .groupBy({ it.first }, { it.second.row })
    }

    /** Takes in the answer of the server to [sent]. */
    private fun merge(reply: Reply, sent: Changes) {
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
            keep(t, id, t.make(when {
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
                    keep(t, id, t.make(merged))
                    continue
                }
            }
            marks[t]!!.remove(id)
            keep(t, id, t.make(remote))
        }
        refused = kept
        cursor = reply.cursor
        reading = reply.more && (reading || reply.reset)
    }

    /** Takes notice of the names in the answer that say nothing about the row. If a damaged row is here, it is sent again. */
    fun merge(reply: Reply, sent: Changes, keys: Keys) {
        merge(reply, sent)
        if (others.isNotEmpty()) {
            val readable = reply.items.map { (t, r) -> keys.name(t, r["id"].string!!) }.toSet() + reply.damaged.keys
            others = others - readable
            newer = newer - readable
        }
        if (reply.damaged.isEmpty() && reply.newer.isEmpty()) return
        val here = tables.flatMap { (t, rows) -> rows.keys.map { keys.name(t, it) to RowId(t, it) } }.toMap()
        for ((name, rev) in reply.damaged) {
            val (t, id) = here[name] ?: continue
            keep(t, id, t.make(tables[t]!![id]!!.row + row("rev" to rev)))
            marks[t]!!.add(id)
        }
        others = others + reply.damaged.filterKeys { it !in here } + reply.newer
        newer = newer + reply.newer.mapValues { here[it.key] }
    }

    /** Checksum of the names and revisions, the same as on the server when both have the same data. */
    fun digest(keys: Keys): String {
        val all = others.entries.map { "${it.key}/${it.value}" } +
            tables.flatMap { (t, rows) -> rows.values.filter { it.row.rev > 0 }.map { keys.name(t, it.id) to it.row.rev } }.filter { it.first !in newer }.map { "${it.first}/${it.second}" }
        return all.sumOf { line -> sha256(line.toByteArray()).take(8).fold(0L) { n, b -> n shl 8 or (b.toLong() and 255) } }.toULong().toString(16).padStart(16, '0')
    }

    /** Compares every row with the server anew. */
    fun startOver() {
        for ((t, rows) in tables) {
            marks[t]!!.addAll(rows.keys)
            for ((id, e) in rows.toList()) keep(t, id, t.make(e.row + row("rev" to if (e.row.rev == 0L) 0 else -1)))
        }
        others = emptyMap()
        newer = emptyMap()
        cursor = ""
        reading = true
    }

    /** Old deletions do not have to take up space on every device. */
    fun forgetDeletions(keys: Keys, now: Long) {
        val oldest = now - KEEP_DELETED
        for ((t, rows) in tables) for (e in rows.values.filter { it.deleted && it.updated < oldest && it.id !in marks[t]!! && RowId(t, it.id) !in newer.values }) {
            others = others + (keys.name(t, e.id) to e.row.rev)
            rows.remove(e.id)
            changed(t)
        }
    }

    companion object {
        private const val KEEP_DELETED = 60 * 24 * 3600_000L

        /** @param current written by a version that encrypts */
        fun decode(o: Row, kinds: List<Table>, current: Boolean = true): RowStore? {
            val rows = o["rows"].obj ?: return null
            val s = RowStore(kinds)
            for (t in kinds) {
                o["dirty"].obj?.get(t.key).array.orEmpty().mapNotNullTo(s.marks[t]!!, JsonElement::string)
                rows[t.key].array.orEmpty().mapNotNull { it.obj }.map { t.make(if (current) it else it - "base") }.forEach { s.tables[t]!![it.id] = it }
            }
            s.cursor = o["cursor"].string.orEmpty()
            s.reading = o["reading"].bool ?: s.cursor.isEmpty()
            s.others = o["others"].obj.orEmpty().mapValues { it.value.long ?: 0 }
            s.newer = o["newer"].obj.orEmpty().mapValues { (_, row) -> row.array?.let { (t, id) -> Table.entries.find { it.key == t.string }?.let { RowId(it, id.string.orEmpty()) } } }
            // The versions before the encryption counted the changes in another way.
            if (!current) s.startOver()
            return s
        }
    }
}

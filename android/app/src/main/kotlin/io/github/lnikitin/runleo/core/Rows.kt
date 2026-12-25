package io.github.lnikitin.runleo.core

import java.security.MessageDigest
import kotlinx.serialization.json.jsonPrimitive

/*
 * Two versions of a row become one: every field has its own time of the last change, a stamp, and the later value wins.
 * The rules are the same as in server/app/merge.py, and tests/rules.json checks that they agree.
 *
 * `updated_at` is the time of the last change of a row, `stamps` holds the times of the fields that were changed earlier,
 * and `base` tells what an edited note, which has not been sent yet, started from; see server/app/sync.py.
 */

private val service = setOf("id", "updated_at", "stamps", "base")

/** Moving a task in its list does not bring it back after it was deleted on another device. */
private val silent = service + setOf("deleted", "position", "created_at")

/** The texts of deleted rows do not stay on the server: a row that comes back takes them from the other version. */
private val texts = listOf("title", "name", "note")

internal fun Row.stamp(field: String) = this["stamps"].obj?.get(field).long ?: this["updated_at"].long ?: 0

/** The row after an edit made at [time], which is later than all its stamps. [fields] may be a copy of a whole row. */
internal fun Row.edited(fields: Row, time: Long): Row {
    val new = fields - service
    val older = (keys - service - new.keys).associateWith { stamp(it) }
    return this - "stamps" + new + row("updated_at" to time) + if (older.isEmpty()) emptyMap() else row("stamps" to older)
}

/** Adds unsent local edits to the version of the server. Returns [remote] itself if nothing has to be sent. */
internal fun mergeRows(unsent: Row, remote: Row): Row {
    var local = unsent
    if (local["base"] == LOST && local["note"] == remote["note"]) {
        // Now it is known what both have in common.
        local = local - "base"
        if (local.stamp("note") > remote.stamp("note")) local = local + row("base" to row("note" to remote["note"], "at" to remote.stamp("note")))
    }
    val fields = remote.keys + local.keys - service
    val mine = fields.filter { f ->
        val difference = local.stamp(f) - remote.stamp(f)
        f in local && (difference > 0 || difference == 0L && remote[f].string == "" && local[f].string != "" ||
            // A note that has not been sent is joined with the one of the server by the server, whichever is later.
            f == "note" && "base" in local)
    }.toSet()
    if (mine.isEmpty()) return remote
    val stamps = fields.associateWith { if (it in mine) local.stamp(it) else remote.stamp(it) }.toMutableMap()
    val values = fields.associateWith { json((if (it in mine) local else remote)[it]) }.toMutableMap()
    val edited = stamps.filterKeys { it !in silent }.values.maxOrNull() ?: 0
    if (values["deleted"].bool == true && edited > stamps.getValue("deleted")) {
        values["deleted"] = json(false)
        stamps["deleted"] = edited
    }
    if (values["deleted"].bool != true) for ((gone, there) in listOf(remote to local, local to remote)) if (gone["deleted"].bool == true) {
        for (f in texts) if (gone[f].string.isNullOrEmpty() && values[f].string.isNullOrEmpty() && !there[f].string.isNullOrEmpty()) {
            values[f] = there.getValue(f)
            if (stamps.getValue(f) > there.stamp(f)) stamps[f] = stamps.getValue(f) + 1
        }
    }
    val updated = stamps.values.max()
    val older = stamps.filterValues { it != updated }
    return values + row("id" to remote["id"], "updated_at" to updated) +
        (if (older.isEmpty()) emptyMap() else row("stamps" to older)) + (local["base"]?.let { mapOf("base" to it) }).orEmpty()
}

/** The note comes from a server that has been restored from a copy since then. */
internal val LOST = json(mapOf("lost" to true))

/** The part of a row in the checksum that is compared with the server. */
internal fun Row.digest(table: Table): Long {
    val older = this["stamps"].obj.orEmpty().toSortedMap().entries.joinToString(",") { (f, s) -> "$f=${s.jsonPrimitive.content}" }
    val line = "${table.key}/${this["id"].string}/${this["updated_at"].long}/$older"
    return MessageDigest.getInstance("SHA-256").digest(line.toByteArray()).take(8).fold(0L) { n, b -> n shl 8 or (b.toLong() and 255) }
}

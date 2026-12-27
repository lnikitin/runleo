package io.github.lnikitin.asterleo.core

import java.util.Base64
import kotlinx.serialization.json.JsonElement

/*
 * Two versions of a row become one: every field has its own time of the last change, a stamp, and the later value wins; a
 * note is joined line by line. The rules are the same as in server/tools/asterleo.py, where the fields of a row are
 * described, and tests/rules.json checks that they agree.
 */

/** They stay on this device. */
private val local = setOf("rev", "base")
private val service = setOf("id", "updated_at", "stamps", "was") + local

/** Moving a task in its list does not bring it back after it was deleted on another device. */
private val silent = setOf("deleted", "position", "created_at")

/** Deleted means deleted: nothing of this is kept. */
private val texts = setOf("title", "name", "note", "was", "secret", "private")
internal const val MAX_NOTE = 100_000
private const val MAX_WAS = 100

internal val Row.rev get() = this["rev"].long ?: 0
internal val Row.deleted get() = this["deleted"].bool == true
internal fun Row.stamp(field: String) = this["stamps"].obj?.get(field).long ?: this["updated_at"].long ?: 0
private val Row.was get() = this["was"].array.orEmpty().mapNotNull { it.string }

/** The mark of the note in this row. Two edits never have the same one, even if the text is the same. */
internal val Row.version get() = version(this["note"].string.orEmpty(), stamp("note"))
private fun version(note: String, at: Long) = Base64.getUrlEncoder().encodeToString(sha256("$at/$note".toByteArray()).copyOf(6))

/** The row as the others get it. */
internal fun Row.wire(): Row = if (deleted) filterKeys { it !in local && it !in texts && !it.startsWith(FILE) } else this - local

/** What an edit of this note starts from. */
internal fun Row.noteBase(): Row = row("note" to this["note"].string.orEmpty(), "at" to stamp("note"))

internal fun pack(id: String, values: Row, stamps: Map<String, Long>, was: List<String>): Row {
    val updated = stamps.values.maxOrNull() ?: 0
    val older = stamps.filterValues { it != updated }
    return values + row("id" to id, "updated_at" to updated) + (if (older.isEmpty()) emptyMap() else row("stamps" to older)) +
        if (was.isEmpty()) emptyMap() else row("was" to was)
}

internal val Row.fields get() = this - service
internal val Row.stamps get() = fields.mapValues { stamp(it.key) }
internal val Row.kept get() = filterKeys { it in local }
internal fun Row.with(field: String, value: Any?, at: Long) = pack(this["id"].string!!, fields + row(field to value), stamps + (field to at), was) + kept

/** The row with the stamps that it had, but not with these fields and not with what is only known on this device */
internal fun Row.without(names: Set<String>): Row {
    val stamps = this["stamps"].obj.orEmpty() - names
    return this - local - names - "stamps" + if (stamps.isEmpty()) emptyMap() else row("stamps" to stamps)
}

internal fun Row.only(names: Set<String>): Row = filterKeys { it in names }.let { known -> pack(this["id"].string!!, known, known.mapValues { stamp(it.key) }, emptyList()) }

/** The fields with these names, and the others */
internal fun Row.split(names: Set<String>): Pair<Row, Row> = filterKeys { it in names } to this - names

private fun newest(marks: List<String>) = marks.asReversed().distinct().take(MAX_WAS).asReversed()

/** The row after an edit made at [time], which is later than all its stamps. [new] may be a copy of a whole row. */
internal fun Row.edited(id: String, new: Row, time: Long): Row {
    val fresh = new - service
    val changed = "note" in fresh && "note" in this
    return pack(id, fields + fresh, stamps + fresh.mapValues { time }, if (changed) newest(was + version) else was) +
        (if (changed) row("base" to noteBase()) else emptyMap()) + kept
}

private class Note(val text: String, val at: Long, val was: List<String>)

private fun Row.noteOrNull() = this["note"].string?.let { Note(it, stamp("note"), was) }

/** For [linear] and [copied] see [mergeRows]. */
private fun mergeNote(local: Row, remote: Row, linear: Boolean, copied: Boolean): Note? {
    val ours = local.noteOrNull() ?: return remote.noteOrNull()
    val theirs = remote.noteOrNull() ?: return ours
    val later = if (ours.at > theirs.at) ours else theirs
    if (ours.text == theirs.text) return later
    if (remote.version in ours.was) return ours
    if (local.version in theirs.was) return theirs
    val base = local["base"].obj?.let { Note(it["note"].string.orEmpty(), it["at"].long ?: 0, emptyList()) }
    val text = when {
        base != null && (linear || version(base.text, base.at) in theirs.was || copied && base.at < theirs.at) -> mergeText(base.text, theirs.text, ours.text)
        linear -> return theirs // it has not been edited here
        copied -> return later
        else -> joinText(theirs.text, ours.text)
    }.take(MAX_NOTE)
    // A new text is a new version.
    val at = later.at + if (text != ours.text && text != theirs.text || text == ours.text && later.at == theirs.at) 1 else 0
    if (text == theirs.text && at == theirs.at) return theirs
    return Note(text, at, newest(theirs.was + ours.was + remote.version + local.version))
}

/**
 * Adds unsent local edits to the version of the server.
 *
 * @param linear the version of the server comes after the one that this device started from
 * @param copied the server was restored from a copy, and the row has not changed there since then. The device has seen a
 *   later version of it or an earlier one. If neither is true, nobody knows what the two have in common.
 */
internal fun mergeRows(local: Row, remote: Row, linear: Boolean, copied: Boolean): Row {
    val values = HashMap<String, JsonElement>()
    val stamps = HashMap<String, Long>()
    for (f in local.keys + remote.keys - service - "note") {
        val source = if (f in local && (f !in remote || local.stamp(f) > remote.stamp(f))) local else remote
        values[f] = source.getValue(f)
        stamps[f] = source.stamp(f)
    }
    val note = mergeNote(local, remote, linear, copied)
    if (note != null) {
        values["note"] = json(note.text)
        stamps["note"] = note.at
    }
    val last = stamps.filterKeys { it !in silent }.values.maxOrNull() ?: 0
    val deleted = stamps["deleted"] ?: 0
    // An edit brings a task back, but a shared list that the user has left stays away until they join it again.
    if (values["deleted"].bool == true && (last > deleted && "done" !in values || values["is_default"].bool == true)) {
        values["deleted"] = json(false)
        stamps["deleted"] = maxOf(last, deleted)
    }
    val merged = pack(remote["id"].string!!, values, stamps, note?.was.orEmpty()) + row("rev" to remote["rev"])
    return if (note == null || note.text == remote["note"].string && note.at == remote.stamp("note")) merged else merged + row("base" to remote.noteBase())
}

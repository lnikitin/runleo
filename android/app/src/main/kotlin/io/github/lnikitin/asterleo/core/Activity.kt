package io.github.lnikitin.asterleo.core

enum class Deed { ASSIGNED, COMPLETED, ADDED }

/** Something that another member has done in a shared list. The rules are in server/tools/asterleo.py, see happened() and worth_telling(). */
data class Activity(val deed: Deed, /** Empty if nobody knows the member any more */ val who: String, val list: String, val task: String, val title: String, val at: Long)

/** How a task was before a sync, as far as it makes news */
data class Before(val done: Boolean, val assignee: String?)

/** The tasks of the shared lists before a sync. Only lists that have been read to the end are here, so that joining a list is not a hundred news. */
typealias Known = Map<String, Map<String, Before>>

private fun Row.text(field: String) = this[field].string?.takeIf { it.isNotEmpty() }

/** [old] is null if there was no such task. */
internal fun happened(old: Before?, new: Row, me: String, since: Long): Triple<Deed, String, Long>? {
    if (new.deleted) return null
    val done = new["is_completed"].bool == true
    val made = old == null && new.text("from") == null
    fun news(deed: Deed, by: String, on: String) = new.text(by)?.takeIf { it != me && new.stamp(on) > since }?.let { Triple(deed, it, new.stamp(on)) }
    if (new.text("assigned_to") == me && !done && (made || old != null && old.assignee != me)) news(Deed.ASSIGNED, "assigned_by", "assigned_to")?.let { return it }
    if (done && old?.done != true) news(Deed.COMPLETED, "completed_by", "is_completed")?.let { return it }
    return if (made && !done) news(Deed.ADDED, "created_by", "created_at") else null
}

/** Whether the change that this device sends is one that others want to hear of */
internal fun Row.worthTelling(me: String, told: Long): Boolean {
    if (deleted) return false
    val made = text("from") == null
    return made && text("created_by") == me && stamp("created_at") > told ||
        this["is_completed"].bool == true && text("completed_by") == me && stamp("is_completed") > told ||
        made && text("assigned_by") == me && text("assigned_to").let { it != null && it != me } && stamp("assigned_to") > told
}

val Database.known: Known
    get() = shared.filterValues { it.store.isReady }.mapValues { (_, s) -> s.store.allLive(Table.TASKS).associate { it.id to Before(it.row["is_completed"].bool == true, it.row["assigned_to"].string) } }

private const val DAY = 86_400_000L

/** What has happened since [before], the oldest first. After a day it is no news any more. */
fun Database.activity(before: Known, since: Long = time() + clock - DAY): List<Activity> = before.flatMap { (list, old) ->
    val s = shared[list] ?: return@flatMap emptyList()
    val me = member(list)
    val names = people(list).associate { it.id to it.name }
    s.store.allLive(Table.TASKS).mapNotNull { r -> happened(old[r.id], r.row, me, since)?.let { (deed, who, at) -> Activity(deed, names[who].orEmpty(), list, r.id, r.row.text("title").orEmpty(), at) } }
}.sortedWith(compareBy({ it.at }, { it.task }))

/** The latest that is there, for a phone that has been woken up and finds nothing new: another part of the app was faster. */
fun Database.latestActivity(since: Long) = activity(shared.mapValues { emptyMap() }, since).lastOrNull()

/** Whether the phones of the other members should hear of the rows that go to this list */
internal fun Database.isWorthTelling(list: String, sent: Changes): Boolean {
    val me = member(list)
    val told = settings["told"].obj?.get(list).long ?: 0
    return sent[Table.TASKS].orEmpty().any { it.worthTelling(me, told) }
}

internal fun Database.setTold(list: String, at: Long) = set("told", settings["told"].obj.orEmpty() + row(list to at))

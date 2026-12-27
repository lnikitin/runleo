package io.github.lnikitin.asterleo.core

import java.time.LocalDate

/**
 * What the user has chosen in the settings. It is a row of the account, so that all devices do the same. [normal] holds until
 * the user chooses, the same as in Microsoft To Do.
 */
enum class Choice(internal val field: String, internal val normal: Boolean) {
    /** New tasks go to the end of the list. */
    NEW_BELOW("new_below", false),
    /** A task that becomes important goes to the top. */
    IMPORTANT_FIRST("important_first", true),
    ASK_BEFORE_DELETING("ask_before_deleting", true),
    /** My Day has the tasks that are due today without being asked. */
    DUE_IN_MY_DAY("due_in_my_day", false),
    HIDE_EMPTY("hide_empty", false),
}

private const val SETTINGS = "settings"

private fun Database.about(kind: String): Row? = main.live(Table.VIEWS, viewId(kind))?.row

private fun Database.setAbout(kind: String, field: String, on: Boolean) =
    write(null, Table.VIEWS, viewId(kind), row("kind" to kind, field to on, "deleted" to false))

fun Database.chosen(what: Choice): Boolean = about(SETTINGS)?.get(what.field).bool ?: what.normal

fun Database.choose(what: Choice, on: Boolean) { if (chosen(what) != on) setAbout(SETTINGS, what.field, on) }

/** Whether the user has taken this built-in view out of the menu */
fun Database.hides(view: ViewRef): Boolean = about(view.kind)?.get("hidden").bool == true

fun Database.hide(view: ViewRef, on: Boolean) { if (hides(view) != on) setAbout(view.kind, "hidden", on) }

/** Whether the menu has this built-in view */
fun Database.shows(view: ViewRef, today: LocalDate = LocalDate.now()): Boolean = view == ViewRef.MyDay ||
    !hides(view) && (!chosen(Choice.HIDE_EMPTY) || (if (view == ViewRef.Completed) done(view, today) else open(view, today)).isNotEmpty())

private fun away(day: LocalDate) = "-$day"

/** My Day has the task because the user wants so, or because it is due and the user has not sent it away for this day. */
internal fun TaskItem.isInMyDay(today: LocalDate, due: Boolean) = myDay == today || due && this.due == today && row["my_day"].string != away(today)

fun Database.isInMyDay(t: TaskItem, today: LocalDate = LocalDate.now()) = t.isInMyDay(today, chosen(Choice.DUE_IN_MY_DAY))

fun Database.setMyDay(id: String, on: Boolean, today: LocalDate = LocalDate.now()) {
    val byItself = !on && chosen(Choice.DUE_IN_MY_DAY) && task(id)?.due == today
    edit(Table.TASKS, id, "my_day" to if (on) "$today" else if (byItself) away(today) else null)
}

fun Database.setImportant(id: String, on: Boolean) {
    val t = task(id)?.takeIf { it.isImportant != on } ?: return
    if (on && !t.isDone && chosen(Choice.IMPORTANT_FIRST)) edit(Table.TASKS, id, "is_important" to true, "position" to top(tasks))
    else edit(Table.TASKS, id, "is_important" to on)
}

/** All categories that tasks have, by name */
val Database.categories: List<String> get() = tasks.flatMap { it.categories }.distinct().sortedWith(compareBy({ it.lowercase() }, { it }))

fun Database.setCategories(id: String, categories: List<String>) {
    val new = categories.map { it.trim() }.filter { it.isNotEmpty() }.distinct()
    if (new != task(id)?.categories) edit(Table.TASKS, id, "categories" to new)
}

/** The color of a category, from 0 to 7, the same on all devices */
fun categoryTone(name: String): Int = Identifiers.named("category/$name").take(2).toInt(16) % 8

package io.github.lnikitin.asterleo.core

import java.time.LocalDate

/** Unfinished tasks of a view in the order in which it shows them. */
fun Database.open(view: ViewRef, today: LocalDate = LocalDate.now()): List<TaskItem> {
    // Sorting keeps the user's own order between equals.
    val open = tasks.filter { !it.isDone }
    return when (view) {
        ViewRef.MyDay -> chosen(Choice.DUE_IN_MY_DAY).let { due -> open.filter { it.isInMyDay(today, due) } }
        ViewRef.Important -> open.filter { it.isImportant }
        ViewRef.Planned -> open.filter { it.due != null }.sortedBy { it.due }
        ViewRef.Assigned -> open.filter(::isMine)
        ViewRef.All -> {
            val order = lists.withIndex().associate { (i, l) -> l.id to i }
            open.sortedBy { order[it.listId] ?: 0 }
        }
        ViewRef.Completed -> emptyList()
        is ViewRef.Of -> sorted(open.filter { it.listId == view.list }, list(view.list)?.sort)
    }
}

/** Finished tasks of a view, the latest first. */
fun Database.done(view: ViewRef, today: LocalDate = LocalDate.now()): List<TaskItem> {
    val due = chosen(Choice.DUE_IN_MY_DAY)
    return tasks.filter {
        it.isDone && when (view) {
            ViewRef.MyDay -> it.isInMyDay(today, due)
            ViewRef.Important, ViewRef.Planned, ViewRef.Assigned -> false
            ViewRef.All, ViewRef.Completed -> true
            is ViewRef.Of -> it.listId == view.list
        }
    }.sortedWith(compareBy<TaskItem> { -it.completed }.thenBy { it.id })
}

private fun sorted(tasks: List<TaskItem>, by: TaskSort?): List<TaskItem> = when (by) {
    TaskSort.IMPORTANT -> tasks.sortedByDescending { it.isImportant }
    TaskSort.DUE -> tasks.sortedWith(compareBy(nullsLast()) { it.due })
    TaskSort.MY_DAY -> tasks.sortedByDescending { it.myDay }
    TaskSort.TITLE -> tasks.sortedBy { it.title.lowercase() }
    TaskSort.CREATED -> tasks.sortedByDescending { it.created }
    null -> tasks
}

/** Who should do a task of a shared list. Null also if they have gone. */
fun Database.assignee(t: TaskItem): Person? = t.assignedTo?.let { knownMember(t, it) }
fun Database.completer(t: TaskItem): Person? = t.completedBy?.takeIf { t.isDone }?.let { knownMember(t, it) }
private fun Database.knownMember(t: TaskItem, member: String) = sharedList(t.listId)?.let { list -> people(list).find { it.id == member } }

/** Whether the user should do it */
fun Database.isMine(t: TaskItem): Boolean = t.assignedTo != null && sharedList(t.listId)?.let(::member) == t.assignedTo

/**
 * The colors of the members of a list, from 0 to 7. They follow from the ids, so that all devices show the same ones; up to
 * eight members have different ones.
 */
fun tones(members: List<String>): List<Int> {
    val out = LinkedHashMap<String, Int>()
    members.sorted().forEachIndexed { i, m ->
        val taken = out.values.drop(i - i % 8)
        var tone = (m.take(2).toIntOrNull(16) ?: 0) % 8
        while (tone in taken) tone = (tone + 1) % 8
        out[m] = tone
    }
    return members.map { out.getValue(it) }
}

/**
 * What a new task says about the member who should do it: “Buy paint @an” is “Buy paint” for Anna. The members that fit, in
 * their order, with the text without them; null if nobody is meant.
 */
fun mention(text: String, people: List<Person>): Pair<String, List<Person>>? {
    val at = text.lastIndexOf('@')
    if (at < 0 || at > 0 && !text[at - 1].isWhitespace()) return null  // an address of a mail
    val wanted = text.substring(at + 1).lowercase()
    val found = people.filter { p -> p.name.lowercase().let { it.startsWith(wanted) || wanted.isNotEmpty() && " $wanted" in it } }
    return if (found.isEmpty()) null else text.substring(0, at).trimEnd() to found
}

class Suggestions(val due: List<TaskItem>, val earlier: List<TaskItem>, val recent: List<TaskItem>) {
    val isEmpty get() = due.isEmpty() && earlier.isEmpty() && recent.isEmpty()
}

/** Tasks that may be worth adding to My Day. */
fun Database.suggestions(today: LocalDate = LocalDate.now()): Suggestions {
    val byItself = chosen(Choice.DUE_IN_MY_DAY)
    val (due, other) = tasks.filter { !it.isDone && !it.isInMyDay(today, byItself) }.partition { it.due != null && it.due <= today }
    val (earlier, recent) = other.partition { it.myDay != null }
    return Suggestions(due, earlier.sortedByDescending { it.myDay }.take(10), recent.sortedByDescending { it.created }.take(10))
}

/** @property inside tasks where only a step or the note matches, with the matching text */
class Found(val tasks: List<TaskItem> = emptyList(), val inside: List<Pair<TaskItem, String>> = emptyList())

fun Database.search(query: String): Found {
    val needle = query.trim().lowercase()
    if (needle.isEmpty()) return Found()
    val steps = steps.groupBy { it.taskId }
    val (titles, others) = tasks.sortedBy { it.isDone }.partition { needle in it.title.lowercase() }
    return Found(titles, others.mapNotNull { t ->
        val texts = steps[t.id].orEmpty().map { it.title } + plainNote(t.note).lines() + t.categories
        texts.find { needle in it.lowercase() }?.let { t to it.trim() }
    })
}

/** Reminders of unfinished tasks after [after], the nearest first. */
fun Database.reminders(after: Long, until: Long = Long.MAX_VALUE): List<TaskItem> =
    tasks.filter { !it.isDone && it.reminder != null && it.reminder > after && it.reminder <= until }.sortedWith(compareBy({ it.reminder }, { it.id }))

package io.github.lnikitin.asterleo.core

/** The fields are read once, when a row arrives or changes, and not at every redraw of a list. */
sealed class Entity(val row: Row) {
    val id = row["id"].string.orEmpty()
    val position = row["position"].double ?: 0.0
    val created = row["created_at"].long ?: 0
    internal val updated = row["updated_at"].long ?: 0
    val deleted = row["deleted"].bool == true

    protected fun text(key: String) = row[key].string.orEmpty()
    protected fun flag(key: String) = row[key].bool == true

    override fun equals(other: Any?) = this === other || other is Entity && other.javaClass == javaClass && other.row == row
    override fun hashCode() = id.hashCode()

    companion object {
        val order = compareBy<Entity>({ it.position }, { it.id })
    }
}

class ListGroup(row: Row) : Entity(row) {
    val name = text("name")
}

enum class TaskSort { IMPORTANT, DUE, MY_DAY, TITLE, CREATED;

    val key get() = name.lowercase()
}

class TaskList(row: Row) : Entity(row) {
    /** The apps show the default list under a translated name. */
    val name = text("name")
    val groupId = row["group_id"].string
    val color = row["color"].string
    val sort = row["sort_by"].string?.let { s -> TaskSort.entries.find { it.key == s } }
    val showCompleted = row["show_completed"].bool != false
    val isDefault = flag("is_default")
}

class TaskItem(row: Row) : Entity(row) {
    val files = row.files
    val listId = text("list_id")
    val title = text("title")
    val note = text("note")
    val isDone = flag("is_completed")
    val completed = row["completed_at"].long ?: 0
    val isImportant = flag("is_important")
    val myDay = parseDay(row["my_day"].string)
    val due = parseDay(row["due_date"].string)
    val reminder = row["reminder_at"].long
    val recurrence = Recurrence.parse(row["recurrence"].string)
    /** The member of the shared list who should do it. They may have gone, see [assignee]. */
    val assignedTo = row["assigned_to"].string
    val completedBy = row["completed_by"].string
    val categories = row["categories"].array.orEmpty().mapNotNull { it.string }
}

class Step(row: Row) : Entity(row) {
    val taskId = text("task_id")
    val title = text("title")
    val isDone = flag("is_completed")
}

/** Settings of a built-in view. */
class ViewSettings(row: Row) : Entity(row) {
    val color = row["color"].string
}

/** A row that no screen shows */
class Plain(row: Row) : Entity(row)

enum class Table(internal val make: (Row) -> Entity) {
    GROUPS(::ListGroup), LISTS(::TaskList), TASKS(::TaskItem), STEPS(::Step), VIEWS(::ViewSettings),
    /** Shared lists with their secrets */
    SPACES(::Plain),
    /** What the user alone decides about tasks in shared lists */
    OWN(::Plain),
    /** Members of a shared list */
    PEOPLE(::Plain);

    val key = name.lowercase()

    internal companion object {
        /** Those of an account and those of a shared list */
        val ACCOUNT = listOf(GROUPS, LISTS, TASKS, STEPS, VIEWS, SPACES, OWN)
        val SHARED = listOf(LISTS, TASKS, STEPS, PEOPLE)
    }
}

/** What a screen shows: a built-in view or a list. */
sealed class ViewRef(
    /** Name of the view in the shared data. */
    val kind: String,
) {
    data object MyDay : ViewRef("myday")
    data object Important : ViewRef("important")
    data object Planned : ViewRef("planned")
    /** Tasks of shared lists that the user should do */
    data object Assigned : ViewRef("assigned")
    data object All : ViewRef("all")
    data object Completed : ViewRef("completed")
    data class Of(val list: String) : ViewRef("list")

    val listId get() = (this as? Of)?.list

    companion object {
        /** The reverse of [toString] for the saved state of the screen: a kind or the id of a list. */
        fun parse(text: String): ViewRef = listOf(MyDay, Important, Planned, Assigned, All, Completed).find { it.kind == text } ?: Of(text)
    }
}

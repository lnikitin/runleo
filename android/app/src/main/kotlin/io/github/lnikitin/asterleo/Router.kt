package io.github.lnikitin.asterleo

import android.net.Uri
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.github.lnikitin.asterleo.core.Database
import io.github.lnikitin.asterleo.core.Link
import io.github.lnikitin.asterleo.core.TaskItem
import io.github.lnikitin.asterleo.core.ViewRef
import io.github.lnikitin.asterleo.core.bool
import io.github.lnikitin.asterleo.core.done
import io.github.lnikitin.asterleo.core.open
import java.time.LocalDate

sealed interface Screen {
    /** The three sections of the bar. */
    enum class Home : Screen { MY_DAY, PLANS, LISTS }
    data class List(val view: ViewRef) : Screen
    data class Task(val id: String) : Screen
    /** The note of a task */
    data class Note(val id: String) : Screen
    data object Search : Screen
    data object Settings : Screen
    /** Signing in again when the server no longer accepts the device. */
    data object SignIn : Screen
    /** Shows the recovery code of the account. */
    data object Code : Screen
    /** Entering the code after another device has started over with a new key. */
    data object EnterCode : Screen
    /** From Microsoft To Do. */
    data object Import : Screen
}

/** A new task takes its first settings from the screen the user is on. */
data class Draft(val list: String? = null, val myDay: Boolean = false, val important: Boolean = false, val due: LocalDate? = null, val shared: Shared? = null)

/** What another app has shared for a new task */
data class Shared(val title: String, val note: String, val files: List<Uri>)

/** Somebody has sent the user a link to a shared list. Without [link] it was damaged. */
class Invitation(val link: Link?)

/** What is open. */
class Router {
    val stack = mutableStateListOf<Screen>(Screen.Home.MY_DAY)
    var draft by mutableStateOf<Draft?>(null)
    /** Day chosen in Plans: a new task gets it as its due date. */
    var plansDay: LocalDate by mutableStateOf(LocalDate.now())
    /** Result of a sign-in in the browser. */
    var signIn by mutableStateOf<Uri?>(null)
    /** Answer of Microsoft to the request to read the tasks. */
    var import by mutableStateOf<Uri?>(null)

    var invitation by mutableStateOf<Invitation?>(null)

    /** Ids of the chosen tasks, while the user chooses several */
    var selection by mutableStateOf<Set<String>?>(null)
    /** What the search has found */
    var found: List<String> = emptyList()

    /** The tasks on the screen, in their order */
    fun choosable(db: Database, today: LocalDate): List<String> {
        fun shown(view: ViewRef): List<TaskItem> {
            val list = view.listId?.let(db::list)
            val done = view == ViewRef.Completed || view != ViewRef.Planned && list?.showCompleted != false && db.settings["done_open"].bool != false
            return db.open(view, today) + if (done) db.done(view, today) else emptyList()
        }
        return when (val s = stack.last { it is Screen.Home || it is Screen.List || it is Screen.Search }) {
            Screen.Home.MY_DAY -> shown(ViewRef.MyDay)
            Screen.Home.PLANS -> shown(ViewRef.Planned)
            is Screen.List -> shown(s.view)
            Screen.Search -> return found
            else -> emptyList()
        }.map { it.id }
    }

    fun toggle(task: String) {
        val old = selection.orEmpty()
        selection = (if (task in old) old - task else old + task).ifEmpty { null }
    }

    val home get() = stack.last { it is Screen.Home } as Screen.Home
    val top get() = stack.last()

    fun go(home: Screen.Home) {
        draft = null
        selection = null
        // Back leads from Plans and Lists to My Day.
        val new = if (home == Screen.Home.MY_DAY) listOf(home) else listOf(Screen.Home.MY_DAY, home)
        while (stack.size > new.size) stack.removeAt(stack.lastIndex)
        new.forEachIndexed { i, s -> if (i < stack.size) { if (stack[i] != s) stack[i] = s } else stack.add(s) }
    }

    fun open(screen: Screen) {
        draft = null
        selection = null
        if (screen is Screen.Task) stack.removeAll { it is Screen.Task || it is Screen.Note }
        if (top != screen) stack.add(screen)
    }

    fun back() {
        selection = null
        if (stack.size > 1) stack.removeAt(stack.lastIndex)
    }
    fun close(screen: Screen) { if (stack.size > 1) stack.remove(screen) }

    fun add(today: LocalDate) {
        draft = when (val s = stack.last { it !is Screen.Task && it !is Screen.Note }) {
            is Screen.List -> Draft(list = s.view.listId, important = s.view == ViewRef.Important)
            Screen.Home.MY_DAY -> Draft(myDay = true)
            Screen.Home.PLANS -> Draft(due = maxOf(plansDay, today))
            else -> Draft()
        }
    }

    /** asterleo://myday, planned, add, task/ID, list/ID, list/ID/TASK, share/… and the results of a sign-in: auth, import. */
    fun follow(link: Uri) {
        val id = link.lastPathSegment.orEmpty()
        when (link.host) {
            "auth" -> signIn = link
            "import" -> { import = link; open(Screen.Import) }
            "share" -> invitation = Invitation(Link.find("$link"))
            "myday" -> go(Screen.Home.MY_DAY)
            "planned" -> go(Screen.Home.PLANS)
            "list" -> {
                go(Screen.Home.LISTS)
                open(Screen.List(ViewRef.Of(link.pathSegments.firstOrNull().orEmpty())))
                if (link.pathSegments.size > 1) open(Screen.Task(id))
            }
            "task" -> open(Screen.Task(id))
            "add" -> { go(Screen.Home.MY_DAY); add(LocalDate.now()) }
        }
    }

    // Android may close the app while it is in the background and open it again later.

    fun save() = ArrayList(stack.map { s ->
        when (s) {
            is Screen.Home -> s.name
            is Screen.List -> "list ${s.view.listId ?: s.view.kind}"
            is Screen.Task -> "task ${s.id}"
            is Screen.Note -> "note ${s.id}"
            else -> s.toString()
        }
    })

    fun restore(saved: List<String>) {
        val screens = saved.mapNotNull { s ->
            Screen.Home.entries.find { it.name == s } ?: when {
                s.startsWith("list ") -> Screen.List(ViewRef.parse(s.drop(5)))
                s.startsWith("task ") -> Screen.Task(s.drop(5))
                s.startsWith("note ") -> Screen.Note(s.drop(5))
                else -> listOf(Screen.Search, Screen.Settings, Screen.SignIn, Screen.EnterCode, Screen.Import).find { it.toString() == s }
            }
        }
        if (screens.firstOrNull() is Screen.Home) {
            stack.clear()
            stack.addAll(screens)
        }
    }
}

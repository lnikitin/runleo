package io.github.lnikitin.asterleo.core

import java.io.File
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URI
import java.net.URLEncoder
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.LocalTime
import java.time.ZoneId
import java.time.ZoneOffset
import java.util.Base64

/*
 * Import from Microsoft To Do. The device asks Microsoft itself: neither the permission nor the tasks pass through our
 * server. The rules are the same as in server/tools/import_ms_todo.py and asterleo.py, tests/rules.json checks that they agree.
 */

/** The app registration at Microsoft that the server uses. */
data class TodoAccess(val client: String, val tenant: String)

/**
 * What Microsoft had, as rows of Asterleo, and the tasks that need a look. [attachments]: those whose files are still only there,
 * [files]: the same tasks with their places there.
 */
class TodoData(val rows: Changes, val recurrence: List<String>, val attachments: List<String>, internal val files: Map<String, String>) {
    val hasFiles get() = files.isNotEmpty()
    internal fun leaving(tasks: List<String>) = TodoData(rows, recurrence, tasks, files)
}

/** Numbers of tasks, and of files */
data class Brought(val added: Int, val changed: Int, val same: Int, val deleted: Int, val files: Int = 0)

sealed class ImportException : Exception() {
    class Offline : ImportException()
    /** The user has pressed Cancel at Microsoft. */
    class Cancelled : ImportException()
    /** Microsoft does not let the app read the tasks of this account. */
    class Refused : ImportException()
    class Failed(val status: Int) : ImportException()
}

/** All calls block and can be interrupted. */
class MicrosoftToDo(private val access: TodoAccess, private val login: String = LOGIN, private val graph: String = GRAPH) {
    private fun form(vararg fields: Pair<String, String>) = fields.joinToString("&") { (k, v) -> "$k=${URLEncoder.encode(v, "UTF-8")}" }
    internal class Source(val id: String, val name: String, val size: Long)

    private val base get() = "$login/${path(access.tenant)}/oauth2/v2.0"

    /** Address of the page where the user signs in at Microsoft. */
    fun signInUrl(state: String, verifier: String) = "$base/authorize?" + form(
        "client_id" to access.client, "response_type" to "code", "redirect_uri" to REDIRECT, "response_mode" to "query", "scope" to SCOPE,
        "state" to state, "code_challenge" to Base64.getUrlEncoder().withoutPadding().encodeToString(sha256(verifier.toByteArray())),
        "code_challenge_method" to "S256", "prompt" to "select_account",
    )

    /** Exchanges the one-time code for a token that can only read tasks. The app forgets it after the import. */
    fun token(code: String, verifier: String): String {
        val (status, reply) = call("$base/token", null, form(
            "client_id" to access.client, "grant_type" to "authorization_code", "code" to code, "redirect_uri" to REDIRECT,
            "code_verifier" to verifier, "scope" to SCOPE,
        ))
        return reply["access_token"].string ?: throw if (status in 400..499) ImportException.Refused() else ImportException.Failed(status)
    }

    private fun call(url: String, token: String?, form: String? = null): Pair<Int, Row> = load(url, token, form) { from -> from?.use { parseObject(it.readBytes().decodeToString()) }.orEmpty() }

    private fun <T> load(url: String, token: String?, form: String? = null, read: (InputStream?) -> T): Pair<Int, T> {
        var attempt = 0
        while (true) {
            if (Thread.interrupted()) throw InterruptedException()
            val connection = URI(url).toURL().openConnection() as HttpURLConnection
            val status: Int
            try {
                connection.connectTimeout = 15_000
                connection.readTimeout = 60_000
                if (token != null) {
                    connection.setRequestProperty("Authorization", "Bearer $token")
                    connection.setRequestProperty("Prefer", "outlook.timezone=\"UTC\", outlook.body-content-type=\"text\"")
                }
                if (form != null) {
                    connection.doOutput = true
                    connection.outputStream.use { it.write(form.toByteArray()) }
                }
                status = connection.responseCode
                val reply = read(if (status < 400) connection.inputStream else connection.errorStream)
                if (status !in RETRY || attempt == ATTEMPTS) return status to reply
                Thread.sleep((connection.getHeaderField("Retry-After")?.toLongOrNull() ?: (1L shl attempt)).coerceIn(0, 60) * 1000)
            } catch (_: IOException) {
                // The code works only once: the request for the token is not repeated.
                if (form != null || attempt == ATTEMPTS) throw ImportException.Offline()
                Thread.sleep((1L shl attempt) * 500)
            } finally {
                connection.disconnect()
            }
            attempt++
        }
    }

    /** The files of a task. Their sizes are not exact. */
    internal fun files(token: String, task: String): List<Source> = pages("$graph/me/todo/$task/attachments", token).orEmpty()
        .filter { it["@odata.type"].string?.endsWith("taskFileAttachment") != false }.map { Source(it["id"].string.orEmpty(), it["name"].string.orEmpty(), it["size"].long ?: 0) }

    internal fun content(token: String, task: String, file: String, to: File) {
        val (status) = load("$graph/me/todo/$task/attachments/${path(file)}/\$value", token) { from -> to.outputStream().use { out -> from?.use { it.copyTo(out) } } }
        if (status == 401 || status == 403 || status == 404) throw ImportException.Refused()
        if (status != 200) throw ImportException.Failed(status)
    }

    /** Null if Microsoft does not understand the question. */
    private fun pages(first: String, token: String): List<Row>? {
        val rows = ArrayList<Row>()
        var url: String? = first
        while (url != null) {
            if (!url.startsWith("$graph/")) throw ImportException.Failed(0) // the token goes to Microsoft only
            val (status, reply) = call(url, token)
            if (status == 400) return null
            if (status == 401 || status == 403 || status == 404) throw ImportException.Refused()
            if (status != 200) throw ImportException.Failed(status)
            reply["value"].array.orEmpty().mapNotNullTo(rows) { it.obj }
            url = reply["@odata.nextLink"].string
        }
        return rows
    }

    /** Microsoft sometimes leaves out the link to the next page of lists, so it is asked for the rest until nothing new comes. */
    private fun lists(token: String): List<Row> {
        val lists = LinkedHashMap<String, Row>()
        while (true) {
            val found = pages("$graph/me/todo/lists?\$top=$PAGE" + if (lists.isEmpty()) "" else "&\$skip=${lists.size}", token).orEmpty().associateBy { it["id"].string.orEmpty() }
            if (lists.keys.containsAll(found.keys)) return lists.values.toList()
            lists += found
        }
    }

    /** All lists with their tasks and steps. [progress] gets the number of lists read, of all lists and of tasks. */
    fun read(token: String, progress: (Int, Int, Int) -> Unit = { _, _, _ -> }): List<Row> {
        val lists = lists(token)
        var count = 0
        return lists.mapIndexed { i, list ->
            progress(i, lists.size, count)
            val base = "$graph/me/todo/lists/${path(list["id"].string.orEmpty())}/tasks"
            val tasks = pages("$base?\$top=$PAGE&\$expand=checklistItems", token) ?: (pages("$base?\$top=$PAGE", token) ?: throw ImportException.Failed(400)).map {
                it + row("checklistItems" to pages("$base/${path(it["id"].string.orEmpty())}/checklistItems", token))
            }
            count += tasks.size
            list + row("tasks" to tasks)
        }.also { progress(lists.size, lists.size, count) }
    }

    companion object {
        const val LOGIN = "https://login.microsoftonline.com"
        const val GRAPH = "https://graph.microsoft.com/v1.0"
        const val REDIRECT = "asterleo://import"
        private const val SCOPE = "https://graph.microsoft.com/Tasks.Read"
        private const val PAGE = 100
        private const val ATTEMPTS = 6
        private val RETRY = setOf(429, 500, 502, 503, 504)

        private const val NAMESPACE = "6f1c1d0e-4a57-4c55-9d5b-0f6f3f0f2a11"
        private val weekdays = listOf("monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday")
        private val frequencies = mapOf(
            "daily" to Frequency.DAILY, "weekly" to Frequency.WEEKLY, "absoluteMonthly" to Frequency.MONTHLY, "relativeMonthly" to Frequency.MONTHLY,
            "absoluteYearly" to Frequency.YEARLY, "relativeYearly" to Frequency.YEARLY,
        )

        private fun path(id: String) = URLEncoder.encode(id, "UTF-8").replace("+", "%20")
        private fun id(name: String) = Identifiers.named(name, NAMESPACE)

        private fun moment(text: String?, zone: String? = null): Instant? {
            val time = runCatching { LocalDateTime.parse(text.orEmpty().removeSuffix("Z")) }.getOrNull() ?: return null
            return time.atZone(zone?.let { runCatching { ZoneId.of(it) }.getOrNull() } ?: ZoneOffset.UTC).toInstant()
        }

        private fun moment(v: Row?): Long? = v?.let { moment(it["dateTime"].string, it["timeZone"].string)?.toEpochMilli() }

        /** To Do keeps a date as the midnight of the place where the user has chosen it. */
        private fun day(v: Row?, local: ZoneId): LocalDate? {
            val named = runCatching { LocalDateTime.parse(v?.get("dateTime").string.orEmpty().removeSuffix("Z")) }.getOrNull() ?: return null
            fun midnight(t: LocalDateTime) = t.toLocalTime().withSecond(0).withNano(0) == LocalTime.MIDNIGHT
            if (midnight(named)) return named.toLocalDate()
            val at = moment(v!!["dateTime"].string, v["timeZone"].string)!!
            val here = at.atZone(local).toLocalDateTime()
            if (midnight(here)) return here.toLocalDate()
            return at.atZone(ZoneOffset.UTC).plusHours(12).toLocalDate() // chosen in another time zone
        }

        private fun text(body: Row?): String {
            var text = body?.get("content").string.orEmpty().replace("\r\n", "\n")
            if (body?.get("contentType").string == "html") {
                text = text.replace(Regex("""(?is)<(head|style|script)\b.*?</\1>"""), "")
                    .replace(Regex("""(?i)<br\s*/?>|</(p|div|li|tr|h[1-6])>"""), "\n").replace(Regex("""(?s)<[^>]*>"""), "")
                for ((name, sign) in listOf("nbsp" to " ", "lt" to "<", "gt" to ">", "quot" to "\"", "#39" to "'", "amp" to "&")) text = text.replace("&$name;", sign)
            }
            return text.trim().take(MAX_NOTE)
        }

        /** The rule and whether it says exactly the same. */
        private fun recurrence(v: Row?): Pair<Recurrence?, Boolean> {
            val p = v?.get("pattern").obj ?: return null to true
            val type = p["type"].string.orEmpty()
            val frequency = frequencies[type] ?: return null to false
            val days = if (frequency == Frequency.WEEKLY) p["daysOfWeek"].array.orEmpty().map { weekdays.indexOf(it.string?.lowercase()) + 1 } else emptyList()
            val day = p["dayOfMonth"].long?.toInt()?.takeIf { type.startsWith("absolute") && it > 0 }
            return Recurrence(frequency, p["interval"].long?.toInt() ?: 1, days, day) to
                (!type.startsWith("relative") && (v!!["range"].obj?.get("type").string ?: "noEnd") == "noEnd")
        }

        /** @param home the default list of Asterleo */
        fun convert(lists: List<Row>, home: String, local: ZoneId = ZoneId.systemDefault()): TodoData {
            val rows = Table.entries.associateWith { ArrayList<Row>() }
            val simplified = ArrayList<String>()
            val files = LinkedHashMap<String, String>()
            for ((i, list) in lists.withIndex()) {
                val kind = list["wellknownListName"].string
                val tasks = list["tasks"].array.orEmpty().mapNotNull { it.obj }
                if (kind == "flaggedEmails" && tasks.isEmpty()) continue // everybody has this list, and few use it
                val listId = if (kind == "defaultList") home else id(list["id"].string.orEmpty())
                // Microsoft does not say when a list was changed.
                if (kind != "defaultList") rows.getValue(Table.LISTS) += row(
                    "id" to listId, "name" to list["displayName"].string.orEmpty(), "position" to i + 1.0, "show_completed" to true, "created_at" to 1, "updated_at" to 1,
                )
                // To Do puts new tasks at the top.
                val sorted = tasks.map { (moment(it["createdDateTime"].string)?.toEpochMilli() ?: 0) to it }.sortedByDescending { it.first }
                for ((n, x) in sorted.withIndex()) {
                    val (created, t) = x
                    val source = t["id"].string.orEmpty()
                    val taskId = id(source)
                    val changed = moment(t["lastModifiedDateTime"].string)?.toEpochMilli() ?: created
                    val done = t["status"].string == "completed"
                    val (rule, exact) = recurrence(t["recurrence"].obj)
                    if (!exact) simplified += taskId
                    if (t["hasAttachments"].bool == true) files[taskId] = "lists/${path(list["id"].string.orEmpty())}/tasks/${path(source)}"
                    rows.getValue(Table.TASKS) += row(
                        "id" to taskId, "list_id" to listId, "title" to t["title"].string.orEmpty(), "note" to text(t["body"].obj),
                        "is_completed" to done, "is_important" to (t["importance"].string == "high"),
                        "completed_at" to if (done) moment(t["completedDateTime"].obj) ?: changed else null,
                        "due_date" to day(t["dueDateTime"].obj, local)?.toString(),
                        "reminder_at" to if (t["isReminderOn"].bool == true) moment(t["reminderDateTime"].obj) else null,
                        "recurrence" to rule?.encoded, "position" to n.toDouble(), "created_at" to created, "updated_at" to changed,
                    )
                    val steps = t["checklistItems"].array.orEmpty().mapNotNull { it.obj }.sortedBy { moment(it["createdDateTime"].string)?.toEpochMilli() ?: 0 }
                    for ((k, s) in steps.withIndex()) rows.getValue(Table.STEPS) += row(
                        "id" to id("$source/${s["id"].string}"), "task_id" to taskId, "title" to s["displayName"].string.orEmpty(),
                        "is_completed" to (s["isChecked"].bool == true), "position" to k.toDouble(), "created_at" to created, "updated_at" to changed,
                    )
                }
            }
            return TodoData(rows.filterValues { it.isNotEmpty() }, simplified, files.keys.toList(), files)
        }
    }
}

// A repeated import

/** What belongs together. A repeated import looks at each of these parts on its own. */
private val parts = mapOf(
    Table.LISTS to listOf(listOf("name")),
    Table.TASKS to listOf(listOf("title"), listOf("note"), listOf("is_completed", "completed_at"), listOf("is_important"), listOf("due_date", "recurrence"), listOf("reminder_at")),
    Table.STEPS to listOf(listOf("title"), listOf("is_completed")),
)

private fun mark(row: Row, part: List<String>): String {
    val text = (part - "completed_at").joinToString("/") { f -> row[f].let { v -> v.string ?: v.bool?.let { if (it) "1" else "0" } ?: v.long?.toString() ?: "" } }
    return Base64.getUrlEncoder().encodeToString(sha256(text.toByteArray()).copyOf(3))
}

/** The field `todo`: four characters for each part as it was in the other app. */
internal fun importMarks(table: Table, row: Row) = parts.getValue(table).joinToString("") { mark(row, it) }

/**
 * The fields that a repeated import changes in [old]. What has been changed only here stays. If a part has been changed in
 * both apps, the later change wins, but of two notes nothing is lost.
 */
internal fun imported(table: Table, old: Row, new: Row): Row {
    val before = old["todo"].string.orEmpty()
    val now = importMarks(table, new)
    val fields = HashMap<String, Any?>()
    for ((i, part) in parts.getValue(table).withIndex()) {
        val was = before.drop(i * 4).take(4)
        val there = now.substring(i * 4, i * 4 + 4)
        val here = mark(old, part)
        if (there == was || there == here) continue
        if (was == here || new.stamp(part[0]) > old.stamp(part[0])) for (f in part) fields[f] = new[f]
        if (part[0] == "note" && was != here) fields["note"] = joinText(old["note"].string.orEmpty(), new["note"].string.orEmpty()).take(MAX_NOTE)
    }
    if (now != before) fields["todo"] = now
    return row(*fields.map { it.toPair() }.toTypedArray())
}

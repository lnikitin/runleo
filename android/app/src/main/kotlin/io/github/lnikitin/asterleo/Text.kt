package io.github.lnikitin.asterleo

import android.app.LocaleManager
import android.content.Context
import android.os.Build
import android.os.LocaleList
import android.text.format.DateFormat
import io.github.lnikitin.asterleo.core.ApiException
import io.github.lnikitin.asterleo.core.ImportException
import io.github.lnikitin.asterleo.core.Database
import io.github.lnikitin.asterleo.core.Frequency
import io.github.lnikitin.asterleo.core.NoRoom
import io.github.lnikitin.asterleo.core.Person
import io.github.lnikitin.asterleo.core.Recurrence
import io.github.lnikitin.asterleo.core.Room
import io.github.lnikitin.asterleo.core.TaskList
import io.github.lnikitin.asterleo.core.TaskSort
import io.github.lnikitin.asterleo.core.ViewRef
import io.github.lnikitin.asterleo.core.day
import io.github.lnikitin.asterleo.core.string
import io.github.lnikitin.asterleo.core.weekday
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

val languages = mapOf("ru" to "Русский", "en" to "English", "uz" to "O‘zbekcha")

/** Language of the interface: ru, en or uz. */
var language = "en"
    private set
private var hours24 = true

/** Android 13 and later keep the language of an app in the system settings, earlier versions leave it to the app. */
fun Context.applyLanguage(db: Database) {
    val chosen = if (Build.VERSION.SDK_INT >= 33) null else db.settings["lang"].string
    language = (chosen ?: resources.configuration.locales[0].language).takeIf { it in languages } ?: "en"
    hours24 = DateFormat.is24HourFormat(this)
}

/** The chosen language or null for that of the system. */
fun Context.chosenLanguage(db: Database): String? =
    if (Build.VERSION.SDK_INT >= 33) getSystemService(LocaleManager::class.java).applicationLocales.takeIf { !it.isEmpty }?.get(0)?.language
    else db.settings["lang"].string

fun Context.chooseLanguage(code: String?, model: Model) {
    if (Build.VERSION.SDK_INT >= 33) {
        getSystemService(LocaleManager::class.java).applicationLocales = if (code == null) LocaleList.getEmptyLocaleList() else LocaleList.forLanguageTags(code)
    } else {
        model.edit { set("lang", code) }
        applyLanguage(model.db)
    }
}

/** Translates an English text and fills in {0}, {1}. Texts.kt is made by android/tools/strings.py. */
fun tr(text: String, vararg args: Any): String {
    val row = texts[text]
    val start = when (language) { "ru" -> row?.first; "uz" -> row?.second; else -> null } ?: text
    return args.indices.reversed().fold(start) { s, i -> s.replace("{$i}", "${args[i]}") } // {0} may be any text of the user
}

/** Inside a phrase, where Russian and Uzbek need a small letter. */
fun String.inPhrase() = if (language == "en") this else replaceFirstChar { it.lowercase() }

private fun russian(n: Int, one: String, few: String, many: String) =
    if (n % 10 == 1 && n % 100 != 11) one else if (n % 10 in 2..4 && n % 100 !in 12..14) few else many

fun taskCount(n: Int) = when (language) {
    "ru" -> "$n ${russian(n, "задача", "задачи", "задач")}"
    "uz" -> "$n ta vazifa"
    else -> if (n == 1) "1 task" else "$n tasks"
}

fun doneCount(n: Int) = when (language) {
    "ru" -> "$n ${russian(n, "завершена", "завершены", "завершено")}"
    "uz" -> "$n tasi bajarilgan"
    else -> "$n completed"
}

// Dates

private fun LocalDate.format(pattern: String) = format(DateTimeFormatter.ofPattern(pattern, Locale.forLanguageTag(language))).replaceFirstChar { it.uppercase() }
private val dayMonth get() = if (language == "uz") "d-MMMM" else "d MMMM"

/** Monday first. */
val shortWeekdays
    get() = when (language) {
        "ru" -> listOf("Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс")
        "uz" -> listOf("Du", "Se", "Cho", "Pa", "Ju", "Sha", "Ya")
        else -> listOf("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")
    }
val LocalDate.shortWeekday get() = shortWeekdays[weekday - 1]

/** 25 December */
val LocalDate.dateText get() = format(dayMonth)
/** Friday, 25 December */
val LocalDate.fullText get() = format("EEEE, $dayMonth")
val LocalDate.weekdayText get() = format("EEEE")
val LocalDate.monthText get() = format("LLLL yyyy")
val LocalDate.dateYearText get() = format(if (language == "uz") "d-MMMM, yyyy" else "d MMMM yyyy")

/** Today, Tomorrow or a date. */
fun LocalDate.text(today: LocalDate): String = when (toEpochDay() - today.toEpochDay()) {
    0L -> tr("Today")
    1L -> tr("Tomorrow")
    -1L -> tr("Yesterday")
    else -> "$shortWeekday, ${if (year == today.year) dateText else dateYearText}"
}

fun timeText(at: Long): String =
    Instant.ofEpochMilli(at).atZone(ZoneId.systemDefault()).format(DateTimeFormatter.ofPattern(if (hours24) "H:mm" else "h:mm a", Locale.forLanguageTag(language)))
val use24Hours get() = hours24

/** The time alone on [today], otherwise with the date. */
fun reminderText(at: Long, today: LocalDate): String = if (at.day() == today) timeText(at) else "${at.day().text(today)}, ${timeText(at)}"

// Names

val Recurrence.label: String
    get() {
        if (isWeekdays) return tr("Weekdays")
        val base = when (frequency) {
            Frequency.DAILY -> if (interval == 1) tr("Daily") else tr("Every {0} days", interval)
            Frequency.WEEKLY -> if (interval == 1) tr("Weekly") else tr("Every {0} weeks", interval)
            Frequency.MONTHLY -> if (interval == 1) tr("Monthly") else tr("Every {0} months", interval)
            Frequency.YEARLY -> if (interval == 1) tr("Yearly") else tr("Every {0} years", interval)
        }
        return if (days.isEmpty()) base else "$base: ${days.joinToString { shortWeekdays[it - 1].lowercase() }}"
    }

/** The default list cannot be renamed, so its name follows the interface language. */
val TaskList.title get() = if (isDefault) tr("Tasks") else name

/** Not every member gives a name. */
val Person.title get() = name.ifEmpty { tr("Without a name") }

fun ViewRef.title(db: Database): String = when (this) {
    ViewRef.MyDay -> tr("My Day")
    ViewRef.Important -> tr("Important")
    ViewRef.Planned -> tr("Plans")
    ViewRef.Assigned -> tr("Assigned to me")
    ViewRef.All -> tr("All")
    ViewRef.Completed -> tr("Completed")
    is ViewRef.Of -> db.list(list)?.title.orEmpty()
}

val TaskSort.label
    get() = when (this) {
        TaskSort.IMPORTANT -> tr("By importance")
        TaskSort.DUE -> tr("By due date")
        TaskSort.MY_DAY -> tr("Added to My Day")
        TaskSort.TITLE -> tr("Alphabetically")
        TaskSort.CREATED -> tr("By creation date")
    }

fun sizeText(bytes: Long): String {
    val (number, large) = io.github.lnikitin.asterleo.core.sizeText(bytes)
    val own = if (language == "en") number else number.replace('.', ',')
    return if (large) tr("{0} MB", own) else tr("{0} KB", own)
}

/** Why the file [name] cannot be added to a task */
fun NoRoom.text(name: String, room: Room?) = when (this) {
    NoRoom.LARGE -> tr("“{0}” is too large. A file can take up to {1}.", name, sizeText(room?.file ?: 0))
    NoRoom.TASK -> tr("The files of one task can take up to {0} together.", sizeText(room?.task ?: 0))
    NoRoom.FULL -> tr("There is no more room for files: {0} of {1} are taken. Delete files you no longer need.", sizeText(room?.used ?: 0), sizeText(room?.limit ?: 0))
    NoRoom.UNREADABLE -> tr("“{0}” cannot be read.", name)
}

/** The same in short, for a file that is on its way */
val NoRoom.short
    get() = when (this) {
        NoRoom.LARGE -> tr("The file is too large")
        NoRoom.TASK, NoRoom.FULL -> tr("No room for this file")
        NoRoom.UNREADABLE -> tr("The file cannot be read")
    }

val ApiException.fileText get() = if (this is ApiException.Server && status == 404) tr("The file is not on the server any more") else text

val ApiException.text
    get() = when (this) {
        is ApiException.Offline -> tr("Cannot reach the server")
        is ApiException.NotAsterleo -> tr("There is no Asterleo server at this address")
        is ApiException.NotProtected -> tr("Without https:// your password could be read on its way. Only a server in your own network may do without it.")
        is ApiException.OldServer -> tr("The server needs an update to sync with this version of the app")
        is ApiException.OldApp -> tr("Update the app to keep syncing")
        is ApiException.Moved -> if (said.startsWith("http")) tr("The server is now at another address: {0}", said) else tr("Update the app to keep syncing")
        is ApiException.NeedsKey -> tr("The data is encrypted with a new key. Enter the recovery code.")
        is ApiException.WrongPassword -> tr("Wrong username or password")
        is ApiException.Unauthorized -> tr("Sign-in required")
        is ApiException.SignInFailed -> tr("Sign-in failed. Please try again.")
        is ApiException.LimitReached -> tr("Your account has reached its limit. Delete tasks you no longer need.")
        is ApiException.TooManyAttempts -> tr("Too many attempts, try again in 15 minutes")
        is ApiException.TooManyRequests -> tr("Too many requests. Try again later.")
        is ApiException.Damaged -> tr("The file is damaged")
        is ApiException.DiskFull -> tr("There is not enough space on this device")
        is ApiException.Server -> tr("Error {0}", status)
        is ApiException.Refused -> when (reason) {
            "cancelled" -> tr("Sign-in was cancelled")
            "not_allowed" -> tr("This account has no access. Ask the server administrator to add it.")
            "no_email" -> tr("The provider did not confirm the email address of this account")
            "disabled" -> tr("Your access has been turned off by the server administrator")
            else -> tr("Sign-in failed. Please try again.")
        }
    }

/** The same for what the user does with a shared list */
val ApiException.sharingText
    get() = when ((this as? ApiException.Server)?.status) {
        403 -> tr("The link is switched off. Ask the owner of the list for a new one.")
        404, 410 -> tr("This list is not shared any more")
        507 -> tr("There is no more room: a list can have 50 members, and an account 200 shared lists.")
        else -> text
    }

val ImportException.text
    get() = when (this) {
        is ImportException.Offline -> tr("Cannot reach Microsoft")
        is ImportException.Cancelled -> tr("Sign-in was cancelled")
        is ImportException.Refused -> tr("Microsoft did not allow access to the tasks. A work or school account may need the permission of its administrator.")
        is ImportException.Failed -> tr("Microsoft answered with an error: {0}. Please try again later.", status)
    }

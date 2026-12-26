package io.github.lnikitin.asterleo.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TimePicker
import androidx.compose.material3.TimePickerDialog
import androidx.compose.material3.rememberDatePickerState
import androidx.compose.material3.rememberTimePickerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import io.github.lnikitin.asterleo.core.Frequency
import io.github.lnikitin.asterleo.core.Recurrence
import io.github.lnikitin.asterleo.core.at
import io.github.lnikitin.asterleo.core.day
import io.github.lnikitin.asterleo.core.nextMonday
import io.github.lnikitin.asterleo.shortWeekday
import io.github.lnikitin.asterleo.shortWeekdays
import io.github.lnikitin.asterleo.timeText
import io.github.lnikitin.asterleo.tr
import io.github.lnikitin.asterleo.use24Hours
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.ZoneOffset

/** What a dialog with a calendar or a form is for. */
enum class Picking { DUE, REMINDER, RECURRENCE }

/** Menus with the usual choices for a task, each with a way to a precise one. */
@Composable
fun ChoiceMenu(
    what: Picking?, due: LocalDate?, reminder: Long?, rule: Recurrence?, close: () -> Unit,
    setDue: (LocalDate?) -> Unit, setReminder: (Long?) -> Unit, setRule: (Recurrence?) -> Unit,
) {
    val today = LocalModel.current.today
    var exact by remember { mutableStateOf<Picking?>(null) }
    fun act(body: () -> Unit) = { close(); body() }
    Menu(what == Picking.DUE, close) {
        MenuItem(tr("Today"), Icons.Calendar, onClick = act { setDue(today) })
        MenuItem(tr("Tomorrow"), Icons.Calendar, onClick = act { setDue(today.plusDays(1)) })
        MenuItem("${tr("Next week")}, ${today.nextMonday.shortWeekday}", Icons.Calendar, onClick = act { setDue(today.nextMonday) })
        HorizontalDivider(Modifier.padding(vertical = 4.dp))
        MenuItem(tr("Pick a date"), Icons.Calendar, onClick = act { exact = Picking.DUE })
        if (due != null) MenuItem(tr("Remove due date"), Icons.Close, danger = true, onClick = act { setDue(null) })
    }
    val ask = rememberNotificationPermission()
    fun remind(at: Long?) { setReminder(at); if (at != null) ask() }
    Menu(what == Picking.REMINDER, close) {
        val hour = LocalDateTime.now().hour + 3
        val nine = today.plusDays(1).at(9)
        val monday = today.nextMonday.at(9)
        if (hour < 24) MenuItem("${tr("Later today")}, ${timeText(today.at(hour))}", Icons.Bell, onClick = act { remind(today.at(hour)) })
        MenuItem("${tr("Tomorrow")}, ${timeText(nine)}", Icons.Bell, onClick = act { remind(nine) })
        MenuItem("${tr("Next week")}, ${today.nextMonday.shortWeekday} ${timeText(monday)}", Icons.Bell, onClick = act { remind(monday) })
        HorizontalDivider(Modifier.padding(vertical = 4.dp))
        MenuItem(tr("Pick a date and time"), Icons.Calendar, onClick = act { exact = Picking.REMINDER })
        if (reminder != null) MenuItem(tr("Remove reminder"), Icons.Close, danger = true, onClick = act { remind(null) })
    }
    Menu(what == Picking.RECURRENCE, close) {
        MenuItem(tr("Daily"), null, onClick = act { setRule(Recurrence(Frequency.DAILY)) })
        MenuItem(tr("Weekdays"), null, onClick = act { setRule(Recurrence.weekdays) })
        MenuItem(tr("Weekly"), null, onClick = act { setRule(Recurrence(Frequency.WEEKLY)) })
        MenuItem(tr("Monthly"), null, onClick = act { setRule(Recurrence(Frequency.MONTHLY)) })
        MenuItem(tr("Yearly"), null, onClick = act { setRule(Recurrence(Frequency.YEARLY)) })
        HorizontalDivider(Modifier.padding(vertical = 4.dp))
        MenuItem(tr("Custom"), null, onClick = act { exact = Picking.RECURRENCE })
        if (rule != null) MenuItem(tr("Do not repeat"), null, danger = true, onClick = act { setRule(null) })
    }
    when (exact) {
        Picking.DUE -> DayDialog(due ?: today, { exact = null }) { setDue(it) }
        Picking.REMINDER -> MomentDialog(reminder, { exact = null }) { remind(it) }
        Picking.RECURRENCE -> RuleDialog(rule, { exact = null }) { setRule(it) }
        null -> {}
    }
}

@Composable
private fun DayDialog(day: LocalDate, close: () -> Unit, set: (LocalDate) -> Unit) {
    val state = rememberDatePickerState(day.atStartOfDay().toInstant(ZoneOffset.UTC).toEpochMilli())
    DatePickerDialog(close, {
        TextAction(tr("Save"), {
            state.selectedDateMillis?.let { set(it.day(ZoneOffset.UTC)) }
            close()
        }, Modifier.testTag("day-save"))
    }, dismissButton = { TextAction(tr("Cancel"), close) }) { DatePicker(state) }
}

/** First the day, then the time. */
@Composable
private fun MomentDialog(moment: Long?, close: () -> Unit, set: (Long) -> Unit) {
    val start = remember { moment?.let { Instant.ofEpochMilli(it).atZone(ZoneId.systemDefault()).toLocalDateTime() } ?: LocalDateTime.now().plusHours(1).withMinute(0) }
    var day by remember { mutableStateOf<LocalDate?>(null) }
    val chosen = day
    if (chosen == null) {
        val state = rememberDatePickerState(start.toLocalDate().atStartOfDay().toInstant(ZoneOffset.UTC).toEpochMilli())
        DatePickerDialog(close, {
            TextAction(tr("Continue"), { day = state.selectedDateMillis?.day(ZoneOffset.UTC) }, Modifier.testTag("day-save"))
        }, dismissButton = { TextAction(tr("Cancel"), close) }) { DatePicker(state) }
        return
    }
    val time = rememberTimePickerState(start.hour, start.minute, use24Hours)
    TimePickerDialog(close, {
        TextAction(tr("Save"), {
            set(chosen.at(time.hour, time.minute))
            close()
        }, Modifier.testTag("time-save"))
    }, { Text(tr("Reminder"), Modifier.padding(bottom = 16.dp), style = Type.Section) }, dismissButton = { TextAction(tr("Back"), { day = null }) }) { TimePicker(time) }
}

@Composable
private fun RuleDialog(rule: Recurrence?, close: () -> Unit, set: (Recurrence) -> Unit) {
    val scheme = MaterialTheme.colorScheme
    var frequency by remember { mutableStateOf(rule?.frequency ?: Frequency.WEEKLY) }
    var interval by remember { mutableIntStateOf(rule?.interval ?: 1) }
    var days by remember { mutableStateOf(rule?.days.orEmpty().toSet()) }
    AlertDialog(
        close, {
            TextAction(tr("Save"), {
                set(Recurrence(frequency, interval, if (frequency == Frequency.WEEKLY) days else emptySet()))
                close()
            }, Modifier.testTag("rule-save"))
        },
        dismissButton = { TextAction(tr("Cancel"), close) }, title = { Text(tr("Repeat every"), style = Type.Sheet) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), Arrangement.spacedBy(16.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                    Step(Icons.Minus, tr("Less")) { interval = maxOf(1, interval - 1) }
                    Text("$interval", style = Type.Title, color = scheme.onSurface)
                    Step(Icons.Plus, tr("More")) { interval = minOf(99, interval + 1) }
                }
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    for ((f, name) in listOf(Frequency.DAILY to "days", Frequency.WEEKLY to "weeks", Frequency.MONTHLY to "months", Frequency.YEARLY to "years")) {
                        Chip(tr(name), f == frequency, { frequency = f })
                    }
                }
                if (frequency == Frequency.WEEKLY) Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(4.dp)) {
                    shortWeekdays.forEachIndexed { i, name ->
                        val on = i + 1 in days
                        Box(
                            Modifier.weight(1f).aspectRatio(1f).clip(CircleShape).background(if (on) scheme.primary else scheme.surfaceContainerHighest)
                                .clickable(role = Role.Checkbox) { days = if (on) days - (i + 1) else days + (i + 1) }.semantics { selected = on },
                            Alignment.Center,
                        ) { Text(name, style = Type.Tiny, color = if (on) scheme.onPrimary else scheme.onSurfaceVariant, maxLines = 1) }
                    }
                }
            }
        },
    )
}

@Composable
private fun Step(icon: ImageVector, label: String, act: () -> Unit) {
    val scheme = MaterialTheme.colorScheme
    Box(Modifier.size(48.dp).clip(CircleShape).background(scheme.secondaryContainer).clickable(role = Role.Button, onClick = act).semantics { contentDescription = label }, Alignment.Center) {
        Icon(icon, null, tint = scheme.onSecondaryContainer)
    }
}

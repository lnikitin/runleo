package io.github.lnikitin.asterleo.ui

import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.MaterialShapes
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.toShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.lnikitin.asterleo.Screen
import io.github.lnikitin.asterleo.core.TaskItem
import io.github.lnikitin.asterleo.core.ViewRef
import io.github.lnikitin.asterleo.core.monday
import io.github.lnikitin.asterleo.core.open
import io.github.lnikitin.asterleo.dateText
import io.github.lnikitin.asterleo.fullText
import io.github.lnikitin.asterleo.monthText
import io.github.lnikitin.asterleo.shortWeekday
import io.github.lnikitin.asterleo.shortWeekdays
import io.github.lnikitin.asterleo.text
import io.github.lnikitin.asterleo.tr
import io.github.lnikitin.asterleo.weekdayText
import java.time.LocalDate
import java.time.temporal.ChronoUnit
import kotlinx.coroutines.launch

/** Everything with a due date, day by day, under a strip with weeks or a month. */
@Composable
fun PlansScreen(rail: Boolean) {
    val model = LocalModel.current
    val router = LocalRouter.current
    val theme = LocalListTheme.current
    val scheme = MaterialTheme.colorScheme
    val today = model.today
    val open = remember(model.db) { model.db.open(ViewRef.Planned) }
    val late = open.filter { it.due!! < today }
    val days = open.filter { it.due!! >= today }.groupBy { it.due!! }.toList()
    val busy = remember(open) { open.mapNotNull { it.due }.toSet() }
    val color = theme.foreground(scheme, LocalDark.current)
    val state = rememberLazyListState()
    val scope = rememberCoroutineScope()
    val steps = stepCounts()
    val selected = (router.stack.lastOrNull { it is Screen.Task } as Screen.Task?)?.id
    var part by rememberSaveable { mutableIntStateOf(0) }
    var themes by remember { mutableStateOf(false) }

    /** Scrolls to the chosen day or to the next one with tasks. */
    fun choose(day: LocalDate) {
        router.plansDay = day
        var at = 1 // after the notice
        if (late.isNotEmpty()) at += late.size + 1
        if (day < today && late.isNotEmpty()) at = 1
        else for ((d, tasks) in days) {
            if (d >= day) break
            if (d != days.last().first) at += tasks.size + 1
        }
        scope.launch { state.animateScrollToItem(at) }
    }

    Box(Modifier.fillMaxSize()) {
        Backdrop(theme, Modifier.fillMaxSize())
        Column(Modifier.padding(top = topSpace(rail)), horizontalAlignment = Alignment.CenterHorizontally) {
            Column(Modifier.widthIn(max = 720.dp).padding(horizontal = 16.dp)) {
                Row(Modifier.fillMaxWidth().padding(start = 8.dp, bottom = 16.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                    Text(tr("Plans"), Modifier.weight(1f).semantics { heading() }, color, style = Type.Title)
                    RoundButton(Icons.Search, tr("Search"), { router.open(Screen.Search) })
                    OptionsButton(ViewRef.Planned, null) { themes = true }
                }
                Connected(listOf(tr("Week"), tr("Month")), part) { part = it }
                Box(Modifier.padding(top = 16.dp, bottom = 8.dp).animateContentSize()) {
                    if (part == 0) Weeks(today, router.plansDay, busy, color, ::choose) else Months(today, router.plansDay, busy, color, ::choose)
                }
            }
            Refreshable {
                LazyColumn(
                    Modifier.fillMaxSize().testTag("plans"), state, PaddingValues(16.dp, 4.dp, 16.dp, barSpace(rail)),
                    verticalArrangement = Arrangement.spacedBy(2.dp), horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    val wide = Modifier.widthIn(max = 720.dp)
                    item("notice") { SyncNotice(wide.padding(bottom = 10.dp)) }
                    fun section(key: String, title: String, right: String, tasks: List<TaskItem>, red: Boolean = false) {
                        item("head $key") { SectionHead(title, right, wide.padding(top = 8.dp, bottom = 6.dp), red) }
                        itemsIndexed(tasks, { _, t -> t.id }, { _, _ -> "task" }) { i, t ->
                            TaskRow(t, ViewRef.Planned, segment(i, tasks.size), wide.padding(bottom = if (i == tasks.lastIndex) 10.dp else 0.dp), steps[t.id], selected = t.id == selected)
                        }
                    }
                    if (late.isNotEmpty()) section("late", tr("Overdue"), "${late.size}", late, red = true)
                    for ((day, tasks) in days) section("$day", if (day <= today.plusDays(1)) day.text(today) else day.weekdayText, day.dateText, tasks)
                    if (open.isEmpty()) item("empty") { Empty(Icons.CalendarFilled, tr("Nothing planned"), tr("Tasks with a due date appear here."), wide) }
                }
            }
        }
    }
    if (themes) ThemeSheet(ViewRef.Planned) { themes = false }
}

@Composable
private fun Weeks(today: LocalDate, chosen: LocalDate, busy: Set<LocalDate>, color: Color, choose: (LocalDate) -> Unit) {
    val first = today.monday.minusWeeks(BEFORE.toLong())
    val pages = rememberPagerState(BEFORE) { 110 }
    HorizontalPager(pages) { n ->
        Row { for (i in 0L..6) Cell(first.plusWeeks(n.toLong()).plusDays(i), today, chosen, busy, color, Modifier.weight(1f), true, choose) }
    }
}

@Composable
private fun Months(today: LocalDate, chosen: LocalDate, busy: Set<LocalDate>, color: Color, choose: (LocalDate) -> Unit) {
    val first = today.withDayOfMonth(1).minusMonths(BEFORE.toLong())
    val pages = rememberPagerState(BEFORE + ChronoUnit.MONTHS.between(today.withDayOfMonth(1), chosen.withDayOfMonth(1)).toInt()) { 60 }
    Column {
        Text(first.plusMonths(pages.currentPage.toLong()).monthText, Modifier.padding(start = 8.dp, bottom = 8.dp), color, style = Type.Section)
        Row { for (d in shortWeekdays) Text(d, Modifier.weight(1f), color.copy(alpha = .7f), style = Type.Tiny, textAlign = TextAlign.Center) }
        HorizontalPager(pages, verticalAlignment = Alignment.Top) { n ->
            val month = first.plusMonths(n.toLong())
            Column {
                for (week in 0L..5) Row {
                    for (i in 0L..6) {
                        val day = month.monday.plusDays(week * 7 + i)
                        if (day.month == month.month) Cell(day, today, chosen, busy, color, Modifier.weight(1f), false, choose) else Box(Modifier.weight(1f))
                    }
                }
            }
        }
    }
}

private const val BEFORE = 8

@Composable
private fun Cell(day: LocalDate, today: LocalDate, chosen: LocalDate, busy: Set<LocalDate>, color: Color, modifier: Modifier, name: Boolean, choose: (LocalDate) -> Unit) {
    val scheme = MaterialTheme.colorScheme
    val isToday = day == today
    val label = day.fullText
    Column(
        modifier.clip(CircleShape).clickable(role = Role.Button) { choose(day) }.semantics(mergeDescendants = true) { contentDescription = label; selected = day == chosen },
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        if (name) Text(day.shortWeekday, Modifier.padding(bottom = 4.dp), color.copy(alpha = .7f), style = Type.Tiny)
        Box(
            Modifier.size(if (name) 46.dp else 38.dp).then(
                if (isToday) Modifier.background(scheme.primary, MaterialShapes.Cookie12Sided.toShape()) else if (day == chosen) Modifier.border(1.5.dp, color, CircleShape) else Modifier),
            Alignment.Center,
        ) {
            Text("${day.dayOfMonth}", style = Type.Strong.copy(fontSize = if (name) 18.sp else 16.sp, fontWeight = if (isToday) FontWeight.Bold else FontWeight.Medium),
                color = if (isToday) scheme.onPrimary else color.copy(alpha = if (day < today) .7f else 1f))
        }
        Box(Modifier.padding(top = if (name) 4.dp else 0.dp, bottom = 2.dp).size(6.dp).background(if (day in busy) (if (LocalListTheme.current.isVivid) Color.White else scheme.primary) else Color.Transparent, CircleShape))
    }
}

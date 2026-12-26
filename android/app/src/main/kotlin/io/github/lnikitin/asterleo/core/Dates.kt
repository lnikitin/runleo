package io.github.lnikitin.asterleo.core

import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneId

fun parseDay(iso: String?): LocalDate? = iso?.take(10)?.let { runCatching { LocalDate.parse(it) }.getOrNull() }

/** 1 = Monday. */
val LocalDate.weekday: Int get() = dayOfWeek.value
val LocalDate.monday: LocalDate get() = minusDays(weekday - 1L)
val LocalDate.nextMonday: LocalDate get() = plusDays(8L - weekday)

fun LocalDate.at(hour: Int, minute: Int = 0, zone: ZoneId = ZoneId.systemDefault()): Long =
    atTime(LocalTime.of(hour, minute)).atZone(zone).toInstant().toEpochMilli()

/** The day of a moment in milliseconds. */
fun Long.day(zone: ZoneId = ZoneId.systemDefault()): LocalDate = Instant.ofEpochMilli(this).atZone(zone).toLocalDate()

/** The same clock time [days] later, whatever daylight saving does in between. */
fun Long.plusDays(days: Long, zone: ZoneId = ZoneId.systemDefault()): Long =
    Instant.ofEpochMilli(this).atZone(zone).plusDays(days).toInstant().toEpochMilli()

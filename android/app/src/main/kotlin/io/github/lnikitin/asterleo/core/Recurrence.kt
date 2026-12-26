package io.github.lnikitin.asterleo.core

import java.time.LocalDate
import java.time.YearMonth

enum class Frequency { DAILY, WEEKLY, MONTHLY, YEARLY }

/**
 * @property days days of the week, 1 = Monday
 * @property day original day of the month: Jan 31, Feb 28, Mar 31
 */
class Recurrence(val frequency: Frequency, interval: Int = 1, days: Collection<Int> = emptyList(), val day: Int? = null) {
    val interval = maxOf(1, interval)
    val days = days.filter { it in 1..7 }.distinct().sorted()

    val isWeekdays get() = frequency == Frequency.WEEKLY && interval == 1 && days == listOf(1, 2, 3, 4, 5)

    val encoded: String
        get() = buildString {
            append("""{"freq":"${frequency.name.lowercase()}","interval":$interval""")
            if (days.isNotEmpty()) append(""","days":[${days.joinToString(",")}]""")
            if (day != null) append(""","day":$day""")
            append('}')
        }

    override fun equals(other: Any?) = other is Recurrence && other.encoded == encoded
    override fun hashCode() = encoded.hashCode()
    override fun toString() = encoded

    /** Remembers the day of the month if it is not set yet. */
    fun anchored(due: LocalDate) =
        if (day == null && frequency >= Frequency.MONTHLY) Recurrence(frequency, interval, days, due.dayOfMonth) else this

    fun withoutDay() = Recurrence(frequency, interval, days)

    private fun step(from: LocalDate): LocalDate = when (frequency) {
        Frequency.DAILY -> from.plusDays(interval.toLong())
        Frequency.WEEKLY -> {
            val first = days.firstOrNull()
            val later = days.firstOrNull { it > from.weekday }
            when {
                first == null -> from.plusWeeks(interval.toLong())
                later != null -> from.plusDays((later - from.weekday).toLong())
                else -> from.plusDays((7 * interval - from.weekday + first).toLong())
            }
        }
        Frequency.MONTHLY, Frequency.YEARLY -> {
            val month = YearMonth.from(from).plusMonths(interval * if (frequency == Frequency.YEARLY) 12L else 1L)
            month.atDay(minOf(day ?: from.dayOfMonth, month.lengthOfMonth()))
        }
    }

    /** The next date after [due], but no earlier than [today]. */
    fun next(due: LocalDate, today: LocalDate): LocalDate = generateSequence(step(due), ::step).first { it >= today }

    companion object {
        val weekdays = Recurrence(Frequency.WEEKLY, days = listOf(1, 2, 3, 4, 5))

        fun parse(text: String?): Recurrence? {
            val o = parseObject(text ?: return null) ?: return null
            val frequency = Frequency.entries.find { it.name.lowercase() == o["freq"].string } ?: return null
            return Recurrence(frequency, o["interval"].long?.toInt() ?: 1, o["days"].array.orEmpty().mapNotNull { it.long?.toInt() }, o["day"].long?.toInt())
        }
    }
}

package io.github.lnikitin.runleo.uitest

import io.github.lnikitin.runleo.core.Api
import io.github.lnikitin.runleo.core.Database
import io.github.lnikitin.runleo.core.Frequency
import io.github.lnikitin.runleo.core.Recurrence
import io.github.lnikitin.runleo.core.Storage
import io.github.lnikitin.runleo.core.Syncer
import io.github.lnikitin.runleo.core.Table
import io.github.lnikitin.runleo.core.ViewRef
import io.github.lnikitin.runleo.core.at
import java.io.File
import java.time.LocalDate
import java.util.UUID

/** The user's other device: fills the account with tasks and later changes them. */
class SecondDevice(folder: File, server: String) {
    private val storage = Storage(File(folder, "${UUID.randomUUID()}"))
    private val syncer = Syncer(storage)

    init {
        val s = Api(server).login("test", "test-password", "Tablet")
        storage.edit { signedIn(s.server, s.username, s.token) }
        syncer.sync()
    }

    val db: Database get() { syncer.sync(); return storage.db }

    fun <T> edit(change: Database.() -> T): T = storage.edit(change).also { syncer.sync() }

    /** The account from the design drafts. */
    fun fill() = edit {
        for (t in tasks) delete(Table.TASKS, t.id)
        for (l in lists) if (!l.isDefault) deleteList(l.id)
        for (g in groups) deleteGroup(g.id)
        val today = LocalDate.now()
        val trip = addList("Поездка в Ташкент")
        val islands = addList("Отпуск на островах")
        val work = addList("Работа")
        val own = addGroup("Личное")
        val home = addList("Дом", own)
        val sport = addList("Тренировки", own)
        val shopping = addList("Покупки", own)
        for ((list, theme) in listOf(trip to "uzbekistan", islands to "philippines", work to "city", home to "autumn", sport to "forest", shopping to "pink")) {
            setTheme(ViewRef.Of(list), theme)
        }
        setTheme(ViewRef.MyDay, "mountains")
        setTheme(ViewRef.Of(defaultList!!.id), "ocean")

        // New tasks go to the top of a list, so the last ones here come first.
        addTask("Собрать чемодан", trip)?.let { id -> repeat(8) { n -> addStep("Вещь ${n + 1}", id).let { s -> if (n < 3) edit(Table.STEPS, s, "is_completed" to true) } } }
        addTask("Обменять деньги", trip, due = today.plusDays(3))
        addTask("Купить билеты в Ташкент", trip, myDay = true)
        addTask("Регистрация на рейс", trip, important = true, due = today.plusDays(4), reminder = today.plusDays(4).at(9, 30))?.let { setNote(it, "Номер билета в письме авиакомпании", "") }
        for (title in listOf("Продлить паспорт", "Выбрать даты")) setDone(addTask(title, trip)!!, true)
        addTask("Забронировать билеты в музей", islands, due = today.plusDays(6))
        addTask("Крем от солнца", islands)
        addTask("Оплатить аренду", home, myDay = true, due = today.minusDays(1), recurrence = Recurrence(Frequency.MONTHLY))
        addTask("Генеральная уборка", home, due = today.plusDays(1), recurrence = Recurrence(Frequency.WEEKLY, 2))
        addTask("Собрать сумку на тренировку", sport)
        addTask("Продлить абонемент", sport, important = true, due = today.plusDays(6))
        addTask("Выбрать подарки", shopping, due = today.plusDays(1))
        addTask("Забрать посылку", due = today)
        setDone(addTask("Записаться к врачу", myDay = true)!!, true)
        val talk = addTask("Подготовить презентацию", work, important = true, myDay = true, due = today)!!
        setNote(talk, "Начать с выводов, таблицы убрать в приложение.", "")
        edit(Table.STEPS, addStep("Собрать цифры за квартал", talk), "is_completed" to true)
        addStep("Сделать слайды", talk)
    }
}

package io.github.lnikitin.asterleo.uitest

import io.github.lnikitin.asterleo.core.Api
import io.github.lnikitin.asterleo.core.Attachment
import io.github.lnikitin.asterleo.core.Choice
import io.github.lnikitin.asterleo.core.Database
import io.github.lnikitin.asterleo.core.Frequency
import io.github.lnikitin.asterleo.core.Keys
import io.github.lnikitin.asterleo.core.Recurrence
import io.github.lnikitin.asterleo.core.Storage
import io.github.lnikitin.asterleo.core.Syncer
import io.github.lnikitin.asterleo.core.Table
import io.github.lnikitin.asterleo.core.Vault
import io.github.lnikitin.asterleo.core.ViewRef
import io.github.lnikitin.asterleo.core.at
import io.github.lnikitin.asterleo.core.choose
import io.github.lnikitin.asterleo.core.hide
import java.io.File
import java.time.LocalDate
import java.util.UUID

/** The user's other device: fills the account with tasks and later changes them. Or that of somebody else, with the name [user]. */
class SecondDevice(folder: File, server: String, user: String? = null) {
    private val storage = Storage(File(folder, "${UUID.randomUUID()}"), object : Vault {
        override fun load() = null
        override fun save(secret: ByteArray?) {}
    })
    private val syncer = Syncer(storage)
    val sharing get() = syncer.sharing

    init {
        if (user != null) java.net.URI("$server/chaos?user=$user").toURL().readText()
        storage.signIn(Api(server).login(user ?: "test", "test-password", "Tablet"))
        if (user == null) check(syncer.unlock(Keys.read(code(folder).readText())!!))
        syncer.sync()
    }

    companion object {
        /** What the user has written down when the app showed the recovery code. */
        fun code(folder: File) = File(folder, "code")
    }

    val db: Database get() { syncer.sync(); return storage.db }

    fun <T> edit(change: Database.() -> T): T = storage.edit(change).also { syncer.sync() }

    fun addFile(task: String, name: String, content: ByteArray) {
        check(syncer.files.add(task, name, content.size.toLong()) { content.inputStream() } == null)
        syncer.files.send()
        syncer.sync()
    }

    fun read(file: Attachment): ByteArray = syncer.files.fetch(file).readBytes()

    /** The account from the design drafts. */
    fun fill(english: Boolean = false) = edit {
        fun say(russian: String, other: String) = if (english) other else russian
        for (c in Choice.entries) choose(c, c == Choice.IMPORTANT_FIRST)
        for (v in listOf(ViewRef.Important, ViewRef.Planned, ViewRef.All, ViewRef.Completed, ViewRef.Assigned)) hide(v, false)
        for (t in tasks) delete(Table.TASKS, t.id)
        for (l in lists) if (!l.isDefault) deleteList(l.id)
        for (g in groups) deleteGroup(g.id)
        val today = LocalDate.now()
        val trip = addList(say("Поездка в Ташкент", "Trip to Tashkent"))
        val islands = addList(say("Отпуск на островах", "Island vacation"))
        val work = addList(say("Работа", "Work"))
        val own = addGroup(say("Личное", "Personal"))
        val home = addList(say("Дом", "Home"), own)
        val sport = addList(say("Тренировки", "Workouts"), own)
        val shopping = addList(say("Покупки", "Shopping"), own)
        for ((list, theme) in listOf(trip to "uzbekistan", islands to "philippines", work to "city", home to "autumn", sport to "forest", shopping to "pink")) {
            setTheme(ViewRef.Of(list), theme)
        }
        setTheme(ViewRef.MyDay, "mountains")
        setTheme(ViewRef.Of(defaultList!!.id), "ocean")

        // New tasks go to the top of a list, so the last ones here come first.
        addTask(say("Собрать чемодан", "Pack the suitcase"), trip)?.let { id -> repeat(8) { n -> addStep(say("Вещь ${n + 1}", "Item ${n + 1}"), id).let { s -> if (n < 3) edit(Table.STEPS, s, "is_completed" to true) } } }
        addTask(say("Обменять деньги", "Exchange money"), trip, due = today.plusDays(3))
        addTask(say("Купить билеты в Ташкент", "Buy tickets to Tashkent"), trip, myDay = true)
        addTask(say("Регистрация на рейс", "Check in for the flight"), trip, important = true, due = today.plusDays(4), reminder = today.plusDays(4).at(9, 30))?.let { setNote(it, say("Номер билета в письме авиакомпании", "The ticket number is in the airline's email"), "") }
        for (title in listOf(say("Продлить паспорт", "Renew the passport"), say("Выбрать даты", "Choose the dates"))) setDone(addTask(title, trip)!!, true)
        addTask(say("Забронировать билеты в музей", "Book museum tickets"), islands, due = today.plusDays(6))
        addTask(say("Крем от солнца", "Sunscreen"), islands)
        addTask(say("Оплатить аренду", "Pay the rent"), home, myDay = true, due = today.minusDays(1), recurrence = Recurrence(Frequency.MONTHLY))
        addTask(say("Генеральная уборка", "Deep cleaning"), home, due = today.plusDays(1), recurrence = Recurrence(Frequency.WEEKLY, 2))
        addTask(say("Собрать сумку на тренировку", "Pack the gym bag"), sport)
        addTask(say("Продлить абонемент", "Renew the gym pass"), sport, important = true, due = today.plusDays(6))
        addTask(say("Выбрать подарки", "Choose gifts"), shopping, due = today.plusDays(1))
        addTask(say("Забрать посылку", "Pick up the parcel"), due = today)
        setDone(addTask(say("Записаться к врачу", "Make a doctor's appointment"), myDay = true)!!, true)
        val talk = addTask(say("Подготовить презентацию", "Prepare the presentation"), work, important = true, myDay = true, due = today)!!
        setNote(talk, say("Начать с выводов, таблицы убрать в приложение.", "Start with the conclusions, move the tables to the appendix."), "")
        edit(Table.STEPS, addStep(say("Собрать цифры за квартал", "Collect the figures for the quarter"), talk), "is_completed" to true)
        addStep(say("Сделать слайды", "Make the slides"), talk)
    }
}

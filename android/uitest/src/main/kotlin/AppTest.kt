package io.github.lnikitin.asterleo.uitest

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.SystemClock
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.BySelector
import androidx.test.uiautomator.Direction
import androidx.test.uiautomator.StaleObjectException
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiObject2
import androidx.test.uiautomator.Until
import com.google.zxing.common.BitMatrix
import com.google.zxing.qrcode.decoder.Decoder
import io.github.lnikitin.asterleo.core.Choice
import io.github.lnikitin.asterleo.core.Keys
import io.github.lnikitin.asterleo.core.Link
import io.github.lnikitin.asterleo.core.Table
import io.github.lnikitin.asterleo.core.ViewRef
import io.github.lnikitin.asterleo.core.choose
import io.github.lnikitin.asterleo.core.chosen
import io.github.lnikitin.asterleo.core.done
import io.github.lnikitin.asterleo.core.hides
import io.github.lnikitin.asterleo.core.open
import java.time.LocalDate
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.FixMethodOrder
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TestWatcher
import org.junit.runner.Description
import org.junit.runner.RunWith
import org.junit.runners.MethodSorters

private const val APP = "io.github.lnikitin.asterleo"

/** Walks through the app on an emulator against a real server and takes pictures of the screens. */
@RunWith(AndroidJUnit4::class)
@FixMethodOrder(MethodSorters.NAME_ASCENDING)
class AppTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val device = UiDevice.getInstance(instrumentation)
    private val context: Context = instrumentation.targetContext
    private val server = InstrumentationRegistry.getArguments().getString("server") ?: "http://10.0.2.2:18080"
    private val today get() = LocalDate.now()

    @get:Rule
    val onFailure = object : TestWatcher() {
        override fun failed(e: Throwable, description: Description) {
            shot("failure-${description.methodName}")
            android.util.Log.e("uitest", description.methodName, e)
            java.io.File(context.cacheDir, "screen.xml").let { f ->
                device.dumpWindowHierarchy(f)
                f.readText().chunked(3500).forEach { android.util.Log.i("uitest", it) }
            }
        }
    }

    private fun shell(command: String): String = device.executeShellCommand(command)
    private fun shot(name: String) { shell("screencap -p /sdcard/shots/$name.png") }
    private fun pause(ms: Long = 900) = SystemClock.sleep(ms)

    private fun find(what: BySelector, seconds: Int = 15): UiObject2 = device.wait(Until.findObject(what), seconds * 1000L) ?: lookAgain(what)

    /** Android 10 loses sight of an app now and then when a menu opens, though it is there and works: its main thread has to answer this. */
    private fun lookAgain(what: BySelector): UiObject2 {
        val answers = "View Hierarchy" in shell("dumpsys activity $APP/.MainActivity")
        val sees = device.hasObject(By.pkg(APP))
        android.util.Log.w("uitest", "$what is missing; the app answers: $answers, is seen: $sees")
        if (answers && !sees) {
            instrumentation.uiAutomation.run { serviceInfo = serviceInfo } // forgets what it knows of the windows
            device.wait(Until.findObject(what), 5000)?.let { return it }
        }
        throw AssertionError("$what is not on the screen" + if (answers) "" else ", and the app does not answer")
    }
    private fun text(s: String, seconds: Int = 15) = find(By.textContains(s), seconds)
    private fun id(s: String, seconds: Int = 15) = find(By.res(s), seconds)
    private fun gone(what: BySelector, seconds: Int = 10) = assertTrue("$what is still there", device.wait(Until.gone(what), seconds * 1000L))

    /** The screen may be drawn anew between looking for something and touching it: then it has to be looked for again. */
    private fun tap(s: String) {
        repeat(4) { try { return id(s).click() } catch (_: StaleObjectException) { pause(300) } }
        id(s).click()
    }

    /** Scrolls down to something and a little further, so that it can be touched. */
    private fun down(s: String) {
        fun once() = find(By.scrollable(true)).run {
            scrollUntil(Direction.DOWN, Until.hasObject(By.res(s)))
            scroll(Direction.DOWN, .3f)
        }
        for (n in 1..4) try { once(); break } catch (e: StaleObjectException) { if (n == 4) throw e; pause(300) }
        id(s)
    }

    /** Presses a button until [result] is there: the keyboard may move the button away at the very moment of the touch. */
    private fun press(button: String, result: String) {
        repeat(3) {
            try { device.findObject(By.res(button))?.click() } catch (_: StaleObjectException) {}
            if (device.wait(Until.hasObject(By.res(result)), 8000) == true) return
        }
        id(result)
    }

    private fun type(field: UiObject2, s: String) {
        field.click()
        pause(500)
        field.text = s
        pause(300)
    }

    private fun type(field: String, s: String, seconds: Int = 15) {
        repeat(4) { try { return type(id(field, seconds), s) } catch (_: StaleObjectException) { pause(300) } }
        type(id(field), s)
    }

    /** The keyboard may still type into the field that has just lost the focus. */
    private fun account(password: String) {
        for (i in 1..3) {
            type("username", "test")
            type("password", password)
            if (id("username").text == "test") return
        }
    }

    private fun launch(link: String? = null) {
        val intent = if (link == null) context.packageManager.getLaunchIntentForPackage(APP)!!
        else Intent(Intent.ACTION_VIEW, Uri.parse("asterleo://$link")).setClassName(APP, "$APP.MainActivity")
        context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        find(By.pkg(APP).depth(0))
    }

    /** What the QR code says. Its place is known: looking for it goes wrong now and then even in a perfect picture. */
    private fun qrCodeOnTheScreen(): String {
        val place = find(By.desc("QR")).visibleBounds
        val screen = instrumentation.uiAutomation.takeScreenshot().copy(android.graphics.Bitmap.Config.ARGB_8888, false)
        return (21..57 step 4).firstNotNullOf { n ->
            val code = BitMatrix(n)
            for (y in 0 until n) for (x in 0 until n) {
                val color = screen.getPixel(place.left + place.width() * (2 * x + 1) / (2 * n), place.top + place.height() * (2 * y + 1) / (2 * n))
                if (android.graphics.Color.luminance(color) < .5f) code.set(x, y)
            }
            runCatching { Decoder().decode(code).text }.getOrNull()
        }
    }

    private fun language(code: String) {
        assumeTrue(Build.VERSION.SDK_INT >= 33)
        shell("cmd locale set-app-locales $APP --user current --locales $code")
    }

    private fun signIn() {
        launch()
        val screen = device.wait({ d -> listOf("tab-my_day", "task-close", "server", "username").firstOrNull { d.hasObject(By.res(it)) } }, 10_000)
        if (screen == "tab-my_day" || screen == "task-close") return launch("myday").also { id("tab-my_day") }
        if (screen == "username") press("another-server", "server")
        type("server", server)
        press("connect", "username")
        account("test-password")
        // The account has a key already: this device gets it from the recovery code.
        press("sign-in", "code-entry")
        type("code-entry", SecondDevice.code(context.cacheDir).readText(), 30)
        press("code-continue", "tab-my_day")
        id("tab-my_day", 30)
    }

    @After
    fun online() { shell("cmd connectivity airplane-mode disable") }

    @Before
    fun prepare() {
        shell("mkdir -p /sdcard/shots")
        device.setOrientationNatural()
        if (Build.VERSION.SDK_INT >= 37) for (p in listOf(APP, context.packageName)) shell("pm grant $p android.permission.ACCESS_LOCAL_NETWORK")
    }

    @Test
    fun test1SignIn() {
        if (Build.VERSION.SDK_INT >= 33) language("ru")
        launch()
        id("server")
        pause()
        shot("01-server")
        type("server", "10.0.2.2:9")
        press("connect", "error")
        shot("02-wrong-address")
        type("server", server)
        press("connect", "username")
        account("wrong-password")
        press("sign-in", "error")
        shot("03-wrong-password")
        type("password", "test-password")
        // The first device of the account makes the key and shows the recovery code.
        press("sign-in", "code")
        val code = id("code", 30).contentDescription
        pause()
        shot("04-recovery-code")
        assertEquals("the QR code says something else", code, Keys.read(qrCodeOnTheScreen())?.recoveryCode)
        SecondDevice.code(context.cacheDir).writeText(code)
        press("code-saved", "tab-my_day")
        id("tab-my_day", 30)
        pause()
        shot("05-first-start")
        // Another phone would have to enter it.
        tap("tab-lists")
        tap("settings")
        down("sign-out")
        tap("sign-out")
        tap("yes")
        account("test-password")
        tap("sign-in")
        type("code-entry", code.dropLast(1) + if (code.last() == '7') '8' else '7', 30)
        pause()
        shot("06-enter-the-code")
        press("code-continue", "error")
        type("code-entry", code.lowercase())
        press("code-continue", "tab-my_day")
        id("tab-my_day", 30)
        tap("tab-lists")
        tap("settings")
        tap("recovery-code")
        assertEquals(code, id("code").contentDescription)
        device.pressBack()
        device.pressBack()
    }

    /** With the recovery code the account is open, and this screen is gone. From then on the app hears of every change, each time. */
    @Test
    fun test1SignInAgain() {
        val tablet = SecondDevice(context.cacheDir, server)
        val times = InstrumentationRegistry.getArguments().getString("again")?.toInt() ?: 3
        var late = 0
        for (n in 1..times) {
            launch()
            if (device.wait(Until.hasObject(By.res("tab-lists")), 8000) == true) {
                launch("myday")
                tap("tab-lists")
                tap("settings")
                down("sign-out")
                tap("sign-out")
                tap("yes")
            }
            signIn()
            // What was there before the sign-in has come with it, but only an app that listens gets this one.
            pause(1500)
            tablet.edit { addTask("Again $n", defaultList!!.id, myDay = true) }
            if (device.wait(Until.hasObject(By.textContains("Again $n")), 10_000) != true) late++.also { shot("06-late-$n") }
        }
        android.util.Log.i("uitest", "SYNC after signing in again: $late of $times too late")
        assertEquals("the app did not listen after a sign-in", 0, late)
    }

    @Test
    fun test2Tour() {
        val tablet = SecondDevice(context.cacheDir, server)
        tablet.fill()
        if (Build.VERSION.SDK_INT >= 33) language("ru")
        signIn()
        text("Подготовить презентацию")
        pause(1500)
        shot("10-my-day")

        // A task
        text("Подготовить презентацию").click()
        id("task-title")
        pause()
        shot("11-task")
        type("new-step", "Отрепетировать")
        device.pressEnter()
        text("Отрепетировать")
        device.pressBack()
        pause()
        tap("reminder")
        pause()
        shot("12-reminder-menu")
        device.findObjects(By.textContains(" 9:00")).first().click()
        // Android 13 and later ask whether the app may show notifications.
        if (Build.VERSION.SDK_INT >= 33) {
            val allow = By.res("com.android.permissioncontroller:id/permission_allow_button")
            find(allow)
            // The first click may come while the dialog is still opening.
            for (n in 1..5) if (device.findObject(allow)?.click() != null) device.wait(Until.gone(allow), 1500)
        }
        pause()
        tap("repeat")
        pause()
        device.findObjects(By.clazz("android.widget.TextView")).last { it.text == "Настроить" || it.text == "Custom" }.click()
        pause()
        shot("13-custom-repeat")
        device.pressBack()
        pause()
        tap("due")
        pause()
        text(if (Build.VERSION.SDK_INT >= 33) "Выбрать дату" else "Pick a date").click()
        pause()
        shot("14-calendar")
        device.pressBack()
        pause()
        tap("task-close")

        // A new task
        tap("add-task")
        val entry = id("new-task")
        pause()
        entry.text = "Заказать торт"
        pause()
        shot("15-new-task")
        tap("new-task-add")
        pause(500)
        device.pressBack()
        pause()
        if (device.hasObject(By.res("new-task"))) device.pressBack()
        gone(By.res("new-task"))
        text("Заказать торт")
        val cake = tablet.db.tasks.first { it.title == "Заказать торт" }
        assertEquals(today, cake.myDay)
        val talk = tablet.db.tasks.first { it.title == "Подготовить презентацию" }
        assertEquals(3, tablet.db.steps(talk.id).size)
        assertNotNull(talk.reminder)

        // Swiping
        text("Заказать торт").swipe(Direction.RIGHT, .5f)
        pause()
        shot("16-swipe")
        text("Заказать торт").visibleBounds.centerY().let { y -> device.swipe(device.displayWidth * 4 / 5, y, device.displayWidth * 9 / 20, y, 60) }
        pause()
        val row = text("Купить билеты в Ташкент").visibleBounds
        val cakeAt = text("Заказать торт").visibleBounds.centerY()
        // not from the edge: that is the gesture for going back
        device.swipe(device.displayWidth * 4 / 5, cakeAt, device.displayWidth / 20, cakeAt, 30)
        gone(By.text("Заказать торт"))
        shot("17-undo")
        find(By.text(if (Build.VERSION.SDK_INT >= 33) "Отменить" else "Undo")).click()
        text("Заказать торт")
        assertTrue(row.height() > 0)

        // Plans
        tap("tab-plans")
        text("Генеральная уборка")
        pause()
        shot("20-plans")
        text(if (Build.VERSION.SDK_INT >= 33) "Месяц" else "Month").click()
        pause()
        shot("21-month")

        // Lists
        tap("tab-lists")
        text("Отпуск на островах")
        pause(1500)
        shot("30-lists")
        tap("add-task")
        pause()
        shot("31-add-menu")
        tap("add-1")
        pause()
        shot("32-name")
        device.pressBack()
        pause()
        device.pressBack()
        pause()
        launch("list/${tablet.db.lists.first { it.name == "Поездка в Ташкент" }.id}")
        text("Обменять деньги")
        pause(1500)
        shot("33-list")
        launch("list/${tablet.db.lists.first { it.name == "Тренировки" }.id}")
        text("Собрать сумку")
        find(By.desc(if (Build.VERSION.SDK_INT >= 33) "Параметры списка" else "List options")).click()
        text(if (Build.VERSION.SDK_INT >= 33) "Тема" else "Theme").click()
        pause(1500)
        shot("34-themes")
        tap("theme-ocean")
        pause()
        shot("35-ocean")
        device.pressBack()
        pause()
        device.pressBack()
        assertEquals("ocean", tablet.db.run { theme(ViewRef.Of(lists.first { it.name == "Тренировки" }.id)) })
        tap("tile-all")
        text("Забронировать билеты")
        pause()
        shot("36-all")
        device.pressBack()
        tap("tile-completed")
        text("Записаться к врачу")
        pause()
        shot("37-completed")
        device.pressBack()

        // Search
        tap("search")
        type("query", "билет")
        text("Забронировать")
        pause()
        shot("40-search")
        device.pressBack()
        device.pressBack()
        pause()
        tap("settings")
        pause()
        shot("41-settings")
        device.pressBack()
    }

    /** A note with formatting, categories, several tasks at once, the settings, and what other apps share */
    @Test
    fun test2Work() {
        fun say(russian: String, other: String) = if (Build.VERSION.SDK_INT >= 33) russian else other
        val tablet = SecondDevice(context.cacheDir, server)
        tablet.fill()
        fun task(title: String) = tablet.db.tasks.find { it.title == title }
        fun until(what: String, done: () -> Boolean) {
            val start = SystemClock.uptimeMillis()
            while (!done()) { assertTrue(what, SystemClock.uptimeMillis() - start < 20_000); pause(300) }
        }
        fun list(name: String) {
            launch("list/${tablet.db.lists.first { it.name == name }.id}")
            pause(1500) // until the screen stands still
        }
        val enter = "input keyevent 66"
        if (Build.VERSION.SDK_INT >= 33) language("ru")
        signIn()

        // A note
        list("Работа")
        text("Подготовить презентацию").click()
        id("task-title")
        down("task-note")
        tap("task-note")
        id("note")
        pause(1500)
        // The keys of a keyboard, as the program for the test cannot use the one on the screen
        // and not faster than a person: "- " becomes a bullet before the next letter comes.
        for (command in listOf(enter, "input text -", "input keyevent 62", "input text bread", enter, "input text milk", enter, enter)) {
            shell(command); pause(400)
            // Android repeats a key that seems to be held down, and on a busy emulator that is one whose end comes late.
            if (id("note").text.orEmpty().endsWith("  ")) { shell("input keyevent 67"); pause(400) }
        }
        find(By.desc(say("Полужирный", "Bold"))).click()
        pause(400)
        shell("input text total")
        val start = "Начать с выводов, таблицы убрать в приложение.\n- bread\n- milk\n"
        until("The note is not on the other device") { task("Подготовить презентацию")!!.note == "$start**total**" }
        find(By.desc(say("Стиль текста", "Text style"))).click()
        text(say("Заголовок", "Heading")).click()
        until("The heading is not on the other device") { task("Подготовить презентацию")!!.note == "$start# **total**" }
        pause()
        shot("18-note")
        // Another device goes on with it.
        tablet.edit { tasks.first { it.title == "Подготовить презентацию" }.let { setNote(it.id, it.note.replace("milk", "[milk](https://example.com)"), it.note) } }
        pause(1500)
        shot("18a-note-link")
        tap("note-close")
        id("task-note") // the task is where the user has left it, so its title is not on the screen
        text("total")

        // Categories
        tap("categories")
        type("new-category", "Срочно")
        tap("category-add")
        until("The category is not on the other device") { task("Подготовить презентацию")!!.categories == listOf("Срочно") }
        pause()
        shot("18b-categories")
        device.pressBack()
        pause()
        if (device.hasObject(By.res("new-category"))) device.pressBack()
        gone(By.res("new-category"))
        pause()
        shot("18c-task")
        tap("task-close")

        // Several tasks
        list("Поездка в Ташкент")
        text("Обменять деньги").longClick()
        id("selection")
        text("Собрать чемодан").click()
        pause()
        assertEquals("2", id("selected").text)
        shot("19-selection")
        tap("selection-more")
        text(say("Отметить как важное", "Mark as important")).click()
        gone(By.res("selection"))
        until("The tasks are not important on the other device") { listOf("Обменять деньги", "Собрать чемодан").all { task(it)!!.isImportant } }
        assertEquals(listOf("Обменять деньги", "Собрать чемодан"), tablet.db.run { open(ViewRef.Of(lists.first { it.name == "Поездка в Ташкент" }.id)) }.take(2).map { it.title })
        tablet.edit { choose(Choice.ASK_BEFORE_DELETING, true) }
        pause(1500)
        text("Обменять деньги").longClick()
        id("selection")
        text("Собрать чемодан").click()
        tap("selection-delete")
        id("yes")
        pause()
        shot("19a-delete")
        tap("yes")
        until("The tasks are still on the other device") { task("Обменять деньги") == null && task("Собрать чемодан") == null }
        gone(By.res("selection"))

        // Settings
        launch("myday")
        tap("tab-lists")
        id("tile-completed")
        tap("settings")
        pause()
        down("choice-due_in_my_day")
        tap("choice-due_in_my_day")
        down("view-completed")
        tap("view-completed")
        pause()
        shot("41a-settings")
        until("The settings are not on the other device") { tablet.db.run { chosen(Choice.DUE_IN_MY_DAY) && hides(ViewRef.Completed) } }
        device.pressBack()
        id("tile-all")
        gone(By.res("tile-completed"))
        tap("tab-my_day")
        text("Забрать посылку") // it is due today
        pause()
        shot("19b-my-day")

        // Other apps
        fun send(intent: Intent) = context.startActivity(intent.setClassName(APP, "$APP.MainActivity").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION))
        send(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_SUBJECT, "Статья о Самарканде").putExtra(Intent.EXTRA_TEXT, "https://example.com/samarkand"))
        id("shared-note")
        pause()
        shot("19c-shared")
        tap("new-task-add")
        until("What was shared is not on the other device") { task("Статья о Самарканде")?.note == "https://example.com/samarkand" }
        if (Build.VERSION.SDK_INT >= 29) {
            val values = android.content.ContentValues().apply { put(android.provider.MediaStore.Downloads.DISPLAY_NAME, "Bilety.txt"); put(android.provider.MediaStore.Downloads.MIME_TYPE, "text/plain") }
            val file = context.contentResolver.insert(android.provider.MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)!!
            context.contentResolver.openOutputStream(file)!!.use { it.write("12A".toByteArray()) }
            send(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_STREAM, file))
            id("shared-files")
            tap("new-task-add")
            until("The file is not on the other device") { task("Bilety")?.files?.size == 1 }
            assertEquals("12A", String(tablet.read(task("Bilety")!!.files[0])))
            context.contentResolver.delete(file, null, null)
        }
        launch("myday")
    }

    /** Both devices are open: a change must be on the other one almost at once. */
    @Test
    fun test3Live() {
        signIn()
        tap("tab-my_day")
        val tablet = SecondDevice(context.cacheDir, server)
        pause(2500)
        val there = ArrayList<Long>()
        val back = ArrayList<Long>()
        for (n in 1..5) {
            val start = SystemClock.uptimeMillis()
            tablet.edit { addTask("С планшета $n", myDay = true) }
            find(By.text("С планшета $n"))
            there += SystemClock.uptimeMillis() - start
            pause(400)
        }
        for (n in 1..5) {
            val task = tablet.db.tasks.first { it.title == "С планшета $n" }
            val row = find(By.text("С планшета $n")).visibleBounds
            val start = SystemClock.uptimeMillis()
            device.click(device.displayWidth / 10, row.centerY())
            while (!tablet.db.task(task.id)!!.isDone) assertTrue(SystemClock.uptimeMillis() - start < 15_000)
            back += SystemClock.uptimeMillis() - start
        }
        instrumentation.sendStatus(0, android.os.Bundle().apply { putString("sync", "to the phone after $there ms, from the phone after $back ms") })
        println("SYNC to the phone after $there ms, from the phone after $back ms")
        android.util.Log.i("uitest", "SYNC to the phone after $there ms, from the phone after $back ms")
        assertTrue("$there $back", there.sorted()[2] < 1500 && back.sorted()[2] < 1500)
        shot("50-live")

        // Without a connection everything works, and it is sent when the network is back.
        shell("cmd connectivity airplane-mode enable")
        pause(2000)
        tap("add-task")
        val entry = id("new-task")
        pause()
        entry.text = "Без интернета"
        pause()
        tap("new-task-add")
        pause(500)
        device.pressBack()
        pause()
        if (device.hasObject(By.res("new-task"))) device.pressBack()
        text("Без интернета")
        pause(4500)
        shot("51-offline")
        shell("cmd connectivity airplane-mode disable")
        val start = SystemClock.uptimeMillis()
        while (tablet.runCatching { db }.getOrNull()?.tasks?.any { it.title == "Без интернета" } != true) {
            assertTrue("not sent", SystemClock.uptimeMillis() - start < 60_000)
            pause(300)
        }
        android.util.Log.i("uitest", "SYNC sent ${SystemClock.uptimeMillis() - start} ms after the network was switched on")
    }

    /** The server says how long it understands this version, and that it has another address. */
    @Test
    fun test3News() {
        signIn()
        fun server(vararg settings: String) = java.net.URL("$server/chaos?" + settings.joinToString("&") { "set=" + Uri.encode(it) }).readText()
        try {
            server("ASTERLEO_PROTOCOL_ENDS:3=${today.plusDays(20)}")
            id("notice", 30)
            pause()
            shot("52-ends")
            server("ASTERLEO_PROTOCOL_ENDS:", "ASTERLEO_MOVED:https://todo.example.com")
            text("https://todo.example.com", 45)
            pause()
            shot("53-moved")
            tap("notice")
            id("yes")
            pause()
            shot("54-move")
            device.pressBack()
        } finally { server("ASTERLEO_PROTOCOL_ENDS:", "ASTERLEO_MOVED:") }
        launch("myday")
        gone(By.res("notice"), 60)
    }

    @Test
    fun test4Reminder() {
        signIn()
        shell("pm grant $APP android.permission.POST_NOTIFICATIONS")
        shell("appops set $APP SCHEDULE_EXACT_ALARM allow")
        val tablet = SecondDevice(context.cacheDir, server)
        val at = System.currentTimeMillis() + 25_000
        val task = tablet.edit { addTask("Позвонить родителям", myDay = true, due = today, reminder = at) }!!
        text("Позвонить родителям")
        pause(1000)
        device.pressHome()
        pause(1000)
        shell("am kill $APP")
        device.openNotification()
        text("Позвонить родителям", 60)
        android.util.Log.i("uitest", "SYNC reminder ${System.currentTimeMillis() - at} ms after its time")
        pause()
        shot("60-reminder")
        val label = if (Build.VERSION.SDK_INT >= 33) "Завершить" else "Mark as completed"
        if (!device.hasObject(By.textContains(label))) text("Позвонить родителям").swipe(Direction.DOWN, .8f)
        find(By.text(java.util.regex.Pattern.compile(label, java.util.regex.Pattern.CASE_INSENSITIVE))).click()
        val start = SystemClock.uptimeMillis()
        while (!tablet.db.task(task)!!.isDone) { assertTrue(SystemClock.uptimeMillis() - start < 30_000); pause(300) }
        device.pressHome()
    }

    @Test
    fun test5Widgets() {
        val tablet = SecondDevice(context.cacheDir, server)
        tablet.fill()
        signIn()
        text("Подготовить презентацию")
        pause(1000)
        shell("appwidget grantbind --package ${context.packageName} --user 0")
        context.startActivity(Intent(context, HostActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        pause(3000)
        shot("70-widgets")
        val rent = find(By.text("Оплатить аренду")).visibleBounds
        val check = device.findObjects(By.descContains("Оплатить аренду")).minBy { kotlin.math.abs(it.visibleBounds.centerY() - rent.centerY()) }
        check.click()
        val start = SystemClock.uptimeMillis()
        while (tablet.db.done(ViewRef.MyDay).none { it.title == "Оплатить аренду" }) { assertTrue(SystemClock.uptimeMillis() - start < 30_000); pause(300) }
        pause(1500)
        shot("71-widgets-after-a-check")
        find(By.text("Подготовить презентацию")).click()
        id("task-title")
        device.pressHome()
    }

    @Test
    fun test6Looks() {
        SecondDevice(context.cacheDir, server).run { fill(); edit { for (t in open(ViewRef.MyDay).takeLast(1)) edit(Table.TASKS, t.id, "is_important" to true) } }
        if (Build.VERSION.SDK_INT >= 33) language("ru")
        signIn()
        shell("cmd uimode night yes")
        pause(1500)
        launch("myday")
        text("Подготовить презентацию")
        pause(1500)
        shot("80-dark-my-day")
        tap("tab-plans")
        pause()
        shot("81-dark-plans")
        tap("tab-lists")
        pause(1500)
        shot("82-dark-lists")
        shell("cmd uimode night no")
        pause(1500)
        if (Build.VERSION.SDK_INT >= 33) for (code in listOf("uz", "en")) {
            language(code)
            pause(1500)
            launch("myday")
            tap("tab-my_day")
            pause()
            shot("83-$code-my-day")
            tap("tab-lists")
            pause()
            shot("84-$code-lists")
        }
        if (Build.VERSION.SDK_INT >= 33) language("ru")
        // A tablet, a large font and a phone on its side
        shell("settings put system font_scale 1.6")
        pause(1500)
        launch("myday")
        pause()
        shot("85-large-font")
        shell("settings put system font_scale 1.0")
        shell("wm size 1600x2560")
        shell("wm density 280")
        device.setOrientationLandscape()
        pause(3000)
        launch("myday")
        text("Подготовить презентацию").click()
        pause(1500)
        shot("86-tablet")
        tap("tab-lists")
        pause()
        shot("87-tablet-lists")
        shell("wm size reset")
        shell("wm density reset")
        device.setOrientationNatural()
        pause(2000)
    }

    /** Files of a task: they come from the other device and are opened here, and one is added on this phone. */
    @Test
    fun test8Files() {
        fun say(russian: String, other: String) = if (Build.VERSION.SDK_INT >= 33) russian else other
        val tablet = SecondDevice(context.cacheDir, server)
        tablet.fill()
        val talk = tablet.db.tasks.first { it.title == "Подготовить презентацию" }.id
        val photo = java.io.ByteArrayOutputStream().also { out ->
            android.graphics.Bitmap.createBitmap(1200, 800, android.graphics.Bitmap.Config.ARGB_8888).apply { eraseColor(0xFF2F6FA8.toInt()) }.compress(android.graphics.Bitmap.CompressFormat.JPEG, 90, out)
        }.toByteArray()
        tablet.addFile(talk, "Презентация Q4.pptx", ByteArray(2_400_000) { (it * it % 251).toByte() })
        tablet.addFile(talk, "Фото зала.jpg", photo)
        fun names() = tablet.db.task(talk)!!.files.map { it.name }
        fun until(what: String, done: () -> Boolean) {
            val start = SystemClock.uptimeMillis()
            while (!done()) { assertTrue(what, SystemClock.uptimeMillis() - start < 30_000); pause(300) }
        }
        shell("mkdir -p /sdcard/Download")
        shell("cp /system/etc/hosts /sdcard/Download/Dogovor.pdf")
        if (Build.VERSION.SDK_INT >= 33) language("ru")
        signIn()
        text("Подготовить презентацию").click()
        id("task-title")
        down("task-note")
        text("Презентация Q4.pptx")
        pause()
        shot("74-files")
        text("Фото зала.jpg").click()
        assertTrue("no other app shows the photo", device.wait({ d -> d.currentPackageName != APP }, 20_000))
        pause(2500)
        shot("74a-opened")
        launch()
        tap("add-file")
        pause()
        shot("74b-add")
        text(say("Выбрать файлы", "Choose files")).click()
        // The chooser is still moving when its entries appear.
        fun press(what: BySelector) {
            for (attempt in 1..5) try { return find(what).click() } catch (_: StaleObjectException) { pause() }
        }
        val file = By.textContains("Dogovor")
        if (device.wait(Until.hasObject(file), 8000) != true) {
            press(By.desc("Show roots"))
            pause(1500)
            press(By.text("Downloads"))
        }
        pause()
        shot("74c-choose")
        for (attempt in 1..5) {
            press(file)
            if (device.wait({ d -> d.currentPackageName == APP }, 5000) == true) break
        }
        until("the file does not reach the other device") { "Dogovor.pdf" in names() }
        assertTrue(String(tablet.read(tablet.db.task(talk)!!.files.last())).contains("127.0.0.1"))
        id("add-file")
        text("Dogovor.pdf")
        pause()
        shot("74d-added")
        find(By.desc("${say("Удалить файл", "Delete file")}: Dogovor.pdf")).click()
        pause()
        shot("74e-delete")
        tap("yes")
        until("the file is not deleted on the other device") { "Dogovor.pdf" !in names() }
        gone(By.text("Dogovor.pdf"))
    }

    /** The user joins the list of a friend and shares one of their own. */
    @Test
    fun test7Shared() {
        val tablet = SecondDevice(context.cacheDir, server)
        tablet.fill()
        val friend = SecondDevice(context.cacheDir, server, "anna${System.currentTimeMillis() % 1_000_000}")
        val flat = friend.edit { addList("Ремонт").also { for (t in listOf("Вызвать электрика", "Купить краску")) addTask(t, it) } }
        friend.sharing.share(flat, "Анна")
        if (Build.VERSION.SDK_INT >= 33) language("ru")
        signIn()
        // The web version opens the app with this address.
        launch("share/" + friend.sharing.link(flat).substringAfter("share=").substringAfter("share/"))
        val name = id("own-name", 30)
        pause()
        type(name, "Лев")
        shot("72-join")
        press("join", "members")
        text("Купить краску")
        pause()
        shot("73-joined")
        val paint = friend.db.tasks.first { it.title == "Купить краску" }
        device.click(device.displayWidth / 10, find(By.text("Купить краску")).visibleBounds.centerY())
        val start = SystemClock.uptimeMillis()
        while (!friend.db.task(paint.id)!!.isDone) { assertTrue("not at the friend's", SystemClock.uptimeMillis() - start < 15_000); pause(200) }
        friend.edit { addTask("Измерить стены", flat) }
        text("Измерить стены")
        assertEquals(setOf("Анна", "Лев"), friend.db.people(flat).map { it.name }.toSet())

        // A task for the friend: “@” in the entry, then one for the user in the task itself
        fun say(russian: String, other: String) = if (Build.VERSION.SDK_INT >= 33) russian else other
        tap("add-task")
        type("new-task", "Выбрать обои @ан")
        id("mention")
        pause()
        shot("73a-mention")
        tap("mention")
        gone(By.res("mention"))
        assertEquals("Выбрать обои", id("new-task").text.trim())
        shot("73b-chosen")
        tap("new-task-add")
        pause()
        repeat(2) { if (device.hasObject(By.res("new-task"))) { device.pressBack(); pause() } }
        gone(By.res("new-task"))
        find(By.desc(say("Исполнитель: Анна", "Assigned to Анна")))
        val paper = friend.db.open(ViewRef.Assigned).single()
        assertEquals("Выбрать обои", paper.title)
        text("Измерить стены").click()
        tap("assign")
        text("Лев").click()
        find(By.res("assign").hasDescendant(By.textContains("Лев")))
        pause()
        shot("73c-task")
        tap("task-close")
        friend.edit { setDone(paper.id, true) }
        find(By.desc(say("Завершено: Анна", "Completed: Анна")))
        pause()
        shot("73d-list")
        device.pressBack()
        tap("tab-lists")
        id("tile-assigned")
        pause()
        shot("73e-lists")
        tap("tile-assigned")
        text("Измерить стены")
        assertTrue(!device.hasObject(By.textContains("Выбрать обои")))
        pause()
        shot("73f-assigned")

        val trip = tablet.db.lists.first { it.name == "Поездка в Ташкент" }.id
        launch("list/$trip")
        text("Обменять деньги")
        find(By.desc(if (Build.VERSION.SDK_INT >= 33) "Параметры списка" else "List options")).click()
        text(if (Build.VERSION.SDK_INT >= 33) "Поделиться списком" else "Share list").click()
        id("own-name")
        pause()
        shot("74-share")
        press("create-link", "link")
        pause(1500)
        shot("75-shared")
        val link = Link.find(id("link").text)!!
        assertEquals("the QR code says something else", link.list, Link.find(qrCodeOnTheScreen())?.list)
        assertEquals(trip, link.list)
        friend.sharing.join(link, "Анна")
        text("Анна", 30)
        pause()
        shot("76-members")
        assertEquals(2, tablet.db.people(trip).size)
        id("stop-sharing").let { if (it.visibleBounds.bottom > device.displayHeight * 9 / 10) id("share-sheet").scroll(Direction.DOWN, 1f) }
        tap("stop-sharing")
        tap("yes")
        gone(By.res("share-sheet"), 20)
        text("Обменять деньги")
        assertTrue(tablet.db.shared.keys == setOf(flat) && trip !in friend.db.shared)
    }

    /** Somebody adds a task to a shared list while the app is closed, and a message of Google wakes the phone up. Only the superuser can send
     * such a message in its name, so .github/android-ui.sh runs this test alone. */
    @Test
    fun test7Woken() {
        assumeTrue(InstrumentationRegistry.getArguments().getString("root") != null)
        shell("pm grant $APP android.permission.POST_NOTIFICATIONS")
        val friend = SecondDevice(context.cacheDir, server, "ira${System.currentTimeMillis() % 1_000_000}")
        val flat = friend.edit { addList("Дача").also { addTask("Полить розы", it) } }
        friend.sharing.share(flat, "Ира")
        signIn()
        launch("share/" + friend.sharing.link(flat).substringAfter("share=").substringAfter("share/"))
        type("own-name", "Лев", 30)
        press("join", "members")
        text("Полить розы")
        device.pressHome()
        pause(3000)
        shell("am kill $APP")
        pause(1000)
        assertEquals("the app still runs", "", shell("pidof $APP").trim())
        friend.edit { addTask("Купить семена", flat) }
        val said = shell("am broadcast -a com.google.android.c2dm.intent.RECEIVE -n $APP/com.google.firebase.iid.FirebaseInstanceIdReceiver " +
            "--es google.message_id ${System.currentTimeMillis()} --es google.delivered_priority high --es from 1 --es shared 1")
        val start = SystemClock.uptimeMillis()
        device.openNotification()
        text("Купить семена", 40)
        android.util.Log.i("uitest", "SYNC a phone that was asleep tells of a shared list after ${SystemClock.uptimeMillis() - start} ms")
        assertTrue(said, device.hasObject(By.textContains("Ира · Дача")))
        pause()
        shot("77-woken")
        text("Купить семена").click()
        id("task-close")
        pause()
        shot("78-from-notification")
        tap("task-close")
        id("members")
        friend.sharing.leave(flat, keep = false)
    }

    /** Pictures for Google Play, see store/README.md. It wants them at most twice as high as wide. */
    @Test
    fun test8Store() {
        assumeTrue(Build.VERSION.SDK_INT == 36)
        shell("wm size 1080x1920")
        // A clean status bar
        shell("settings put global sysui_demo_allowed 1")
        for (c in listOf("enter", "clock -e hhmm 0930", "notifications -e visible false", "battery -e level 100 -e plugged false", "network -e mobile show -e level 4 -e datatype none", "network -e wifi show -e level 4")) {
            shell("am broadcast -a com.android.systemui.demo -e command $c")
        }
        pause(2000)
        for (english in listOf(true, false)) {
            fun name(russian: String, other: String) = text(if (english) other else russian)
            val folder = if (english) "en-US" else "ru-RU"
            fun picture(n: Int) { pause(1500); shot("store-$folder-$n") }
            language(if (english) "en" else "ru")
            val tablet = SecondDevice(context.cacheDir, server)
            tablet.fill(english)
            signIn()
            launch("myday")
            name("Подготовить презентацию", "Prepare the presentation")
            picture(1)
            tap("tab-plans")
            name("Забрать посылку", "Pick up the parcel")
            picture(2)
            tap("tab-lists")
            name("Отпуск на островах", "Island vacation")
            picture(3)
            val trip = tablet.db.lists.first { it.name == if (english) "Trip to Tashkent" else "Поездка в Ташкент" }
            launch("list/${trip.id}")
            name("Обменять деньги", "Exchange money")
            picture(4)
            launch("task/${tablet.db.tasks.first { it.title == if (english) "Prepare the presentation" else "Подготовить презентацию" }.id}")
            id("task-title")
            picture(5)
            tap("task-close")
        }
        shell("wm size reset")
        shell("am broadcast -a com.android.systemui.demo -e command exit")
        pause(2000)
    }

    @Test
    fun test9Google() {
        if (Build.VERSION.SDK_INT >= 33) language("ru")
        signIn()
        tap("tab-lists")
        tap("settings")
        down("sign-out")
        tap("sign-out")
        pause()
        device.findObjects(By.text(if (Build.VERSION.SDK_INT >= 33) "Выйти" else "Sign out")).last().click()
        press("another-server", "server")
        type("server", "http://127.0.0.1:18081")
        press("connect", "with-google")
        pause()
        shot("95-google")
        tap("with-google")
        // The browser signs in at once and comes back to the app, on some versions after a tap on the page.
        val end = SystemClock.uptimeMillis() + 60_000
        while (!device.hasObject(By.res("tab-my_day")) && SystemClock.uptimeMillis() < end) {
            pause(1000)
            device.findObject(By.res("code-saved"))?.click()
            device.findObject(By.pkg("com.android.chrome").text(java.util.regex.Pattern.compile(".*(Asterleo|Открыть|Open|Continue|Продолжить|without an account).*")).clickable(true))?.click()
        }
        id("tab-my_day")
        pause()
        shot("96-after-google")
        press("import", "with-microsoft")
        pause()
        shot("97-import")
        // The rest of the import is in .github/android-ui.sh.
    }
}

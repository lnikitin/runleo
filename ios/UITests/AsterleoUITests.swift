import AsterleoCore
import CoreImage
import XCTest

/// Walks through the app in the simulator against a real server on this Mac and takes pictures of the screens.
@MainActor
final class AsterleoUITests: XCTestCase {
    private let server = ProcessInfo.processInfo.environment["ASTERLEO_TEST_SERVER"] ?? "http://127.0.0.1:18080"
    private let ssoServer = ProcessInfo.processInfo.environment["ASTERLEO_TEST_SSO_SERVER"] ?? "http://127.0.0.1:18081"
    private let shots = URL(fileURLWithPath: "/tmp/ios-shots")
    private let app = XCUIApplication()
    private var failures = 0
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUpWithError() throws {
        continueAfterFailure = false
        try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
    }

    override func record(_ issue: XCTIssue) {
        MainActor.assumeIsolated {
            failures += 1
            shot("failure-\(failures)-" + (name.split(separator: " ").last.map { $0.trimmingCharacters(in: .punctuationCharacters) } ?? ""))
            try? app.debugDescription.write(to: shots.appendingPathComponent("failure.txt"), atomically: true, encoding: .utf8)
            try? springboard.debugDescription.write(to: shots.appendingPathComponent("failure-system.txt"), atomically: true, encoding: .utf8)
        }
        super.record(issue)
    }

    private func shot(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: shots.appendingPathComponent("\(name).png"))
    }

    private func launch(_ language: String, signedIn: Bool = true) {
        app.launchEnvironment = signedIn ? ["ASTERLEO_TEST_ACCOUNT": "\(server) test test-password", "ASTERLEO_TEST_CODE": SecondDevice.code] : ["ASTERLEO_TEST_SIGNED_OUT": "1"]
        app.launchEnvironment["ASTERLEO_TEST_MICROSOFT"] = ProcessInfo.processInfo.environment["ASTERLEO_TEST_MICROSOFT"] ?? "http://127.0.0.1:18083"
        app.launchArguments = ["-AppleLanguages", "(\(language))", "-AppleLocale", ["ru": "ru_RU", "uz": "uz_UZ"][language] ?? "en_US"]
        app.launch()
    }

    /// Waits for an element whose label contains the text.
    @discardableResult
    private func find(_ text: String, in type: XCUIElement.ElementType = .any, timeout: TimeInterval = 15, line: UInt = #line) -> XCUIElement {
        let e = app.descendants(matching: type).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        XCTAssert(e.waitForExistence(timeout: timeout), "No “\(text)” on the screen", line: line)
        return e
    }

    private func tab(_ name: String) { app.tabBars.buttons[name].firstMatch.tap() }

    /// Runs the work of the other device. The tests themselves are not async: only so XCTest stops them at the first mistake.
    private func run(_ work: @escaping @Sendable () async throws -> Void) {
        let done = expectation(description: "The other device")
        Task.detached {
            do { try await work() } catch { XCTFail("\(error)") }
            done.fulfill()
        }
        wait(for: [done], timeout: 60)
    }

    /// Types into a field and checks that no letter was lost while the keyboard was appearing.
    private func fill(_ field: XCUIElement, _ text: String, line: UInt = #line) {
        XCTAssert(field.waitForExistence(timeout: 20), line: line)
        // The panel may still be moving when it is tapped for the first time.
        for _ in 0..<4 where field.value(forKey: "hasKeyboardFocus") as? Bool != true {
            sleep(1)
            field.tap()
            _ = app.keyboards.firstMatch.waitForExistence(timeout: 5)
        }
        if let old = field.value as? String, old != field.placeholderValue, !old.isEmpty {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
        }
        field.typeText(text)
        guard field.elementType != .secureTextField else { return }  // iOS does not tell how many letters it has
        var typed: Int { (field.value as? String)?.count ?? 0 }
        for _ in 0..<5 where typed != text.count { sleep(1) }
        XCTAssertEqual(typed, text.count, "\(field.value ?? "")", line: line)
    }

    private func press(_ name: String) { app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch.tap() }

    /// Presses until the result is there: on a slow machine a tap can come while the screen still moves, and is lost.
    private func press(_ button: XCUIElement, until result: XCUIElement, line: UInt = #line) {
        for _ in 0..<4 {
            if button.exists, button.isHittable { button.tap() }
            if result.waitForExistence(timeout: 15) { return }
        }
        XCTFail("\(result) did not appear", line: line)
    }

    private func signIn() {
        // The app remembers the server of the previous test.
        if app.buttons["Другой сервер"].waitForExistence(timeout: 10) { press("Другой сервер") }
        fill(app.textFields["server"], server)
        press("Продолжить")
        fill(app.textFields["username"], "test")
        fill(app.secureTextFields["password"], "test-password")
        press("Войти")
        // iOS sometimes offers to save the password. It hides everything else until it gets an answer.
        let later = NSPredicate(format: "label IN %@", ["Not Now", "Не сейчас"])
        for _ in 0..<8 {
            for place in [app, springboard] {
                let button = place.buttons.matching(later).firstMatch
                if button.exists { return button.tap() }
            }
            sleep(1)
        }
    }

    func test1SignInWithGoogle() throws {
        launch("ru", signedIn: false)
        let address = app.textFields["server"]
        fill(address, ssoServer)
        press("Продолжить")
        find("Google", in: .button)
        sleep(1)
        shot("01-sign-in")
        find("Google", in: .button).tap()
        // iOS asks whether the app may open the sign-in page.
        let allow = springboard.alerts.buttons.element(boundBy: 1)
        if allow.waitForExistence(timeout: 45) { allow.tap() }
        // The first device of the account shows the recovery code.
        let saved = app.buttons["code-saved"]
        XCTAssert(saved.waitForExistence(timeout: 90))
        sleep(1)
        shot("01-recovery-code")
        let code = app.staticTexts["code"].label
        XCTAssertNotNil(Keys(code: code), code)
        saved.tap()
        XCTAssert(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        find("Планы на сегодня")
        shot("02-first-start")

        // Everything from Microsoft To Do
        let microsoft = app.buttons["with-microsoft"]
        press(app.buttons["import"].firstMatch, until: microsoft)
        sleep(1)
        shot("02-import")
        microsoft.tap()
        if allow.waitForExistence(timeout: 45) { allow.tap() }
        sleep(20)  // A question about the screen hangs while the page of Microsoft closes.
        XCTAssert(app.descendants(matching: .any)["import-added"].firstMatch.waitForExistence(timeout: 90))
        find("263")
        XCTAssert(app.descendants(matching: .any)["import-files"].firstMatch.exists)
        sleep(1)
        shot("02-imported")
        app.buttons["import-close"].firstMatch.tap()

        // Leave the account: the next test signs in with a password.
        tab("Списки")
        sleep(1)
        shot("02-first-lists")
        find("Настройки", in: .button).tap()
        find("anna@example.com")
        shot("03-settings")
        app.swipeUp()  // looking for a button that is below the edge takes a minute
        sleep(1)
        press("Выйти")
        app.alerts.buttons["Выйти"].tap()
        find("Google", in: .button)
    }

    func test2SignInWithPassword() throws {
        launch("ru", signedIn: false)
        signIn()
        // The account has a key already.
        let code = SecondDevice.code, field = app.textViews["code-entry"].exists ? app.textViews["code-entry"] : app.textFields["code-entry"]
        XCTAssert(app.descendants(matching: .any)["code-entry"].waitForExistence(timeout: 30))
        fill(field, String(code.dropLast()) + (code.last == "7" ? "8" : "7"))
        shot("04-enter-the-code")
        app.buttons["code-continue"].tap()
        find("В коде ошибка")
        fill(field, code)
        app.buttons["code-continue"].tap()
        find("Планы на сегодня")
    }

    func test3Tour() throws {
        let tablet = SecondDevice()
        run { [server] in
            try await tablet.signIn(server: server, username: "test", password: "test-password")
            try await tablet.fill()
        }

        launch("ru")
        find("Подготовить презентацию")
        sleep(1)
        shot("10-my-day")

        // A task and its details
        find("Подготовить презентацию", in: .button).tap()
        XCTAssert(app.buttons["task-close"].waitForExistence(timeout: 10))
        sleep(1)
        shot("11-task")
        let step = app.textFields["new-step"].exists ? app.textFields["new-step"] : app.descendants(matching: .any)["new-step"]
        step.tap()
        step.typeText("Отрепетировать\n")
        find("Напоминание", in: .button).tap()
        sleep(1)
        shot("12-reminder-menu")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Завтра'")).firstMatch.tap()
        let allow = springboard.alerts.buttons.element(boundBy: 1)
        XCTAssert(allow.waitForExistence(timeout: 10), "No question about notifications")
        allow.tap()
        find("Повтор", in: .button).tap()
        find("Настроить", in: .button).tap()
        sleep(1)
        shot("13-custom-repeat")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        sleep(1)
        app.buttons["task-close"].tap()

        // A new task
        app.buttons["add-task"].firstMatch.tap()
        let entry = app.textFields["new-task"]
        XCTAssert(entry.waitForExistence(timeout: 10))
        entry.typeText("Заказать торт")
        sleep(1)
        shot("14-new-task")
        app.buttons["new-task-add"].tap()
        find("Заказать торт")
        entry.typeText("\n")  // an empty line closes the entry
        XCTAssert(entry.waitForNonExistence(timeout: 10))

        // Everything arrives at the other device.
        sleep(5)
        run { try await tablet.sync() }
        var db = tablet.storage.read()
        let cake = try XCTUnwrap(db.tasks.first { $0.title == "Заказать торт" })
        XCTAssertEqual(cake.myDay, .today)
        let talk = try XCTUnwrap(db.tasks.first { $0.title == "Подготовить презентацию" })
        XCTAssertEqual(db.steps(of: talk.id).count, 3)
        XCTAssertEqual(talk.reminder, (Day.today + 1).date(9))

        // Completing, deleting and bringing back
        let circles = app.buttons.matching(NSPredicate(format: "label == 'Отметить завершённой' OR label == 'Завершить'"))
        XCTAssertGreaterThan(circles.count, 0)
        find("Заказать торт", in: .button).swipeLeft()
        sleep(1)
        shot("15-swipe")
        find("Удалить задачу", in: .button).tap()
        // It stays for a few seconds only, and a picture may take as long on a busy computer.
        find("Отменить", in: .button).tap()
        find("Заказать торт")

        // Plans, lists, a list, themes
        tab("Планы")
        find("Просрочено")
        sleep(1)
        shot("20-plans")
        app.swipeUp()
        sleep(1)
        shot("20-plans-scrolled")
        find("Показать месяц", in: .button).tap()
        sleep(1)
        shot("21-month")
        app.swipeDown(velocity: .fast)
        app.swipeDown()  // the tab bar is small after scrolling
        sleep(1)
        tab("Списки")
        find("Отпуск на островах")
        sleep(1)
        shot("30-lists")
        find("Поездка в Ташкент", in: .button).tap()
        find("Обменять деньги")
        sleep(1)
        shot("31-list")
        find("Параметры списка", in: .button).tap()
        find("Тема", in: .button).tap()
        sleep(2)
        shot("32-themes")
        find("Океан", in: .button).tap()
        sleep(1)
        shot("33-ocean")
        find("Узбекистан", in: .button).tap()
        app.navigationBars.buttons.matching(NSPredicate(format: "label == 'Закрыть' OR label == 'Close'")).firstMatch.tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["tile-all"].tap()
        find("Забронировать билеты")
        app.swipeUp()
        find("Генеральная уборка")
        sleep(1)
        shot("34-all-scrolled")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.swipeDown()

        // Search
        tab("Поиск")
        let search = app.searchFields.firstMatch
        XCTAssert(search.waitForExistence(timeout: 10))
        search.typeText("билет")
        find("Забронировать")
        sleep(1)
        shot("40-search")

        // Changes and reminders from another device
        launch("ru")
        run {
            try await tablet.edit { _ = $0.addTask("Позвонить родителям", myDay: true, due: .today, reminder: Date().addingTimeInterval(75)) }
        }
        tab("Мой день")
        find("Позвонить родителям", timeout: 45)
        sleep(2)
        XCUIDevice.shared.press(.home)
        let banner = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Позвонить родителям'")).firstMatch
        var came = banner.waitForExistence(timeout: 90)
        if !came {
            // The simulator of a beta may stand still for a minute, longer than a banner stays.
            run {
                try await tablet.edit { db in
                    for t in db.tasks where t.title == "Позвонить родителям" { db.setReminder(t.id, Date().addingTimeInterval(75)) }
                }
            }
            app.activate()
            sleep(8)
            XCUIDevice.shared.press(.home)
            came = banner.waitForExistence(timeout: 90)
        }
        XCTAssert(came, "No reminder")
        shot("60-reminder")
        banner.press(forDuration: 1.5)
        let done = springboard.buttons.matching(NSPredicate(format: "label CONTAINS 'авершить' OR label CONTAINS 'завершённой'")).firstMatch
        XCTAssert(done.waitForExistence(timeout: 10))
        sleep(1)
        shot("61-reminder-actions")
        done.tap()
        sleep(8)
        run { try await tablet.sync() }
        db = tablet.storage.read()
        XCTAssertEqual(db.tasks.first { $0.title == "Позвонить родителям" }?.isDone, true)
    }

    /// A note with formatting, categories, several tasks at once, and the settings
    func test3Work() throws {
        let tablet = SecondDevice(), title = "Подготовить презентацию", exchange = "Обменять деньги", suitcase = "Собрать чемодан", server = server
        run {
            try await tablet.signIn(server: server, username: "test", password: "test-password")
            try await tablet.fill()
        }
        let start = "Начать с выводов, таблицы убрать в приложение. Уложиться в 10 слайдов.\n- хлеб\n- молоко\n"
        launch("ru")
        find(title, in: .button).tap()
        XCTAssert(app.buttons["task-close"].waitForExistence(timeout: 10))
        let note = app.descendants(matching: .any)["task-note"].firstMatch
        for _ in 0..<4 where !note.isHittable { app.swipeUp() }
        note.tap()
        let field = app.textViews["note"]
        XCTAssert(field.waitForExistence(timeout: 10))
        sleep(2)
        field.typeText("\n- хлеб\nмолоко\n\n")
        app.buttons["Полужирный"].tap()
        field.typeText("итого")
        run { try await tablet.wait { db in db.tasks.first { $0.title == title }?.note == start + "**итого**" } }
        app.buttons["Стиль текста"].tap()
        find("Заголовок", in: .button).tap()
        run { try await tablet.wait { db in db.tasks.first { $0.title == title }?.note == start + "# **итого**" } }
        // Another device goes on with it.
        run {
            try await tablet.edit { db in
                let t = db.tasks.first { $0.title == title }!
                db.setNote(t.id, t.note.replacingOccurrences(of: "молоко", with: "[молоко](https://example.com)"), from: t.note)
            }
        }
        sleep(3)
        shot("16-note")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        find("итого")
        sleep(1)
        shot("16-note-in-task")

        // Categories
        let categories = app.buttons["categories"].firstMatch
        for _ in 0..<4 where !categories.isHittable { app.swipeDown() }
        categories.tap()
        find("Новая категория", in: .button).tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssert(name.waitForExistence(timeout: 10))
        name.typeText("Срочно")
        app.alerts.buttons["Добавить"].tap()
        run { try await tablet.wait { db in db.tasks.first { $0.title == title }?.categories == ["Срочно"] } }
        sleep(1)
        shot("16-categories")
        app.buttons["task-close"].tap()

        // Several tasks
        tab("Списки")
        find("Поездка в Ташкент", in: .button).tap()
        find(exchange)
        find("Параметры списка", in: .button).tap()
        find("Выбрать задачи", in: .button).tap()
        XCTAssert(app.buttons["selection-delete"].waitForExistence(timeout: 10))
        app.staticTexts[exchange].firstMatch.tap()
        app.staticTexts[suitcase].firstMatch.tap()
        sleep(1)
        XCTAssertEqual(app.staticTexts["selected"].label, "Выбрано: 2")
        shot("17-selection")
        let important = app.buttons["Отметить как важное"].firstMatch
        press(app.buttons["selection-more"].firstMatch, until: important)
        sleep(1)
        shot("17-selection-more")
        important.tap()
        XCTAssert(app.buttons["selection-delete"].waitForNonExistence(timeout: 10))
        run {
            try await tablet.wait { db in
                let list = db.lists.first { $0.name == "Поездка в Ташкент" }!.id
                return db.open(in: .list(list)).prefix(2).map(\.title) == [exchange, suitcase] && db.tasks.filter { [exchange, suitcase].contains($0.title) }.allSatisfy(\.isImportant)
            }
            try await tablet.edit { $0.choose(.askBeforeDeleting, true) }
        }
        sleep(3)
        find("Параметры списка", in: .button).tap()
        find("Выбрать задачи", in: .button).tap()
        app.staticTexts[exchange].firstMatch.tap()
        app.staticTexts[suitcase].firstMatch.tap()
        app.buttons["selection-delete"].tap()
        XCTAssert(app.alerts.firstMatch.waitForExistence(timeout: 10))
        sleep(1)
        shot("17-delete")
        app.alerts.buttons["Удалить"].tap()
        run { try await tablet.wait { db in !db.tasks.contains { [exchange, suitcase].contains($0.title) } } }
        XCTAssert(app.buttons["selection-delete"].waitForNonExistence(timeout: 10))
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // The settings
        XCTAssert(app.buttons["tile-completed"].waitForExistence(timeout: 10))
        find("Настройки", in: .button).tap()
        for id in ["choice-due_in_my_day", "shows-completed", "shows-planned"] {
            let toggle = app.switches[id].firstMatch
            for _ in 0..<5 where !toggle.isHittable { app.swipeUp(velocity: .slow) }
            // The switch is on the right side of its row.
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        }
        sleep(1)
        shot("18-settings")
        run { try await tablet.wait { $0.chosen(.dueInMyDay) && $0.hides(.completed) && $0.hides(.planned) } }
        app.navigationBars.buttons.matching(NSPredicate(format: "label == 'Закрыть' OR label == 'Close'")).firstMatch.tap()
        XCTAssert(app.buttons["tile-completed"].waitForNonExistence(timeout: 10))
        tab("Мой день")
        find("Забрать посылку")  // it is due today
        sleep(1)
        shot("18-my-day")
        run { try await tablet.edit { $0.hide(.planned, false) } }
    }

    /// The server says how long it understands this version, and that it has another address.
    func test9News() throws {
        launch("ru")
        find("Подготовить презентацию")
        tab("Списки")
        let server = server
        addTeardownBlock { try? await SecondDevice.set(["ASTERLEO_PROTOCOL_ENDS": "", "ASTERLEO_MOVED": ""], on: server) }
        run { try await SecondDevice.set(["ASTERLEO_PROTOCOL_ENDS": "3=\((Day.today + 20).iso)"], on: server) }
        find("перестанет синхронизироваться", timeout: 45)
        sleep(1)
        shot("91-ends")
        run { try await SecondDevice.set(["ASTERLEO_PROTOCOL_ENDS": "", "ASTERLEO_MOVED": "https://todo.example.com"], on: server) }
        let notice = find("https://todo.example.com", in: .button, timeout: 45)
        sleep(1)
        shot("92-moved")
        notice.tap()
        XCTAssert(app.alerts.buttons["Отмена"].waitForExistence(timeout: 10))
        sleep(1)
        shot("93-move")
        app.alerts.buttons["Отмена"].tap()
    }

    func test4OtherLanguages() throws {
        launch("uz")
        find("Подготовить презентацию")
        sleep(1)
        shot("70-uzbek")
        tab("Rejalar")
        sleep(1)
        shot("71-uzbek-plans")
        launch("en")
        find("Подготовить презентацию")
        tab("Plans")
        sleep(1)
        shot("72-english-plans")
        find("Подготовить презентацию", in: .button).tap()
        sleep(1)
        shot("73-english-task")
    }

    /// Adds a widget to the Home Screen the way a person does it.
    func test5Widgets() throws {
        launch("ru")
        find("Подготовить презентацию")
        XCUIDevice.shared.press(.home)
        sleep(2)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62)).press(forDuration: 2)
        sleep(2)
        for (name, swipes) in [("my-day", 1), ("list", 3), ("add", 8), ("plans", 6)] { addWidget(swipes: swipes, name) }
        springboard.buttons["Done"].firstMatch.tap()
        sleep(3)
        shot("89-widgets")

        // The check mark works without opening the app.
        let tablet = SecondDevice()
        run { [server] in try await tablet.signIn(server: server, username: "test", password: "test-password") }
        let before = tablet.storage.read().done(in: .myDay).count
        springboard.buttons.matching(NSPredicate(format: "label == 'Mark as completed'")).element(boundBy: 2).tap()
        sleep(10)
        shot("90-widget-tapped")
        run { try await tablet.sync() }
        XCTAssertEqual(tablet.storage.read().done(in: .myDay).count, before + 1)
    }

    /// Files of a task: they come from the other device and are shown here, and a photo is added on this phone.
    func test8Files() throws {
        let tablet = SecondDevice(), title = "Подготовить презентацию"
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 800)).jpegData(withCompressionQuality: 0.9) { c in
            UIColor(red: 0.18, green: 0.44, blue: 0.66, alpha: 1).setFill()
            c.fill(CGRect(x: 0, y: 0, width: 1200, height: 800))
        }
        run { [server] in
            try await tablet.signIn(server: server, username: "test", password: "test-password")
            try await tablet.fill()
            let task = tablet.storage.read().tasks.first { $0.title == title }!.id
            try await tablet.addFile("Презентация Q4.pptx", Data((0..<2_400_000).map { UInt8($0 % 251) }), to: task)
            try await tablet.addFile("Фото зала.jpg", photo, to: task)
        }
        launch("ru")
        press(find(title, in: .button), until: app.buttons["task-close"])
        let add = app.descendants(matching: .any)["add-file"].firstMatch
        for _ in 0..<4 where !add.isHittable { app.swipeUp() }
        find("Презентация Q4.pptx")
        sleep(1)
        shot("54-files")
        find("Фото зала.jpg", in: .button).tap()
        XCTAssert(add.waitForNonExistence(timeout: 15) || !add.isHittable, "The photo is not shown")
        sleep(2)
        shot("55-file-shown")

        launch("ru")
        press(find(title, in: .button), until: app.buttons["task-close"])
        for _ in 0..<4 where !add.isHittable { app.swipeUp() }
        press(add, until: app.buttons["Выбрать фото"])
        sleep(1)
        shot("56-add-file")
        app.buttons["Выбрать фото"].tap()
        // The photos are shown by another program: it needs a moment, and the first tap may be lost.
        let picture = app.images.matching(NSPredicate(format: "identifier == 'PXGGridLayout-Info' OR label BEGINSWITH 'Фото' OR label BEGINSWITH 'Photo'")).firstMatch
        XCTAssert(picture.waitForExistence(timeout: 30), "No photos")
        sleep(3)
        shot("57-photos")
        picture.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()  // the pictures of another program do not count as hittable
        sleep(1)
        let done = app.buttons.matching(NSPredicate(format: "label IN %@", ["Добавить", "Add", "Готово", "Done"])).firstMatch
        XCTAssert(done.waitForExistence(timeout: 10), "No button to add the photo")
        done.tap()
        run { try await tablet.wait { $0.tasks.first { $0.title == title }?.files.count == 3 } }
        let added = try XCTUnwrap(tablet.files(of: title).last)
        run {
            let content = try await tablet.read(added)
            XCTAssertEqual(Int64(content.count), added.size)
        }
        sleep(2)
        shot("58-added")
        app.buttons["Удалить файл: Презентация Q4.pptx"].firstMatch.tap()
        sleep(1)
        shot("59-delete-file")
        app.alerts.buttons["Удалить"].tap()
        run { try await tablet.wait { $0.tasks.first { $0.title == title }?.files.count == 2 } }
    }

    /// Runs separately, after the simulator has been switched to the dark mode.
    func test6Dark() throws {
        launch("ru")
        find("Купить билеты в Ташкент")
        sleep(1)
        shot("50-dark-my-day")
        find("Купить билеты в Ташкент", in: .button).tap()
        sleep(1)
        shot("51-dark-task")
        app.buttons["task-close"].tap()
        tab("Планы")
        sleep(1)
        shot("52-dark-plans")
        tab("Списки")
        sleep(1)
        shot("53-dark-lists")
        app.buttons["add-task"].firstMatch.tap()
        sleep(1)
        shot("54-dark-new-task")
    }

    /// Joins a list of somebody else and shares one with them.
    func test7Shared() throws {
        let friend = SecondDevice(), server = server
        run {
            try await friend.signUp(server: server)
            try await friend.share("Ремонт", task: "Купить краску")
        }
        let flat = try XCTUnwrap(ListLink(in: friend.link)).list
        launch("ru")
        find("Подготовить презентацию")
        app.open(URL(string: friend.link)!)
        let own = app.textFields["own-name"]
        fill(own, "Лев")
        sleep(1)
        shot("74-join")
        app.buttons["join"].tap()
        find("Купить краску", timeout: 30)
        sleep(1)
        shot("75-joined")
        app.buttons.matching(NSPredicate(format: "label == 'Отметить завершённой' OR label == 'Завершить'")).firstMatch.tap()
        run {
            try await friend.wait { $0.tasks.contains { $0.title == "Купить краску" && $0.isDone } }
            try await friend.edit { $0.addTask("Измерить стены", list: flat) }
        }
        find("Измерить стены")
        XCTAssertEqual(Set(friend.storage.read().people(flat).map(\.name)), ["Анна", "Лев"])

        // The app is closed, and the message of Apple (see tools/push.py) says nothing but that something has happened. A real iPhone lets
        // PushService find out what; the simulator does not start it for such messages, so the general text appears.
        XCUIDevice.shared.press(.home)
        sleep(6)
        run {
            try await friend.edit { $0.addTask("Купить кисти", list: flat) }
            let (said, _) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:18084/")!)
            NSLog("Asterleo: push \(String(decoding: said, as: UTF8.self))")
        }
        // In English, as only the app itself has been started in Russian.
        let told = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Купить кисти' OR label CONTAINS 'shared lists'")).firstMatch
        XCTAssert(told.waitForExistence(timeout: 40), "No word of what the friend has done")
        dump("75e-push")
        told.tap()
        find("Купить кисти")

        // A task for the friend: “@” in the entry, then one for the user in the task itself
        app.buttons["add-task"].firstMatch.tap()
        fill(app.textFields["new-task"], "Выбрать обои @ан")
        let mention = app.buttons["mention"].firstMatch
        XCTAssert(mention.waitForExistence(timeout: 5))
        sleep(1)
        shot("75a-mention")
        mention.tap()
        XCTAssert(mention.waitForNonExistence(timeout: 5))
        XCTAssertEqual((app.textFields["new-task"].value as? String)?.trimmingCharacters(in: .whitespaces), "Выбрать обои")
        shot("75b-chosen")
        app.buttons["new-task-add"].tap()
        find("Исполнитель: Анна")
        app.textFields["new-task"].typeText("\n")  // an empty line closes the entry
        XCTAssert(app.textFields["new-task"].waitForNonExistence(timeout: 10))
        run { try await friend.wait { $0.open(in: .assigned).map(\.title) == ["Выбрать обои"] } }
        let assign = app.descendants(matching: .any)["assign"].firstMatch
        press(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Измерить стены' AND NOT label CONTAINS 'Отметить'")).firstMatch, until: assign)
        press(assign, until: app.buttons["Лев (вы)"])
        app.buttons["Лев (вы)"].tap()
        sleep(1)
        shot("75c-task")
        app.buttons["task-close"].tap()
        run { try await friend.edit { db in db.open(in: .assigned).forEach { db.setDone($0.id, true) } } }
        find("Завершено: Анна")
        sleep(1)
        shot("75d-list")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        sleep(1)
        shot("76-shared-in-lists")
        app.buttons["tile-assigned"].tap()
        find("Измерить стены")
        sleep(1)
        shot("76a-assigned")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        sleep(1)
        find("Поездка в Ташкент", in: .button).tap()
        find("Купить билеты в Ташкент")
        press(app.buttons["share"].firstMatch, until: app.buttons["create-link"])
        sleep(1)
        shot("77-share")
        app.buttons["create-link"].tap()
        let shown = app.staticTexts["link"]
        XCTAssert(shown.waitForExistence(timeout: 30))
        sleep(2)
        shot("78-shared")
        let link = try XCTUnwrap(ListLink(in: shown.label), shown.label)
        XCTAssertEqual(qrCodeOnTheScreen().flatMap { ListLink(in: $0) }, link)
        run { try await friend.sharing.join(link, as: "Анна") }
        find("Анна", timeout: 30)
        sleep(1)
        shot("79-members")
        // The share sheet gives the link to Asterleo itself, like that of any other app.
        for _ in 0..<4 where !app.buttons["Отправить ссылку"].isHittable { app.swipeDown() }
        app.buttons["Отправить ссылку"].tap()
        let inSheet = app.cells.matching(NSPredicate(format: "label == 'Asterleo'")).firstMatch
        XCTAssert(inSheet.waitForExistence(timeout: 30), "Asterleo is not in the share sheet")
        sleep(2)
        shot("79a-share-sheet")
        inSheet.tap()
        let addShared = app.buttons["shared-add"]
        XCTAssert(addShared.waitForExistence(timeout: 30))
        sleep(3)
        shot("79b-shared")
        addShared.tap()
        XCTAssert(addShared.waitForNonExistence(timeout: 30))
        let address = shown.label, tablet = SecondDevice()
        run {
            try await tablet.signIn(server: server, username: "test", password: "test-password")
            try await tablet.wait { db in db.tasks.contains { $0.note.contains(address) || $0.title.contains(address) } }
        }
        let stop = app.buttons["stop-sharing"]
        for _ in 0..<4 where !(stop.exists && stop.isHittable) { app.swipeUp() }
        stop.tap()
        app.alerts.buttons["Закрыть общий доступ"].firstMatch.tap()
        XCTAssert(app.buttons["share-close"].waitForNonExistence(timeout: 30))
        find("Купить билеты в Ташкент")
        run { try await friend.wait { $0.list(link.list) == nil } }
    }

    private func qrCodeOnTheScreen() -> String? {
        guard let picture = CIImage(image: XCUIScreen.main.screenshot().image) else { return nil }
        let found = CIDetector(ofType: CIDetectorTypeQRCode, context: nil)?.features(in: picture) ?? []
        return found.compactMap { ($0 as? CIQRCodeFeature)?.messageString }.first
    }

    private func dump(_ name: String) {
        shot(name)
        try? springboard.debugDescription.write(to: shots.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
    }

    /// The gallery shows the sizes of all widgets one after another.
    private func addWidget(swipes: Int, _ name: String) {
        springboard.buttons["Edit"].firstMatch.tap()
        sleep(2)
        dump("79-edit-menu-\(name)")
        springboard.buttons["Add Widget"].firstMatch.tap()
        let search = springboard.searchFields.firstMatch
        XCTAssert(search.waitForExistence(timeout: 20))
        search.tap()
        search.typeText("Asterleo")
        sleep(3)
        dump("80-gallery-\(name)")
        springboard.cells.matching(NSPredicate(format: "label CONTAINS 'Asterleo'")).firstMatch.tap()
        sleep(3)
        for _ in 0..<swipes {
            springboard.swipeLeft()
            sleep(1)
        }
        dump("81-widget-\(name)")
        springboard.buttons.matching(NSPredicate(format: "label CONTAINS 'Add Widget'")).firstMatch.tap()
        sleep(3)
    }
}

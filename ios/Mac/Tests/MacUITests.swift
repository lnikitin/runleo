import AsterleoCore
import XCTest

/// Walks through the program for the Mac against a real server and takes pictures of its windows.
@MainActor
final class MacUITests: XCTestCase {
    private let server = ProcessInfo.processInfo.environment["ASTERLEO_TEST_SERVER"] ?? "http://127.0.0.1:18080"
    private let app = XCUIApplication()

    override func setUpWithError() throws { continueAfterFailure = false }

    override func record(_ issue: XCTIssue) {
        MainActor.assumeIsolated {
            shot("failure")
            let text = XCTAttachment(string: "\(issue)\n\(app.debugDescription)")
            text.name = "failure"
            text.lifetime = .keepAlways
            add(text)
        }
        super.record(issue)
    }

    private func shot(_ name: String) {
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }

    private func launch(_ language: String = "ru", dark: Bool = false) {
        app.launchEnvironment = ["ASTERLEO_TEST_ACCOUNT": "\(server) test test-password", "ASTERLEO_TEST_CODE": (try? String(contentsOfFile: "/tmp/asterleo-code", encoding: .utf8)) ?? SecondDevice.code]
        app.launchArguments = ["-AppleLanguages", "(\(language))", "-AppleLocale", language == "ru" ? "ru_RU" : "en_US", "-ApplePersistenceIgnoreState", "YES"]
        if dark { app.launchEnvironment["ASTERLEO_TEST_DARK"] = "1" }
        // XCTest has once gone on asking the program of the previous test.
        if app.state != .notRunning {
            app.terminate()
            _ = app.wait(for: .notRunning, timeout: 15)
        }
        app.launch()
    }

    private func run(_ work: @escaping @Sendable () async throws -> Void) {
        let done = expectation(description: "The other device")
        Task.detached {
            do { try await work() } catch { XCTFail("\(error)") }
            done.fulfill()
        }
        wait(for: [done], timeout: 60)
    }

    @discardableResult
    private func find(_ text: String, timeout: TimeInterval = 15, line: UInt = #line) -> XCUIElement {
        let e = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@ OR title CONTAINS %@", text, text, text)).firstMatch
        XCTAssert(e.waitForExistence(timeout: timeout), "No “\(text)” on the screen", line: line)
        return e
    }

    /// The text itself: the circle in front of a task has the title of the task as well.
    private func click(_ text: String, line: UInt = #line) {
        let e = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch
        XCTAssert(e.waitForExistence(timeout: 15), "No “\(text)” on the screen", line: line)
        if app.state != .runningForeground { app.activate() }  // the system sometimes shows something of its own
        e.click()
    }

    func test1Tour() throws {
        let tablet = SecondDevice(), server = server
        run {
            try await tablet.signIn(server: server, username: "test", password: "test-password")
            try await tablet.fill()
        }
        launch()
        find("Подготовить презентацию", timeout: 40)
        sleep(1)
        shot("1-my-day")

        // A new task with the keyboard, then a change from the other device
        app.typeKey("n", modifierFlags: .command)
        let field = app.textFields["new-task"]
        XCTAssert(field.waitForExistence(timeout: 5))
        field.typeText("Позвонить маме")
        shot("2-new-task")
        app.typeKey(.return, modifierFlags: [])  // to the window: the field may be on its way to a new width
        find("Позвонить маме")
        run {
            for _ in 0..<40 where !tablet.storage.read().tasks.contains(where: { $0.title == "Позвонить маме" }) {
                try await tablet.sync()
                try await Task.sleep(for: .milliseconds(100))
            }
            guard let task = tablet.storage.read().tasks.first(where: { $0.title == "Позвонить маме" }) else { throw APIError.offline }
            try await tablet.edit { $0.edit(.tasks, task.id, ["title": "Позвонить родителям"]) }
        }
        find("Позвонить родителям")

        click("Подготовить презентацию")
        XCTAssert(app.descendants(matching: .any)["task-note"].waitForExistence(timeout: 5))
        sleep(1)
        shot("3-task")

        app.typeKey("3", modifierFlags: .command)
        sleep(1)
        shot("4-planned")
        click("Поездка в Ташкент")
        sleep(1)
        shot("5-list")
        app.typeKey("f", modifierFlags: .command)
        app.typeText("би")
        find("Забронировать")
        sleep(1)
        shot("6-search")
        app.typeKey(",", modifierFlags: .command)
        XCTAssert(app.descendants(matching: .any)["recovery-code"].waitForExistence(timeout: 5))
        sleep(1)
        shot("7-settings")
        find("Claude, ChatGPT").click()
        let toggle = app.descendants(matching: .any)["connector"].firstMatch
        XCTAssert(toggle.waitForExistence(timeout: 5))
        toggle.click()
        find("Списки, которые им видны")
        sleep(1)
        shot("7-connector")
    }

    /// A note with formatting, categories, several tasks at once, and the settings
    func test2Work() throws {
        let tablet = SecondDevice(), title = "Подготовить презентацию", exchange = "Обменять деньги", suitcase = "Собрать чемодан", server = server
        run {
            try await tablet.signIn(server: server, username: "test", password: "test-password")
            try await tablet.fill()
        }
        let start = "Начать с выводов, таблицы убрать в приложение. Уложиться в 10 слайдов.\n- хлеб\n- молоко\n"
        launch()
        click(title)
        let note = app.textViews["task-note"].firstMatch
        XCTAssert(note.waitForExistence(timeout: 10))
        for _ in 0..<4 where !note.isHittable { app.descendants(matching: .any)["task-title"].firstMatch.scroll(byDeltaX: 0, deltaY: -200) }
        note.click()
        app.typeKey(.downArrow, modifierFlags: .command)
        app.typeText("\n- хлеб\nмолоко\n\n")
        app.typeKey("b", modifierFlags: .command)
        app.typeText("итого")
        run { try await tablet.wait { db in db.tasks.first { $0.title == title }?.note == start + "**итого**" } }
        app.buttons["Ссылка"].firstMatch.click()
        XCTAssert(app.buttons["Отменить"].firstMatch.waitForExistence(timeout: 5) || app.buttons["Отмена"].firstMatch.exists)
        app.typeKey(.escape, modifierFlags: [])
        // Another device goes on with it.
        run {
            try await tablet.edit { db in
                let t = db.tasks.first { $0.title == title }!
                db.setNote(t.id, t.note.replacingOccurrences(of: "молоко", with: "[молоко](https://example.com)").replacingOccurrences(of: "**итого**", with: "## Итого"), from: t.note)
                db.setCategories(t.id, ["Срочно"])
            }
        }
        sleep(3)
        shot("10-note")

        click("Поездка в Ташкент")
        click(exchange)
        XCUIElement.perform(withKeyModifiers: .command) { click(suitcase) }
        sleep(1)
        shot("11-selection")
        app.typeKey("i", modifierFlags: .command)
        run {
            try await tablet.wait { db in
                let list = db.lists.first { $0.name == "Поездка в Ташкент" }!.id
                return Set(db.open(in: .list(list)).prefix(2).map(\.title)) == [exchange, suitcase] && db.tasks.filter { [exchange, suitcase].contains($0.title) }.allSatisfy(\.isImportant)
            }
            try await tablet.edit { $0.choose(.askBeforeDeleting, true) }
        }
        sleep(3)
        app.typeKey(.delete, modifierFlags: .command)
        let yes = app.windows.buttons["Удалить"].firstMatch  // not the one in the Touch Bar
        XCTAssert(yes.waitForExistence(timeout: 5))
        shot("12-delete")
        yes.click()
        run { try await tablet.wait { db in !db.tasks.contains { [exchange, suitcase].contains($0.title) } } }

        app.typeKey(",", modifierFlags: .command)
        find("Claude, ChatGPT")
        app.toolbars.buttons["Задачи"].firstMatch.click()
        for id in ["choice-due_in_my_day", "shows-completed"] {
            let toggle = app.descendants(matching: .any)[id].firstMatch
            XCTAssert(toggle.waitForExistence(timeout: 5))
            toggle.click()
        }
        sleep(1)
        shot("13-settings")
        run { try await tablet.wait { $0.chosen(.dueInMyDay) && $0.hides(.completed) } }
        run { try await tablet.edit { $0.hide(.completed, false) } }
    }

    /// Files of a task: one comes from the other device, another one is chosen here.
    func test4Files() throws {
        let tablet = SecondDevice(), server = server, title = "Подготовить презентацию"
        run {
            try await tablet.signIn(server: server, username: "test", password: "test-password")
            try await tablet.fill()
            let task = tablet.storage.read().tasks.first { $0.title == title }!.id
            try await tablet.addFile("Презентация Q4.pptx", Data((0..<2_400_000).map { UInt8($0 % 251) }), to: task)
        }
        let source = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Договор.txt")
        try Data("Договор".utf8).write(to: source)
        launch()
        find(title, timeout: 40)
        click(title)
        find("Презентация Q4.pptx")
        let add = app.descendants(matching: .any)["add-file"].firstMatch
        XCTAssert(add.waitForExistence(timeout: 10))
        for _ in 0..<4 where !add.isHittable { app.descendants(matching: .any)["task-note"].firstMatch.scroll(byDeltaX: 0, deltaY: -200) }
        sleep(1)
        shot("14-files")
        add.click()
        sleep(2)
        app.typeKey("g", modifierFlags: [.command, .shift])
        sleep(1)
        app.typeText(source.path)
        sleep(1)
        shot("15-choose")
        app.typeKey(.return, modifierFlags: [])
        sleep(2)
        app.typeKey(.return, modifierFlags: [])
        run { try await tablet.wait { $0.tasks.first { $0.title == title }?.files.map(\.name) == ["Презентация Q4.pptx", "Договор.txt"] } }
        let added = try XCTUnwrap(tablet.files(of: title).last)
        run {
            let content = try await tablet.read(added)
            XCTAssertEqual(content, Data("Договор".utf8))
        }
        find("Договор.txt")
        sleep(1)
        shot("16-added")
        app.buttons["Удалить файл: Договор.txt"].firstMatch.click()
        sleep(1)
        shot("17-delete-file")
        app.windows.buttons["Удалить"].firstMatch.click()  // not the one in the Touch Bar
        run { try await tablet.wait { $0.tasks.first { $0.title == title }?.files.count == 1 } }
    }

    /// The server says how long it understands this version, and that it has another address.
    func test5News() throws {
        launch()
        find("Подготовить презентацию", timeout: 40)
        let server = server
        addTeardownBlock { try? await SecondDevice.set(["ASTERLEO_PROTOCOL_ENDS": "", "ASTERLEO_MOVED": ""], on: server) }
        run { try await SecondDevice.set(["ASTERLEO_PROTOCOL_ENDS": "3=\((Day.today + 20).iso)"], on: server) }
        find("перестанет синхронизироваться", timeout: 45)
        sleep(1)
        shot("18-ends")
        run { try await SecondDevice.set(["ASTERLEO_PROTOCOL_ENDS": "", "ASTERLEO_MOVED": "https://todo.example.com"], on: server) }
        find("https://todo.example.com", timeout: 45)
        sleep(1)
        shot("19-moved")
        app.buttons["notice"].firstMatch.click()
        let cancel = app.windows.buttons["Отмена"].firstMatch
        XCTAssert(cancel.waitForExistence(timeout: 10))
        sleep(1)
        shot("20-move")
        cancel.click()
    }

    func test2Dark() throws {
        launch("en", dark: true)
        find("Подготовить презентацию", timeout: 40)
        click("Подготовить презентацию")
        sleep(1)
        shot("8-dark")
    }

    func test3Shared() throws {
        let friend = SecondDevice(), server = server
        run {
            try await friend.signUp(server: server)
            try await friend.share("Ремонт", task: "Купить краску")
        }
        launch()
        find("Подготовить презентацию", timeout: 40)
        click("Поездка в Ташкент")
        let share = app.descendants(matching: .any)["share"].firstMatch
        XCTAssert(share.waitForExistence(timeout: 10))
        share.click()
        let name = app.textFields["own-name"]
        XCTAssert(name.waitForExistence(timeout: 10))
        name.click()
        name.typeKey("a", modifierFlags: .command)
        name.typeText("Лев")
        shot("9-share")
        app.buttons["create-link"].click()
        let shown = app.staticTexts["link"]
        XCTAssert(shown.waitForExistence(timeout: 30))
        sleep(1)
        let text = (shown.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? shown.label
        let link = try XCTUnwrap(ListLink(in: text), text)
        run { try await friend.sharing.join(link, as: "Анна") }
        find("Анна", timeout: 30)
        sleep(1)
        shot("10-members")
        app.typeKey(.escape, modifierFlags: [])
        sleep(1)
        shot("11-shared")

        // A task for the friend: “@” in the field, then one for the user in the details
        app.typeKey("n", modifierFlags: .command)
        let field = app.textFields["new-task"]
        XCTAssert(field.waitForExistence(timeout: 5))
        field.typeText("Забронировать отель @ан")
        XCTAssert(app.buttons["mention"].firstMatch.waitForExistence(timeout: 5))
        shot("11a-mention")
        app.typeKey(.return, modifierFlags: [])
        XCTAssert(app.buttons["mention"].firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertEqual((field.value as? String)?.trimmingCharacters(in: .whitespaces), "Забронировать отель")
        shot("11b-chosen")
        app.typeKey(.return, modifierFlags: [])
        run { try await friend.wait { $0.open(in: .assigned).map(\.title) == ["Забронировать отель"] } }
        click("Купить билеты в Ташкент")
        let assign = app.descendants(matching: .any)["assign"].firstMatch
        XCTAssert(assign.waitForExistence(timeout: 10))
        let menu = app.menuButtons["Назначить"].firstMatch
        (menu.exists ? menu : assign).click()
        app.menuItems["Лев (вы)"].firstMatch.click()
        run { try await friend.edit { db in db.open(in: .assigned).forEach { db.setDone($0.id, true) } } }
        find("Завершено: Анна")
        sleep(1)
        shot("11c-assigned")
        app.typeKey("4", modifierFlags: .command)
        find("Купить билеты в Ташкент")
        sleep(1)
        shot("11d-mine")

        app.open(URL(string: friend.link)!)
        XCTAssert(app.buttons["join"].waitForExistence(timeout: 30))
        sleep(1)
        shot("12-join")
        app.buttons["join"].click()
        find("Купить краску", timeout: 30)
        sleep(1)
        shot("13-joined")
    }
}

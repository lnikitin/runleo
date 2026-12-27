import Foundation
import AsterleoCore

/// The user's other device: fills the account with tasks and later changes them.
final class SecondDevice: @unchecked Sendable {
    private final class Memory: TokenStore, @unchecked Sendable {
        private var value: String?, key: Data?
        func token() -> String? { value }
        func setToken(_ token: String?) { value = token }
        func secret(of account: String) -> Data? { key }
        func setSecret(_ secret: Data?, of account: String) { key = secret }
    }

    let storage = Storage(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    private let tokens = Memory()
    private var syncer: Syncer { Syncer(storage: storage, tokens: tokens) }

    func signIn(server: String, username: String, password: String) async throws {
        syncer.signIn(try await API(server: server).login(username: username, password: password, device: "Tablet"))
        guard let keys = Keys(code: Self.code), try await syncer.unlock(keys) else { throw APIError.needsKey }
        try await syncer.sync()
    }

    /// Starts the server again with these settings.
    static func set(_ settings: [String: String], on server: String) async throws {
        var c = URLComponents(string: "\(server)/chaos")!
        c.queryItems = settings.map { URLQueryItem(name: "set", value: "\($0):\($1)") }
        _ = try await URLSession.shared.data(from: c.url!)
    }

    /// Somebody else with an account of their own
    func signUp(server: String) async throws {
        let name = "friend\(Int.random(in: 1...1_000_000_000))"
        _ = try await URLSession.shared.data(from: URL(string: "\(server)/chaos?user=\(name)")!)
        syncer.signIn(try await API(server: server).login(username: name, password: "test-password", device: "Phone"))
        try await syncer.sync()
    }

    var sharing: Sharing { syncer.sharing }
    /// The link to a list that this person shares
    private(set) var link = ""

    func share(_ name: String, task: String) async throws {
        let list = storage.edit { db in
            let list = db.addList(name)
            db.addTask(task, list: list)
            return list
        }
        try await sharing.share(list, as: "Анна")
        link = try await sharing.link(to: list)
    }

    /// Until the edits of the others have come
    func wait(until ready: @Sendable (Database) -> Bool) async throws {
        for _ in 0..<100 {
            try await syncer.sync()
            if ready(storage.read()) { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw APIError.offline
    }

    /// What the user has written down: the tests of the core have made the key of this account.
    static var code: String { (try? String(contentsOfFile: "/tmp/asterleo-code", encoding: .utf8)) ?? "" }

    func edit(_ change: (inout Database) -> Void) async throws {
        storage.edit(change)
        try await syncer.sync()
    }

    func sync() async throws { try await syncer.sync() }

    func addFile(_ name: String, _ content: Data, to task: String) async throws {
        try await syncer.files.add(content, as: name, to: task)
        try await syncer.files.send()
        try await syncer.sync()
    }

    func read(_ file: Attachment) async throws -> Data { try Data(contentsOf: await syncer.files.fetch(file)) }
    func files(of title: String) -> [Attachment] { storage.read().tasks.first { $0.title == title }?.files ?? [] }

    /// The account from the design drafts.
    func fill() async throws {
        try await edit { db in
            for c in Choice.allCases { db.choose(c, c == .importantFirst) }
            for view in [ViewRef.important, .planned, .all, .completed, .assigned] { db.hide(view, false) }
            for t in db.tasks { db.delete(.tasks, t.id) }
            for l in db.lists where !l.isDefault { db.deleteList(l.id) }
            for g in db.groups { db.deleteGroup(g.id) }
            let today = Day.today
            let trip = db.addList("Поездка в Ташкент"), islands = db.addList("Отпуск на островах"), work = db.addList("Работа")
            let own = db.addGroup("Личное")
            let home = db.addList("Дом", group: own), sport = db.addList("Тренировки", group: own), shopping = db.addList("Покупки", group: own)
            for (list, theme) in [(trip, "uzbekistan"), (islands, "philippines"), (work, "city"), (home, "autumn"), (sport, "forest"), (shopping, "pink")] {
                db.setTheme(of: .list(list), theme)
            }
            db.setTheme(of: .myDay, "mountains")
            db.setTheme(of: .list(db.defaultList!.id), "ocean")

            // New tasks go to the top of a list, so the last ones here come first.
            db.addTask("Собрать чемодан", list: trip)
            db.addTask("Обменять деньги", list: trip, due: today + 3)
            db.addTask("Купить билеты в Ташкент", list: trip, myDay: true)
            db.addTask("Регистрация на рейс", list: trip, important: true, due: today + 4, reminder: (today + 4).date(9, 30))
            for title in ["Продлить паспорт", "Выбрать даты"] { db.setDone(db.addTask(title, list: trip)!, true) }
            db.addTask("Забронировать билеты в музей", list: islands, due: today + 6)
            db.addTask("Крем от солнца", list: islands)
            let rent = db.addTask("Оплатить аренду", list: home, myDay: true, due: today - 1, recurrence: .init(.monthly))!
            db.edit(.tasks, rent, ["note": "Квитанция приходит на почту"])
            db.addTask("Генеральная уборка", list: home, due: today + 1, recurrence: .init(.weekly, every: 2))
            db.addTask("Собрать сумку на тренировку", list: sport)
            db.addTask("Продлить абонемент", list: sport, important: true, due: today + 6)
            db.addTask("Выбрать подарки", list: shopping, due: today + 1)
            db.addTask("Забрать посылку", due: today)
            db.setDone(db.addTask("Записаться к врачу", myDay: true)!, true)
            let talk = db.addTask("Подготовить презентацию", list: work, important: true, myDay: true, due: today)!
            db.edit(.tasks, talk, ["note": "Начать с выводов, таблицы убрать в приложение. Уложиться в 10 слайдов."])
            db.edit(.steps, db.addStep("Собрать цифры за квартал", to: talk), ["is_completed": true])
            db.addStep("Сделать слайды", to: talk)
        }
    }
}

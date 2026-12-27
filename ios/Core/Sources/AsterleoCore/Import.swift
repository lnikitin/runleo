import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Import from Microsoft To Do. The device asks Microsoft itself: neither the permission nor the tasks pass through our
// server. The rules are the same as in server/tools/import_ms_todo.py and asterleo.py, tests/rules.json checks that they agree.

/// The app registration at Microsoft that the server uses.
public struct TodoAccess: Equatable, Sendable {
    public var client: String, tenant: String
    public init(client: String, tenant: String) { (self.client, self.tenant) = (client, tenant) }
}

/// What Microsoft had, as rows of Asterleo, and the tasks that need a look.
public struct TodoData: Sendable {
    public internal(set) var rows: [DataTable: [Row]] = [:]
    /// Tasks that Asterleo repeats in a simpler way.
    public internal(set) var recurrence: [String] = []
    /// Tasks whose files are still only at Microsoft
    public internal(set) var attachments: [String] = []
    /// The same tasks with their places there
    var files: [(task: String, place: String)] = []
    public var hasFiles: Bool { !files.isEmpty }
}

/// Numbers of tasks, and of files
public struct Brought: Equatable, Sendable {
    public var added = 0, changed = 0, same = 0, deleted = 0, files = 0

    public init(added: Int = 0, changed: Int = 0, same: Int = 0, deleted: Int = 0, files: Int = 0) {
        (self.added, self.changed, self.same, self.deleted, self.files) = (added, changed, same, deleted, files)
    }
}

public enum ImportError: Error, Equatable, Sendable {
    case offline
    /// The user has pressed Cancel at Microsoft.
    case cancelled
    /// Microsoft does not let the app read the tasks of this account.
    case refused
    case failed(Int)
}

public struct MicrosoftToDo: Sendable {
    public static let login = "https://login.microsoftonline.com", graph = "https://graph.microsoft.com/v1.0"
    static let redirect = "asterleo://import"
    private static let scope = "https://graph.microsoft.com/Tasks.Read"
    private static let page = 100, attempts = 6

    let access: TodoAccess, login: String, graph: String, session: URLSession

    public init(_ access: TodoAccess, login: String = Self.login, graph: String = Self.graph, session: URLSession = .shared) {
        (self.access, self.login, self.graph, self.session) = (access, login, graph, session)
    }

    private static func encode(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")) ?? "" }
    private static func form(_ fields: [(String, String)]) -> String { fields.map { "\($0)=\(encode($1))" }.joined(separator: "&") }
    private var base: String { "\(login)/\(Self.encode(access.tenant))/oauth2/v2.0" }

    /// Address of the page where the user signs in at Microsoft.
    public func signInURL(state: String, verifier: String) -> URL? {
        let challenge = Data(sha256(verifier)).base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
        return URL(string: "\(base)/authorize?" + Self.form([
            ("client_id", access.client), ("response_type", "code"), ("redirect_uri", Self.redirect), ("response_mode", "query"), ("scope", Self.scope),
            ("state", state), ("code_challenge", challenge), ("code_challenge_method", "S256"), ("prompt", "select_account"),
        ]))
    }

    /// Exchanges the one-time code for a token that can only read tasks. The app forgets it after the import.
    public func token(code: String, verifier: String) async throws -> String {
        let (status, reply) = try await call("\(base)/token", token: nil, form: Self.form([
            ("client_id", access.client), ("grant_type", "authorization_code"), ("code", code), ("redirect_uri", Self.redirect),
            ("code_verifier", verifier), ("scope", Self.scope),
        ]))
        guard let token = reply["access_token"]?.string else { throw (400..<500).contains(status) ? ImportError.refused : .failed(status) }
        return token
    }

    private func call(_ address: String, token: String?, form: String? = nil) async throws -> (Int, Row) {
        let (status, data) = try await load(address, token: token, form: form)
        return (status, (try? JSONValue.parse(data).object) ?? [:])
    }

    private func load(_ address: String, token: String?, form: String? = nil) async throws -> (Int, Data) {
        guard let url = URL(string: address) else { throw ImportError.failed(0) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("outlook.timezone=\"UTC\", outlook.body-content-type=\"text\"", forHTTPHeaderField: "Prefer")
        }
        if let form {
            request.httpMethod = "POST"
            request.httpBody = Data(form.utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        for attempt in 0... {
            try Task.checkCancellation()
            do {
                let (data, response) = try await session.data(for: request)
                let http = response as? HTTPURLResponse, status = http?.statusCode ?? 0
                if ![429, 500, 502, 503, 504].contains(status) || attempt == Self.attempts { return (status, data) }
                let wait = http?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? Double(1 << attempt)
                try await Task.sleep(for: .seconds(min(60, max(0, wait))))
            } catch is URLError {
                try Task.checkCancellation()
                // The code works only once: the request for the token is not repeated.
                if form != nil || attempt == Self.attempts { throw ImportError.offline }
                try await Task.sleep(for: .milliseconds(500 << attempt))
            }
        }
        throw ImportError.offline
    }

    /// Nil if Microsoft does not understand the question.
    private func pages(_ first: String, _ token: String) async throws -> [Row]? {
        var rows: [Row] = [], next: String? = first
        while let url = next {
            guard url.hasPrefix(graph + "/") else { throw ImportError.failed(0) }  // the token goes to Microsoft only
            let (status, reply) = try await call(url, token: token)
            switch status {
            case 200: break
            case 400: return nil
            case 401, 403, 404: throw ImportError.refused
            default: throw ImportError.failed(status)
            }
            rows += (reply["value"]?.array ?? []).compactMap(\.object)
            next = reply["@odata.nextLink"]?.string
        }
        return rows
    }

    /// Microsoft sometimes leaves out the link to the next page of lists, so it is asked for the rest until nothing new comes.
    private func lists(_ token: String) async throws -> [Row] {
        var lists: [Row] = [], known: Set<String> = []
        while true {
            let found = try await pages("\(graph)/me/todo/lists?$top=\(Self.page)" + (lists.isEmpty ? "" : "&$skip=\(lists.count)"), token) ?? []
            let new = found.filter { known.insert($0["id"]?.string ?? "").inserted }
            if new.isEmpty { return lists }
            lists += new
        }
    }

    /// All lists with their tasks and steps. [progress] gets the number of lists read, of all lists and of tasks.
    public func read(_ token: String, progress: @Sendable (Int, Int, Int) async -> Void = { _, _, _ in }) async throws -> [Row] {
        var lists = try await lists(token), count = 0
        for i in lists.indices {
            await progress(i, lists.count, count)
            let base = "\(graph)/me/todo/lists/\(Self.encode(lists[i]["id"]?.string ?? ""))/tasks"
            var tasks: [Row]
            if let all = try await pages("\(base)?$top=\(Self.page)&$expand=checklistItems", token) { tasks = all } else {
                guard let all = try await pages("\(base)?$top=\(Self.page)", token) else { throw ImportError.failed(400) }
                tasks = all
                for n in tasks.indices {
                    let steps = try await pages("\(base)/\(Self.encode(tasks[n]["id"]?.string ?? ""))/checklistItems", token) ?? []
                    tasks[n]["checklistItems"] = .array(steps.map { .object($0) })
                }
            }
            count += tasks.count
            lists[i]["tasks"] = .array(tasks.map { .object($0) })
        }
        await progress(lists.count, lists.count, count)
        return lists
    }

    /// The files of a task. Their sizes are not exact.
    func files(_ token: String, _ task: String) async throws -> [(id: String, name: String, size: Int64)] {
        try await pages("\(graph)/me/todo/\(task)/attachments", token).map { found in
            found.filter { $0["@odata.type"]?.string?.hasSuffix("taskFileAttachment") != false }.map { ($0["id"]?.string ?? "", $0["name"]?.string ?? "", $0["size"]?.int ?? 0) }
        } ?? []
    }

    func content(_ token: String, _ task: String, _ file: String) async throws -> Data {
        switch try await load("\(graph)/me/todo/\(task)/attachments/\(Self.encode(file))/$value", token: token) {
        case (200, let data): return data
        case (401, _), (403, _), (404, _): throw ImportError.refused
        case (let status, _): throw ImportError.failed(status)
        }
    }

    // MARK: Conversion

    private static let namespace = UUID(uuidString: "6f1c1d0e-4a57-4c55-9d5b-0f6f3f0f2a11")!
    private static func id(_ name: String) -> String { Identifiers.named(name, in: namespace) }

    /// Date and time as Microsoft writes them: 2026-03-01T01:30:00.1234567, sometimes with a Z.
    private struct Moment {
        var day: Day, time: Int64  // milliseconds after midnight

        init?(_ text: String?) {
            guard let text, let day = Day(iso: text), let t = text.split(separator: "T").dropFirst().first?.split(separator: "Z").first else { return nil }
            let whole = t.split(separator: "."), clock = whole[0].split(separator: ":").compactMap { Int64($0) }
            guard clock.count >= 2 else { return nil }
            let fraction = whole.count > 1 ? Int64((whole[1] + "000").prefix(3)) ?? 0 : 0
            self.day = day
            time = (clock[0] * 60 + clock[1]) * 60_000 + (clock.count > 2 ? clock[2] : 0) * 1000 + fraction
        }

        var isMidnight: Bool { time < 60_000 }
        var utc: Int64 { Int64(day.number) * 86_400_000 + time }

        func milliseconds(in zone: String?) -> Int64 {
            guard let zone, zone != "UTC", let z = TimeZone(identifier: zone) else { return utc }
            return day.date(Int(time / 3_600_000), Int(time / 60_000 % 60), in: z).milliseconds + time % 60_000
        }
    }

    private static func milliseconds(_ v: JSONValue?) -> Int64? {
        v?.object.flatMap { o in Moment(o["dateTime"]?.string)?.milliseconds(in: o["timeZone"]?.string) }
    }

    /// To Do keeps a date as the midnight of the place where the user has chosen it.
    private static func day(_ v: JSONValue?, _ local: TimeZone) -> Day? {
        guard let o = v?.object, let m = Moment(o["dateTime"]?.string) else { return nil }
        if m.isMidnight { return m.day }
        let at = m.milliseconds(in: o["timeZone"]?.string), here = Date(milliseconds: at), c = Day.calendar(local).dateComponents([.hour, .minute], from: here)
        if c.hour == 0, c.minute == 0 { return Day(here, in: local) }
        return Day(number: Int((at + 43_200_000) / 86_400_000))  // chosen in another time zone
    }

    private static func text(_ body: Row?) -> String {
        var text = (body?["content"]?.string ?? "").replacingOccurrences(of: "\r\n", with: "\n")
        if body?["contentType"]?.string == "html" {
            for (pattern, new) in [("(?is)<(head|style|script)\\b.*?</\\1>", ""), ("(?i)<br\\s*/?>|</(p|div|li|tr|h[1-6])>", "\n"), ("(?s)<[^>]*>", "")] {
                text = text.replacingOccurrences(of: pattern, with: new, options: .regularExpression)
            }
            for (name, sign) in [("nbsp", " "), ("lt", "<"), ("gt", ">"), ("quot", "\""), ("#39", "'"), ("amp", "&")] {
                text = text.replacingOccurrences(of: "&\(name);", with: sign)
            }
        }
        return String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxNote))
    }

    private static let weekdays = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
    private static let frequencies: [String: Recurrence.Frequency] = [
        "daily": .daily, "weekly": .weekly, "absoluteMonthly": .monthly, "relativeMonthly": .monthly, "absoluteYearly": .yearly, "relativeYearly": .yearly,
    ]

    /// The rule and whether it says exactly the same.
    private static func recurrence(_ v: Row?) -> (rule: Recurrence?, exact: Bool) {
        guard let p = v?["pattern"]?.object else { return (nil, true) }
        let type = p["type"]?.string ?? ""
        guard let f = frequencies[type] else { return (nil, false) }
        let days = f == .weekly ? (p["daysOfWeek"]?.array ?? []).compactMap { weekdays.firstIndex(of: $0.string?.lowercased() ?? "") }.map { $0 + 1 } : []
        let day = type.hasPrefix("absolute") ? p["dayOfMonth"]?.int.flatMap { $0 > 0 ? Int($0) : nil } : nil
        return (Recurrence(f, every: Int(p["interval"]?.int ?? 1), on: days, day: day),
                !type.hasPrefix("relative") && (v?["range"]?.object?["type"]?.string ?? "noEnd") == "noEnd")
    }

    /// - Parameter home: the default list of Asterleo
    public static func convert(_ lists: [Row], home: String, local: TimeZone = .current) -> TodoData {
        var data = TodoData()
        for (i, list) in lists.enumerated() {
            let kind = list["wellknownListName"]?.string, tasks = (list["tasks"]?.array ?? []).compactMap(\.object)
            if kind == "flaggedEmails", tasks.isEmpty { continue }  // everybody has this list, and few use it
            let listID = kind == "defaultList" ? home : id(list["id"]?.string ?? "")
            if kind != "defaultList" {
                // Microsoft does not say when a list was changed.
                data.rows[.lists, default: []].append(["id": .string(listID), "name": .string(list["displayName"]?.string ?? ""), "position": .double(Double(i + 1)),
                                                       "show_completed": true, "created_at": 1, "updated_at": 1])
            }
            // To Do puts new tasks at the top.
            let sorted = tasks.map { (created: Moment($0["createdDateTime"]?.string)?.utc ?? 0, task: $0) }.enumerated()
                .sorted { ($1.element.created, $0.offset) < ($0.element.created, $1.offset) }.map(\.element)
            for (n, x) in sorted.enumerated() {
                let t = x.task, source = t["id"]?.string ?? "", taskID = id(source)
                let changed = Moment(t["lastModifiedDateTime"]?.string)?.utc ?? x.created, done = t["status"]?.string == "completed"
                let (rule, exact) = recurrence(t["recurrence"]?.object)
                if !exact { data.recurrence.append(taskID) }
                if t["hasAttachments"]?.bool == true {
                    data.attachments.append(taskID)
                    data.files.append((taskID, "lists/\(encode(list["id"]?.string ?? ""))/tasks/\(encode(source))"))
                }
                func number(_ n: Int64?) -> JSONValue { n.map { .int($0) } ?? .null }
                data.rows[.tasks, default: []].append([
                    "id": .string(taskID), "list_id": .string(listID), "title": .string(t["title"]?.string ?? ""), "note": .string(text(t["body"]?.object)),
                    "is_completed": .bool(done), "is_important": .bool(t["importance"]?.string == "high"),
                    "completed_at": number(done ? milliseconds(t["completedDateTime"]) ?? changed : nil),
                    "due_date": JSONValue(day(t["dueDateTime"], local)?.iso),
                    "reminder_at": number(t["isReminderOn"]?.bool == true ? milliseconds(t["reminderDateTime"]) : nil),
                    "recurrence": JSONValue(rule?.encoded), "position": .double(Double(n)), "created_at": .int(x.created), "updated_at": .int(changed),
                ])
                let steps = (t["checklistItems"]?.array ?? []).compactMap(\.object).enumerated()
                    .map { (created: Moment($1["createdDateTime"]?.string)?.utc ?? 0, order: $0, step: $1) }.sorted { ($0.created, $0.order) < ($1.created, $1.order) }
                for (k, s) in steps.enumerated() {
                    data.rows[.steps, default: []].append([
                        "id": .string(id("\(source)/\(s.step["id"]?.string ?? "")")), "task_id": .string(taskID), "title": .string(s.step["displayName"]?.string ?? ""),
                        "is_completed": .bool(s.step["isChecked"]?.bool == true), "position": .double(Double(k)), "created_at": .int(x.created), "updated_at": .int(changed),
                    ])
                }
            }
        }
        return data
    }
}

// MARK: A repeated import

/// What belongs together. A repeated import looks at each of these parts on its own.
private let parts: [DataTable: [[String]]] = [
    .lists: [["name"]],
    .tasks: [["title"], ["note"], ["is_completed", "completed_at"], ["is_important"], ["due_date", "recurrence"], ["reminder_at"]],
    .steps: [["title"], ["is_completed"]],
]

extension Row {
    private func mark(_ part: [String]) -> String {
        let text = part.filter { $0 != "completed_at" }.map { f -> String in
            switch self[f] {
            case .string(let s): s
            case .bool(let b): b ? "1" : "0"
            case .int, .double: "\(self[f]!.int ?? 0)"
            default: ""
            }
        }.joined(separator: "/")
        return Data(sha256(text).prefix(3)).base64EncodedString().replacing("+", with: "-").replacing("/", with: "_")
    }

    /// The field `todo`: four characters for each part as it was in the other app.
    func importMarks(_ table: DataTable) -> String { parts[table]!.map(mark).joined() }

    /// The fields that a repeated import changes in this row. What has been changed only here stays. If a part has been
    /// changed in both apps, the later change wins, but of two notes nothing is lost.
    func imported(_ table: DataTable, _ new: Row) -> Row {
        let before = self["todo"]?.string ?? "", now = new.importMarks(table)
        var fields: Row = [:]
        for (i, part) in parts[table]!.enumerated() {
            let was = String(before.dropFirst(i * 4).prefix(4)), there = String(now.dropFirst(i * 4).prefix(4)), here = mark(part)
            if there == was || there == here { continue }
            if was == here || new.stamp(part[0]) > stamp(part[0]) { for f in part { fields[f] = new[f] ?? .null } }
            if part[0] == "note", was != here { fields["note"] = .string(String(joinText(self["note"]?.string ?? "", new["note"]?.string ?? "").prefix(maxNote))) }
        }
        if now != before { fields["todo"] = .string(now) }
        return fields
    }
}

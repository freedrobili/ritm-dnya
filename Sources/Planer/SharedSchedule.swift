import Foundation
import SwiftData

struct SharedSchedule: Codable, Identifiable {
    struct Task: Codable {
        let id: UUID
        let title: String
        let day: String
        let start: String?
        let end: String?
        let done: Bool
    }

    struct Lesson: Codable {
        let id: UUID
        let weekday: Int
        let subject: String
        let start: String
        let end: String
        let room: String
        let group: String
        let kind: String
        let parity: String
    }

    static let fileExtension = "ritmplan"
    static let format = "ru.local.planer.schedule"
    static let maxBytes = 5 * 1024 * 1024
    var id: UUID { sourceID }

    let format: String
    let version: Int
    let sourceID: UUID
    let name: String
    let exportedAt: Date
    let semester: ScheduleSemester
    let tasks: [Task]
    let lessons: [Lesson]

    init(sourceID: UUID, name: String, semester: ScheduleSemester, tasks: [Task], lessons: [Lesson]) {
        self.format = Self.format
        self.version = 1
        self.sourceID = sourceID
        self.name = name
        self.exportedAt = .now
        self.semester = semester
        self.tasks = tasks
        self.lessons = lessons
    }

    func encoded() throws -> Data {
        try validate()
        let data = try JSONEncoder().encode(self)
        guard data.count <= Self.maxBytes else { throw ScheduleExchangeError.tooLarge }
        return data
    }

    static func read(from url: URL) throws -> Self {
        guard url.isFileURL, url.pathExtension.lowercased() == fileExtension else { throw ScheduleExchangeError.invalid }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw ScheduleExchangeError.invalid
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes else { throw ScheduleExchangeError.tooLarge }
        struct Header: Decodable { let format: String; let version: Int }
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data), header.format == format else {
            throw ScheduleExchangeError.invalid
        }
        guard header.version == 1 else { throw ScheduleExchangeError.unsupportedVersion }
        guard let schedule = try? decoder.decode(Self.self, from: data) else { throw ScheduleExchangeError.invalid }
        try schedule.validate()
        return schedule
    }

    private func validate() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 80,
              tasks.count <= 10_000, lessons.count <= 2_000,
              Set(tasks.map(\.id)).count == tasks.count,
              Set(lessons.map(\.id)).count == lessons.count,
              semester.isValid else { throw ScheduleExchangeError.invalid }
        for task in tasks {
            guard ScheduleSemester.date(task.day) != nil, !task.title.isEmpty, task.title.count <= 10_000,
                  task.start == nil || plannerClockMinutes(task.start) != nil,
                  task.end == nil || plannerClockMinutes(task.end) != nil
            else { throw ScheduleExchangeError.invalid }
        }
        for lesson in lessons {
            guard (1...7).contains(lesson.weekday), !lesson.subject.isEmpty, lesson.subject.count <= 10_000,
                  let start = plannerClockMinutes(lesson.start), let end = plannerClockMinutes(lesson.end), start < end,
                  ["all", "odd", "even"].contains(lesson.parity)
            else { throw ScheduleExchangeError.invalidLesson(lesson.subject) }
        }
    }

    static func normalizedTime(_ value: String?) -> String? {
        guard let minutes = plannerClockMinutes(value) else { return nil }
        return String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }
}

struct ScheduleSemester: Codable {
    let start: String?
    let end: String?

    var isValid: Bool {
        (start == nil || Self.date(start) != nil) && (end == nil || Self.date(end) != nil)
            && (start == nil || end == nil || (start ?? "") <= (end ?? ""))
    }

    static func key(for personID: UUID) -> String { "sharedSchedule.semester.\(personID.uuidString)" }

    static func local(settings: [PlannerSetting]) -> Self {
        Self(
            start: normalized(settings.first { $0.key == "semester_start" }?.value),
            end: normalized(settings.first { $0.key == "semester_end" }?.value)
        )
    }

    static func imported(personID: UUID?, settings: [PlannerSetting]) -> Self? {
        guard let personID, let value = settings.first(where: { $0.key == key(for: personID) })?.value else { return nil }
        return try? JSONDecoder().decode(Self.self, from: Data(value.utf8))
    }

    static func date(_ value: String?) -> Date? {
        guard let value, value.utf8.count == 10 else { return nil }
        let formatter = dayFormatter
        guard let date = formatter.date(from: value), formatter.string(from: date) == value else { return nil }
        return date
    }

    static func dayString(_ date: Date) -> String { dayFormatter.string(from: date) }

    func includes(day: Date, parity: String) -> Bool {
        let day = day.plannerDay
        let from = Self.date(start)
        let to = Self.date(end)
        if let from, day < from { return false }
        if let to, day > to { return false }
        if parity == "all" { return true }

        let calendar = Calendar(identifier: .iso8601)
        let week: Int
        if let from, let first = calendar.dateInterval(of: .weekOfYear, for: from)?.start,
           let current = calendar.dateInterval(of: .weekOfYear, for: day)?.start {
            week = max(1, (calendar.dateComponents([.day], from: first, to: current).day ?? 0) / 7 + 1)
        } else {
            week = calendar.component(.weekOfYear, from: day)
        }
        return parity == (week.isMultiple(of: 2) ? "even" : "odd")
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        return date(value) != nil ? value : parsePlannerDate(value).map(dayString)
    }

    private static var dayFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }
}

enum ScheduleExchangeError: LocalizedError {
    case invalid, tooLarge, unsupportedVersion, ownSchedule, olderSnapshot
    case invalidLesson(String)

    var errorDescription: String? {
        switch self {
        case .invalid: "Файл повреждён или содержит неверные данные расписания."
        case .tooLarge: "Файл расписания больше 5 МБ."
        case .unsupportedVersion: "Этот файл сделан в другой версии формата. Обновите «Ритм дня»."
        case .ownSchedule: "Это ваш собственный график. Откройте его в планере."
        case .olderSnapshot: "На этом Mac уже есть более свежий файл этого графика."
        case .invalidLesson(let subject): "Проверьте день и время пары «\(subject)»."
        }
    }
}

@MainActor
enum SharedScheduleStore {
    struct Receipt: Codable {
        let personID: UUID
        let exportedAt: Date
        let taskIDs: [UUID: UUID]
        let lessonIDs: [UUID: UUID]
    }

    private static let receiptPrefix = "sharedSchedule.source."

    static func importedTaskIDs(from settings: [PlannerSetting]) -> Set<UUID> {
        let decoder = JSONDecoder()
        var ids = Set<UUID>()
        for setting in settings where setting.key.hasPrefix(receiptPrefix) {
            guard let receipt = try? decoder.decode(Receipt.self, from: Data(setting.value.utf8)) else { continue }
            ids.formUnion(receipt.taskIDs.values)
        }
        return ids
    }

    static func receipt(for sourceID: UUID, in context: ModelContext) throws -> Receipt? {
        guard let setting = try setting(for: receiptKey(sourceID), in: context) else { return nil }
        return try JSONDecoder().decode(Receipt.self, from: Data(setting.value.utf8))
    }

    static func person(id: UUID, in context: ModelContext) throws -> PlannerPerson? {
        var request = FetchDescriptor<PlannerPerson>(predicate: #Predicate { $0.id == id })
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    static func incomingPerson(for schedule: SharedSchedule, in context: ModelContext) throws -> PlannerPerson? {
        guard let receipt = try receipt(for: schedule.sourceID, in: context),
              let person = try person(id: receipt.personID, in: context) else { return nil }
        guard receipt.exportedAt <= schedule.exportedAt else { throw ScheduleExchangeError.olderSnapshot }
        return person
    }

    static func install(_ schedule: SharedSchedule, name: String, in context: ModelContext) throws -> UUID {
        let previous = try receipt(for: schedule.sourceID, in: context)
        let existing = try incomingPerson(for: schedule, in: context)
        do {
            if let existing, previous?.exportedAt == schedule.exportedAt {
                if name != existing.name {
                    existing.name = name
                    try context.save()
                }
                return existing.id
            }
            let person: PlannerPerson
            if let existing {
                person = existing
            } else {
                let count = try context.fetchCount(FetchDescriptor<PlannerPerson>())
                person = PlannerPerson(name: name, color: "teal", position: count)
                context.insert(person)
            }
            person.name = name
            let owner = Optional(person.id)
            let existingTasks = try context.fetch(FetchDescriptor<PlannerTask>(predicate: #Predicate { $0.personID == owner }))
            let existingLessons = try context.fetch(FetchDescriptor<ClassMeeting>(predicate: #Predicate { $0.personID == owner }))
            let old = existing == nil ? nil : previous
            var taskIDs = old?.taskIDs ?? [:]
            var lessonIDs: [UUID: UUID] = [:]
            let tasksByID = Dictionary(uniqueKeysWithValues: existingTasks.map { ($0.id, $0) })
            let lessonsByID = Dictionary(uniqueKeysWithValues: existingLessons.map { ($0.id, $0) })
            let incomingTasks = Set(schedule.tasks.map(\.id))
            let incomingLessons = Set(schedule.lessons.map(\.id))

            for (sourceID, localID) in taskIDs where !incomingTasks.contains(sourceID) {
                if let task = tasksByID[localID], task.deletedAt == nil { task.deletedAt = .now }
            }
            for (sourceID, localID) in old?.lessonIDs ?? [:] where !incomingLessons.contains(sourceID) {
                if let lesson = lessonsByID[localID] { context.delete(lesson) }
            }

            for item in schedule.tasks {
                guard let day = ScheduleSemester.date(item.day) else { throw ScheduleExchangeError.invalid }
                let current = taskIDs[item.id].flatMap { tasksByID[$0] }
                let task = current ?? PlannerTask(title: item.title, day: day, personID: person.id)
                if current == nil { context.insert(task) }
                task.title = item.title
                task.day = day
                task.startsAt = SharedSchedule.normalizedTime(item.start)
                task.endsAt = SharedSchedule.normalizedTime(item.end)
                task.isDone = item.done
                task.deletedAt = nil
                taskIDs[item.id] = task.id
            }

            for item in schedule.lessons {
                let current = old?.lessonIDs[item.id].flatMap { lessonsByID[$0] }
                let start = SharedSchedule.normalizedTime(item.start) ?? item.start
                let end = SharedSchedule.normalizedTime(item.end) ?? item.end
                let lesson = current ?? ClassMeeting(weekday: item.weekday, startsAt: start, endsAt: end, subject: item.subject, personID: person.id)
                if current == nil { context.insert(lesson) }
                lesson.weekday = item.weekday
                lesson.startsAt = start
                lesson.endsAt = end
                lesson.subject = item.subject
                lesson.room = item.room
                lesson.groupName = item.group
                lesson.kind = item.kind
                lesson.weekParity = item.parity
                lessonIDs[item.id] = lesson.id
            }

            try set(Receipt(personID: person.id, exportedAt: schedule.exportedAt, taskIDs: taskIDs, lessonIDs: lessonIDs),
                    for: receiptKey(schedule.sourceID), in: context)
            try set(schedule.semester, for: ScheduleSemester.key(for: person.id), in: context)
            try context.save()
            return person.id
        } catch {
            context.rollback()
            throw error
        }
    }

    private static func receiptKey(_ sourceID: UUID) -> String { receiptPrefix + sourceID.uuidString }

    private static func setting(for key: String, in context: ModelContext) throws -> PlannerSetting? {
        var request = FetchDescriptor<PlannerSetting>(predicate: #Predicate { $0.key == key })
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    private static func set<T: Encodable>(_ value: T, for key: String, in context: ModelContext) throws {
        let string = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        if let existing = try setting(for: key, in: context) {
            existing.value = string
        } else {
            context.insert(PlannerSetting(key: key, value: string))
        }
    }
}

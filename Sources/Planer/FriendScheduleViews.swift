import AppKit
import CoreTransferable
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let ritmSchedule = UTType(exportedAs: SharedSchedule.format, conformingTo: .json)
}

private struct FriendScheduleFile: FileDocument, Transferable {
    static let readableContentTypes: [UTType] = [.ritmSchedule]
    static let filename = "Расписание.ritmplan"
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw ScheduleExchangeError.invalid }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }

    func writeTemporaryFile() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(Self.filename)
        try data.write(to: url, options: .atomic)
        return url
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .ritmSchedule) { (file: Self) in
            SentTransferredFile(try file.writeTemporaryFile())
        }
    }
}

struct ShareOwnScheduleView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.rhythmPalette) private var palette
    @AppStorage("planner.sharedScheduleName") private var name = ""
    @Query private var settings: [PlannerSetting]
    @Query(filter: #Predicate<PlannerTask> { $0.personID == nil && $0.deletedAt == nil })
    private var ownTasks: [PlannerTask]
    private var tasks: [PlannerTask] { ownTasks.filter { $0.isBoardTask == false } }
    @Query(filter: #Predicate<ClassMeeting> { $0.personID == nil })
    private var lessons: [ClassMeeting]
    @State private var includeTasks = false
    @State private var file: FriendScheduleFile?
    @State private var savingFile = false
    @State private var error: String?
    @State private var saved = false

    let sourceID: UUID

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Отправить мой график").font(.title2.bold())
            Text("Друг сможет открыть файл в «Ритме дня» и наложить ваш график на свой.")
                .foregroundStyle(palette.muted)
            TextField("Имя, которое увидит друг", text: $name)
                .textFieldStyle(.roundedBorder)
            Text("Повторяющихся пар · \(lessons.count)").font(.subheadline)
            Toggle("Включить задачи с названиями · \(tasks.count)", isOn: $includeTasks)
            if let file {
                Text(saved ? "Файл сохранён" : "Выберите AirDrop или другой способ отправки.")
                    .foregroundStyle(palette.muted)
                HStack {
                    Button("Готово") { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Сохранить файл…") { savingFile = true }
                    ShareLink(item: file, preview: SharePreview(FriendScheduleFile.filename)) {
                        Label("Поделиться…", systemImage: "square.and.arrow.up")
                    }
                    Button("AirDrop…", systemImage: "airplayaudio") { sendViaAirDrop(file) }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                HStack {
                    Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Подготовить файл", action: prepare)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(trimmedName.isEmpty || trimmedName.count > 80)
                }
            }
        }
        .rhythmEditor(width: 540)
        .onChange(of: name) { _, _ in file = nil; saved = false }
        .onChange(of: includeTasks) { _, _ in file = nil; saved = false }
        .fileExporter(isPresented: $savingFile, document: file, contentType: .ritmSchedule,
                      defaultFilename: FriendScheduleFile.filename) { result in
            switch result {
            case .success: saved = true
            case .failure(let failure): error = failure.localizedDescription
            }
        }
        .alert("Не удалось подготовить график", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) { Button("OK") { error = nil } } message: { Text(error ?? "") }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func sendViaAirDrop(_ file: FriendScheduleFile) {
        do {
            let url = try file.writeTemporaryFile()
            guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: [url]) else {
                error = "AirDrop сейчас недоступен. Можно сохранить файл и отправить его другим способом."
                return
            }
            service.perform(withItems: [url])
        } catch let failure {
            error = failure.localizedDescription
        }
    }

    private func prepare() {
        let exportedTasks = includeTasks ? tasks.map { task in
            SharedSchedule.Task(
                id: task.id, title: task.title, day: ScheduleSemester.dayString(task.day),
                start: SharedSchedule.normalizedTime(task.startsAt), end: SharedSchedule.normalizedTime(task.endsAt),
                done: task.isDone
            )
        } : []
        let exportedLessons = lessons.map { lesson in
            SharedSchedule.Lesson(
                id: lesson.id, weekday: lesson.weekday, subject: lesson.subject,
                start: lesson.startsAt, end: lesson.endsAt, room: lesson.room,
                group: lesson.groupName, kind: lesson.kind, parity: lesson.weekParity
            )
        }
        do {
            let schedule = SharedSchedule(
                sourceID: sourceID, name: trimmedName, semester: .local(settings: settings),
                tasks: exportedTasks, lessons: exportedLessons
            )
            file = try FriendScheduleFile(data: schedule.encoded())
        } catch let failure {
            error = failure.localizedDescription
        }
    }
}

struct ImportFriendScheduleView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.rhythmPalette) private var palette
    @Environment(\.modelContext) private var context
    @State private var name: String
    @State private var overlay = true
    @State private var error: String?
    let schedule: SharedSchedule
    let isUpdate: Bool
    let didImport: (UUID, Bool) -> Void

    init(schedule: SharedSchedule, existingName: String?, didImport: @escaping (UUID, Bool) -> Void) {
        self.schedule = schedule
        self.isUpdate = existingName != nil
        self.didImport = didImport
        self._name = State(initialValue: existingName ?? schedule.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(isUpdate ? "Обновить график друга" : "Добавить график друга").font(.title2.bold())
            Text("Отправитель · \(schedule.name)").foregroundStyle(palette.muted)
            TextField("Имя в списке «Люди»", text: $name).textFieldStyle(.roundedBorder)
            Text("Задач · \(schedule.tasks.count)     Повторяющихся пар · \(schedule.lessons.count)")
                .font(.headline)
            Text("Файл от \(schedule.exportedAt.formatted(.dateTime.day().month(.wide).year().hour().minute()))")
                .foregroundStyle(palette.muted)
            if isUpdate {
                Text("Записи из предыдущего файла будут заменены. Вручную добавленные записи сохранятся.")
                    .foregroundStyle(palette.muted)
            }
            Toggle("Наложить на мой график", isOn: $overlay)
            HStack {
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(isUpdate ? "Обновить" : "Импортировать", action: install)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedName.isEmpty || trimmedName.count > 80)
            }
        }
        .rhythmEditor(width: 520)
        .alert("Не удалось импортировать график", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) { Button("OK") { error = nil } } message: { Text(error ?? "") }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func install() {
        do {
            let personID = try SharedScheduleStore.install(schedule, name: trimmedName, in: context)
            didImport(personID, overlay)
        } catch let failure {
            error = failure.localizedDescription
        }
    }
}

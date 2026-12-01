import AppKit
import SwiftData
import SwiftUI

struct BoardTaskEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.rhythmPalette) private var palette
    @State private var title: String
    @State private var details: String
    @State private var pendingFiles: [TaskAttachment] = []
    @State private var removedIDs: Set<UUID> = []
    @State private var errorMessage: String?
    private let task: PlannerTask
    private let taskID: UUID

    init(task: PlannerTask) {
        self.task = task
        taskID = task.id
        _title = State(initialValue: task.title)
        _details = State(initialValue: task.details)
    }

    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func savedFiles() throws -> [TaskAttachment] {
        guard let manifest = task.attachmentManifest else { return [] }
        return try JSONDecoder().decode([TaskAttachment].self, from: manifest)
    }

    var body: some View {
        let files = ((try? savedFiles()) ?? []) + pendingFiles
        let visibleFiles = files.filter { !removedIDs.contains($0.id) }

        VStack(alignment: .leading, spacing: 16) {
            Text("Задача").font(.title2.bold())

            VStack(alignment: .leading, spacing: 6) {
                Text("Название").font(.headline)
                TextField("Название", text: $title)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Описание").font(.headline)
                TextField("Описание", text: $details, axis: .vertical)
                    .labelsHidden()
                    .lineLimit(3...6)
                    .textFieldStyle(.roundedBorder)
            }

            Divider()

            HStack {
                Text("Прикреплённые файлы").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Прикрепить файлы", systemImage: "paperclip", action: attachFiles)
            }

            if visibleFiles.isEmpty {
                Text("Файлов пока нет").font(.subheadline).foregroundStyle(palette.muted)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(visibleFiles) { file in
                            HStack(spacing: 12) {
                                Button {
                                    open(file)
                                } label: {
                                    Label(file.name, systemImage: "doc")
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(RhythmPressStyle())
                                .help(file.name)

                                Button {
                                    removedIDs.insert(file.id)
                                } label: {
                                    Image(systemName: "xmark.circle")
                                        .foregroundStyle(palette.muted)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Убрать вложение «\(file.name)»")
                                .help("Убрать вложение")
                            }
                        }
                    }
                }
                .frame(height: CGFloat(min(visibleFiles.count, 4)) * 34)
            }

            HStack {
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Сохранить", action: save)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedTitle.isEmpty)
            }
        }
        .rhythmEditor(width: 520)
        .onDisappear {
            for file in pendingFiles {
                file.discard(for: taskID)
            }
        }
        .alert("Не удалось выполнить действие", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("Хорошо") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func attachFiles() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Прикрепить"
        panel.begin { response in
            guard response == .OK else { return }
            do {
                for url in panel.urls {
                    pendingFiles.append(try TaskAttachment.copy(from: url, taskID: taskID))
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func open(_ file: TaskAttachment) {
        do {
            let url = try file.location(for: taskID)
            if !NSWorkspace.shared.open(url) {
                errorMessage = "Не удалось открыть файл «\(file.name)»."
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func save() {
        guard !trimmedTitle.isEmpty else { return }
        do {
            var removedFiles: [TaskAttachment] = []
            if !pendingFiles.isEmpty || !removedIDs.isEmpty {
                let files = try savedFiles() + pendingFiles
                removedFiles = files.filter { removedIDs.contains($0.id) }
                let keptFiles = files.filter { !removedIDs.contains($0.id) }
                task.attachmentManifest = keptFiles.isEmpty ? nil : try JSONEncoder().encode(keptFiles)
            }
            task.title = trimmedTitle
            task.details = details
            try context.save()
            pendingFiles.removeAll()
            for file in removedFiles {
                file.discard(for: taskID)
            }
            dismiss()
        } catch {
            context.rollback()
            errorMessage = error.localizedDescription
        }
    }
}

private struct TaskAttachment: Codable, Identifiable {
    var id = UUID()
    let name: String

    private func directory(for taskID: UUID) throws -> URL {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        return support
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "ru.local.planer", isDirectory: true)
            .appendingPathComponent("Task Attachments", isDirectory: true)
            .appendingPathComponent(taskID.uuidString, isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func location(for taskID: UUID) throws -> URL {
        try directory(for: taskID).appendingPathComponent(name, isDirectory: false)
    }

    static func copy(from source: URL, taskID: UUID) throws -> Self {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let resolvedSource = source.resolvingSymlinksInPath()
        guard try resolvedSource.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }

        let file = Self(name: source.lastPathComponent)
        do {
            let directory = try file.directory(for: taskID)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: resolvedSource, to: file.location(for: taskID))
            return file
        } catch {
            file.discard(for: taskID)
            throw error
        }
    }

    func discard(for taskID: UUID) {
        try? FileManager.default.removeItem(at: directory(for: taskID))
    }
}

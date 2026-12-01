import AppKit
import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

private enum ScheduleFormat: String, CaseIterable, Identifiable {
    case text
    case html
    case calendar

    var id: Self { self }

    var title: String {
        switch self {
        case .text: "Текст"
        case .html: "HTML"
        case .calendar: "Календарь (.ics)"
        }
    }

    var detail: String {
        switch self {
        case .text: "Скопируйте расписание в сообщение."
        case .html: "Откройте файл в браузере или отправьте его вложением."
        case .calendar: "Импортируйте события в календарь. Задачи без времени будут событиями на весь день."
        }
    }

    var contentType: UTType {
        switch self {
        case .text: .plainText
        case .html: .html
        case .calendar: UTType(filenameExtension: "ics", conformingTo: .calendarEvent) ?? .calendarEvent
        }
    }

    var fileExtension: String {
        switch self {
        case .text: "txt"
        case .html: "html"
        case .calendar: "ics"
        }
    }
}

private struct ScheduleAttachment: Transferable {
    let data: Data
    let filename: String
    let format: ScheduleFormat

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .html) { (item: Self) in item.data }
            .exportingCondition { $0.format == .html }
            .suggestedFileName { $0.filename }
        DataRepresentation(exportedContentType: ScheduleFormat.calendar.contentType) { (item: Self) in item.data }
            .exportingCondition { $0.format == .calendar }
            .suggestedFileName { $0.filename }
    }
}

private struct ScheduleDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.html, ScheduleFormat.calendar.contentType] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct ScheduleShareView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.rhythmPalette) private var palette
    @State private var format = ScheduleFormat.text
    @State private var includeOverlay = false
    @State private var busyOnly = false
    @State private var showingExporter = false
    @State private var exportError: String?
    @State private var feedback: String?
    let schedule: ScheduleSnapshot

    var body: some View {
        let count = schedule.includedDays(includeOverlay: includeOverlay, busyOnly: busyOnly)
            .reduce(0) { $0 + $1.entries.count }

        VStack(alignment: .leading, spacing: 16) {
            Text("Поделиться расписанием").font(.title2.bold())
            VStack(alignment: .leading, spacing: 3) {
                Text(schedule.title).font(.headline)
                Text(schedule.owner).foregroundStyle(palette.muted)
            }

            Picker("Формат", selection: $format) {
                ForEach(ScheduleFormat.allCases) { format in
                    Text(format.title).tag(format)
                }
            }
            .pickerStyle(.segmented)
            Text(format.detail).font(.callout).foregroundStyle(palette.muted)

            Divider()
            Toggle("Только время, без названий", isOn: $busyOnly)
            if let overlay = schedule.overlay {
                Toggle("Добавить наложенный график · \(overlay)", isOn: $includeOverlay)
            }
            if let tag = schedule.tag {
                Text("Фильтр задач · \(tag)").font(.caption).foregroundStyle(palette.muted)
            }

            HStack {
                Text(feedback ?? (count == 0 ? "В расписании нет записей для отправки" : "Записей к отправке · \(count)"))
                    .font(.caption)
                    .foregroundStyle(palette.muted)
                Spacer()
                Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
                actions.disabled(count == 0)
            }
        }
        .rhythmEditor(width: 560)
        .onChange(of: format) { _, _ in feedback = nil }
        .onChange(of: busyOnly) { _, _ in feedback = nil }
        .onChange(of: includeOverlay) { _, _ in feedback = nil }
        .fileExporter(
            isPresented: $showingExporter,
            document: ScheduleDocument(data: attachment.data),
            contentType: format.contentType,
            defaultFilename: attachment.filename
        ) { result in
            switch result {
            case .success: feedback = "Файл сохранён"
            case .failure(let error): exportError = error.localizedDescription
            }
        }
        .alert("Не удалось сохранить расписание", isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        )) {
            Button("OK") { exportError = nil }
        } message: {
            Text(exportError ?? "")
        }
    }

    @ViewBuilder
    private var actions: some View {
        if format == .text {
            Button("Скопировать текст") {
                let clipboard = NSPasteboard.general
                clipboard.clearContents()
                if clipboard.setString(content, forType: .string) { feedback = "Текст скопирован" }
            }
            .buttonStyle(.borderedProminent)
            ShareLink(item: content) {
                Label("Отправить", systemImage: "square.and.arrow.up")
            }
        } else {
            Button("Сохранить…") { showingExporter = true }
            ShareLink(item: attachment, preview: SharePreview(attachment.filename)) {
                Label("Отправить", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var content: String {
        switch format {
        case .text: schedule.plainText(includeOverlay: includeOverlay, busyOnly: busyOnly)
        case .html: schedule.html(includeOverlay: includeOverlay, busyOnly: busyOnly)
        case .calendar: schedule.calendarFile(includeOverlay: includeOverlay, busyOnly: busyOnly)
        }
    }

    private var attachment: ScheduleAttachment {
        ScheduleAttachment(data: Data(content.utf8), filename: schedule.filename + "." + format.fileExtension, format: format)
    }
}

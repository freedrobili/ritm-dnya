import Foundation

struct ScheduleSnapshot: Identifiable {
    struct Entry {
        let id: UUID
        let title: String
        let start: String?
        let end: String?
        let detail: String
        let isLesson: Bool
        let isDone: Bool
        let isOverlay: Bool

        var timeLabel: String? {
            guard let start, !start.isEmpty else { return nil }
            guard let end, !end.isEmpty else { return start }
            return "\(start)–\(end)"
        }

        private static func minutes(_ time: String?) -> Int? {
            let parts = time?.split(separator: ":", omittingEmptySubsequences: false) ?? []
            guard parts.count >= 2, let hour = Int(parts[0]), let minute = Int(parts[1]),
                  (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
            return hour * 60 + minute
        }

        var startMinute: Int? { Self.minutes(start) }
        var endMinute: Int? { Self.minutes(end) }
    }

    struct Day {
        let date: Date
        let entries: [Entry]
    }

    let id = UUID()
    let title: String
    let owner: String
    let overlay: String?
    let tag: String?
    let days: [Day]

    var filename: String {
        let date = days.first?.date ?? .now
        let period = days.count > 1 ? "Неделя" : "День"
        return "Расписание-\(period)-\(date.formatted(isoDate))"
    }

    func includedDays(includeOverlay: Bool, busyOnly: Bool) -> [Day] {
        days.map { day in
            let entries = day.entries
                .filter { (includeOverlay || !$0.isOverlay) && (!busyOnly || $0.startMinute != nil) }
                .sorted { ($0.startMinute ?? .max, $0.title) < ($1.startMinute ?? .max, $1.title) }
            return Day(date: day.date, entries: entries)
        }
    }

    func plainText(includeOverlay: Bool, busyOnly: Bool) -> String {
        let selectedDays = includedDays(includeOverlay: includeOverlay, busyOnly: busyOnly)
        let sections = selectedDays.map { day in
            let rows = day.entries.map { entry in
                let time = entry.timeLabel ?? "Без времени"
                let title = label(for: entry, busyOnly: busyOnly)
                let status = entry.isDone && !busyOnly ? " ✓" : ""
                return "\(time) · \(title)\(status)"
            }
            return ([day.date.russianDay.capitalized] + (rows.isEmpty ? ["Нет записей"] : rows)).joined(separator: "\n")
        }
        return (["Расписание · " + title] + sections).joined(separator: "\n\n")
    }

    func html(includeOverlay: Bool, busyOnly: Bool) -> String {
        let sections = includedDays(includeOverlay: includeOverlay, busyOnly: busyOnly).map { day in
            let rows = day.entries.map { entry in
                let time = Self.escapeHTML(entry.timeLabel ?? "Без времени")
                let name = Self.escapeHTML(label(for: entry, busyOnly: busyOnly))
                let detail = entry.detail.isEmpty || busyOnly ? "" : "<small>\(Self.escapeHTML(entry.detail))</small>"
                let status = entry.isDone && !busyOnly ? " ✓" : ""
                return "<li><span class='time'>\(time)</span><div><strong>\(name)\(status)</strong>\(detail)</div></li>"
            }.joined()
            let content = rows.isEmpty ? "<p>Нет записей</p>" : "<ul>\(rows)</ul>"
            return "<section><h2>\(Self.escapeHTML(day.date.russianDay.capitalized))</h2>\(content)</section>"
        }.joined()
        let subtitle = busyOnly ? "Только занятость" : ([owner] + (includeOverlay ? overlay.map { [$0] } ?? [] : [])).joined(separator: " · ")
        return """
        <!doctype html>
        <html lang="ru"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Расписание · \(Self.escapeHTML(title))</title>
        <style>
        body{font:16px/1.5 system-ui,sans-serif;max-width:760px;margin:32px auto;padding:0 16px;color:#252932;background:#f4f2f7}
        h1{font-size:26px;margin-bottom:0} h2{font-size:19px;margin-top:0} p,small,.time{color:#625d6a}
        section{margin:16px 0;padding:16px;background:white;border-radius:14px}ul{list-style:none;padding:0;margin:0}
        li{display:flex;flex-wrap:wrap;gap:4px 14px;align-items:baseline;padding:8px 0;border-bottom:1px solid #ece9f0;overflow-wrap:anywhere}
        li:last-child{border:0}.time{font-variant-numeric:tabular-nums;min-width:100px}small{display:block}
        </style></head><body>
        <h1>\(Self.escapeHTML(title))</h1><p>\(Self.escapeHTML(subtitle))</p>\(sections)
        </body></html>
        """
    }

    func calendarFile(includeOverlay: Bool, busyOnly: Bool) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let dateTime = DateFormatter()
        dateTime.locale = Locale(identifier: "en_US_POSIX")
        dateTime.calendar = calendar
        dateTime.timeZone = TimeZone(secondsFromGMT: 0)
        dateTime.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let stamp = dateTime.string(from: .now)
        var lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Ritm Dnya//Schedule//RU", "CALSCALE:GREGORIAN"]
        for day in includedDays(includeOverlay: includeOverlay, busyOnly: busyOnly) {
            let dayCode = day.date.formatted(isoDate).replacingOccurrences(of: "-", with: "")
            for entry in day.entries {
                let kind = entry.isLesson ? "lesson" : "task"
                let privacy = busyOnly ? "-busy" : ""
                lines += [
                    "BEGIN:VEVENT",
                    "UID:\(kind)-\(entry.id.uuidString)-\(dayCode)\(privacy)@ritm-dnya",
                    "DTSTAMP:\(stamp)",
                    "SUMMARY:\(Self.escapeCalendar(label(for: entry, busyOnly: busyOnly)))"
                ]
                if let startMinute = entry.startMinute,
                   let start = calendar.date(bySettingHour: startMinute / 60, minute: startMinute % 60, second: 0, of: day.date) {
                    lines.append("DTSTART:\(dateTime.string(from: start))")
                    if let endMinute = entry.endMinute, endMinute > startMinute,
                       let end = calendar.date(bySettingHour: endMinute / 60, minute: endMinute % 60, second: 0, of: day.date),
                       end > start {
                        lines.append("DTEND:\(dateTime.string(from: end))")
                    }
                } else {
                    lines += ["DTSTART;VALUE=DATE:\(dayCode)", "TRANSP:TRANSPARENT"]
                }
                if !busyOnly && !entry.detail.isEmpty {
                    lines.append("LOCATION:\(Self.escapeCalendar(entry.detail))")
                }
                lines.append("END:VEVENT")
            }
        }
        lines.append("END:VCALENDAR")
        return lines.map(Self.foldCalendarLine).joined(separator: "\r\n") + "\r\n"
    }

    private var isoDate: Date.ISO8601FormatStyle {
        Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateSeparator(.dash)
    }

    private func label(for entry: Entry, busyOnly: Bool) -> String {
        if busyOnly { return "Занято" }
        if entry.isOverlay, let overlay { return "\(entry.title) (\(overlay))" }
        return entry.title
    }

    private static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func escapeCalendar(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: ";", with: "\\;")
    }

    private static func foldCalendarLine(_ line: String) -> String {
        var result = ""
        var count = 0
        for scalar in line.unicodeScalars {
            let length = String(scalar).utf8.count
            if count + length > 75 {
                result += "\r\n "
                count = 1
            }
            result.unicodeScalars.append(scalar)
            count += length
        }
        return result
    }
}

import Foundation

/// Shared number formatting for the performance readout, panel, detail charts
/// and the Settings → Performance page.

func perfFormatMB(_ mb: Double) -> String {
    if mb >= 1024 {
        return String(format: "%.2f GB", mb / 1024)
    }
    return String(format: "%.0f MB", mb)
}

func perfFormatPercent(_ value: Double) -> String {
    String(format: "%.0f%%", value)
}

func perfFormatMs(_ value: Double) -> String {
    if value >= 1000 {
        return String(format: "%.2f s", value / 1000)
    }
    return String(format: "%.0f ms", value)
}

func perfFormatFileSize(_ bytes: Int) -> String {
    if bytes >= 1_048_576 {
        return String(format: "%.2f MB", Double(bytes) / 1_048_576)
    }
    if bytes >= 1024 {
        return String(format: "%.0f KB", Double(bytes) / 1024)
    }
    return "\(bytes) B"
}

/// `HH:mm:ss` for chart tooltips and alert rows. One shared formatter —
/// building a `DateFormatter` per chart tick / hover frame is surprisingly
/// expensive (charts call this for every time label on every redraw).
private let perfClockFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "HH:mm:ss"
    return formatter
}()
private let perfClockLock = NSLock()

func perfFormatClock(_ date: Date) -> String {
    perfClockLock.lock()
    defer { perfClockLock.unlock() }
    return perfClockFormatter.string(from: date)
}

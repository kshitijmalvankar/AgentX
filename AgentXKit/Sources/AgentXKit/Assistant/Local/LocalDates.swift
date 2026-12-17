import Foundation

/// Dates and times in what you typed ("tomorrow at 1pm", "friday 3pm", "at 6",
/// "in 2 hours"). macOS's own date reader (NSDataDetector) does most of it;
/// this fills its gaps: bare times like "at 6", "in N minutes", and telling a
/// date ("tomorrow", which it reads as noon) from a date and time.
enum LocalDates {
    struct When: Equatable {
        var date: Date
        /// False for a day without a time ("tomorrow"): an all-day reminder, a 9:00 event.
        var hasTime: Bool
    }

    static func parse(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> When? {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }

        // "in 20 minutes", "in 2 hours", "in 3 days".
        if let m = t.firstMatch(of: /\bin (\d{1,3}) ?(min(?:ute)?s?|hours?|hrs?|days?|weeks?)\b/) {
            let n = Int(m.1) ?? 0, unit = String(m.2)
            let (component, hasTime): (Calendar.Component, Bool) = unit.hasPrefix("min") ? (.minute, true)
                : unit.hasPrefix("h") ? (.hour, true) : unit.hasPrefix("d") ? (.day, false) : (.weekOfYear, false)
            guard let date = calendar.date(byAdding: component, value: n, to: now) else { return nil }
            return When(date: hasTime ? date : calendar.startOfDay(for: date), hasTime: hasTime)
        }

        let typedTime = explicitTime(in: t)
        var when: When?
        if let detected = detect(t) {
            when = When(date: detected.date, hasTime: typedTime != nil || mentionsTimeOfDay(detected.text))
        }
        // A time the detector missed or read as morning ("tomorrow at 6", "at 6").
        if let (hour, minute, saidAmPm) = typedTime {
            let day = when.map { calendar.startOfDay(for: $0.date) } ?? calendar.startOfDay(for: now)
            let h = saidAmPm ? hour : (1...7).contains(hour) ? hour + 12 : hour
            if let date = calendar.date(bySettingHour: h, minute: minute, second: 0, of: day) {
                when = When(date: date, hasTime: true)
            }
        }
        guard var result = when else { return nil }
        if !result.hasTime { result.date = calendar.startOfDay(for: result.date) }
        // "at 8" when it's already 9: tomorrow, unless a day was named.
        if result.hasTime, result.date < now, !namesADay(t) {
            result.date = calendar.date(byAdding: .day, value: 1, to: result.date) ?? result.date
        }
        return result
    }

    /// When a period people use about files starts ("today", "this week", "last month", "past 3 days").
    static func since(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> Date? {
        let t = text.lowercased()
        let today = calendar.startOfDay(for: now)
        func start(of c: Calendar.Component, back: Int = 0) -> Date? {
            calendar.date(byAdding: c, value: -back, to: now).flatMap { calendar.dateInterval(of: c, for: $0)?.start }
        }
        if let m = t.firstMatch(of: /(?:last|past) (\d{1,3}) days?/), let n = Int(m.1) { return calendar.date(byAdding: .day, value: -n, to: today) }
        if t.contains("today") { return today }
        if t.contains("yesterday") { return calendar.date(byAdding: .day, value: -1, to: today) }
        if t.contains("last week") || t.contains("past week") { return start(of: .weekOfYear, back: 1) }
        if t.contains("this week") { return start(of: .weekOfYear) }
        if t.contains("last month") || t.contains("past month") { return start(of: .month, back: 1) }
        if t.contains("this month") { return start(of: .month) }
        if t.contains("this year") { return start(of: .year) }
        return nil
    }

    /// "at 6", "6pm", "6:30", "at 7:15 am" → (hour, minute, whether am/pm was said).
    static func explicitTime(in t: String) -> (Int, Int, Bool)? {
        var found: (hour: Int, minute: Int, ampm: String)?
        if let m = t.firstMatch(of: /\b(\d{1,2})(?::(\d{2}))? ?(a\.?m\.?|p\.?m\.?)(?![a-z])/) {
            found = (Int(m.1) ?? 99, m.2.flatMap { Int($0) } ?? 0, String(m.3))
        } else if let m = t.firstMatch(of: /\bat (\d{1,2})(?::(\d{2}))?\b(?! ?(?:%|percent|minutes|mins|hours|days))/) {
            found = (Int(m.1) ?? 99, m.2.flatMap { Int($0) } ?? 0, "")
        } else if let m = t.firstMatch(of: /(?:^|[^\d:])(\d{1,2}):(\d{2})\b/) {
            found = (Int(m.1) ?? 99, Int(m.2) ?? 99, "")
        }
        guard let f = found, f.hour <= 23, f.minute < 60 else { return nil }
        var hour = f.hour
        let minute = f.minute, ampm = f.ampm
        if ampm.hasPrefix("p"), hour < 12 { hour += 12 }
        if ampm.hasPrefix("a"), hour == 12 { hour = 0 }
        return (hour, minute, !ampm.isEmpty || hour > 12 || hour == 0)
    }

    /// How long, when it's said: "2 pm to 2:30 pm", "from 10 to 11:15am", "3-4pm", "for 45
    /// minutes", "for an hour and a half". Nil when it isn't (an event then lasts an hour).
    static func minutes(_ text: String) -> Int? {
        let t = text.lowercased()
        if let m = t.firstMatch(of: /\bfor (?:(an?|one|\d{1,2}(?:\.\d)?) ?(?:hours?|hrs?)(?: and (?:a )?half)?|half an hour|(\d{1,3}) ?(?:minutes?|mins?))\b/) {
            if let n = m.2.flatMap({ Int($0) }) { return n > 0 ? n : nil }
            if m.1 == nil { return 30 }   // half an hour
            let count = m.1.map { ["a", "an", "one"].contains(String($0)) ? 1 : Double($0) ?? 1 } ?? 1
            let half = m.0.contains("half") ? 30 : 0
            return Int(count * 60) + half
        }
        let ampm = #"(a\.?m\.?|p\.?m\.?)"#
        let time = #"(\d{1,2})(?::(\d{2}))? ?"# + ampm + "?"
        let pattern = #"\b"# + time + #" ?(?:to|until|till|–|-) ?"# + time + #"(?![\d:])"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { return nil }
        func part(_ i: Int) -> String? { Range(m.range(at: i), in: t).map { String(t[$0]) } }
        guard var h1 = part(1).flatMap(Int.init), var h2 = part(4).flatMap(Int.init), h1 <= 23, h2 <= 23 else { return nil }
        let m1 = part(2).flatMap(Int.init) ?? 0, m2 = part(5).flatMap(Int.init) ?? 0
        let p1 = part(3), p2 = part(6)
        // "3-4" alone could be anything; a time needs am/pm, minutes or "to".
        let joiner = t[Range(m.range, in: t)!]
        guard p1 != nil || p2 != nil || part(2) != nil || part(5) != nil || joiner.contains("to") || joiner.contains("til") else { return nil }
        func hour24(_ h: Int, _ p: String?) -> Int {
            guard let p else { return h }
            if p.hasPrefix("p"), h < 12 { return h + 12 }
            if p.hasPrefix("a"), h == 12 { return 0 }
            return h
        }
        // "2 to 3pm": the start shares the end's am/pm, unless that would put it after the end.
        h1 = hour24(h1, p1 ?? (hour24(h1, p2) <= hour24(h2, p2) ? p2 : nil))
        h2 = hour24(h2, p2 ?? p1)
        var length = (h2 * 60 + m2) - (h1 * 60 + m1)
        if length <= 0 { length += 12 * 60 }   // "11 to 1"
        if length <= 0 { length += 12 * 60 }
        return length <= 16 * 60 ? length : nil
    }

    /// "30 minutes", "1 hour", "1 hour 15 minutes".
    static func describe(minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        let hours = h == 0 ? nil : h == 1 ? "1 hour" : "\(h) hours"
        let mins = m == 0 ? nil : m == 1 ? "1 minute" : "\(m) minutes"
        return [hours, mins].compactMap { $0 }.joined(separator: " ")
    }

    private static func detect(_ t: String) -> (date: Date, text: String)? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
              let match = detector.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)), let date = match.date,
              let range = Range(match.range, in: t) else { return nil }
        return (date, String(t[range]))
    }

    private static func mentionsTimeOfDay(_ t: String) -> Bool {
        t.range(of: #"\b(noon|midday|midnight|morning|afternoon|evening|tonight|night)\b"#, options: .regularExpression) != nil
    }

    private static func namesADay(_ t: String) -> Bool {
        t.range(of: #"\b(today|tonight|tomorrow|monday|tuesday|wednesday|thursday|friday|saturday|sunday|next|\d{1,2}(st|nd|rd|th)?\s+(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)|(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\s+\d{1,2})\b"#,
                options: .regularExpression) != nil
    }
}

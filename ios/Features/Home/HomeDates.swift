import Foundation

/// 首页上的时间写法，照安卓 TodoTime / spokenDay / homeRowShortTime。
struct HomeDates {
    let now: Date
    let calendar: Calendar

    private func parts(_ date: Date) -> DateComponents {
        calendar.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: date)
    }

    func clock(_ date: Date) -> String {
        let p = parts(date)
        return String(format: "%02d:%02d", p.hour ?? 0, p.minute ?? 0)
    }

    /// 相对今天隔几天，过去为正。
    func daysAgo(_ date: Date) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
    }

    func isToday(_ date: Date) -> Bool { daysAgo(date) == 0 }

    /// 12月28日；跨年带年份。
    func monthDay(_ date: Date) -> String {
        let p = parts(date)
        let text = "\(p.month ?? 0) 月 \(p.day ?? 0) 日"
        return p.year == parts(now).year ? text : "\(p.year ?? 0) 年 \(text)"
    }

    /// 今天 20:50、明天 15:00、12 月 28 日 14:30。
    func headline(_ date: Date) -> String {
        let day = switch daysAgo(date) {
        case 0: "今天"
        case -1: "明天"
        case 1: "昨天"
        default: monthDay(date)
        }
        return "\(day) \(clock(date))"
    }

    /// 行右上角：今天只写钟点，其余写「昨天」或日期。
    func short(_ date: Date) -> String {
        switch daysAgo(date) {
        case 0: return clock(date)
        case 1: return "昨天"
        default:
            let p = parts(date)
            let text = "\(p.month ?? 0)月\(p.day ?? 0)日"
            return p.year == parts(now).year ? text : "\(p.year ?? 0)年\(text)"
        }
    }

    private func weekdayName(_ date: Date) -> String {
        "周" + String(Array("日一二三四五六")[(parts(date).weekday ?? 1) - 1])
    }

    /// 分组小标题：今天、昨天、前天、周三、上周三、11 月 28 日。
    func spokenDay(_ date: Date) -> String {
        let days = daysAgo(date)
        let week = weekdayName(date)
        let today = calendar.startOfDay(for: now)
        let weekday = parts(now).weekday ?? 1
        let monday = calendar.date(byAdding: .day, value: -((weekday + 5) % 7), to: today) ?? today
        let lastMonday = calendar.date(byAdding: .day, value: -7, to: monday) ?? monday
        if days <= 0 { return "今天" }
        if days == 1 { return "昨天" }
        if days == 2 { return "前天" }
        if date >= monday { return week }
        if date >= lastMonday { return "上" + week }
        return monthDay(date)
    }

    /// 海面上的日期小标签：「12 月 25 日  周五」。
    func seaDate() -> String {
        let p = parts(now)
        return "\(p.month ?? 0) 月 \(p.day ?? 0) 日  \(weekdayName(now))"
    }

    /// 快捷改期：一小时后、今晚、明早；已经过去的不列。
    func rescheduleChoices() -> [(label: String, date: Date)] {
        let today = calendar.startOfDay(for: now)
        let hourLater = calendar.date(byAdding: .hour, value: 1, to: now).map(floorToMinute)
        let tonight = calendar.date(bySettingHour: 20, minute: 0, second: 0, of: today)
        let morning = calendar.date(byAdding: .day, value: 1, to: today)
            .flatMap { calendar.date(bySettingHour: 9, minute: 0, second: 0, of: $0) }
        return [("一小时后", hourLater), ("今晚", tonight), ("明早", morning)].compactMap { label, date in
            guard let date, date > now else { return nil }
            return (label, date)
        }
    }

    func floorToMinute(_ date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)
    }

    /// 时间页的起点：原定时间还没到就用原定的，否则一小时后（进位到整分钟）。
    func initialPick(_ existing: Date?) -> Date {
        if let existing, existing > now { return floorToMinute(existing) }
        let later = now.addingTimeInterval(3600)
        let floor = floorToMinute(later)
        return floor == later ? floor : floor.addingTimeInterval(60)
    }

    /// 按五分钟对齐前后挪动 `steps` 格，不早于现在。
    func nudge(_ date: Date, steps: Int) -> Date {
        var value = floorToMinute(date)
        let soonest = nextFive(after: now)
        for _ in 0..<abs(steps) {
            let rest = (parts(value).minute ?? 0) % 5
            let delta = steps > 0 ? 5 - rest : -(rest == 0 ? 5 : rest)
            value = value.addingTimeInterval(Double(delta) * 60)
        }
        return max(value, soonest)
    }

    private func nextFive(after date: Date) -> Date {
        let floor = floorToMinute(date)
        let minute = parts(floor).minute ?? 0
        return floor.addingTimeInterval(Double(5 - minute % 5) * 60)
    }
}

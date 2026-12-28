// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 清单上的时间：语言跟 App，12 / 24 小时制跟系统。
import Foundation
import NXCore
import NXLauncher
import NXModel

enum LauncherClock {
    /// `language`：App 的语言代号
    static func locale(_ language: String, hours: Locale.HourCycle = Locale.current.hourCycle) -> Locale {
        var parts = Locale.Components(identifier: language)
        parts.hourCycle = hours
        return Locale(components: parts)
    }

    /// 跟通讯软件的聊天清单一样：今天写几点，昨天写「昨天」，7 天内写星期，更早写月日，不是今年加年份
    static func short(_ date: Date, now: Date = Date(), locale: Locale, calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        let f = DateFormatter(); f.locale = locale; f.calendar = calendar; f.timeZone = calendar.timeZone; f.formattingContext = .standalone
        switch days {
        case ...0: f.setLocalizedDateFormatFromTemplate("jmm")
        case 1:   // 系统只认真正的今天，照它算出来的「昨天」拿那个词
            f.dateStyle = .short; f.doesRelativeDateFormatting = true
            return f.string(from: Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? date)
        case 2..<7: f.setLocalizedDateFormatFromTemplate("EEE")
        default: f.setLocalizedDateFormatFromTemplate(calendar.isDate(date, equalTo: now, toGranularity: .year) ? "Md" : "yMd")
        }
        return f.string(from: date)
    }

    /// 完整的：几月几日几点；不是今年加年份
    static func full(_ date: Date, now: Date = Date(), locale: Locale, calendar: Calendar = .current) -> String {
        let f = DateFormatter(); f.locale = locale; f.calendar = calendar; f.timeZone = calendar.timeZone
        f.setLocalizedDateFormatFromTemplate(calendar.isDate(date, equalTo: now, toGranularity: .year) ? "MMMdjmm" : "yMMMdjmm")
        return f.string(from: date)
    }
}

extension Localizer {
    /// 「今天 14:20」「12-24 21:05」；不是今年的带年份。`inline`：接在别的字后面，首字母不大写
    func moment(_ at: Date, inline: Bool = false) -> String {
        let f = DateFormatter()
        f.locale = LauncherClock.locale(lang.code); f.formattingContext = inline ? .middleOfSentence : .beginningOfSentence
        if Calendar.current.isDateInToday(at) || Calendar.current.isDateInYesterday(at) {
            f.dateStyle = .short; f.timeStyle = .short; f.doesRelativeDateFormatting = true
            return f.string(from: at)
        }
        f.setLocalizedDateFormatFromTemplate(Calendar.current.isDate(at, equalTo: Date(), toGranularity: .year) ? "MMdd" : "yMMdd")
        let day = f.string(from: at).replacingOccurrences(of: "/", with: "-")
        f.setLocalizedDateFormatFromTemplate("jmm")
        return day + " " + f.string(from: at)
    }
    /// 680 宽的弹窗，左边组名那一栏
    var groupLabelNarrow: CGFloat { lang.code.hasPrefix("zh") ? LauncherTheme.Metrics.groupLabelNarrow : LauncherTheme.Metrics.groupLabelNarrowWide }
}

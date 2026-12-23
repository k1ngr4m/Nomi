import SwiftUI
import NomiCore

// MARK: - Category Tabs

enum HealthDataCategory: String, CaseIterable, Identifiable {
    case sleep = "睡眠"
    case activity = "活动"
    case vitals = "生命体征"
    case body = "身体"
    case nutrition = "营养"

    var id: String { rawValue }
}

// MARK: - Metric Display Descriptor

struct HealthDataRowItem: Identifiable {
    enum ChartKind {
        case bar
        case line
        case none
    }

    enum StatusTone {
        case normal
        case elevatedWarning
        case infoDelta
    }

    let id: String
    let category: HealthDataCategory
    let title: String
    let icon: String
    let iconColor: Color
    let chartColor: Color
    let chartKind: ChartKind
    let primaryNumber: String
    let primaryUnit: String
    let secondaryNumber: String?
    let secondaryUnit: String?
    let timeLabel: String
    let statusText: String?
    let statusTone: StatusTone
    let series7: [Double?]
    let baselineValue: Double?
}

// MARK: - Metric Builder (Maps 100% of AppleHealthState -> Grouped Cards)

enum HealthDataBuilder {
    static func buildAllItems(from health: AppleHealthState) -> [HealthDataRowItem] {
        var items: [HealthDataRowItem] = []
        guard health.hasData else { return items }

        let descDays = health.dailySummaries // newest first
        let asc7 = Array(descDays.prefix(7).reversed())
        let todayKey = descDays.first?.date ?? ""
        let yesterdayKey = descDays.count > 1 ? descDays[1].date : ""
        let defaultSyncTime = health.syncedAt.map { MemoryDateFormatters.hourMinute($0) } ?? ""
        let latestMetricByKey: [String: AppleHealthMetricItem] = Dictionary(
            uniqueKeysWithValues: health.latestMetrics.map { ($0.key, $0) }
        )
        var coveredLatestKeys = Set<String>()

        func timeLabelForDay(_ dateStr: String?) -> String {
            guard let dateStr else { return defaultSyncTime }
            if dateStr == todayKey { return defaultSyncTime.isEmpty ? "今天" : defaultSyncTime }
            if dateStr == yesterdayKey { return "昨天" }
            if dateStr.count >= 10 {
                let parts = dateStr.split(separator: "-")
                if parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]) {
                    return "\(m)月\(d)日"
                }
            }
            return dateStr
        }

        func timeLabelForDate(_ date: Date?) -> String {
            guard let date else { return defaultSyncTime }
            if Calendar.current.isDateInToday(date) {
                return MemoryDateFormatters.hourMinute(date)
            }
            if Calendar.current.isDateInYesterday(date) {
                return "昨天"
            }
            return MemoryDateFormatters.monthDay(date)
        }

        func padded7(_ raw: [Double?]) -> [Double?] {
            if raw.count >= 7 { return Array(raw.suffix(7)) }
            return Array(repeating: nil, count: 7 - raw.count) + raw
        }

        func latestEntry(_ extractor: (AppleHealthDailySummary) -> Double?) -> (value: Double, date: String, day: AppleHealthDailySummary)? {
            for day in descDays {
                if let val = extractor(day) {
                    return (val, day.date, day)
                }
            }
            return nil
        }

        func baselineMean(_ extractor: (AppleHealthDailySummary) -> Double?) -> Double? {
            let vals = descDays.prefix(14).compactMap(extractor)
            guard vals.count >= 2 else { return nil }
            return vals.reduce(0, +) / Double(vals.count)
        }

        func compareStatus(
            latest: Double,
            baseline: Double?,
            toleranceRatio: Double = 0.12,
            highIsWarning: Bool = false,
            baselineFormatted: (Double) -> String
        ) -> (String?, HealthDataRowItem.StatusTone) {
            guard let baseline, baseline > 0 else { return (nil, .normal) }
            let ratio = (latest - baseline) / baseline
            let baseStr = baselineFormatted(baseline)
            if abs(ratio) <= toleranceRatio {
                return ("正常 · \(baseStr)", .normal)
            } else if ratio > toleranceRatio {
                return ("略高 · \(baseStr)", highIsWarning ? .elevatedWarning : .infoDelta)
            } else {
                return ("略低 · \(baseStr)", .infoDelta)
            }
        }

        func hmNumbers(_ hours: Double) -> (String, String, String?, String?) {
            let totalMin = max(0, Int((hours * 60).rounded()))
            let h = totalMin / 60
            let m = totalMin % 60
            if h == 0 {
                return ("\(m)", "分钟", nil, nil)
            }
            if m == 0 {
                return ("\(h)", "小时", nil, nil)
            }
            return ("\(h)", "小时", "\(m)", "分钟")
        }

        func hmInline(_ hours: Double) -> String {
            let totalMin = max(0, Int((hours * 60).rounded()))
            let h = totalMin / 60
            let m = totalMin % 60
            if h == 0 { return "\(m)分钟" }
            if m == 0 { return "\(h)小时" }
            return "\(h)小时 \(m)分钟"
        }

        func formatDecimal(_ value: Double, digits: Int = 1) -> String {
            let scale = pow(10.0, Double(digits))
            let rounded = (value * scale).rounded() / scale
            if rounded.truncatingRemainder(dividingBy: 1) == 0 && digits <= 1 {
                return "\(Int(rounded))"
            }
            return String(format: "%.\(digits)f", rounded)
        }

        func parseNumeric(_ text: String?) -> Double? {
            guard let text else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            var numBuf = ""
            var started = false
            for ch in trimmed {
                if ch.isNumber || ch == "." || (ch == "-" && !started) {
                    numBuf.append(ch)
                    started = true
                } else if started {
                    break
                }
            }
            return Double(numBuf)
        }

        func appendExtraMetric(
            extraKey: String,
            id: String,
            category: HealthDataCategory,
            title: String,
            unitFallback: String,
            icon: String,
            color: Color,
            chartKind: HealthDataRowItem.ChartKind,
            digits: Int = 1
        ) {
            let extractor: (AppleHealthDailySummary) -> Double? = { d in
                parseNumeric(d.extraMetrics[extraKey])
            }
            guard let latest = latestEntry(extractor) else { return }
            let rawText = latest.day.extraMetrics[extraKey] ?? ""
            let split = splitValueAndUnit(rawText)
            let base = baselineMean(extractor)
            let unitStr = split.unit.isEmpty ? unitFallback : split.unit
            let statusText: String? = base.map { "均值 · \(formatDecimal($0, digits: digits))\(unitStr)" }
            items.append(HealthDataRowItem(
                id: id,
                category: category,
                title: title,
                icon: icon,
                iconColor: color,
                chartColor: color,
                chartKind: chartKind,
                primaryNumber: split.number.isEmpty ? formatDecimal(latest.value, digits: digits) : split.number,
                primaryUnit: unitStr,
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDay(latest.date),
                statusText: statusText,
                statusTone: .normal,
                series7: padded7(asc7.map(extractor)),
                baselineValue: base
            ))
        }

        // ============================================================
        // 1. 睡眠 (Sleep & Mindfulness)
        // ============================================================
        let sleepBlue = Color(red: 0.10, green: 0.60, blue: 0.94)
        let sleepPurple = Color(red: 0.68, green: 0.34, blue: 0.86)
        let sleepAmber = Color(red: 0.96, green: 0.72, blue: 0.12)

        if let latest = latestEntry(\.sleepHours) {
            let base = baselineMean(\.sleepHours)
            let (st, tone) = compareStatus(latest: latest.value, baseline: base, toleranceRatio: 0.15) { hmInline($0) }
            let nums = hmNumbers(latest.value)
            items.append(HealthDataRowItem(
                id: "sleep_duration",
                category: .sleep,
                title: "睡眠时长",
                icon: "moon.fill",
                iconColor: sleepBlue,
                chartColor: sleepBlue,
                chartKind: .bar,
                primaryNumber: nums.0,
                primaryUnit: nums.1,
                secondaryNumber: nums.2,
                secondaryUnit: nums.3,
                timeLabel: timeLabelForDay(latest.date),
                statusText: st,
                statusTone: tone,
                series7: padded7(asc7.map(\.sleepHours)),
                baselineValue: base
            ))
        }

        if let latest = latestEntry(\.sleepInBedHours) {
            let base = baselineMean(\.sleepInBedHours)
            let nums = hmNumbers(latest.value)
            items.append(HealthDataRowItem(
                id: "sleep_in_bed",
                category: .sleep,
                title: "在床时长",
                icon: "chart.bar.fill",
                iconColor: sleepBlue,
                chartColor: sleepBlue,
                chartKind: .bar,
                primaryNumber: nums.0,
                primaryUnit: nums.1,
                secondaryNumber: nums.2,
                secondaryUnit: nums.3,
                timeLabel: timeLabelForDay(latest.date),
                statusText: base.map { "均值 · \(hmInline($0))" },
                statusTone: .normal,
                series7: padded7(asc7.map(\.sleepInBedHours)),
                baselineValue: base
            ))
        }

        let efficiencyExtractor: (AppleHealthDailySummary) -> Double? = { d in
            guard let s = d.sleepHours, let b = d.sleepInBedHours, b > 0.1 else { return nil }
            return min(100.0, max(0.0, (s / b) * 100.0))
        }
        if let latest = latestEntry(efficiencyExtractor) {
            let base = baselineMean(efficiencyExtractor)
            let (st, tone) = compareStatus(latest: latest.value, baseline: base, toleranceRatio: 0.08) {
                "\(formatDecimal($0, digits: 1))%"
            }
            items.append(HealthDataRowItem(
                id: "sleep_efficiency",
                category: .sleep,
                title: "睡眠效率",
                icon: "gauge.with.dots.needle.67percent",
                iconColor: sleepPurple,
                chartColor: sleepPurple,
                chartKind: .line,
                primaryNumber: formatDecimal(latest.value, digits: 1),
                primaryUnit: "%",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDay(latest.date),
                statusText: st,
                statusTone: tone,
                series7: padded7(asc7.map(efficiencyExtractor)),
                baselineValue: base
            ))
        }

        if let latest = latestEntry(\.sleepAwakeHours) {
            let nums = hmNumbers(latest.value)
            items.append(HealthDataRowItem(
                id: "sleep_awake",
                category: .sleep,
                title: "清醒时长",
                icon: "chart.bar.fill",
                iconColor: sleepAmber,
                chartColor: sleepAmber,
                chartKind: .bar,
                primaryNumber: nums.0,
                primaryUnit: nums.1,
                secondaryNumber: nums.2,
                secondaryUnit: nums.3,
                timeLabel: timeLabelForDay(latest.date),
                statusText: nil,
                statusTone: .normal,
                series7: padded7(asc7.map(\.sleepAwakeHours)),
                baselineValue: nil
            ))
        }

        if let latest = latestEntry(\.sleepRemHours) {
            let base = baselineMean(\.sleepRemHours)
            let nums = hmNumbers(latest.value)
            items.append(HealthDataRowItem(
                id: "sleep_rem",
                category: .sleep,
                title: "REM 睡眠时长",
                icon: "moon.fill",
                iconColor: sleepBlue,
                chartColor: sleepBlue,
                chartKind: .bar,
                primaryNumber: nums.0,
                primaryUnit: nums.1,
                secondaryNumber: nums.2,
                secondaryUnit: nums.3,
                timeLabel: timeLabelForDay(latest.date),
                statusText: base.map { "均值 · \(hmInline($0))" },
                statusTone: .normal,
                series7: padded7(asc7.map(\.sleepRemHours)),
                baselineValue: base
            ))
        }

        if let latest = latestEntry(\.sleepCoreHours) {
            let base = baselineMean(\.sleepCoreHours)
            let nums = hmNumbers(latest.value)
            items.append(HealthDataRowItem(
                id: "sleep_core",
                category: .sleep,
                title: "核心睡眠时长",
                icon: "moon.stars.fill",
                iconColor: Color(red: 0.24, green: 0.54, blue: 0.92),
                chartColor: Color(red: 0.24, green: 0.54, blue: 0.92),
                chartKind: .bar,
                primaryNumber: nums.0,
                primaryUnit: nums.1,
                secondaryNumber: nums.2,
                secondaryUnit: nums.3,
                timeLabel: timeLabelForDay(latest.date),
                statusText: base.map { "均值 · \(hmInline($0))" },
                statusTone: .normal,
                series7: padded7(asc7.map(\.sleepCoreHours)),
                baselineValue: base
            ))
        }

        if let latest = latestEntry(\.sleepDeepHours) {
            let base = baselineMean(\.sleepDeepHours)
            let nums = hmNumbers(latest.value)
            items.append(HealthDataRowItem(
                id: "sleep_deep",
                category: .sleep,
                title: "深度睡眠时长",
                icon: "bed.double.fill",
                iconColor: Color(red: 0.34, green: 0.42, blue: 0.88),
                chartColor: Color(red: 0.34, green: 0.42, blue: 0.88),
                chartKind: .bar,
                primaryNumber: nums.0,
                primaryUnit: nums.1,
                secondaryNumber: nums.2,
                secondaryUnit: nums.3,
                timeLabel: timeLabelForDay(latest.date),
                statusText: base.map { "均值 · \(hmInline($0))" },
                statusTone: .normal,
                series7: padded7(asc7.map(\.sleepDeepHours)),
                baselineValue: base
            ))
        }

        if let latest = latestEntry(\.mindfulMinutes), latest.value > 0 {
            items.append(HealthDataRowItem(
                id: "mindful_minutes",
                category: .sleep,
                title: "正念时长",
                icon: "brain.head.profile",
                iconColor: Color(red: 0.20, green: 0.68, blue: 0.66),
                chartColor: Color(red: 0.20, green: 0.68, blue: 0.66),
                chartKind: .bar,
                primaryNumber: "\(Int(latest.value.rounded()))",
                primaryUnit: "分钟",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDay(latest.date),
                statusText: nil,
                statusTone: .normal,
                series7: padded7(asc7.map(\.mindfulMinutes)),
                baselineValue: nil
            ))
        }

        // ============================================================
        // 2. 活动 (Activity, Fitness & Mobility)
        // ============================================================
        let actBlue = Color(red: 0.12, green: 0.60, blue: 0.94)
        let actOrange = Color(red: 0.96, green: 0.50, blue: 0.14)
        let actGreen = Color(red: 0.22, green: 0.72, blue: 0.38)
        let actCoral = Color(red: 0.94, green: 0.32, blue: 0.38)
        let actCyan = Color(red: 0.16, green: 0.68, blue: 0.78)

        let stepsExtractor: (AppleHealthDailySummary) -> Double? = { $0.steps.map(Double.init) }
        if let latest = latestEntry(stepsExtractor) {
            let base = baselineMean(stepsExtractor)
            let (st, tone) = compareStatus(latest: latest.value, baseline: base, toleranceRatio: 0.85) {
                "\(Int($0.rounded()))步"
            }
            items.append(HealthDataRowItem(
                id: "daily_steps",
                category: .activity,
                title: "每日步数",
                icon: "figure.walk",
                iconColor: actBlue,
                chartColor: actBlue,
                chartKind: .bar,
                primaryNumber: HealthMetricFormatter.formattedSteps(Int(latest.value.rounded())),
                primaryUnit: "步",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDay(latest.date),
                statusText: st,
                statusTone: tone,
                series7: padded7(asc7.map(stepsExtractor)),
                baselineValue: base
            ))
        }

        if let latest = latestEntry(\.activeEnergyKcal) {
            let base = baselineMean(\.activeEnergyKcal)
            let goalText: String? = {
                if let g = latest.day.moveGoalKcal, g > 0 {
                    return "目标 · \(Int(g.rounded()))千卡"
                }
                return base.map { "均值 · \(Int($0.rounded()))千卡" }
            }()
            items.append(HealthDataRowItem(
                id: "active_energy",
                category: .activity,
                title: "活动能量",
                icon: "flame.fill",
                iconColor: actCoral,
                chartColor: actCoral,
                chartKind: .bar,
                primaryNumber: HealthMetricFormatter.formattedSteps(Int(latest.value.rounded())),
                primaryUnit: "千卡",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDay(latest.date),
                statusText: goalText,
                statusTone: .normal,
                series7: padded7(asc7.map(\.activeEnergyKcal)),
                baselineValue: latest.day.moveGoalKcal ?? base
            ))
        }

        if let latest = latestEntry(\.basalEnergyKcal) {
            items.append(HealthDataRowItem(
                id: "basal_energy",
                category: .activity,
                title: "基础能量",
                icon: "flame.fill",
                iconColor: actOrange,
                chartColor: actOrange,
                chartKind: .bar,
                primaryNumber: HealthMetricFormatter.formattedSteps(Int(latest.value.rounded())),
                primaryUnit: "千卡",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDay(latest.date),
                statusText: nil,
                statusTone: .normal,
                series7: padded7(asc7.map(\.basalEnergyKcal)),
                baselineValue: nil
            ))
        }

        if let latest = latestEntry(\.distanceKm) {
            let useMeters = latest.value < 1.0
            let numStr = useMeters
                ? "\(Int((latest.value * 1000).rounded()))"
                : formatDecimal(latest.value, digits: 2)
            let unitStr = useMeters ? "米" : "公里"
            items.append(HealthDataRowItem(
                id: "walk_run_distance",
                category: .activity,
                title: "步行与跑步距离",
                icon: "chart.bar.fill",
                iconColor: actBlue,
                chartColor: actBlue,
                chartKind: .bar,
                primaryNumber: numStr,
                primaryUnit: unitStr,
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDay(latest.date),
                statusText: nil,
                statusTone: .normal,
                series7: padded7(asc7.map(\.distanceKm)),
                baselineValue: nil
            ))
        }

        if let latest = latestEntry(\.exerciseMinutes) {
            let goalText = latest.day.exerciseGoalMin.flatMap { $0 > 0 ? "目标 · \(Int($0.rounded()))分钟" : nil }
            items.append(HealthDataRowItem(
                id: "exercise_minutes",
                category: .activity,
                title: "锻炼时间",
                icon: "figure.run",
                iconColor: actGreen,
                chartColor: actGreen,
                chartKind: .bar,
                primaryNumber: "\(Int(latest.value.rounded()))",
                primaryUnit: "分钟",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDay(latest.date),
                statusText: goalText,
                statusTone: .normal,
                series7: padded7(asc7.map(\.exerciseMinutes)),
                baselineValue: latest.day.exerciseGoalMin
            ))
        }

        let standHourExtractor: (AppleHealthDailySummary) -> Double? = { $0.standHours.map(Double.init) }
        if let latest = latestEntry(standHourExtractor) {
            let goalText = latest.day.standGoalHours.flatMap { $0 > 0 ? "目标 · \($0)小时" : nil }
            items.append(HealthDataRowItem(
                id: "stand_hours",
                category: .activity,
                title: "站立小时",
                icon: "figure.stand",
                iconColor: actCyan,
                chartColor: actCyan,
                chartKind: .bar,
                primaryNumber: "\(Int(latest.value.rounded()))",
                primaryUnit: "小时",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDay(latest.date),
                statusText: goalText,
                statusTone: .normal,
                series7: padded7(asc7.map(standHourExtractor)),
                baselineValue: latest.day.standGoalHours.map(Double.init)
            ))
        }

        if let latest = latestEntry(\.standMinutes) {
            items.append(HealthDataRowItem(
                id: "stand_minutes",
                category: .activity,
                title: "站立时长",
                icon: "figure.stand",
                iconColor: actCyan,
                chartColor: actCyan,
                chartKind: .bar,
                primaryNumber: "\(Int(latest.value.rounded()))",
                primaryUnit: "分钟",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDay(latest.date),
                statusText: nil,
                statusTone: .normal,
                series7: padded7(asc7.map(\.standMinutes)),
                baselineValue: nil
            ))
        }

        let flightsExtractor: (AppleHealthDailySummary) -> Double? = { $0.flightsClimbed.map(Double.init) }
        if let latest = latestEntry(flightsExtractor) {
            items.append(HealthDataRowItem(
                id: "flights_climbed",
                category: .activity,
                title: "爬楼层数",
                icon: "figure.stairs",
                iconColor: actBlue,
                chartColor: actBlue,
                chartKind: .bar,
                primaryNumber: "\(Int(latest.value.rounded()))",
                primaryUnit: "层",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDay(latest.date),
                statusText: nil,
                statusTone: .normal,
                series7: padded7(asc7.map(flightsExtractor)),
                baselineValue: nil
            ))
        }

        if let latest = latestEntry(\.cyclingKm), latest.value > 0 {
            items.append(HealthDataRowItem(
                id: "cycling_km",
                category: .activity,
                title: "骑行距离",
                icon: "bicycle",
                iconColor: actGreen,
                chartColor: actGreen,
                chartKind: .bar,
                primaryNumber: formatDecimal(latest.value, digits: 2),
                primaryUnit: "公里",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDay(latest.date),
                statusText: nil,
                statusTone: .normal,
                series7: padded7(asc7.map(\.cyclingKm)),
                baselineValue: nil
            ))
        }

        if let latest = latestEntry(\.swimmingKm), latest.value > 0 {
            let useMeters = latest.value < 1.0
            items.append(HealthDataRowItem(
                id: "swimming_km",
                category: .activity,
                title: "游泳距离",
                icon: "figure.pool.swim",
                iconColor: actCyan,
                chartColor: actCyan,
                chartKind: .bar,
                primaryNumber: useMeters ? "\(Int((latest.value * 1000).rounded()))" : formatDecimal(latest.value, digits: 2),
                primaryUnit: useMeters ? "米" : "公里",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDay(latest.date),
                statusText: nil,
                statusTone: .normal,
                series7: padded7(asc7.map(\.swimmingKm)),
                baselineValue: nil
            ))
        }

        if let latest = latestEntry(\.daylightMinutes), latest.value > 0 {
            items.append(HealthDataRowItem(
                id: "daylight_minutes",
                category: .activity,
                title: "日光照射时长",
                icon: "sun.max.fill",
                iconColor: sleepAmber,
                chartColor: sleepAmber,
                chartKind: .bar,
                primaryNumber: "\(Int(latest.value.rounded()))",
                primaryUnit: "分钟",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDay(latest.date),
                statusText: nil,
                statusTone: .normal,
                series7: padded7(asc7.map(\.daylightMinutes)),
                baselineValue: nil
            ))
        }

        // Mobility / running / cycling extraMetrics from dailySummaries
        appendExtraMetric(extraKey: "步行速度", id: "extra_walk_speed", category: .activity, title: "步行速度", unitFallback: "km/h", icon: "figure.walk.motion", color: actBlue, chartKind: .line)
        appendExtraMetric(extraKey: "步长", id: "extra_step_len", category: .activity, title: "步行步长", unitFallback: "cm", icon: "shoeprints.fill", color: actBlue, chartKind: .line, digits: 0)
        appendExtraMetric(extraKey: "步行不对称性", id: "extra_walk_asym", category: .activity, title: "步行不对称性", unitFallback: "%", icon: "figure.walk", color: actOrange, chartKind: .line)
        appendExtraMetric(extraKey: "双支撑时间", id: "extra_double_support", category: .activity, title: "双支撑时间", unitFallback: "%", icon: "figure.walk", color: actCyan, chartKind: .line)
        appendExtraMetric(extraKey: "跑步速度", id: "extra_run_speed", category: .activity, title: "跑步速度", unitFallback: "km/h", icon: "figure.run", color: actGreen, chartKind: .line)
        appendExtraMetric(extraKey: "跑步功率", id: "extra_run_power", category: .activity, title: "跑步功率", unitFallback: "W", icon: "bolt.fill", color: actOrange, chartKind: .line, digits: 0)
        appendExtraMetric(extraKey: "跑步步幅", id: "extra_run_stride", category: .activity, title: "跑步步幅", unitFallback: "m", icon: "figure.run", color: actGreen, chartKind: .line, digits: 2)
        appendExtraMetric(extraKey: "骑行速度", id: "extra_cycle_speed", category: .activity, title: "骑行速度", unitFallback: "km/h", icon: "bicycle", color: actGreen, chartKind: .line)
        appendExtraMetric(extraKey: "骑行功率", id: "extra_cycle_power", category: .activity, title: "骑行功率", unitFallback: "W", icon: "bolt.fill", color: actOrange, chartKind: .line, digits: 0)

        if let sixMin = latestMetricByKey["six_min_walk"] {
            coveredLatestKeys.insert("six_min_walk")
            let sp = splitValueAndUnit(sixMin.valueText)
            items.append(HealthDataRowItem(
                id: "six_min_walk",
                category: .activity,
                title: sixMin.label,
                icon: "figure.walk.circle.fill",
                iconColor: actBlue,
                chartColor: actBlue,
                chartKind: .none,
                primaryNumber: sp.number,
                primaryUnit: sp.unit,
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDate(sixMin.recordedAt),
                statusText: nil,
                statusTone: .normal,
                series7: [],
                baselineValue: nil
            ))
        }

        // ============================================================
        // 3. 生命体征 (Vitals, Heart, Respiratory & Hearing)
        // ============================================================
        let hrOrange = Color(red: 0.96, green: 0.50, blue: 0.16)
        let hrvTeal = Color(red: 0.26, green: 0.66, blue: 0.78)
        let spo2Cyan = Color(red: 0.14, green: 0.62, blue: 0.88)
        let respGreen = Color(red: 0.24, green: 0.72, blue: 0.42)

        if let latest = latestEntry(\.restingHeartRate) {
            coveredLatestKeys.insert("resting_hr")
            let base = baselineMean(\.restingHeartRate)
            let (st, tone) = compareStatus(
                latest: latest.value,
                baseline: base,
                toleranceRatio: 0.08,
                highIsWarning: true
            ) { "\(Int($0.rounded()))次/分" }
            items.append(HealthDataRowItem(
                id: "resting_hr",
                category: .vitals,
                title: "静息心率",
                icon: "heart.fill",
                iconColor: hrOrange,
                chartColor: hrOrange,
                chartKind: .line,
                primaryNumber: "\(Int(latest.value.rounded()))",
                primaryUnit: "次/分",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: latestMetricByKey["resting_hr"].map { timeLabelForDate($0.recordedAt) } ?? timeLabelForDay(latest.date),
                statusText: st,
                statusTone: tone,
                series7: padded7(asc7.map(\.restingHeartRate)),
                baselineValue: base
            ))
        }

        if let latest = latestEntry(\.hrvMs) {
            coveredLatestKeys.insert("hrv")
            let base = baselineMean(\.hrvMs)
            let (st, tone) = compareStatus(latest: latest.value, baseline: base, toleranceRatio: 0.20) {
                "\(Int($0.rounded())) 毫秒"
            }
            items.append(HealthDataRowItem(
                id: "hrv_sdnn",
                category: .vitals,
                title: "心率变异性 (SDNN)",
                icon: "heart.fill",
                iconColor: sleepAmber,
                chartColor: hrvTeal,
                chartKind: .line,
                primaryNumber: "\(Int(latest.value.rounded()))",
                primaryUnit: "毫秒",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: latestMetricByKey["hrv"].map { timeLabelForDate($0.recordedAt) } ?? timeLabelForDay(latest.date),
                statusText: st,
                statusTone: tone,
                series7: padded7(asc7.map(\.hrvMs)),
                baselineValue: base
            ))
        }

        if let latest = latestEntry(\.heartRateAvg) {
            coveredLatestKeys.insert("heart_rate")
            let base = baselineMean(\.heartRateAvg)
            let rangeText: String? = {
                if let mn = latest.day.heartRateMin, let mx = latest.day.heartRateMax {
                    return "范围 · \(Int(mn.rounded())) ~ \(Int(mx.rounded())) 次/分"
                }
                return base.map { "均值 · \(Int($0.rounded())) 次/分" }
            }()
            items.append(HealthDataRowItem(
                id: "heart_rate_avg",
                category: .vitals,
                title: "平均心率",
                icon: "waveform.path.ecg",
                iconColor: actCoral,
                chartColor: actCoral,
                chartKind: .line,
                primaryNumber: "\(Int(latest.value.rounded()))",
                primaryUnit: "次/分",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: latestMetricByKey["heart_rate"].map { timeLabelForDate($0.recordedAt) } ?? timeLabelForDay(latest.date),
                statusText: rangeText,
                statusTone: .normal,
                series7: padded7(asc7.map(\.heartRateAvg)),
                baselineValue: base
            ))
        }

        if let latest = latestEntry(\.walkingHeartRateAvg) {
            let base = baselineMean(\.walkingHeartRateAvg)
            items.append(HealthDataRowItem(
                id: "walking_hr",
                category: .vitals,
                title: "步行心率均值",
                icon: "heart.circle.fill",
                iconColor: hrOrange,
                chartColor: hrOrange,
                chartKind: .line,
                primaryNumber: "\(Int(latest.value.rounded()))",
                primaryUnit: "次/分",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDay(latest.date),
                statusText: base.map { "均值 · \(Int($0.rounded()))次/分" },
                statusTone: .normal,
                series7: padded7(asc7.map(\.walkingHeartRateAvg)),
                baselineValue: base
            ))
        }

        if let hrRec = latestMetricByKey["hr_recovery"] {
            coveredLatestKeys.insert("hr_recovery")
            let sp = splitValueAndUnit(hrRec.valueText)
            items.append(HealthDataRowItem(
                id: "hr_recovery",
                category: .vitals,
                title: "1分钟心率恢复",
                icon: "heart.circle",
                iconColor: respGreen,
                chartColor: respGreen,
                chartKind: .none,
                primaryNumber: sp.number,
                primaryUnit: sp.unit == "bpm" ? "次/分" : sp.unit,
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDate(hrRec.recordedAt),
                statusText: nil,
                statusTone: .normal,
                series7: [],
                baselineValue: nil
            ))
        }

        if let latest = latestEntry(\.spo2Pct) {
            coveredLatestKeys.insert("spo2")
            let base = baselineMean(\.spo2Pct)
            let (st, tone) = compareStatus(latest: latest.value, baseline: base, toleranceRatio: 0.02) {
                "\(Int($0.rounded()))%"
            }
            items.append(HealthDataRowItem(
                id: "spo2",
                category: .vitals,
                title: "血氧饱和度",
                icon: "lungs.fill",
                iconColor: spo2Cyan,
                chartColor: spo2Cyan,
                chartKind: .line,
                primaryNumber: formatDecimal(latest.value, digits: 1),
                primaryUnit: "%",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: latestMetricByKey["spo2"].map { timeLabelForDate($0.recordedAt) } ?? timeLabelForDay(latest.date),
                statusText: st,
                statusTone: tone,
                series7: padded7(asc7.map(\.spo2Pct)),
                baselineValue: base
            ))
        }

        if let latest = latestEntry(\.respiratoryRate) {
            let base = baselineMean(\.respiratoryRate)
            let (st, tone) = compareStatus(latest: latest.value, baseline: base, toleranceRatio: 0.08) {
                "\(Int($0.rounded()))次/分"
            }
            items.append(HealthDataRowItem(
                id: "respiratory_rate",
                category: .vitals,
                title: "呼吸频率",
                icon: "lungs.fill",
                iconColor: respGreen,
                chartColor: respGreen,
                chartKind: .line,
                primaryNumber: formatDecimal(latest.value, digits: 1),
                primaryUnit: "次/分",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDay(latest.date),
                statusText: st,
                statusTone: tone,
                series7: padded7(asc7.map(\.respiratoryRate)),
                baselineValue: base
            ))
        }

        if let latest = latestEntry(\.envAudioDb) {
            let base = baselineMean(\.envAudioDb)
            items.append(HealthDataRowItem(
                id: "env_audio",
                category: .vitals,
                title: "环境声音暴露",
                icon: "waveform",
                iconColor: hrOrange,
                chartColor: hrOrange,
                chartKind: .line,
                primaryNumber: "\(Int(latest.value.rounded()))",
                primaryUnit: "分贝",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDay(latest.date),
                statusText: base.map { "正常 · \(Int($0.rounded()))分贝" },
                statusTone: .normal,
                series7: padded7(asc7.map(\.envAudioDb)),
                baselineValue: base
            ))
        }

        if let latest = latestEntry(\.headphoneAudioDb) {
            let base = baselineMean(\.headphoneAudioDb)
            items.append(HealthDataRowItem(
                id: "headphone_audio",
                category: .vitals,
                title: "耳机音量",
                icon: "headphones",
                iconColor: sleepPurple,
                chartColor: sleepPurple,
                chartKind: .line,
                primaryNumber: "\(Int(latest.value.rounded()))",
                primaryUnit: "分贝",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDay(latest.date),
                statusText: base.map { "均值 · \(Int($0.rounded()))分贝" },
                statusTone: .normal,
                series7: padded7(asc7.map(\.headphoneAudioDb)),
                baselineValue: base
            ))
        }

        if let latest = latestEntry(\.vo2Max) {
            coveredLatestKeys.insert("vo2max")
            let base = baselineMean(\.vo2Max)
            items.append(HealthDataRowItem(
                id: "vo2_max",
                category: .vitals,
                title: "最大摄氧量",
                icon: "wind",
                iconColor: spo2Cyan,
                chartColor: spo2Cyan,
                chartKind: .line,
                primaryNumber: formatDecimal(latest.value, digits: 1),
                primaryUnit: "mL/kg·min",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: latestMetricByKey["vo2max"].map { timeLabelForDate($0.recordedAt) } ?? timeLabelForDay(latest.date),
                statusText: base.map { "均值 · \(formatDecimal($0, digits: 1))" },
                statusTone: .normal,
                series7: padded7(asc7.map(\.vo2Max)),
                baselineValue: base
            ))
        }

        if let latestSys = latestEntry(\.bloodPressureSystolic),
           let latestDia = latestEntry(\.bloodPressureDiastolic) {
            coveredLatestKeys.insert("blood_pressure")
            items.append(HealthDataRowItem(
                id: "blood_pressure",
                category: .vitals,
                title: "血压",
                icon: "heart.text.square.fill",
                iconColor: actCoral,
                chartColor: actCoral,
                chartKind: .line,
                primaryNumber: "\(Int(latestSys.value.rounded()))/\(Int(latestDia.value.rounded()))",
                primaryUnit: "mmHg",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: latestMetricByKey["blood_pressure"].map { timeLabelForDate($0.recordedAt) } ?? timeLabelForDay(latestSys.date),
                statusText: nil,
                statusTone: .normal,
                series7: padded7(asc7.map(\.bloodPressureSystolic)),
                baselineValue: baselineMean(\.bloodPressureSystolic)
            ))
        }

        if let latest = latestEntry(\.bloodGlucoseMmol) {
            coveredLatestKeys.insert("blood_glucose")
            items.append(HealthDataRowItem(
                id: "blood_glucose",
                category: .vitals,
                title: "血糖",
                icon: "drop.fill",
                iconColor: actCoral,
                chartColor: actCoral,
                chartKind: .line,
                primaryNumber: formatDecimal(latest.value, digits: 2),
                primaryUnit: "mmol/L",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: latestMetricByKey["blood_glucose"].map { timeLabelForDate($0.recordedAt) } ?? timeLabelForDay(latest.date),
                statusText: nil,
                statusTone: .normal,
                series7: padded7(asc7.map(\.bloodGlucoseMmol)),
                baselineValue: baselineMean(\.bloodGlucoseMmol)
            ))
        }

        // ============================================================
        // 4. 身体 (Body Temperature, Measurements & Profile)
        // ============================================================
        if let latest = latestEntry(\.wristTempC) {
            coveredLatestKeys.insert("wrist_temp")
            let base = baselineMean(\.wristTempC)
            let (st, tone) = compareStatus(latest: latest.value, baseline: base, toleranceRatio: 0.015) {
                "\(formatDecimal($0, digits: 1))°C"
            }
            items.append(HealthDataRowItem(
                id: "skin_temp",
                category: .body,
                title: "皮肤温度",
                icon: "thermometer.medium",
                iconColor: hrOrange,
                chartColor: hrOrange,
                chartKind: .line,
                primaryNumber: formatDecimal(latest.value, digits: 2),
                primaryUnit: "°C",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: latestMetricByKey["wrist_temp"].map { timeLabelForDate($0.recordedAt) } ?? timeLabelForDay(latest.date),
                statusText: st,
                statusTone: tone,
                series7: padded7(asc7.map(\.wristTempC)),
                baselineValue: base
            ))
        }

        if let latest = latestEntry(\.bodyTempC) {
            coveredLatestKeys.insert("body_temp")
            let base = baselineMean(\.bodyTempC)
            let (st, tone) = compareStatus(latest: latest.value, baseline: base, toleranceRatio: 0.015) {
                "\(formatDecimal($0, digits: 1))°C"
            }
            items.append(HealthDataRowItem(
                id: "body_temp",
                category: .body,
                title: "体温",
                icon: "thermometer.high",
                iconColor: actCoral,
                chartColor: actCoral,
                chartKind: .line,
                primaryNumber: formatDecimal(latest.value, digits: 1),
                primaryUnit: "°C",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: latestMetricByKey["body_temp"].map { timeLabelForDate($0.recordedAt) } ?? timeLabelForDay(latest.date),
                statusText: st,
                statusTone: tone,
                series7: padded7(asc7.map(\.bodyTempC)),
                baselineValue: base
            ))
        }

        if let weight = health.profile.latestWeightKg {
            coveredLatestKeys.insert("weight")
            items.append(HealthDataRowItem(
                id: "body_weight",
                category: .body,
                title: "体重",
                icon: "scalemass.fill",
                iconColor: sleepPurple,
                chartColor: sleepPurple,
                chartKind: .none,
                primaryNumber: formatDecimal(weight, digits: 1),
                primaryUnit: "kg",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: latestMetricByKey["weight"].map { timeLabelForDate($0.recordedAt) } ?? defaultSyncTime,
                statusText: nil,
                statusTone: .normal,
                series7: [],
                baselineValue: nil
            ))
        }

        if let bmi = health.profile.latestBMI {
            coveredLatestKeys.insert("bmi")
            items.append(HealthDataRowItem(
                id: "body_bmi",
                category: .body,
                title: "身体质量指数 (BMI)",
                icon: "figure.arms.open",
                iconColor: actBlue,
                chartColor: actBlue,
                chartKind: .none,
                primaryNumber: formatDecimal(bmi, digits: 1),
                primaryUnit: "",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: latestMetricByKey["bmi"].map { timeLabelForDate($0.recordedAt) } ?? defaultSyncTime,
                statusText: nil,
                statusTone: .normal,
                series7: [],
                baselineValue: nil
            ))
        }

        if let fat = health.profile.latestBodyFatPct {
            coveredLatestKeys.insert("body_fat")
            items.append(HealthDataRowItem(
                id: "body_fat",
                category: .body,
                title: "体脂率",
                icon: "percent",
                iconColor: hrOrange,
                chartColor: hrOrange,
                chartKind: .none,
                primaryNumber: formatDecimal(fat, digits: 1),
                primaryUnit: "%",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: latestMetricByKey["body_fat"].map { timeLabelForDate($0.recordedAt) } ?? defaultSyncTime,
                statusText: nil,
                statusTone: .normal,
                series7: [],
                baselineValue: nil
            ))
        }

        if let lean = latestMetricByKey["lean_mass"] {
            coveredLatestKeys.insert("lean_mass")
            let sp = splitValueAndUnit(lean.valueText)
            items.append(HealthDataRowItem(
                id: "body_lean_mass",
                category: .body,
                title: "瘦体重",
                icon: "figure.strengthtraining.traditional",
                iconColor: sleepPurple,
                chartColor: sleepPurple,
                chartKind: .none,
                primaryNumber: sp.number,
                primaryUnit: sp.unit,
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDate(lean.recordedAt),
                statusText: nil,
                statusTone: .normal,
                series7: [],
                baselineValue: nil
            ))
        }

        if let height = health.profile.heightCm {
            coveredLatestKeys.insert("height")
            items.append(HealthDataRowItem(
                id: "body_height",
                category: .body,
                title: "身高",
                icon: "ruler.fill",
                iconColor: actGreen,
                chartColor: actGreen,
                chartKind: .none,
                primaryNumber: formatDecimal(height, digits: 1),
                primaryUnit: "cm",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: latestMetricByKey["height"].map { timeLabelForDate($0.recordedAt) } ?? defaultSyncTime,
                statusText: nil,
                statusTone: .normal,
                series7: [],
                baselineValue: nil
            ))
        }

        if let waist = latestMetricByKey["waist"] {
            coveredLatestKeys.insert("waist")
            let sp = splitValueAndUnit(waist.valueText)
            items.append(HealthDataRowItem(
                id: "body_waist",
                category: .body,
                title: "腰围",
                icon: "ruler",
                iconColor: actOrange,
                chartColor: actOrange,
                chartKind: .none,
                primaryNumber: sp.number,
                primaryUnit: sp.unit,
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDate(waist.recordedAt),
                statusText: nil,
                statusTone: .normal,
                series7: [],
                baselineValue: nil
            ))
        }

        // ============================================================
        // 5. 营养 (Nutrition & Hydration)
        // ============================================================
        if let latest = latestEntry(\.waterMl), latest.value > 0 {
            let base = baselineMean(\.waterMl)
            items.append(HealthDataRowItem(
                id: "water_ml",
                category: .nutrition,
                title: "饮水量",
                icon: "drop.fill",
                iconColor: actBlue,
                chartColor: actBlue,
                chartKind: .bar,
                primaryNumber: "\(Int(latest.value.rounded()))",
                primaryUnit: "mL",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDay(latest.date),
                statusText: base.map { "均值 · \(Int($0.rounded())) mL" },
                statusTone: .normal,
                series7: padded7(asc7.map(\.waterMl)),
                baselineValue: base
            ))
        }

        if let latest = latestEntry(\.dietaryEnergyKcal), latest.value > 0 {
            let base = baselineMean(\.dietaryEnergyKcal)
            items.append(HealthDataRowItem(
                id: "dietary_energy",
                category: .nutrition,
                title: "饮食能量摄入",
                icon: "fork.knife",
                iconColor: actOrange,
                chartColor: actOrange,
                chartKind: .bar,
                primaryNumber: "\(Int(latest.value.rounded()))",
                primaryUnit: "千卡",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDay(latest.date),
                statusText: base.map { "均值 · \(Int($0.rounded())) 千卡" },
                statusTone: .normal,
                series7: padded7(asc7.map(\.dietaryEnergyKcal)),
                baselineValue: base
            ))
        }

        if let latest = latestEntry(\.proteinG), latest.value > 0 {
            let base = baselineMean(\.proteinG)
            items.append(HealthDataRowItem(
                id: "protein_g",
                category: .nutrition,
                title: "蛋白质",
                icon: "leaf.fill",
                iconColor: actGreen,
                chartColor: actGreen,
                chartKind: .bar,
                primaryNumber: formatDecimal(latest.value, digits: 1),
                primaryUnit: "g",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDay(latest.date),
                statusText: base.map { "均值 · \(formatDecimal($0, digits: 1)) g" },
                statusTone: .normal,
                series7: padded7(asc7.map(\.proteinG)),
                baselineValue: base
            ))
        }

        if let latest = latestEntry(\.carbsG), latest.value > 0 {
            let base = baselineMean(\.carbsG)
            items.append(HealthDataRowItem(
                id: "carbs_g",
                category: .nutrition,
                title: "碳水化合物",
                icon: "circle.grid.2x2.fill",
                iconColor: sleepAmber,
                chartColor: sleepAmber,
                chartKind: .bar,
                primaryNumber: formatDecimal(latest.value, digits: 1),
                primaryUnit: "g",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDay(latest.date),
                statusText: base.map { "均值 · \(formatDecimal($0, digits: 1)) g" },
                statusTone: .normal,
                series7: padded7(asc7.map(\.carbsG)),
                baselineValue: base
            ))
        }

        if let latest = latestEntry(\.fatG), latest.value > 0 {
            let base = baselineMean(\.fatG)
            items.append(HealthDataRowItem(
                id: "fat_g",
                category: .nutrition,
                title: "总脂肪",
                icon: "drop.halffull",
                iconColor: hrOrange,
                chartColor: hrOrange,
                chartKind: .bar,
                primaryNumber: formatDecimal(latest.value, digits: 1),
                primaryUnit: "g",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDay(latest.date),
                statusText: base.map { "均值 · \(formatDecimal($0, digits: 1)) g" },
                statusTone: .normal,
                series7: padded7(asc7.map(\.fatG)),
                baselineValue: base
            ))
        }

        if let latest = latestEntry(\.caffeineMg), latest.value > 0 {
            let base = baselineMean(\.caffeineMg)
            items.append(HealthDataRowItem(
                id: "caffeine_mg",
                category: .nutrition,
                title: "咖啡因",
                icon: "cup.and.saucer.fill",
                iconColor: NomiTheme.accent,
                chartColor: NomiTheme.accent,
                chartKind: .bar,
                primaryNumber: "\(Int(latest.value.rounded()))",
                primaryUnit: "mg",
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDay(latest.date),
                statusText: base.map { "均值 · \(Int($0.rounded())) mg" },
                statusTone: .normal,
                series7: padded7(asc7.map(\.caffeineMg)),
                baselineValue: base
            ))
        }

        appendExtraMetric(extraKey: "糖分", id: "extra_sugar", category: .nutrition, title: "糖分", unitFallback: "g", icon: "cube.fill", color: actCoral, chartKind: .bar)
        appendExtraMetric(extraKey: "膳食纤维", id: "extra_fiber", category: .nutrition, title: "膳食纤维", unitFallback: "g", icon: "leaf.circle.fill", color: actGreen, chartKind: .bar)
        appendExtraMetric(extraKey: "钠", id: "extra_sodium", category: .nutrition, title: "钠", unitFallback: "mg", icon: "sparkles", color: sleepAmber, chartKind: .bar, digits: 0)
        appendExtraMetric(extraKey: "维生素 C", id: "extra_vit_c", category: .nutrition, title: "维生素 C", unitFallback: "mg", icon: "sun.min.fill", color: actOrange, chartKind: .bar)
        appendExtraMetric(extraKey: "维生素 D", id: "extra_vit_d", category: .nutrition, title: "维生素 D", unitFallback: "μg", icon: "sun.max.fill", color: sleepAmber, chartKind: .bar)
        appendExtraMetric(extraKey: "钙", id: "extra_calcium", category: .nutrition, title: "钙", unitFallback: "mg", icon: "capsule.fill", color: actCyan, chartKind: .bar, digits: 0)
        appendExtraMetric(extraKey: "铁", id: "extra_iron", category: .nutrition, title: "铁", unitFallback: "mg", icon: "capsule.lefthalf.filled", color: actCoral, chartKind: .bar)

        // ============================================================
        // 6. Catch-all for any unmapped extraMetrics or latestMetrics
        // ============================================================
        let knownExtraKeys: Set<String> = [
            "步行速度", "步长", "步行不对称性", "双支撑时间",
            "跑步速度", "跑步功率", "跑步步幅", "骑行速度", "骑行功率",
            "糖分", "膳食纤维", "钠", "维生素 C", "维生素 D", "钙", "铁",
        ]
        var unmappedExtraKeys: [String] = []
        for day in descDays {
            for k in day.extraMetrics.keys where !knownExtraKeys.contains(k) && !unmappedExtraKeys.contains(k) {
                unmappedExtraKeys.append(k)
            }
        }
        for key in unmappedExtraKeys {
            appendExtraMetric(
                extraKey: key,
                id: "extra_other_\(key)",
                category: .body,
                title: key,
                unitFallback: "",
                icon: "chart.xyaxis.line",
                color: NomiTheme.accent,
                chartKind: .line
            )
        }

        for metric in health.latestMetrics where !coveredLatestKeys.contains(metric.key) {
            let mappedCat = mapMetricCategory(metric.category, key: metric.key)
            let split = splitValueAndUnit(metric.valueText)
            items.append(HealthDataRowItem(
                id: "latest_\(metric.key)",
                category: mappedCat,
                title: metric.label,
                icon: iconForCategory(mappedCat),
                iconColor: colorForCategory(mappedCat),
                chartColor: colorForCategory(mappedCat),
                chartKind: .none,
                primaryNumber: split.number,
                primaryUnit: split.unit,
                secondaryNumber: nil,
                secondaryUnit: nil,
                timeLabel: timeLabelForDate(metric.recordedAt),
                statusText: nil,
                statusTone: .normal,
                series7: [],
                baselineValue: nil
            ))
        }

        return items
    }

    private static func mapMetricCategory(_ raw: String, key: String) -> HealthDataCategory {
        let lower = (raw + " " + key).lowercased()
        if lower.contains("sleep") || lower.contains("mindful") {
            return .sleep
        }
        if lower.contains("activity") || lower.contains("step") || lower.contains("walk") || lower.contains("workout") || lower.contains("distance") || lower.contains("energy") || lower.contains("run") || lower.contains("cycle") {
            return .activity
        }
        if lower.contains("vital") || lower.contains("heart") || lower.contains("hrv") || lower.contains("oxygen") || lower.contains("spo2") || lower.contains("resp") || lower.contains("blood") || lower.contains("audio") || lower.contains("vo2") || lower.contains("fitness") {
            return .vitals
        }
        if lower.contains("nutrit") || lower.contains("water") || lower.contains("diet") || lower.contains("caff") || lower.contains("protein") || lower.contains("carb") {
            return .nutrition
        }
        return .body
    }

    private static func iconForCategory(_ cat: HealthDataCategory) -> String {
        switch cat {
        case .sleep: return "moon.fill"
        case .activity: return "figure.walk"
        case .vitals: return "heart.fill"
        case .body: return "figure.arms.open"
        case .nutrition: return "fork.knife"
        }
    }

    private static func colorForCategory(_ cat: HealthDataCategory) -> Color {
        switch cat {
        case .sleep: return Color(red: 0.10, green: 0.60, blue: 0.94)
        case .activity: return Color(red: 0.22, green: 0.72, blue: 0.38)
        case .vitals: return Color(red: 0.96, green: 0.50, blue: 0.16)
        case .body: return NomiTheme.accent
        case .nutrition: return Color(red: 0.96, green: 0.50, blue: 0.14)
        }
    }

    private static func splitValueAndUnit(_ text: String) -> (number: String, unit: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: " ", maxSplits: 1)
        if parts.count == 2 {
            return (String(parts[0]), String(parts[1]))
        }
        if trimmed.hasSuffix("%") {
            return (String(trimmed.dropLast()), "%")
        }
        return (trimmed, "")
    }
}

// MARK: - All Health Data List View

struct HealthDataListView: View {
    @Bindable var state: NomiAppState
    @Environment(\.macRightPaneTopInset) private var macRightPaneTopInset
    @State private var selectedCategory: HealthDataCategory = .sleep
    @State private var showManageSheet: Bool = false

    private var isEmbeddedInMacRightPane: Bool {
        macRightPaneTopInset > 0
    }

    private var allItems: [HealthDataRowItem] {
        HealthDataBuilder.buildAllItems(from: state.appleHealth)
    }

    private var visibleCategories: [HealthDataCategory] {
        let base: [HealthDataCategory] = [.sleep, .activity, .vitals, .body]
        let hasNutrition = allItems.contains { $0.category == .nutrition }
        return hasNutrition ? base + [.nutrition] : base
    }

    private var filteredItems: [HealthDataRowItem] {
        allItems.filter { $0.category == selectedCategory }
    }

    private var hasProfileCharacteristics: Bool {
        let p = state.appleHealth.profile
        return !p.biologicalSex.isEmpty || p.age != nil || !p.bloodType.isEmpty
    }

    private var showWorkoutsSection: Bool {
        selectedCategory == .activity && !state.appleHealth.recentWorkouts.isEmpty
    }

    private var showProfileSection: Bool {
        selectedCategory == .body && hasProfileCharacteristics
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if isEmbeddedInMacRightPane {
                    HStack(spacing: 10) {
                        MacRightPaneBackButton()

                        Text("健康数据")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        Spacer()

                        NavigationLink {
                            HealthDataSourcesView(state: state)
                        } label: {
                            HealthSyncCloudLabel(
                                isSyncing: state.isSyncingHealth,
                                isHealthy: state.appleHealth.isEnabled && state.appleHealth.hasData
                            )
                            .frame(width: 34, height: 34)
                            .background(NomiTheme.elevated, in: Circle())
                            .overlay(Circle().stroke(NomiTheme.hairline.opacity(0.75), lineWidth: 0.7))
                            .shadow(color: Color.black.opacity(0.05), radius: 5, y: 2)
                        }
                        .buttonStyle(.plain)
                        .help("查看已连接的数据源")
                    }
                }

                // Category filter pills: 睡眠 / 活动 / 生命体征 / 身体 (+ 营养 when data exists)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(visibleCategories) { cat in
                            let isSelected = selectedCategory == cat
                            Button {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    selectedCategory = cat
                                }
                            } label: {
                                Text(cat.rawValue)
                                    .font(.subheadline.weight(isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? NomiTheme.inkPrimary : NomiTheme.inkSecondary)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 8)
                                    .background(
                                        isSelected ? NomiTheme.elevated : NomiTheme.surface,
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule()
                                            .stroke(
                                                isSelected ? NomiTheme.hairline : Color.clear,
                                                lineWidth: 0.8
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }

                // Data source section title
                HStack {
                    Text("Apple Health")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkPrimary)

                    Spacer()

                    let sectionCount = filteredItems.count
                        + (showWorkoutsSection ? state.appleHealth.recentWorkouts.count : 0)
                        + (showProfileSection ? 1 : 0)
                    if sectionCount > 0 {
                        Text("\(sectionCount) 项")
                            .font(.caption)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                }
                .padding(.top, 2)

                if !state.appleHealth.hasData {
                    emptyHealthDataPrompt
                } else if filteredItems.isEmpty && !showWorkoutsSection && !showProfileSection {
                    emptyCategoryPrompt
                } else {
                    LazyVStack(spacing: 12) {
                        if showProfileSection {
                            profileCharacteristicsCard
                        }

                        ForEach(filteredItems) { item in
                            HealthDataRowCard(item: item)
                        }

                        if showWorkoutsSection {
                            recentWorkoutsSection
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8 + macRightPaneTopInset)
            .padding(.bottom, 28)
        }
        .background(NomiTheme.canvas.ignoresSafeArea())
        .navigationTitle(isEmbeddedInMacRightPane ? "" : "健康数据")
        .navigationBarBackButtonHidden(isEmbeddedInMacRightPane)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if !isEmbeddedInMacRightPane {
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink {
                        HealthDataSourcesView(state: state)
                    } label: {
                        HealthSyncCloudLabel(
                            isSyncing: state.isSyncingHealth,
                            isHealthy: state.appleHealth.isEnabled && state.appleHealth.hasData
                        )
                    }
                    .help("查看已连接的数据源")
                }
            }
        }
        .task {
            await state.refreshAppleHealthSummary()
            if filteredItems.isEmpty && !showWorkoutsSection && !showProfileSection,
               let firstAvailable = visibleCategories.first(where: { cat in
                   allItems.contains(where: { $0.category == cat })
                       || (cat == .activity && !state.appleHealth.recentWorkouts.isEmpty)
                       || (cat == .body && hasProfileCharacteristics)
               }) {
                selectedCategory = firstAvailable
            }
        }
        .sheet(isPresented: $showManageSheet) {
            AppleHealthIntegrationFlowSheet(state: state)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Profile Characteristics Card (in 身体 tab)

    private var profileCharacteristicsCard: some View {
        let p = state.appleHealth.profile
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "person.text.rectangle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(NomiTheme.accent)
                Text("基础健康档案")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Spacer()
                if let synced = state.appleHealth.syncedAt {
                    Text(MemoryDateFormatters.hourMinute(synced))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(NomiTheme.inkSecondary)
                }
            }

            HStack(spacing: 12) {
                if !p.biologicalSex.isEmpty {
                    profilePill(label: "性别", value: p.biologicalSex)
                }
                if let age = p.age {
                    profilePill(label: "年龄", value: "\(age) 岁")
                }
                if !p.bloodType.isEmpty {
                    profilePill(label: "血型", value: p.bloodType)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NomiTheme.elevated, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.85), lineWidth: 0.85)
        )
    }

    private func profilePill(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(NomiTheme.inkSecondary)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(NomiTheme.inkPrimary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Recent Workouts Section (in 活动 tab)

    private var recentWorkoutsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("体能训练")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Spacer()
                Text("\(state.appleHealth.recentWorkouts.count) 次")
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
            }
            .padding(.top, 8)

            ForEach(state.appleHealth.recentWorkouts) { workout in
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(red: 0.22, green: 0.72, blue: 0.38).opacity(0.14))
                            .frame(width: 42, height: 42)
                        Image(systemName: "figure.run")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(Color(red: 0.22, green: 0.72, blue: 0.38))
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(workout.activityType)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkPrimary)
                        HStack(spacing: 6) {
                            Text(workout.startAt.formatted(date: .abbreviated, time: .shortened))
                            if !workout.sourceName.isEmpty {
                                Text("· \(workout.sourceName)")
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .lineLimit(1)
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 3) {
                        Text("\(Int(workout.durationMinutes.rounded())) 分钟")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(NomiTheme.inkPrimary)
                        HStack(spacing: 6) {
                            if let kcal = workout.energyKcal {
                                Text("\(Int(kcal.rounded())) 千卡")
                            }
                            if let dist = workout.distanceKm, dist > 0 {
                                Text(String(format: "%.2f km", dist))
                            }
                        }
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(NomiTheme.inkSecondary)
                    }
                }
                .padding(14)
                .background(NomiTheme.elevated, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(NomiTheme.hairline.opacity(0.85), lineWidth: 0.85)
                )
            }
        }
    }

    private var emptyHealthDataPrompt: some View {
        VStack(spacing: 14) {
            Image(systemName: "heart.text.square")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(NomiTheme.accent)
            Text("暂未同步 Apple 健康数据")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(NomiTheme.inkPrimary)
            Text("连接并授权 Apple 健康后，这里将按睡眠、活动、生命体征、身体与营养分组展示你的全部指标与 7 天趋势。")
                .font(.caption)
                .foregroundStyle(NomiTheme.inkSecondary)
                .multilineTextAlignment(.center)
            Button {
                showManageSheet = true
            } label: {
                Text(state.isHealthKitSupportedOnDevice ? "授权并同步" : "查看连接说明")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 10)
                    .background(NomiTheme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(28)
        .background(NomiTheme.elevated, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.8), lineWidth: 0.8)
        )
    }

    private var emptyCategoryPrompt: some View {
        VStack(spacing: 10) {
            Text("暂无「\(selectedCategory.rawValue)」分类数据")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(NomiTheme.inkPrimary)
            Text("Apple 健康中尚未读取到该分类记录，可点击右上角云图标重新同步或在系统健康权限中开启对应项目。")
                .font(.caption)
                .foregroundStyle(NomiTheme.inkSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(26)
        .background(NomiTheme.elevated, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.8), lineWidth: 0.8)
        )
    }
}

// MARK: - Single Health Data Horizontal Card

private struct HealthDataRowCard: View {
    let item: HealthDataRowItem

    private var statusColor: Color {
        switch item.statusTone {
        case .normal:
            return Color(red: 0.16, green: 0.64, blue: 0.36)
        case .elevatedWarning:
            return Color(red: 0.86, green: 0.28, blue: 0.28)
        case .infoDelta:
            return Color(red: 0.16, green: 0.54, blue: 0.86)
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            // Left: Icon + Title + Big Value + Baseline Status
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Image(systemName: item.icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(item.iconColor)

                    Text(item.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(NomiTheme.inkPrimary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(item.primaryNumber)
                            .font(.system(size: 26, weight: .semibold, design: .rounded))
                            .foregroundStyle(NomiTheme.inkPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)

                        if !item.primaryUnit.isEmpty {
                            Text(item.primaryUnit)
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }

                        if let secNum = item.secondaryNumber {
                            Text(secNum)
                                .font(.system(size: 26, weight: .semibold, design: .rounded))
                                .foregroundStyle(NomiTheme.inkPrimary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }

                        if let secUnit = item.secondaryUnit, !secUnit.isEmpty {
                            Text(secUnit)
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }
                    }

                    if let statusText = item.statusText {
                        Text(statusText)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(statusColor)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Right: Timestamp top-right + 7-day Sparkline bottom-right
            VStack(alignment: .trailing, spacing: 10) {
                Text(item.timeLabel)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(NomiTheme.inkSecondary)

                Spacer(minLength: 0)

                switch item.chartKind {
                case .bar:
                    BaselineBarSparkline(
                        values: item.series7,
                        baseline: item.baselineValue,
                        accentColor: item.chartColor
                    )
                    .frame(width: 118, height: 58)

                case .line:
                    BaselineLineSparkline(
                        values: item.series7,
                        baseline: item.baselineValue,
                        lineColor: item.chartColor
                    )
                    .frame(width: 118, height: 52)

                case .none:
                    EmptyView()
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 132)
        .background(
            NomiTheme.elevated,
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.85), lineWidth: 0.85)
        )
    }
}

// MARK: - 7-Day Charts with Optional Dashed Baseline

private struct BaselineBarSparkline: View {
    let values: [Double?]
    let baseline: Double?
    let accentColor: Color

    var body: some View {
        let nonNil = values.compactMap { $0 }
        let rawMax = max(nonNil.max() ?? 1, baseline ?? 0)
        let safeMax = max(rawMax, 0.001)
        let lastValidIndex = values.lastIndex(where: { ($0 ?? 0) > 0 }) ?? (values.count - 1)

        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                HStack(alignment: .bottom, spacing: 5) {
                    ForEach(Array(values.enumerated()), id: \.offset) { idx, val in
                        let ratio = val.map { max(0.10, min(1.0, $0 / safeMax)) } ?? 0.10
                        let h = max(5, geo.size.height * ratio)
                        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                            .fill(
                                idx == lastValidIndex && (val ?? 0) > 0
                                    ? accentColor
                                    : NomiTheme.hairline.opacity(val == nil ? 0.35 : 0.92)
                            )
                            .frame(maxWidth: .infinity)
                            .frame(height: h)
                    }
                }

                if let baseline, baseline > 0 {
                    let norm = max(0.08, min(0.95, baseline / safeMax))
                    let yFromTop = geo.size.height * (1.0 - norm)
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: yFromTop))
                        path.addLine(to: CGPoint(x: geo.size.width, y: yFromTop))
                    }
                    .stroke(
                        accentColor.opacity(0.45),
                        style: StrokeStyle(lineWidth: 1.0, dash: [2.5, 2.5])
                    )
                }
            }
        }
    }
}

private struct BaselineLineSparkline: View {
    let values: [Double?]
    let baseline: Double?
    let lineColor: Color

    var body: some View {
        Canvas { context, size in
            let valid = values.compactMap { $0 }
            guard !valid.isEmpty else { return }

            let count = max(values.count, 2)
            let hInset: CGFloat = 5
            let vInset: CGFloat = 6
            let plotW = max(1, size.width - hInset * 2)
            let plotH = max(1, size.height - vInset * 2)

            let allNums = valid + (baseline.map { [$0] } ?? [])
            let minVal = allNums.min() ?? 0
            let maxVal = allNums.max() ?? 1
            let span = max(maxVal - minVal, 1.0)

            func yPos(for v: Double) -> CGFloat {
                let norm = (v - minVal) / span
                return vInset + plotH * (1.0 - CGFloat(norm) * 0.72 - 0.14)
            }

            if let baseline {
                let by = yPos(for: baseline)
                var basePath = Path()
                basePath.move(to: CGPoint(x: 0, y: by))
                basePath.addLine(to: CGPoint(x: size.width, y: by))
                context.stroke(
                    basePath,
                    with: .color(lineColor.opacity(0.40)),
                    style: StrokeStyle(lineWidth: 1.0, dash: [2.5, 2.5])
                )
            }

            var points: [CGPoint] = []
            for (idx, val) in values.enumerated() {
                guard let val else { continue }
                let x = hInset + plotW * CGFloat(idx) / CGFloat(count - 1)
                points.append(CGPoint(x: x, y: yPos(for: val)))
            }

            guard !points.isEmpty else { return }
            if points.count >= 2 {
                var path = Path()
                path.move(to: points[0])
                for pt in points.dropFirst() {
                    path.addLine(to: pt)
                }
                context.stroke(
                    path,
                    with: .color(lineColor.opacity(0.85)),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                )
            }

            for pt in points {
                let rect = CGRect(x: pt.x - 2.6, y: pt.y - 2.6, width: 5.2, height: 5.2)
                context.fill(Path(ellipseIn: rect), with: .color(NomiTheme.elevated))
                context.stroke(Path(ellipseIn: rect), with: .color(lineColor), lineWidth: 1.4)
            }
        }
    }
}

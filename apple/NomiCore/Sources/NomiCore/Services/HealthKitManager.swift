import Foundation
#if os(iOS)
import HealthKit
import UIKit
#endif

public enum HealthKitServiceError: LocalizedError, Sendable {
    case unavailable
    case authorizationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable:
            return "当前设备不支持直接读取 Apple 健康（请在 iPhone 端授权同步，Mac 端可自动共享查看）。"
        case let .authorizationFailed(msg):
            return "Apple 健康授权失败：\(msg)"
        }
    }
}

private final class HealthObserverCompletionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable () -> Void)?

    init(_ handler: @escaping @Sendable () -> Void) {
        self.handler = handler
    }

    func finish() {
        lock.lock()
        let callback = handler
        handler = nil
        lock.unlock()
        callback?()
    }
}

public actor HealthKitManager {
    #if os(iOS)
    private let store = HKHealthStore()
    private var observerQueries: [HKObserverQuery] = []
    private var isBackgroundDeliveryRunning = false
    #endif

    public init() {}

    public nonisolated var isAvailable: Bool {
        #if os(iOS)
        return HKHealthStore.isHealthDataAvailable()
        #else
        return false
        #endif
    }

    private var backgroundDeliveryGeneration: UInt64 = 0

    public func startBackgroundDelivery(
        onDelivery: @escaping @Sendable (String, Bool) async -> Void
    ) async {
        #if os(iOS)
        guard HKHealthStore.isHealthDataAvailable() else { return }
        guard !isBackgroundDeliveryRunning else { return }
        isBackgroundDeliveryRunning = true
        backgroundDeliveryGeneration &+= 1
        let generation = backgroundDeliveryGeneration

        let descriptors = Self.backgroundDeliveryDescriptors()
        for descriptor in descriptors {
            guard isBackgroundDeliveryRunning, backgroundDeliveryGeneration == generation else { return }
            let sampleType = descriptor.sampleType
            let identifier = descriptor.identifier
            let isImmediate = descriptor.frequency == .immediate

            let query = HKObserverQuery(sampleType: sampleType, predicate: nil) { _, completionHandler, error in
                let box = HealthObserverCompletionBox {
                    completionHandler()
                }
                guard error == nil else {
                    box.finish()
                    return
                }
                Task {
                    let timeoutTask = Task {
                        try? await Task.sleep(for: .seconds(20))
                        box.finish()
                    }
                    await onDelivery(identifier, isImmediate)
                    timeoutTask.cancel()
                    box.finish()
                }
            }
            observerQueries.append(query)
            store.execute(query)

            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                store.enableBackgroundDelivery(for: sampleType, frequency: descriptor.frequency) { _, _ in
                    cont.resume()
                }
            }
            if !isBackgroundDeliveryRunning || backgroundDeliveryGeneration != generation {
                store.stop(query)
                observerQueries.removeAll { $0 === query }
                return
            }
        }
        #endif
    }

    public func stopBackgroundDelivery() async {
        #if os(iOS)
        backgroundDeliveryGeneration &+= 1
        for query in observerQueries {
            store.stop(query)
        }
        observerQueries.removeAll()
        isBackgroundDeliveryRunning = false
        guard HKHealthStore.isHealthDataAvailable() else { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            store.disableAllBackgroundDelivery { _, _ in
                cont.resume()
            }
        }
        #endif
    }

    #if os(iOS)
    private struct BackgroundDeliveryDescriptor {
        let identifier: String
        let sampleType: HKSampleType
        let frequency: HKUpdateFrequency
    }

    private static func backgroundDeliveryDescriptors() -> [BackgroundDeliveryDescriptor] {
        var list: [BackgroundDeliveryDescriptor] = []
        let hourlyQuantities: [HKQuantityTypeIdentifier] = [
            .stepCount,
            .activeEnergyBurned,
            .appleExerciseTime,
            .heartRate,
            .restingHeartRate,
            .heartRateVariabilitySDNN,
            .oxygenSaturation,
        ]
        for id in hourlyQuantities {
            if let qty = HKQuantityType.quantityType(forIdentifier: id) {
                list.append(BackgroundDeliveryDescriptor(identifier: id.rawValue, sampleType: qty, frequency: .hourly))
            }
        }
        if let bodyMass = HKQuantityType.quantityType(forIdentifier: .bodyMass) {
            list.append(BackgroundDeliveryDescriptor(identifier: HKQuantityTypeIdentifier.bodyMass.rawValue, sampleType: bodyMass, frequency: .immediate))
        }
        if let sleep = HKCategoryType.categoryType(forIdentifier: .sleepAnalysis) {
            list.append(BackgroundDeliveryDescriptor(identifier: HKCategoryTypeIdentifier.sleepAnalysis.rawValue, sampleType: sleep, frequency: .immediate))
        }
        list.append(BackgroundDeliveryDescriptor(identifier: HKWorkoutTypeIdentifier, sampleType: HKObjectType.workoutType(), frequency: .immediate))
        return list
    }
    #endif

    public func readAuthorizationStatus(hasSyncedData: Bool, isEnabled: Bool) async -> DeviceSystemAuthStatus {
        #if os(iOS)
        guard HKHealthStore.isHealthDataAvailable() else {
            return .unsupported
        }
        let readTypes = Self.allReadObjectTypes()
        return await withCheckedContinuation { cont in
            store.getRequestStatusForAuthorization(toShare: Set(), read: readTypes) { status, error in
                if error != nil {
                    cont.resume(returning: hasSyncedData || isEnabled ? .authorized : .notDetermined)
                    return
                }
                switch status {
                case .unnecessary:
                    cont.resume(returning: .authorized)
                case .shouldRequest:
                    cont.resume(returning: .notDetermined)
                case .unknown:
                    cont.resume(returning: hasSyncedData || isEnabled ? .authorized : .notDetermined)
                @unknown default:
                    cont.resume(returning: .notDetermined)
                }
            }
        }
        #else
        return .unsupported
        #endif
    }

    public func requestReadAuthorization() async throws {
        #if os(iOS)
        guard HKHealthStore.isHealthDataAvailable() else {
            throw HealthKitServiceError.unavailable
        }
        let readTypes = Self.allReadObjectTypes()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            store.requestAuthorization(toShare: nil, read: readTypes) { success, error in
                if let error {
                    cont.resume(throwing: HealthKitServiceError.authorizationFailed(error.localizedDescription))
                } else if !success {
                    cont.resume(throwing: HealthKitServiceError.authorizationFailed("系统未完成授权流程"))
                } else {
                    cont.resume(returning: ())
                }
            }
        }
        #else
        throw HealthKitServiceError.unavailable
        #endif
    }

    public func fetchHealthSnapshot(days: Int = 14, deviceName: String = "") async throws -> AppleHealthSyncDraft {
        #if os(iOS)
        guard HKHealthStore.isHealthDataAvailable() else {
            throw HealthKitServiceError.unavailable
        }

        let cal = Calendar.current
        let now = Date()
        let todayStart = cal.startOfDay(for: now)
        let clampedDays = max(1, min(30, days))
        let startDate = cal.date(byAdding: .day, value: -(clampedDays - 1), to: todayStart) ?? todayStart

        let dateKeys: [String] = (0..<clampedDays).compactMap { offset in
            guard let d = cal.date(byAdding: .day, value: -offset, to: todayStart) else { return nil }
            return Self.formatYMD(d)
        }
        var dayMap: [String: AppleHealthDailySummary] = [:]
        for key in dateKeys {
            dayMap[key] = AppleHealthDailySummary(date: key)
        }

        // 1. Cumulative daily metrics (batched concurrently to avoid 23x sequential XPC latency)
        async let stepsTask = fetchDailySum(.stepCount, unit: .count(), start: startDate, end: now)
        async let activeEnergyTask = fetchDailySum(.activeEnergyBurned, unit: .kilocalorie(), start: startDate, end: now)
        async let basalEnergyTask = fetchDailySum(.basalEnergyBurned, unit: .kilocalorie(), start: startDate, end: now)
        async let exerciseMinTask = fetchDailySum(.appleExerciseTime, unit: .minute(), start: startDate, end: now)
        async let standMinTask = fetchDailySum(.appleStandTime, unit: .minute(), start: startDate, end: now)
        async let walkRunKmTask = fetchDailySum(.distanceWalkingRunning, unit: .meterUnit(with: .kilo), start: startDate, end: now)
        async let cyclingKmTask = fetchDailySum(.distanceCycling, unit: .meterUnit(with: .kilo), start: startDate, end: now)
        async let swimmingKmTask = fetchDailySum(.distanceSwimming, unit: .meterUnit(with: .kilo), start: startDate, end: now)
        let (steps, activeEnergy, basalEnergy, exerciseMin, standMin, walkRunKm, cyclingKm, swimmingKm) = await (
            stepsTask, activeEnergyTask, basalEnergyTask, exerciseMinTask, standMinTask, walkRunKmTask, cyclingKmTask, swimmingKmTask
        )

        async let flightsTask = fetchDailySum(.flightsClimbed, unit: .count(), start: startDate, end: now)
        async let waterMlTask = fetchDailySum(.dietaryWater, unit: .literUnit(with: .milli), start: startDate, end: now)
        async let dietaryKcalTask = fetchDailySum(.dietaryEnergyConsumed, unit: .kilocalorie(), start: startDate, end: now)
        async let proteinGTask = fetchDailySum(.dietaryProtein, unit: .gram(), start: startDate, end: now)
        async let carbsGTask = fetchDailySum(.dietaryCarbohydrates, unit: .gram(), start: startDate, end: now)
        async let fatGTask = fetchDailySum(.dietaryFatTotal, unit: .gram(), start: startDate, end: now)
        async let caffeineMgTask = fetchDailySum(.dietaryCaffeine, unit: .gramUnit(with: .milli), start: startDate, end: now)
        async let sugarGTask = fetchDailySum(.dietarySugar, unit: .gram(), start: startDate, end: now)
        let (flights, waterMl, dietaryKcal, proteinG, carbsG, fatG, caffeineMg, sugarG) = await (
            flightsTask, waterMlTask, dietaryKcalTask, proteinGTask, carbsGTask, fatGTask, caffeineMgTask, sugarGTask
        )

        async let fiberGTask = fetchDailySum(.dietaryFiber, unit: .gram(), start: startDate, end: now)
        async let sodiumMgTask = fetchDailySum(.dietarySodium, unit: .gramUnit(with: .milli), start: startDate, end: now)
        async let vitCMgTask = fetchDailySum(.dietaryVitaminC, unit: .gramUnit(with: .milli), start: startDate, end: now)
        async let vitDMcgTask = fetchDailySum(.dietaryVitaminD, unit: .gramUnit(with: .micro), start: startDate, end: now)
        async let calciumMgTask = fetchDailySum(.dietaryCalcium, unit: .gramUnit(with: .milli), start: startDate, end: now)
        async let ironMgTask = fetchDailySum(.dietaryIron, unit: .gramUnit(with: .milli), start: startDate, end: now)
        async let daylightMinTask = fetchDailySum(.timeInDaylight, unit: .minute(), start: startDate, end: now)
        let (fiberG, sodiumMg, vitCMg, vitDMcg, calciumMg, ironMg, daylightMin) = await (
            fiberGTask, sodiumMgTask, vitCMgTask, vitDMcgTask, calciumMgTask, ironMgTask, daylightMinTask
        )

        // 2. Discrete daily stats (batched concurrently)
        let bpmUnit = HKUnit.count().unitDivided(by: .minute())
        let glucoseUnit = HKUnit.moleUnit(with: .milli, molarMass: HKUnitMolarMassBloodGlucose).unitDivided(by: .liter())
        let dbUnit = HKUnit.decibelAWeightedSoundPressureLevel()
        let vo2Unit = HKUnit.literUnit(with: .milli).unitDivided(by: HKUnit.gramUnit(with: .kilo).unitMultiplied(by: .minute()))
        let speedUnit = HKUnit.meter().unitDivided(by: .second())

        async let hrStatsTask = fetchDailyDiscreteStats(.heartRate, unit: bpmUnit, start: startDate, end: now)
        async let restingHRTask = fetchDailyDiscreteAvg(.restingHeartRate, unit: bpmUnit, start: startDate, end: now)
        async let walkingHRTask = fetchDailyDiscreteAvg(.walkingHeartRateAverage, unit: bpmUnit, start: startDate, end: now)
        async let hrvTask = fetchDailyDiscreteAvg(.heartRateVariabilitySDNN, unit: .secondUnit(with: .milli), start: startDate, end: now)
        async let spo2Task = fetchDailyDiscreteAvg(.oxygenSaturation, unit: .percent(), start: startDate, end: now)
        async let respRateTask = fetchDailyDiscreteAvg(.respiratoryRate, unit: bpmUnit, start: startDate, end: now)
        async let bodyTempTask = fetchDailyDiscreteAvg(.bodyTemperature, unit: .degreeCelsius(), start: startDate, end: now)
        async let wristTempTask = fetchDailyDiscreteAvg(.appleSleepingWristTemperature, unit: .degreeCelsius(), start: startDate, end: now)
        let (hrStats, restingHR, walkingHR, hrv, spo2, respRate, bodyTemp, wristTemp) = await (
            hrStatsTask, restingHRTask, walkingHRTask, hrvTask, spo2Task, respRateTask, bodyTempTask, wristTempTask
        )

        async let bpSysTask = fetchDailyDiscreteAvg(.bloodPressureSystolic, unit: .millimeterOfMercury(), start: startDate, end: now)
        async let bpDiaTask = fetchDailyDiscreteAvg(.bloodPressureDiastolic, unit: .millimeterOfMercury(), start: startDate, end: now)
        async let glucoseTask = fetchDailyDiscreteAvg(.bloodGlucose, unit: glucoseUnit, start: startDate, end: now)
        async let headphoneDbTask = fetchDailyDiscreteAvg(.headphoneAudioExposure, unit: dbUnit, start: startDate, end: now)
        async let envDbTask = fetchDailyDiscreteAvg(.environmentalAudioExposure, unit: dbUnit, start: startDate, end: now)
        async let vo2MaxTask = fetchDailyDiscreteAvg(.vo2Max, unit: vo2Unit, start: startDate, end: now)
        async let walkSpeedMsTask = fetchDailyDiscreteAvg(.walkingSpeed, unit: speedUnit, start: startDate, end: now)
        async let stepLenCmTask = fetchDailyDiscreteAvg(.walkingStepLength, unit: .meterUnit(with: .centi), start: startDate, end: now)
        let (bpSys, bpDia, glucose, headphoneDb, envDb, vo2Max, walkSpeedMs, stepLenCm) = await (
            bpSysTask, bpDiaTask, glucoseTask, headphoneDbTask, envDbTask, vo2MaxTask, walkSpeedMsTask, stepLenCmTask
        )

        async let walkAsymTask = fetchDailyDiscreteAvg(.walkingAsymmetryPercentage, unit: .percent(), start: startDate, end: now)
        async let doubleSupportTask = fetchDailyDiscreteAvg(.walkingDoubleSupportPercentage, unit: .percent(), start: startDate, end: now)
        async let runSpeedMsTask = fetchDailyDiscreteAvg(.runningSpeed, unit: speedUnit, start: startDate, end: now)
        async let runPowerWTask = fetchDailyDiscreteAvg(.runningPower, unit: .watt(), start: startDate, end: now)
        async let runStrideMTask = fetchDailyDiscreteAvg(.runningStrideLength, unit: .meter(), start: startDate, end: now)
        async let cycleSpeedMsTask = fetchDailyDiscreteAvg(.cyclingSpeed, unit: speedUnit, start: startDate, end: now)
        async let cyclePowerWTask = fetchDailyDiscreteAvg(.cyclingPower, unit: .watt(), start: startDate, end: now)
        let (walkAsym, doubleSupport, runSpeedMs, runPowerW, runStrideM, cycleSpeedMs, cyclePowerW) = await (
            walkAsymTask, doubleSupportTask, runSpeedMsTask, runPowerWTask, runStrideMTask, cycleSpeedMsTask, cyclePowerWTask
        )

        // 3. Sleep, Mindful, Stand Hours, Activity Rings (concurrent)
        async let sleepByDayTask = fetchDailySleep(start: cal.date(byAdding: .day, value: -1, to: startDate) ?? startDate, end: now)
        async let mindfulByDayTask = fetchDailyMindfulMinutes(start: startDate, end: now)
        async let standHoursByDayTask = fetchDailyStandHours(start: startDate, end: now)
        async let ringsByDayTask = fetchActivityRingGoals(start: startDate, end: now)
        let (sleepByDay, mindfulByDay, standHoursByDay, ringsByDay) = await (
            sleepByDayTask, mindfulByDayTask, standHoursByDayTask, ringsByDayTask
        )

        for key in dateKeys {
            guard var d = dayMap[key] else { continue }
            if let v = steps[key] { d.steps = Int(v.rounded()) }
            if let v = activeEnergy[key] { d.activeEnergyKcal = Self.round1(v) }
            if let v = basalEnergy[key] { d.basalEnergyKcal = Self.round1(v) }
            if let v = exerciseMin[key] { d.exerciseMinutes = Self.round1(v) }
            if let v = standMin[key] { d.standMinutes = Self.round1(v) }
            if let v = standHoursByDay[key] { d.standHours = v }
            if let ring = ringsByDay[key] {
                if ring.moveGoal > 0 { d.moveGoalKcal = Self.round1(ring.moveGoal) }
                if ring.exerciseGoal > 0 { d.exerciseGoalMin = Self.round1(ring.exerciseGoal) }
                if ring.standGoal > 0 { d.standGoalHours = Int(ring.standGoal.rounded()) }
                if d.activeEnergyKcal == nil && ring.moveBurned > 0 { d.activeEnergyKcal = Self.round1(ring.moveBurned) }
                if d.exerciseMinutes == nil && ring.exerciseDone > 0 { d.exerciseMinutes = Self.round1(ring.exerciseDone) }
                if d.standHours == nil && ring.standDone > 0 { d.standHours = Int(ring.standDone.rounded()) }
            }
            if let v = walkRunKm[key] { d.distanceKm = Self.round2(v) }
            if let v = cyclingKm[key] { d.cyclingKm = Self.round2(v) }
            if let v = swimmingKm[key] { d.swimmingKm = Self.round2(v) }
            if let v = flights[key] { d.flightsClimbed = Int(v.rounded()) }
            if let s = sleepByDay[key] {
                if s.asleepHours > 0 { d.sleepHours = Self.round2(s.asleepHours) }
                if s.deepHours > 0 { d.sleepDeepHours = Self.round2(s.deepHours) }
                if s.coreHours > 0 { d.sleepCoreHours = Self.round2(s.coreHours) }
                if s.remHours > 0 { d.sleepRemHours = Self.round2(s.remHours) }
                if s.awakeHours > 0 { d.sleepAwakeHours = Self.round2(s.awakeHours) }
                if s.inBedHours > 0 { d.sleepInBedHours = Self.round2(s.inBedHours) }
            }
            if let v = mindfulByDay[key] { d.mindfulMinutes = Self.round1(v) }
            if let hr = hrStats[key] {
                d.heartRateAvg = Self.round1(hr.avg)
                d.heartRateMin = Self.round1(hr.min)
                d.heartRateMax = Self.round1(hr.max)
            }
            if let v = restingHR[key] { d.restingHeartRate = Self.round1(v) }
            if let v = walkingHR[key] { d.walkingHeartRateAvg = Self.round1(v) }
            if let v = hrv[key] { d.hrvMs = Self.round1(v) }
            if let v = spo2[key] { d.spo2Pct = Self.round1(v * 100.0) }
            if let v = respRate[key] { d.respiratoryRate = Self.round1(v) }
            if let v = bodyTemp[key] { d.bodyTempC = Self.round2(v) }
            if let v = wristTemp[key] { d.wristTempC = Self.round2(v) }
            if let v = bpSys[key] { d.bloodPressureSystolic = Self.round1(v) }
            if let v = bpDia[key] { d.bloodPressureDiastolic = Self.round1(v) }
            if let v = glucose[key] { d.bloodGlucoseMmol = Self.round2(v) }
            if let v = waterMl[key] { d.waterMl = Self.round1(v) }
            if let v = dietaryKcal[key] { d.dietaryEnergyKcal = Self.round1(v) }
            if let v = proteinG[key] { d.proteinG = Self.round1(v) }
            if let v = carbsG[key] { d.carbsG = Self.round1(v) }
            if let v = fatG[key] { d.fatG = Self.round1(v) }
            if let v = caffeineMg[key] { d.caffeineMg = Self.round1(v) }
            if let v = daylightMin[key] { d.daylightMinutes = Self.round1(v) }
            if let v = headphoneDb[key] { d.headphoneAudioDb = Self.round1(v) }
            if let v = envDb[key] { d.envAudioDb = Self.round1(v) }
            if let v = vo2Max[key] { d.vo2Max = Self.round1(v) }

            var extras: [String: String] = [:]
            if let v = sugarG[key], v > 0 { extras["糖分"] = "\(Self.round1(v)) g" }
            if let v = fiberG[key], v > 0 { extras["膳食纤维"] = "\(Self.round1(v)) g" }
            if let v = sodiumMg[key], v > 0 { extras["钠"] = "\(Int(v.rounded())) mg" }
            if let v = vitCMg[key], v > 0 { extras["维生素 C"] = "\(Self.round1(v)) mg" }
            if let v = vitDMcg[key], v > 0 { extras["维生素 D"] = "\(Self.round1(v)) μg" }
            if let v = calciumMg[key], v > 0 { extras["钙"] = "\(Int(v.rounded())) mg" }
            if let v = ironMg[key], v > 0 { extras["铁"] = "\(Self.round1(v)) mg" }
            if let v = walkSpeedMs[key], v > 0 { extras["步行速度"] = "\(Self.round1(v * 3.6)) km/h" }
            if let v = stepLenCm[key], v > 0 { extras["步长"] = "\(Int(v.rounded())) cm" }
            if let v = walkAsym[key], v >= 0 { extras["步行不对称性"] = "\(Self.round1(v * 100.0)) %" }
            if let v = doubleSupport[key], v > 0 { extras["双支撑时间"] = "\(Self.round1(v * 100.0)) %" }
            if let v = runSpeedMs[key], v > 0 { extras["跑步速度"] = "\(Self.round1(v * 3.6)) km/h" }
            if let v = runPowerW[key], v > 0 { extras["跑步功率"] = "\(Int(v.rounded())) W" }
            if let v = runStrideM[key], v > 0 { extras["跑步步幅"] = "\(Self.round2(v)) m" }
            if let v = cycleSpeedMs[key], v > 0 { extras["骑行速度"] = "\(Self.round1(v * 3.6)) km/h" }
            if let v = cyclePowerW[key], v > 0 { extras["骑行功率"] = "\(Int(v.rounded())) W" }
            d.extraMetrics = extras

            dayMap[key] = d
        }

        let nonEmptyDays = dateKeys.compactMap { dayMap[$0] }.filter { Self.hasAnyMetric($0) }

        // 4. Profile & latest single readings (look back 180 days for body measurements/vitals)
        let latestStart = cal.date(byAdding: .day, value: -180, to: now) ?? startDate
        var profile = readCharacteristics()
        var latestMetrics: [AppleHealthMetricItem] = []

        if let s = await fetchLatestQuantity(.height, unit: .meterUnit(with: .centi), since: latestStart) {
            profile.heightCm = Self.round1(s.value)
            latestMetrics.append(AppleHealthMetricItem(key: "height", label: "身高", category: "body", valueText: "\(Self.round1(s.value)) cm", recordedAt: s.date))
        }
        if let s = await fetchLatestQuantity(.bodyMass, unit: .gramUnit(with: .kilo), since: latestStart) {
            profile.latestWeightKg = Self.round1(s.value)
            latestMetrics.append(AppleHealthMetricItem(key: "weight", label: "体重", category: "body", valueText: "\(Self.round1(s.value)) kg", recordedAt: s.date))
        }
        if let s = await fetchLatestQuantity(.bodyMassIndex, unit: .count(), since: latestStart) {
            profile.latestBMI = Self.round1(s.value)
            latestMetrics.append(AppleHealthMetricItem(key: "bmi", label: "BMI", category: "body", valueText: "\(Self.round1(s.value))", recordedAt: s.date))
        }
        if let s = await fetchLatestQuantity(.bodyFatPercentage, unit: .percent(), since: latestStart) {
            let pct = Self.round1(s.value * 100.0)
            profile.latestBodyFatPct = pct
            latestMetrics.append(AppleHealthMetricItem(key: "body_fat", label: "体脂率", category: "body", valueText: "\(pct)%", recordedAt: s.date))
        }
        if let s = await fetchLatestQuantity(.leanBodyMass, unit: .gramUnit(with: .kilo), since: latestStart) {
            latestMetrics.append(AppleHealthMetricItem(key: "lean_mass", label: "瘦体重", category: "body", valueText: "\(Self.round1(s.value)) kg", recordedAt: s.date))
        }
        if let s = await fetchLatestQuantity(.waistCircumference, unit: .meterUnit(with: .centi), since: latestStart) {
            latestMetrics.append(AppleHealthMetricItem(key: "waist", label: "腰围", category: "body", valueText: "\(Self.round1(s.value)) cm", recordedAt: s.date))
        }
        if let s = await fetchLatestQuantity(.heartRate, unit: bpmUnit, since: startDate) {
            latestMetrics.append(AppleHealthMetricItem(key: "heart_rate", label: "最新心率", category: "vitals", valueText: "\(Int(s.value.rounded())) bpm", recordedAt: s.date))
        }
        if let s = await fetchLatestQuantity(.restingHeartRate, unit: bpmUnit, since: startDate) {
            latestMetrics.append(AppleHealthMetricItem(key: "resting_hr", label: "静息心率", category: "vitals", valueText: "\(Int(s.value.rounded())) bpm", recordedAt: s.date))
        }
        if let s = await fetchLatestQuantity(.heartRateVariabilitySDNN, unit: .secondUnit(with: .milli), since: startDate) {
            latestMetrics.append(AppleHealthMetricItem(key: "hrv", label: "HRV", category: "vitals", valueText: "\(Int(s.value.rounded())) ms", recordedAt: s.date))
        }
        if let s = await fetchLatestQuantity(.oxygenSaturation, unit: .percent(), since: latestStart) {
            latestMetrics.append(AppleHealthMetricItem(key: "spo2", label: "血氧饱和度", category: "vitals", valueText: "\(Self.round1(s.value * 100.0))%", recordedAt: s.date))
        }
        if let s = await fetchLatestQuantity(.vo2Max, unit: vo2Unit, since: latestStart) {
            latestMetrics.append(AppleHealthMetricItem(key: "vo2max", label: "最大摄氧量", category: "fitness", valueText: "\(Self.round1(s.value)) mL/kg·min", recordedAt: s.date))
        }
        if let sys = await fetchLatestQuantity(.bloodPressureSystolic, unit: .millimeterOfMercury(), since: latestStart),
           let dia = await fetchLatestQuantity(.bloodPressureDiastolic, unit: .millimeterOfMercury(), since: latestStart) {
            latestMetrics.append(AppleHealthMetricItem(
                key: "blood_pressure",
                label: "血压",
                category: "vitals",
                valueText: "\(Int(sys.value.rounded()))/\(Int(dia.value.rounded())) mmHg",
                recordedAt: max(sys.date, dia.date)
            ))
        }
        if let s = await fetchLatestQuantity(.bloodGlucose, unit: glucoseUnit, since: latestStart) {
            latestMetrics.append(AppleHealthMetricItem(key: "blood_glucose", label: "血糖", category: "vitals", valueText: "\(Self.round2(s.value)) mmol/L", recordedAt: s.date))
        }
        if let s = await fetchLatestQuantity(.bodyTemperature, unit: .degreeCelsius(), since: latestStart) {
            latestMetrics.append(AppleHealthMetricItem(key: "body_temp", label: "体温", category: "vitals", valueText: "\(Self.round1(s.value)) °C", recordedAt: s.date))
        }
        if let s = await fetchLatestQuantity(.appleSleepingWristTemperature, unit: .degreeCelsius(), since: startDate) {
            latestMetrics.append(AppleHealthMetricItem(key: "wrist_temp", label: "手腕睡眠体温", category: "vitals", valueText: "\(Self.round2(s.value)) °C", recordedAt: s.date))
        }
        if let s = await fetchLatestQuantity(.heartRateRecoveryOneMinute, unit: bpmUnit, since: latestStart) {
            latestMetrics.append(AppleHealthMetricItem(key: "hr_recovery", label: "1分钟心率恢复", category: "vitals", valueText: "\(Int(s.value.rounded())) bpm", recordedAt: s.date))
        }
        if let s = await fetchLatestQuantity(.sixMinuteWalkTestDistance, unit: .meter(), since: latestStart) {
            latestMetrics.append(AppleHealthMetricItem(key: "six_min_walk", label: "6分钟步行测试距离", category: "activity", valueText: "\(Int(s.value.rounded())) 米", recordedAt: s.date))
        }

        // 5. Recent workouts
        let workouts = await fetchRecentWorkouts(start: startDate, end: now, limit: 30)

        return AppleHealthSyncDraft(
            deviceName: deviceName,
            timezone: TimeZone.current.identifier,
            syncedAt: now,
            profile: profile,
            dailySummaries: nonEmptyDays,
            latestMetrics: latestMetrics,
            recentWorkouts: workouts
        )
        #else
        throw HealthKitServiceError.unavailable
        #endif
    }

    #if os(iOS)
    // MARK: - Comprehensive Read-Only HealthKit Type Set

    private static func allReadObjectTypes() -> Set<HKObjectType> {
        var types = Set<HKObjectType>()

        let quantityIds: [HKQuantityTypeIdentifier] = [
            // Activity & Fitness
            .stepCount,
            .distanceWalkingRunning,
            .distanceCycling,
            .distanceSwimming,
            .distanceDownhillSnowSports,
            .flightsClimbed,
            .activeEnergyBurned,
            .basalEnergyBurned,
            .appleExerciseTime,
            .appleStandTime,
            .vo2Max,
            .runningSpeed,
            .runningPower,
            .runningStrideLength,
            .cyclingSpeed,
            .cyclingPower,
            .physicalEffort,
            // Heart & Vitals
            .heartRate,
            .restingHeartRate,
            .walkingHeartRateAverage,
            .heartRateVariabilitySDNN,
            .heartRateRecoveryOneMinute,
            .oxygenSaturation,
            .respiratoryRate,
            .bodyTemperature,
            .appleSleepingWristTemperature,
            .bloodPressureSystolic,
            .bloodPressureDiastolic,
            .bloodGlucose,
            // Body Measurements
            .height,
            .bodyMass,
            .bodyMassIndex,
            .bodyFatPercentage,
            .leanBodyMass,
            .waistCircumference,
            // Nutrition
            .dietaryWater,
            .dietaryEnergyConsumed,
            .dietaryProtein,
            .dietaryCarbohydrates,
            .dietaryFatTotal,
            .dietarySugar,
            .dietaryFiber,
            .dietarySodium,
            .dietaryCaffeine,
            .dietaryVitaminC,
            .dietaryVitaminD,
            .dietaryCalcium,
            .dietaryIron,
            // Hearing, Mobility & Environment
            .environmentalAudioExposure,
            .headphoneAudioExposure,
            .timeInDaylight,
            .walkingSpeed,
            .walkingStepLength,
            .walkingAsymmetryPercentage,
            .walkingDoubleSupportPercentage,
            .sixMinuteWalkTestDistance,
        ]
        for id in quantityIds {
            if let qt = HKObjectType.quantityType(forIdentifier: id) {
                types.insert(qt)
            }
        }

        let categoryIds: [HKCategoryTypeIdentifier] = [
            .sleepAnalysis,
            .appleStandHour,
            .mindfulSession,
            .highHeartRateEvent,
            .lowHeartRateEvent,
            .irregularHeartRhythmEvent,
            .environmentalAudioExposureEvent,
            .headphoneAudioExposureEvent,
        ]
        for id in categoryIds {
            if let ct = HKObjectType.categoryType(forIdentifier: id) {
                types.insert(ct)
            }
        }

        let charIds: [HKCharacteristicTypeIdentifier] = [
            .biologicalSex,
            .dateOfBirth,
            .bloodType,
        ]
        for id in charIds {
            if let ch = HKObjectType.characteristicType(forIdentifier: id) {
                types.insert(ch)
            }
        }

        types.insert(HKObjectType.workoutType())
        types.insert(HKObjectType.activitySummaryType())
        return types
    }

    // MARK: - Characteristics

    private func readCharacteristics() -> AppleHealthProfile {
        var profile = AppleHealthProfile()
        if let sexObj = try? store.biologicalSex() {
            switch sexObj.biologicalSex {
            case .female: profile.biologicalSex = "女"
            case .male: profile.biologicalSex = "男"
            case .other: profile.biologicalSex = "其他"
            default: break
            }
        }
        if let dobComps = try? store.dateOfBirthComponents(),
           let dob = Calendar.current.date(from: dobComps) {
            let years = Calendar.current.dateComponents([.year], from: dob, to: Date()).year
            if let years, years > 0 && years < 130 {
                profile.age = years
            }
        }
        if let bloodObj = try? store.bloodType() {
            switch bloodObj.bloodType {
            case .aPositive: profile.bloodType = "A+"
            case .aNegative: profile.bloodType = "A-"
            case .bPositive: profile.bloodType = "B+"
            case .bNegative: profile.bloodType = "B-"
            case .abPositive: profile.bloodType = "AB+"
            case .abNegative: profile.bloodType = "AB-"
            case .oPositive: profile.bloodType = "O+"
            case .oNegative: profile.bloodType = "O-"
            default: break
            }
        }
        return profile
    }

    // MARK: - Query Helpers

    private struct DiscreteStat: Sendable {
        let avg: Double
        let min: Double
        let max: Double
    }

    private struct SleepBucket: Sendable {
        var asleepHours: Double = 0
        var deepHours: Double = 0
        var coreHours: Double = 0
        var remHours: Double = 0
        var awakeHours: Double = 0
        var inBedHours: Double = 0
    }

    private struct ActivityRingBucket: Sendable {
        let moveBurned: Double
        let moveGoal: Double
        let exerciseDone: Double
        let exerciseGoal: Double
        let standDone: Double
        let standGoal: Double
    }

    private struct LatestQuantityReading: Sendable {
        let value: Double
        let date: Date
    }

    private func fetchDailySum(
        _ id: HKQuantityTypeIdentifier,
        unit: HKUnit,
        start: Date,
        end: Date
    ) async -> [String: Double] {
        guard let qType = HKObjectType.quantityType(forIdentifier: id) else { return [:] }
        let anchor = Calendar.current.startOfDay(for: start)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let interval = DateComponents(day: 1)

        return await withCheckedContinuation { cont in
            let query = HKStatisticsCollectionQuery(
                quantityType: qType,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum,
                anchorDate: anchor,
                intervalComponents: interval
            )
            query.initialResultsHandler = { _, collection, _ in
                var out: [String: Double] = [:]
                collection?.enumerateStatistics(from: start, to: end) { stats, _ in
                    if let sum = stats.sumQuantity()?.doubleValue(for: unit), sum > 0 {
                        out[Self.formatYMD(stats.startDate)] = sum
                    }
                }
                cont.resume(returning: out)
            }
            store.execute(query)
        }
    }

    private func fetchDailyDiscreteAvg(
        _ id: HKQuantityTypeIdentifier,
        unit: HKUnit,
        start: Date,
        end: Date
    ) async -> [String: Double] {
        guard let qType = HKObjectType.quantityType(forIdentifier: id) else { return [:] }
        let anchor = Calendar.current.startOfDay(for: start)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let interval = DateComponents(day: 1)

        return await withCheckedContinuation { cont in
            let query = HKStatisticsCollectionQuery(
                quantityType: qType,
                quantitySamplePredicate: predicate,
                options: .discreteAverage,
                anchorDate: anchor,
                intervalComponents: interval
            )
            query.initialResultsHandler = { _, collection, _ in
                var out: [String: Double] = [:]
                collection?.enumerateStatistics(from: start, to: end) { stats, _ in
                    if let avg = stats.averageQuantity()?.doubleValue(for: unit) {
                        out[Self.formatYMD(stats.startDate)] = avg
                    }
                }
                cont.resume(returning: out)
            }
            store.execute(query)
        }
    }

    private func fetchDailyDiscreteStats(
        _ id: HKQuantityTypeIdentifier,
        unit: HKUnit,
        start: Date,
        end: Date
    ) async -> [String: DiscreteStat] {
        guard let qType = HKObjectType.quantityType(forIdentifier: id) else { return [:] }
        let anchor = Calendar.current.startOfDay(for: start)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let interval = DateComponents(day: 1)

        return await withCheckedContinuation { cont in
            let query = HKStatisticsCollectionQuery(
                quantityType: qType,
                quantitySamplePredicate: predicate,
                options: [.discreteAverage, .discreteMin, .discreteMax],
                anchorDate: anchor,
                intervalComponents: interval
            )
            query.initialResultsHandler = { _, collection, _ in
                var out: [String: DiscreteStat] = [:]
                collection?.enumerateStatistics(from: start, to: end) { stats, _ in
                    if let avg = stats.averageQuantity()?.doubleValue(for: unit) {
                        let minV = stats.minimumQuantity()?.doubleValue(for: unit) ?? avg
                        let maxV = stats.maximumQuantity()?.doubleValue(for: unit) ?? avg
                        out[Self.formatYMD(stats.startDate)] = DiscreteStat(avg: avg, min: minV, max: maxV)
                    }
                }
                cont.resume(returning: out)
            }
            store.execute(query)
        }
    }

    private func fetchLatestQuantity(
        _ id: HKQuantityTypeIdentifier,
        unit: HKUnit,
        since: Date
    ) async -> LatestQuantityReading? {
        guard let qType = HKObjectType.quantityType(forIdentifier: id) else { return nil }
        let predicate = HKQuery.predicateForSamples(withStart: since, end: Date(), options: .strictStartDate)
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)

        return await withCheckedContinuation { cont in
            let query = HKSampleQuery(
                sampleType: qType,
                predicate: predicate,
                limit: 1,
                sortDescriptors: [sort]
            ) { _, samples, _ in
                if let sample = samples?.first as? HKQuantitySample {
                    let val = sample.quantity.doubleValue(for: unit)
                    cont.resume(returning: LatestQuantityReading(value: val, date: sample.endDate))
                } else {
                    cont.resume(returning: nil)
                }
            }
            store.execute(query)
        }
    }

    private func fetchDailySleep(start: Date, end: Date) async -> [String: SleepBucket] {
        guard let sType = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else { return [:] }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)

        return await withCheckedContinuation { cont in
            let query = HKSampleQuery(
                sampleType: sType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [sort]
            ) { _, samples, _ in
                let catSamples = (samples as? [HKCategorySample]) ?? []
                // Group intervals by wake-up calendar date (endDate) and sleep category, merging overlaps
                var grouped: [String: [Int: [(Date, Date)]]] = [:]
                for s in catSamples {
                    guard s.endDate > s.startDate else { continue }
                    let dayKey = Self.formatYMD(s.endDate)
                    grouped[dayKey, default: [:]][s.value, default: []].append((s.startDate, s.endDate))
                }

                var out: [String: SleepBucket] = [:]
                for (dayKey, stages) in grouped {
                    var bucket = SleepBucket()
                    var asleepIntervals: [(Date, Date)] = []

                    let deep = Self.mergedDurationHours(stages[HKCategoryValueSleepAnalysis.asleepDeep.rawValue] ?? [])
                    let core = Self.mergedDurationHours(stages[HKCategoryValueSleepAnalysis.asleepCore.rawValue] ?? [])
                    let rem = Self.mergedDurationHours(stages[HKCategoryValueSleepAnalysis.asleepREM.rawValue] ?? [])
                    let awake = Self.mergedDurationHours(stages[HKCategoryValueSleepAnalysis.awake.rawValue] ?? [])
                    let inBed = Self.mergedDurationHours(stages[HKCategoryValueSleepAnalysis.inBed.rawValue] ?? [])

                    for rawVal in [
                        HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
                        HKCategoryValueSleepAnalysis.asleepCore.rawValue,
                        HKCategoryValueSleepAnalysis.asleepREM.rawValue,
                        HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
                    ] {
                        asleepIntervals.append(contentsOf: stages[rawVal] ?? [])
                    }

                    bucket.asleepHours = Self.mergedDurationHours(asleepIntervals)
                    bucket.deepHours = deep
                    bucket.coreHours = core
                    bucket.remHours = rem
                    bucket.awakeHours = awake
                    bucket.inBedHours = inBed
                    if bucket.asleepHours > 0 || bucket.inBedHours > 0 {
                        out[dayKey] = bucket
                    }
                }
                cont.resume(returning: out)
            }
            store.execute(query)
        }
    }

    private func fetchDailyMindfulMinutes(start: Date, end: Date) async -> [String: Double] {
        guard let mType = HKObjectType.categoryType(forIdentifier: .mindfulSession) else { return [:] }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)

        return await withCheckedContinuation { cont in
            let query = HKSampleQuery(
                sampleType: mType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, samples, _ in
                var out: [String: Double] = [:]
                for s in (samples as? [HKCategorySample]) ?? [] {
                    let mins = s.endDate.timeIntervalSince(s.startDate) / 60.0
                    if mins > 0 {
                        let key = Self.formatYMD(s.startDate)
                        out[key, default: 0] += mins
                    }
                }
                cont.resume(returning: out)
            }
            store.execute(query)
        }
    }

    private func fetchDailyStandHours(start: Date, end: Date) async -> [String: Int] {
        guard let sType = HKObjectType.categoryType(forIdentifier: .appleStandHour) else { return [:] }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)

        return await withCheckedContinuation { cont in
            let query = HKSampleQuery(
                sampleType: sType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, samples, _ in
                var out: [String: Int] = [:]
                for s in (samples as? [HKCategorySample]) ?? [] {
                    if s.value == HKCategoryValueAppleStandHour.stood.rawValue {
                        let key = Self.formatYMD(s.startDate)
                        out[key, default: 0] += 1
                    }
                }
                cont.resume(returning: out)
            }
            store.execute(query)
        }
    }

    private func fetchActivityRingGoals(start: Date, end: Date) async -> [String: ActivityRingBucket] {
        let cal = Calendar.current
        var startComps = cal.dateComponents([.era, .year, .month, .day], from: start)
        startComps.calendar = cal
        var endComps = cal.dateComponents([.era, .year, .month, .day], from: end)
        endComps.calendar = cal
        let predicate = HKQuery.predicate(forActivitySummariesBetweenStart: startComps, end: endComps)

        return await withCheckedContinuation { cont in
            let query = HKActivitySummaryQuery(predicate: predicate) { _, summaries, _ in
                var out: [String: ActivityRingBucket] = [:]
                for sum in summaries ?? [] {
                    let comps = sum.dateComponents(for: cal)
                    if let d = cal.date(from: comps) {
                        out[Self.formatYMD(d)] = ActivityRingBucket(
                            moveBurned: sum.activeEnergyBurned.doubleValue(for: .kilocalorie()),
                            moveGoal: sum.activeEnergyBurnedGoal.doubleValue(for: .kilocalorie()),
                            exerciseDone: sum.appleExerciseTime.doubleValue(for: .minute()),
                            exerciseGoal: sum.appleExerciseTimeGoal.doubleValue(for: .minute()),
                            standDone: sum.appleStandHours.doubleValue(for: .count()),
                            standGoal: sum.appleStandHoursGoal.doubleValue(for: .count())
                        )
                    }
                }
                cont.resume(returning: out)
            }
            store.execute(query)
        }
    }

    private func fetchRecentWorkouts(start: Date, end: Date, limit: Int) async -> [AppleHealthWorkout] {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)

        return await withCheckedContinuation { cont in
            let query = HKSampleQuery(
                sampleType: HKObjectType.workoutType(),
                predicate: predicate,
                limit: limit,
                sortDescriptors: [sort]
            ) { _, samples, _ in
                let workouts = (samples as? [HKWorkout]) ?? []
                let mapped: [AppleHealthWorkout] = workouts.map { w in
                    let energyQty = w.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()
                    let kcal = energyQty.map { Self.round1($0.doubleValue(for: .kilocalorie())) }
                    let distKm = w.totalDistance.map { Self.round2($0.doubleValue(for: .meterUnit(with: .kilo))) }
                    return AppleHealthWorkout(
                        activityType: Self.workoutActivityName(w.workoutActivityType),
                        startAt: w.startDate,
                        endAt: w.endDate,
                        durationMinutes: Self.round1(w.duration / 60.0),
                        energyKcal: kcal,
                        distanceKm: distKm,
                        sourceName: w.sourceRevision.source.name
                    )
                }
                cont.resume(returning: mapped)
            }
            store.execute(query)
        }
    }

    private static func mergedDurationHours(_ intervals: [(Date, Date)]) -> Double {
        guard !intervals.isEmpty else { return 0 }
        let sorted = intervals.sorted { $0.0 < $1.0 }
        var totalSeconds: TimeInterval = 0
        var curStart = sorted[0].0
        var curEnd = sorted[0].1
        for item in sorted.dropFirst() {
            if item.0 <= curEnd {
                if item.1 > curEnd {
                    curEnd = item.1
                }
            } else {
                totalSeconds += curEnd.timeIntervalSince(curStart)
                curStart = item.0
                curEnd = item.1
            }
        }
        totalSeconds += curEnd.timeIntervalSince(curStart)
        return totalSeconds / 3600.0
    }

    private static func hasAnyMetric(_ d: AppleHealthDailySummary) -> Bool {
        d.steps != nil
            || d.activeEnergyKcal != nil
            || d.basalEnergyKcal != nil
            || d.exerciseMinutes != nil
            || d.standHours != nil
            || d.standMinutes != nil
            || d.distanceKm != nil
            || d.cyclingKm != nil
            || d.swimmingKm != nil
            || d.flightsClimbed != nil
            || d.sleepHours != nil
            || d.sleepInBedHours != nil
            || d.sleepDeepHours != nil
            || d.sleepCoreHours != nil
            || d.sleepRemHours != nil
            || d.sleepAwakeHours != nil
            || d.mindfulMinutes != nil
            || d.heartRateAvg != nil
            || d.restingHeartRate != nil
            || d.walkingHeartRateAvg != nil
            || d.hrvMs != nil
            || d.spo2Pct != nil
            || d.respiratoryRate != nil
            || d.bodyTempC != nil
            || d.wristTempC != nil
            || d.bloodPressureSystolic != nil
            || d.bloodGlucoseMmol != nil
            || d.waterMl != nil
            || d.dietaryEnergyKcal != nil
            || d.proteinG != nil
            || d.carbsG != nil
            || d.fatG != nil
            || d.caffeineMg != nil
            || d.daylightMinutes != nil
            || d.headphoneAudioDb != nil
            || d.envAudioDb != nil
            || d.vo2Max != nil
            || !d.extraMetrics.isEmpty
    }

    private static func formatYMD(_ date: Date) -> String {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 2026, comps.month ?? 1, comps.day ?? 1)
    }

    private static func round1(_ v: Double) -> Double {
        (v * 10.0).rounded() / 10.0
    }

    private static func round2(_ v: Double) -> Double {
        (v * 100.0).rounded() / 100.0
    }

    private static func workoutActivityName(_ type: HKWorkoutActivityType) -> String {
        switch type {
        case .running: return "跑步"
        case .walking: return "步行"
        case .cycling: return "骑行"
        case .swimming: return "游泳"
        case .hiking: return "徒步"
        case .yoga: return "瑜伽"
        case .pilates: return "普拉提"
        case .functionalStrengthTraining: return "功能性力量训练"
        case .traditionalStrengthTraining: return "传统力量训练"
        case .highIntensityIntervalTraining: return "高强度间歇训练 (HIIT)"
        case .coreTraining: return "核心训练"
        case .elliptical: return "椭圆机"
        case .rowing: return "划船"
        case .stairClimbing: return "爬楼梯"
        case .badminton: return "羽毛球"
        case .basketball: return "篮球"
        case .soccer: return "足球"
        case .tennis: return "网球"
        case .tableTennis: return "乒乓球"
        case .golf: return "高尔夫"
        case .boxing, .kickboxing: return "拳击"
        case .jumpRope: return "跳绳"
        case .socialDance, .cardioDance: return "舞蹈"
        case .downhillSkiing, .crossCountrySkiing, .snowboarding: return "滑雪"
        case .mindAndBody: return "身心训练"
        case .cooldown: return "整理放松"
        default: return "体能训练"
        }
    }
    #endif
}

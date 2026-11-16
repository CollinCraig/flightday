import Foundation
import HealthKit
import FlightDayCore

/// Reads Sleep Analysis from Apple Health (with the person's permission) and reduces it to nightly summaries on the
/// phone. Raw samples never leave this file.
enum SleepLog {
    static let store = HKHealthStore()
    static var available: Bool { HKHealthStore.isHealthDataAvailable() }

    /// Asks for read access to Sleep only. iOS shows its own sheet; a refusal simply yields no data.
    static func requestAccess() async {
        guard available else { return }
        try? await store.requestAuthorization(toShare: [], read: [HKCategoryType(.sleepAnalysis)])
    }

    static func read(days: Int = 8) async -> (source: String, nights: [SleepNight])? {
        guard available else { return nil }
        await requestAccess()
        let cal = Calendar.current
        let start = cal.startOfDay(for: Date.now.addingTimeInterval(-Double(days) * 86400))
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis), predicate: HKQuery.predicateForSamples(withStart: start, end: .now))],
            sortDescriptors: [SortDescriptor(\.startDate)])
        guard let samples = try? await descriptor.result(for: store), !samples.isEmpty else { return nil }

        // A night belongs to the morning it ends on: samples from 18:00 the evening before until 14:00 that day.
        var nights: [SleepNight] = []
        var fromWatch = false
        for offset in 0..<days {
            guard let day = cal.date(byAdding: .day, value: -offset, to: cal.startOfDay(for: .now)),
                  let from = cal.date(byAdding: .hour, value: -6, to: day), let to = cal.date(byAdding: .hour, value: 14, to: day) else { continue }
            var inWindow = samples.filter { $0.startDate >= from && $0.startDate < to }
            guard !inWindow.isEmpty else { continue }
            func minutes(_ values: [HKCategoryValueSleepAnalysis]) -> Int {
                Int(inWindow.filter { s in values.contains { $0.rawValue == s.value } }.reduce(0) { $0 + $1.endDate.timeIntervalSince($1.startDate) } / 60)
            }
            // When a watch recorded stages, use only the sources that did, so phone "in bed" time is not counted twice.
            let staged = inWindow.filter { [HKCategoryValueSleepAnalysis.asleepCore, .asleepDeep, .asleepREM].map(\.rawValue).contains($0.value) }
            let hasStages = !staged.isEmpty
            if hasStages {
                let sources = Set(staged.map { $0.sourceRevision.source.bundleIdentifier })
                inWindow = inWindow.filter { sources.contains($0.sourceRevision.source.bundleIdentifier) }
                fromWatch = true
            }
            let asleepValues: [HKCategoryValueSleepAnalysis] = [.asleepUnspecified, .asleepCore, .asleepDeep, .asleepREM]
            let asleep = inWindow.filter { s in asleepValues.contains { $0.rawValue == s.value } }
            let span = asleep.isEmpty ? inWindow : asleep
            guard let bed = span.map(\.startDate).min(), let wake = span.map(\.endDate).max() else { continue }
            let asleepMinutes = asleep.isEmpty ? minutes([.inBed]) : minutes(asleepValues)
            guard asleepMinutes >= 60 else { continue }
            nights.append(SleepNight(bed: bed, wake: wake, asleepMinutes: asleepMinutes, inBedMinutes: Int(wake.timeIntervalSince(bed) / 60),
                                     awakeMinutes: hasStages ? minutes([.awake]) : nil, remMinutes: hasStages ? minutes([.asleepREM]) : nil,
                                     coreMinutes: hasStages ? minutes([.asleepCore]) : nil, deepMinutes: hasStages ? minutes([.asleepDeep]) : nil))
        }
        return nights.isEmpty ? nil : (fromWatch ? "apple-watch" : "iphone", nights)
    }
}

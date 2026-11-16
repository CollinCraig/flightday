import Foundation

public enum WakeHistorySample {
    /// Only the clearly labelled Demo surface calls this. Never substitute sample rows for house history.
    public static func service(now: Date = .now, wake: Date = .now.addingTimeInterval(3600)) throws -> FakeWakeControlService {
        guard DemoHouse.enabled else { throw HAError.protocolError("Sample history is only available in Demo house") }
        guard let url = Bundle.module.url(forResource: "wake-control-sample", withExtension: "json") else { throw HAError.protocolError("Sample history unavailable") }
        let json = try JSONValue.parse(Data(contentsOf: url))
        let rows = json["events"].array.enumerated().map { index, row in
            WakeRun(id: "sample-\(index)", at: now.addingTimeInterval(-(row["minutes_ago"].double ?? 0) * 60), action: row["action"].string ?? "", by: row["by"].string ?? "")
        }
        return FakeWakeControlService(rows: rows, wake: wake)
    }
}

#if DEBUG
public enum WakeControlSample {
    public static func entities() -> [String: HAEntity] {
        var values: [String: HAEntity] = [:]
        func add(_ id: String, _ state: String, _ attributes: [String: JSONValue] = [:]) { values[id] = HAEntity(entityID: id, state: state, attributes: attributes) }
        add("input_boolean.launch_alarm_enabled", "on")
        add("input_datetime.launch_override", SleepSchedule.clearedOverride, ["has_date": true])
        let sampleTime = ScheduleTime(clock: Date.now.addingTimeInterval(3600))!.wire
        for day in HAClient.weekdays { add("input_datetime.launch_time_\(day)", sampleTime); add("input_boolean.launch_alarm_\(day)", "on") }
        return values
    }
}
#endif

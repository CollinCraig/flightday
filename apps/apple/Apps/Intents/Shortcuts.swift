import AppIntents

/// Siri phrases — available as soon as the app is installed, no setup.
struct FlightDayShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: GoodnightIntent(), phrases: ["Goodnight with \(.applicationName)", "\(.applicationName) goodnight", "Start sleep mode in \(.applicationName)"],
                    shortTitle: "Goodnight", systemImageName: "moon")
        AppShortcut(intent: SetLaunchAlarmIntent(), phrases: ["Set my launch alarm in \(.applicationName)", "Set the launch alarm in \(.applicationName)", "\(.applicationName) launch alarm"],
                    shortTitle: "Launch alarm", systemImageName: "alarm")
        AppShortcut(intent: MovieNightIntent(), phrases: ["Movie night in \(.applicationName)", "\(.applicationName) movie night"],
                    shortTitle: "Movie night", systemImageName: "popcorn")
        AppShortcut(intent: NextLaunchIntent(), phrases: ["Next launch in \(.applicationName)", "What's the next launch in \(.applicationName)", "\(.applicationName) next launch"],
                    shortTitle: "Next launch", systemImageName: "flame")
        AppShortcut(intent: PlanLeftIntent(), phrases: ["How much Claude is left in \(.applicationName)", "\(.applicationName) plan limits", "How much Claude is left with \(.applicationName)"],
                    shortTitle: "Claude left", systemImageName: "gauge.with.dots.needle.33percent")
        AppShortcut(intent: AllLightsOffIntent(), phrases: ["All lights off in \(.applicationName)"], shortTitle: "Lights off", systemImageName: "lightbulb.slash")
        AppShortcut(intent: DelayWakeIntent(), phrases: ["Delay my alarm \(\.$when) in \(.applicationName)", "Delay my alarm to \(\.$when) in \(.applicationName)", "Push my alarm back \(\.$when) in \(.applicationName)", "Push my alarm to \(\.$when) in \(.applicationName)", "Delay my wake in \(.applicationName)"], shortTitle: "Delay wake", systemImageName: "alarm")
        AppShortcut(intent: CancelWakeIntent(), phrases: ["Cancel today's alarm in \(.applicationName)", "Cancel my wake-up in \(.applicationName)"], shortTitle: "Cancel wake", systemImageName: "xmark.circle")
        AppShortcut(intent: BackToBedIntent(), phrases: ["Back to bed with \(.applicationName)"], shortTitle: "Back to bed", systemImageName: "bed.double")
        AppShortcut(intent: NextWakeIntent(), phrases: ["When's my alarm in \(.applicationName)", "Next wake time in \(.applicationName)"], shortTitle: "Wake time", systemImageName: "alarm")
    }
}

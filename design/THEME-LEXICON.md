# Flight Day theme lexicon

Use the space theme where it makes a feature easier to recognize. These rules apply to the apps, website, documentation and Home Assistant friendly names.

## Copy rules

- Give a themed heading a plain subtitle. Established words such as Snooze and Briefing can stand alone when their meaning is clear.
- Keep navigation, Settings rows, permission prompts and system dialogs literal. A themed Settings heading needs its explanation on the same row. **Crew** takes the subtitle “People who live here.”
- Use the plain meaning for VoiceOver and TalkBack. A button can say **Scrub** with “Alarm off today” underneath. Its accessibility label is “Turn off today's alarm.”
- Keep source, freshness and error messages literal. Preserve labels such as Real, Sample data, Concept and AI-made, along with the specific reason for a Go/No-Go verdict.
- Keep the Night area, night overlay and sleep-mode screens quiet. Use plain labels and values there.
- Give each theme word one meaning. Use at most one mission word per line. Keep API fields, entity IDs and service names literal.

## Vocabulary

| Surface | Visible copy | Plain meaning or subtitle | Accessibility label |
|---|---|---|---|
| House check | Systems check | What needs attention at home | House check |
| Check severity | Caution / Warning | Attention / problem | Needs attention / Problem |
| Check summary | Systems check · {n} need you | Nothing needs you when empty | {n} things need attention |
| Thermostat card | Cabin climate | Smart Comfort · {summary}, or Thermostat when comfort is off | Climate |
| Sleep and wake history | Flight Log | Your last 7 mornings | Sleep and wake history |
| Changelog page | Mission Log | What's new in each release | What's new |
| Setup progress | Pre-launch checklist · Step {i} of {n} | Step titles describe the task | Setup, step {i} of {n} |
| Standalone connection | Solo flight | This device only, no Home Assistant | Standalone mode |
| Standalone setup complete | Done. Next liftoff {day} {time} · Solo flight | The next alarm on this device | Read the next alarm time |
| Notices list | Comms | Notices from Flight Day and your integrations | Notices |
| Turn off today's alarm | Scrub | Alarm off today | Turn off today's alarm |

Keep the Settings row for the changelog **What's new** and the standalone setup action **Continue without Home Assistant**. Use literal names for individual notices. Use **Notice sound** for the setting, with **Off** and **Quindar tone** as choices. The opt-in Apollo radio beep precedes non-urgent notices. Suppress it at night, in sleep mode, on bedroom screens, during an alarm or countdown, and for errors.

Use “On this day in {year}: {event}” for a sourced spaceflight anniversary in the morning briefing. Credit the public source. Omit the line at night and when there is no entry for the local date.

## Rulings

- **Home, Space, House, Night and Status** are the navigation labels. “Mission control” can appear once in website prose. **Screen** avoids confusion with a weather station, radio station or the ISS. The optional component is **Flight Day Hub**.
- **Liftoff** means the alarm fires. Keep the half-asleep action **Snooze**. **Hold** already has several meanings. **Scrub** turns the alarm off for today. Keep **I'm up**, **Back to bed** and **Goodnight** for the distinct wake and evening actions.
- Use **Briefing** for the morning and **Debrief** for the evening summary. Reserve **Flight Plan** for the AI-made plan. The calendar uses **Today** and **Tomorrow**.
- Reserve **Launch weather** for a rocket's pad forecast. **Go / No-Go** is the morning verdict. **Systems check** identifies what needs attention at home. Use the plain empty state **Nothing needs you**.
- **Cabin climate** is a card heading. The integration is **Smart Comfort** and its schedule is **Comfort schedule**. “Life support offline” would turn a routine configuration problem into an alarming message.
- Keep **Diagnostics**, **Integrations** and **Robot vacuum** literal. “Anomaly report” obscures the action, “modules” is a wire name, and “rover” already has a meaning in Space.
- **Telemetry** labels room readings, **Flight Director** is the pre-stream launch screen, and **Crew** means people who live here. Home Assistant friendly names stay literal except for per-day Crew selections and the Systems check module with its house-check description.


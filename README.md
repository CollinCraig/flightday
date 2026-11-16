# Flight Day

Flight Day is free and open source (Apache-2.0). It is in development. It is a project for daily alarms, countdowns, briefings, and optional home integrations.

Fully free at launch. In development, aiming for 8 Dec: web/Android, iPhone and iPad first. Apple TV, Mac and Watch are coming after launch.

The single planned public API is **Flight Day API 1.0**: the model and five calls, with a one-page guide and demo-house checks in development. Hub HTTP and client internals stay private. Agent control is a separate contract, planned for Labs after launch.

The core covers the first day on a device and device integrations under safety rules. Builder desk and Continue training are planned as first-party packages. AI brief, Flight Plan and Smart Comfort stay built in, off by default in Labs.

[Flight Day source](https://github.com/CollinCraig/flightday) · [Website source](https://github.com/CollinCraig/flightday-site)

- [Web app](apps/web/) and [Android wrapper](apps/android/)
- [Apple apps](apps/apple/)
- [Rust hub](hub/)
- [Synthetic fixtures](fixtures/)
- [Contracts](contracts/) and [design documentation](design/)

Start with the component source and its build configuration. The repository is a source export; component integration and release checks remain in progress. Use synthetic fixtures for development and keep credentials in local configuration.

Code is licensed under [Apache-2.0](LICENSE). The hub retains its [MIT OR Apache-2.0](hub/README.md) choice. Third-party materials retain their own terms; see [NOTICE](NOTICE). Brand assets require separate permission.

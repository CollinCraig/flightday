# Hub changelog

The usage collector was renamed from `wall-usage` to `flightday-usage`. Update service commands, container entry points and references to the example configuration (`flightday-usage.example.toml`).

The collector now reads provider retry deadlines from `~/.cache/flightday/limits`. Stop the collector before upgrading and copy the contents of `~/.cache/omarchy-wall/limits` into the new directory under the collector account, preserving permissions. On a fresh installation this directory is created on first use. Without the previous cache the collector starts without its saved retry deadlines.

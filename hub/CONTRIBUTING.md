# Contributing

Contributions are dual licensed MIT OR Apache-2.0. Keep provider payloads out of fixtures: use synthetic metadata and usage records. Never add prompts, responses, tokens, local paths, or private addresses. Keep clients' schema compatibility and stale-data behavior explicit.

Run `cargo fmt --all --check`, `cargo clippy --locked --all-targets -- -D warnings`, and `cargo test --locked`. Use the LL development host during development; live tests must be opt-in. Document any added outbound host, polling interval, permissions, and data retention. Do not open issues containing real logs or credentials.

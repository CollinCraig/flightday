FROM rust:1.95-bookworm AS build
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY src ./src
COPY assets ./assets
RUN CARGO_BUILD_JOBS=2 cargo build --locked --release --bins
RUN mkdir -p /runtime/data && chown 65532:65532 /runtime/data
FROM gcr.io/distroless/cc-debian12:nonroot
COPY --from=build /src/target/release/wallhub /usr/local/bin/wallhub
COPY --from=build /src/target/release/flightday-usage /usr/local/bin/flightday-usage
COPY --from=build --chown=65532:65532 /runtime/data /data
ENV WALLHUB_BIND=0.0.0.0:8787 WALLHUB_DATA_DIR=/data
EXPOSE 8787
VOLUME ["/data"]
ENTRYPOINT ["/usr/local/bin/wallhub"]

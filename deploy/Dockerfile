# Waypoint server image. Build from the repository root:
#   docker build -f deploy/Dockerfile -t waypoint-server .
# Small, runs as a non-root user, works with a read-only root filesystem (data lives in /data).

FROM rust:1.100-slim-bookworm AS build
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY core core
COPY server server
COPY ffi ffi
COPY tools tools
RUN cargo build --release --locked -p waypoint-server \
 && strip target/release/waypoint-server

FROM debian:bookworm-slim
RUN useradd --system --uid 10001 --home-dir /data --shell /usr/sbin/nologin waypoint \
 && mkdir /data && chown waypoint /data
COPY --from=build /src/target/release/waypoint-server /usr/local/bin/waypoint-server
USER waypoint
ENV WAYPOINT_DATA=/data \
    WAYPOINT_BIND=0.0.0.0:8787
VOLUME ["/data"]
EXPOSE 8787
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD ["waypoint-server", "health"]
ENTRYPOINT ["waypoint-server"]
CMD ["serve"]

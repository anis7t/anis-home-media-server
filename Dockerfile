# Build the React SPA with the same Node.js major used by CI.
FROM public.ecr.aws/docker/library/node:24-bookworm-slim AS web-build
WORKDIR /src/web
COPY web/package.json web/package-lock.json ./
RUN npm ci --no-update-notifier
COPY web/ ./
RUN npm run build

# Build the Axum server on Debian so native TLS dependencies match the runtime.
FROM public.ecr.aws/docker/library/rust:1.88-bookworm AS api-build
RUN apt-get update \
    && apt-get install -y --no-install-recommends build-essential pkg-config libssl-dev \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY rust/ ./rust/
RUN cargo build --locked --release --manifest-path rust/Cargo.toml --bin media-server-api --bin media-server-transcode-worker

# Runtime includes software FFmpeg, MKVToolNix (fast Matroska subtitle demux),
# TLS certificates, health-check tooling, and procps for terminating FFmpeg
# subprocesses on Linux.
FROM public.ecr.aws/docker/library/debian:bookworm-slim AS runtime
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl ffmpeg libssl3 mkvtoolnix procps \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --uid 10001 --create-home --home-dir /var/lib/media-server media-server \
    && install -d -o media-server -g media-server /app /media /cache /tmp

WORKDIR /app
COPY --from=api-build --chown=media-server:media-server \
    /src/rust/target/release/media-server-api /usr/local/bin/media-server-api
COPY --from=api-build --chown=media-server:media-server \
    /src/rust/target/release/media-server-transcode-worker /usr/local/bin/media-server-transcode-worker
COPY --from=web-build --chown=media-server:media-server /src/web/dist ./web/dist

ENV RUST_HOST=0.0.0.0 \
    RUST_PORT=8000 \
    MEDIA_SERVER_BASE_DIR=/app \
    MEDIA_SERVER_STATIC_DIR=/app/web/dist \
    MEDIA_SERVER_MEDIA_ROOT=/media \
    MEDIA_SERVER_CACHE_DIR=/cache \
    MEDIA_SERVER_GPU_LOG_DIR=/tmp/gpu-logs

USER 10001:10001
EXPOSE 8000
STOPSIGNAL SIGTERM
HEALTHCHECK --interval=30s --timeout=5s --start-period=45s --retries=3 \
    CMD curl --fail --silent http://127.0.0.1:8000/health || exit 1

ENTRYPOINT ["/usr/local/bin/media-server-api"]

# A separate test-only image exercises the real OAuth start/callback code
# against a deterministic local provider. The normal `runtime` target above
# does not enable this Cargo feature and always uses Google's HTTPS endpoints.
FROM api-build AS phase0-oauth-build
RUN cargo build --locked --release \
    --manifest-path rust/Cargo.toml \
    --features phase0-oauth-test \
    --bin media-server-api \
    --bin media-server-oauth-mock

FROM runtime AS phase0-oauth-api
LABEL org.anisparvez.media-server.image-purpose="phase0-oauth-test-only"
COPY --from=phase0-oauth-build --chown=media-server:media-server \
    /src/rust/target/release/media-server-api /usr/local/bin/media-server-api

FROM public.ecr.aws/docker/library/debian:bookworm-slim AS phase0-oauth-mock
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --uid 10001 --create-home --home-dir /var/lib/media-server media-server
COPY --from=phase0-oauth-build --chown=media-server:media-server \
    /src/rust/target/release/media-server-oauth-mock /usr/local/bin/media-server-oauth-mock
USER 10001:10001
EXPOSE 8080
HEALTHCHECK --interval=5s --timeout=2s --start-period=5s --retries=12 \
    CMD curl --fail --silent http://127.0.0.1:8080/health || exit 1
ENTRYPOINT ["/usr/local/bin/media-server-oauth-mock"]

# Keep the default image target equivalent to the ordinary runtime stage even
# though explicitly requested Phase 0 test targets follow it in this file.
FROM runtime AS final

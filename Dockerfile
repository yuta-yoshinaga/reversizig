FROM debian:trixie-slim AS builder

ARG TARGETARCH
WORKDIR /app
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl xz-utils \
    && rm -rf /var/lib/apt/lists/*
COPY scripts/install-zig.sh /tmp/install-zig.sh
RUN /tmp/install-zig.sh /opt/zig \
    && ln -s /opt/zig/zig /usr/local/bin/zig

COPY build.zig build.zig.zon ./
COPY src/ ./src/
RUN set -eu; \
    case "$TARGETARCH" in amd64) zig_target=x86_64 ;; arm64) zig_target=aarch64 ;; esac; \
    zig build -Doptimize=ReleaseSafe -Dtarget=${zig_target}-linux-musl

FROM gcr.io/distroless/static-debian13:nonroot
WORKDIR /app
COPY --from=builder --chown=nonroot:nonroot /app/zig-out/bin/reversizig ./reversizig
COPY --chown=nonroot:nonroot public/ ./public/
ENV PORT=8080
EXPOSE 8080
CMD ["/app/reversizig"]

FROM debian:trixie-slim AS builder

ARG TARGETARCH
WORKDIR /app
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl xz-utils \
    && rm -rf /var/lib/apt/lists/*
RUN set -eux; \
    case "$TARGETARCH" in \
      amd64) zig_arch=x86_64; zig_target=x86_64; zig_sha=3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a ;; \
      arm64) zig_arch=aarch64; zig_target=aarch64; zig_sha=a1546d5646eb184437918d6635ca6b762a0e889eac09cef720ee7a1ed3fe7795 ;; \
      *) echo "unsupported Docker architecture: $TARGETARCH" >&2; exit 1 ;; \
    esac; \
    curl -fsSL "https://ziglang.org/download/0.17.1/zig-${zig_arch}-linux-0.17.1.tar.xz" -o /tmp/zig.tar.xz; \
    echo "$zig_sha  /tmp/zig.tar.xz" | sha256sum -c -; \
    tar -xJf /tmp/zig.tar.xz -C /opt; \
    ln -s "/opt/zig-${zig_arch}-linux-0.17.1/zig" /usr/local/bin/zig; \
    rm /tmp/zig.tar.xz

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

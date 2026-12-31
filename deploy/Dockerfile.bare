# syntax=docker/dockerfile:1
# One native image for the service and CLI. Build from the repository root.
FROM debian:trixie-slim AS builder
ARG TARGETARCH
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates clang curl libcurl4-openssl-dev libpq-dev tar zstd \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY spec/lean-toolchain spec/lean-toolchain
RUN set -eu; \
    version="$(sed -n 's#^leanprover/lean4:##p' spec/lean-toolchain)"; test -n "$version"; \
    case "$TARGETARCH" in amd64) arch=linux ;; arm64) arch=linux_aarch64 ;; *) exit 1 ;; esac; \
    curl -fsSL "https://releases.lean-lang.org/lean4/$version/lean-${version#v}-$arch.tar.zst" -o /tmp/lean.tar.zst; \
    mkdir /opt/lean; tar --zstd -xf /tmp/lean.tar.zst -C /opt/lean --strip-components=1; rm /tmp/lean.tar.zst
ENV PATH="/opt/lean/bin:${PATH}"
COPY .land/tool/lean .land/tool/lean
COPY vendor vendor
COPY VERSION VERSION
COPY spec spec
COPY native native
COPY scripts scripts
RUN bash scripts/build_core.sh --native && bash scripts/build_serve.sh && bash scripts/build_cli.sh \
    && test ! -e native/build/libprospecta_core.so && test ! -e native/build/.obj/stepped.o \
    && native/build/prospecta-serve --check-core && native/build/prospecta-cli --check-core

FROM debian:trixie-slim AS runtime
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates libcurl4t64 libpq5 postgresql-client-17 \
    && rm -rf /var/lib/apt/lists/* && useradd --system --uid 10001 prospecta
COPY --from=builder /src/native/build/prospecta-serve /usr/local/bin/prospecta-serve
COPY --from=builder /src/native/build/prospecta-cli /usr/local/bin/prospecta-cli
COPY db/migrations/ /usr/local/share/prospecta/migrations/
USER prospecta
ENV PROSPECTA_SERVICE_HOST=0.0.0.0 PROSPECTA_SERVICE_PORT=8080 \
    PROSPECTA_MIGRATIONS_DIR=/usr/local/share/prospecta/migrations
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=5s --start-period=5s --retries=3 \
    CMD ["/bin/bash", "-ec", "exec 3<>/dev/tcp/127.0.0.1/${PROSPECTA_SERVICE_PORT:-8080}; printf 'GET /healthz HTTP/1.1\\r\\nHost: localhost\\r\\nConnection: close\\r\\n\\r\\n' >&3; read -r _ code _ <&3; test \"$code\" = 200"]
ENTRYPOINT ["/usr/local/bin/prospecta-serve"]

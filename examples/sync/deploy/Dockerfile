# From the workspace root: docker build -f examples/sync/deploy/Dockerfile -t sync-operator .
FROM debian:trixie-slim AS build
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates clang curl git libc6-dev libssl-dev
RUN curl -fsSLo /tmp/install.sh https://github.com/anomalyco/blood/raw/v0.0.19/tools/install/install.sh \
    && sh /tmp/install.sh --version 0.0.19
ENV PATH="/root/.blood/bin:$PATH"
WORKDIR /src
COPY . .
# `generic` runs on any node, not only ones with this machine's CPU features.
RUN blood pkg fetch && BLOOD_CPU=generic blood build sync_operator.main -o /sync-operator

# The same Debian, so glibc and OpenSSL match.
FROM debian:trixie-slim
RUN apt-get update && apt-get install -y --no-install-recommends libssl3t64 && rm -rf /var/lib/apt/lists/*
COPY --from=build /sync-operator /sync-operator
USER 65532:65532
ENTRYPOINT ["/sync-operator"]

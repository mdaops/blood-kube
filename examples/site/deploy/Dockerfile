# From the workspace root: docker build -f examples/site/deploy/Dockerfile -t kube-demo .
FROM debian:trixie-slim AS build
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates clang curl git libc6-dev
RUN curl -fsSLo /tmp/install.sh https://github.com/anomalyco/blood/raw/v0.0.19/tools/install/install.sh \
    && sh /tmp/install.sh --version 0.0.19
ENV PATH="/root/.blood/bin:$PATH"
WORKDIR /src
COPY . .
# `generic` runs on any node, not only ones with this machine's CPU features.
RUN blood pkg fetch && BLOOD_CPU=generic blood build demo.main -o /kube-demo

# The same Debian, so glibc matches. The program needs nothing else, not even CA certificates.
FROM debian:trixie-slim
COPY --from=build /kube-demo /kube-demo
USER 65532:65532
ENTRYPOINT ["/kube-demo"]

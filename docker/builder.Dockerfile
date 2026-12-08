# A fishc builder: a released Linux fishc, clang and lld, and a musl sysroot for static binaries.
#   docker build -f docker/builder.Dockerfile -t fishc-builder .
# Builds for the platform it runs on, linux/arm64 or linux/amd64. A static build inside it:
#   fishc build --release --static --target "$(uname -m)-unknown-linux-musl" main.fsh -o app

# Alpine's root is the musl sysroot: musl's headers and libc, and gcc's crt files and libgcc.
FROM alpine:3 AS musl
RUN apk add --no-cache musl-dev gcc linux-headers openssl-dev openssl-libs-static zlib-dev zlib-static

# The release fishc for Linux links glibc, so the builder is Debian; trixie's clang is 19, and fishc
# needs 15 or newer.
FROM debian:trixie-slim
ARG FISHC_VERSION=0.1.4
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl clang lld libc6-dev libssl-dev zlib1g-dev \
 && rm -rf /var/lib/apt/lists/*
COPY --from=musl /lib /opt/musl/lib
COPY --from=musl /usr /opt/musl/usr
ENV FISH_SYSROOT=/opt/musl
# install.sh downloads the release, checks its sha256 and builds a hello world with clang.
COPY install.sh /tmp/install.sh
RUN FISHC_HOME=/opt/fishc FISHC_BIN_DIR=/usr/local/bin FISHC_NO_MODIFY_PATH=1 sh /tmp/install.sh \
 && rm /tmp/install.sh
WORKDIR /src

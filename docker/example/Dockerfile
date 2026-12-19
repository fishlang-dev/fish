# A Fish HTTP service built static over musl in the fishc builder and shipped in an image holding
# only its binary. Build the builder first (docker/builder.Dockerfile), then from this directory:
#   docker build -t fish-server .
#   docker run --rm -p 8080:8080 fish-server
ARG BUILDER=fishc-builder
FROM ${BUILDER} AS build
COPY server.fsh .
RUN mkdir /out && fishc build --release --static --target "$(uname -m)-unknown-linux-musl" server.fsh -o /out/server

FROM scratch
COPY --from=build /out/server /server
USER 65532:65532
EXPOSE 8080
ENTRYPOINT ["/server"]

# Atrium Gateway + the Atrium web app, in one image.
#
#   docker build -t atrium .
#   docker buildx build --platform linux/amd64,linux/arm64 -t atrium .
#
# Stage 1 runs on the build machine's own platform: the web build is
# platform-independent, and the gateway is cross-compiled for the target.

ARG FLUTTER_IMAGE=ghcr.io/cirruslabs/flutter:3.41.9
# Set by BuildKit; the default keeps the legacy builder working.
ARG BUILDPLATFORM=linux/amd64

FROM --platform=$BUILDPLATFORM ${FLUTTER_IMAGE} AS build
ARG TARGETARCH
# GPL: Settings > About links here. Point it at the source of what you deploy.
ARG ATRIUM_SOURCE_URL=https://github.com/SohamDarekar/Atrium
WORKDIR /src
COPY . .
RUN flutter pub get \
 && dart run tool/build_all.dart
# --no-web-resources-cdn bundles CanvasKit, so nothing is fetched from a
# CDN at runtime (the CSP would block it anyway).
RUN cd app && flutter build web --release --no-web-resources-cdn \
      --dart-define=ATRIUM_SOURCE_URL="$ATRIUM_SOURCE_URL"
RUN case "${TARGETARCH:-amd64}" in \
      amd64) arch=x64 ;; arm64) arch=arm64 ;; *) echo "unsupported $TARGETARCH"; exit 1 ;; \
    esac \
 && mkdir -p /out/data \
 && dart compile exe gateway/bin/atrium_gateway.dart \
      --target-os=linux --target-arch="$arch" -o /out/atrium-gateway

# glibc, CA certificates, no shell; runs as uid 65532.
FROM gcr.io/distroless/cc-debian12:nonroot
COPY --from=build /out/atrium-gateway /app/atrium-gateway
COPY --from=build /src/app/build/web /app/web
COPY --from=build --chown=65532:65532 /out/data /data
ENV ATRIUM_WEB_ROOT=/app/web \
    ATRIUM_DATA_DIR=/data \
    PORT=8080
VOLUME /data
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=5s --retries=3 \
  CMD ["/app/atrium-gateway", "--healthcheck"]
ENTRYPOINT ["/app/atrium-gateway"]

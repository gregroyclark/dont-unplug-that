FROM eclipse-temurin:17.0.17_10-jdk@sha256:710bbe5d41a4c48ecd1e8d5be5f05d49132a102ab70961006d0675ed8b387d86
# Root only creates empty directories. Every download and dependency execution
# below runs as the unprivileged verification user, with no application source.
RUN mkdir -p /opt/gradle /opt/dependencies /opt/gradle-cache /opt/checks && chown -R 1000:1000 /opt/gradle /opt/dependencies /opt/gradle-cache /opt/checks
USER 1000:1000
ENV GRADLE_USER_HOME=/opt/gradle-cache
COPY --chown=1000:1000 verification/download-kotlin-dependencies.sh /opt/download-dependencies.sh
RUN bash /opt/download-dependencies.sh
WORKDIR /opt/checks
COPY --chown=1000:1000 verification/kotlin/ ./
ARG TARGETARCH
RUN --mount=type=cache,id=dut-verification-gradle-9.3.1-kotlin-2.4.0-${TARGETARCH},target=/tmp/dependency-cache,uid=1000,gid=1000,sharing=locked \
    mkdir -p src/main/kotlin && mv DependencySeed.kt src/main/kotlin/ && \
    GRADLE_USER_HOME=/tmp/dependency-cache /opt/gradle/bin/gradle --no-daemon --console=plain --dependency-verification=strict classes cacheRuntime && \
    cp -a /tmp/dependency-cache/. /opt/gradle-cache/ && rm -rf src build .gradle .kotlin

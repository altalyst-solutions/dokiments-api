# syntax=docker/dockerfile:1

# Dokiments API container image.
#
#   docker build -t dokiments-api .
#
# Optional build arguments. CI passes them, because there is no .git directory inside
# the build context to read them from:
#   --build-arg APP_VERSION=1.4.0 --build-arg GIT_COMMIT=$(git rev-parse --short=12 HEAD)
#
# On a network with a TLS-inspecting proxy, hand the proxy's root CA certificate (PEM) to
# the build stage as a secret. It is only used while Gradle downloads dependencies and
# never ends up in an image layer:
#   --secret id=extra_ca,src=/path/to/proxy-root-ca.pem

# The JDK (build) and JRE (runtime) tags are written out in full rather than through a
# shared ARG, because Dependabot can only update tags it can read directly. Keep both on
# the same Java version.

# Stage 1, build: compile and package the Spring Boot jar.
FROM eclipse-temurin:25.0.5.1_2-jdk-noble AS build
WORKDIR /workspace

# Runs a command with the optional `extra_ca` secret (a proxy's root certificate) added to a throwaway truststore.
# The certificate is only ever read from the secret mount, so it never ends up in an image layer.
COPY --chmod=755 <<'EOF' /usr/local/bin/with-extra-ca
#!/bin/sh
set -eu
if [ -s /run/secrets/extra_ca ]; then
    cp "$JAVA_HOME/lib/security/cacerts" /tmp/truststore
    keytool -importcert -noprompt -alias extra-ca -file /run/secrets/extra_ca \
        -keystore /tmp/truststore -storepass changeit >/dev/null
    export JAVA_TOOL_OPTIONS="-Djavax.net.ssl.trustStore=/tmp/truststore -Djavax.net.ssl.trustStorePassword=changeit"
fi
exec "$@"
EOF

# The build definition first, and the Gradle distribution and every dependency downloaded from it alone, in a layer of
# their own. That layer is reused, by a local build and by CI's build cache alike, until the build definition changes,
# so a change to the code only compiles it.
COPY gradlew settings.gradle.kts build.gradle.kts gradle.properties ./
COPY gradle ./gradle
RUN --mount=type=secret,id=extra_ca,required=false \
    with-extra-ca ./gradlew downloadDependencies --no-daemon --no-configuration-cache --console=plain

COPY src/main ./src/main

ARG APP_VERSION=""
ARG GIT_COMMIT=""

# Tests don't run here: CI runs them alongside building the image. Everything needed is in the layer above, so this
# step doesn't download anything.
RUN --mount=type=secret,id=extra_ca,required=false \
    with-extra-ca ./gradlew bootJar --no-daemon --no-configuration-cache --console=plain \
        -PappVersion="${APP_VERSION}" -PgitCommit="${GIT_COMMIT}" \
    && cp build/libs/dokiments-api-*.jar /workspace/app.jar

# Split the jar into layers ordered from least to most frequently changing (dependencies,
# loader, snapshot dependencies, application), so a code change only rebuilds and
# re-pushes the small application layer.
RUN java -Djarmode=tools -jar app.jar extract --layers --launcher --destination /workspace/extracted

# Stage 2, runtime: JRE only, non-root, no build tools.
FROM eclipse-temurin:25.0.5.1_2-jre-noble AS runtime

ARG APP_VERSION=""
ARG GIT_COMMIT=""
LABEL org.opencontainers.image.title="dokiments-api" \
      org.opencontainers.image.description="Dokiments backend API" \
      org.opencontainers.image.source="https://github.com/altalyst-solutions/dokiments-api" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.revision="${GIT_COMMIT}"

# Install the Ubuntu security updates published since the base image was built. The
# Temurin images are only rebuilt every few weeks, so without this the image ships OS
# packages with known, already-fixed vulnerabilities. Only the runtime stage needs it: the
# build stage is never shipped. The package lists are removed afterwards to keep the image
# small.
#
# Docker caches this step like any other, so it would keep the updates from the first build
# forever. CI passes today's date as SECURITY_UPDATES_DATE: a new value invalidates the
# cache, so the updates are fetched again at most once a day. Local builds leave it empty.
ARG SECURITY_UPDATES_DATE=""
RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get upgrade -y --no-install-recommends \
    && rm -rf /var/lib/apt/lists/*

RUN groupadd --system --gid 10001 app \
    && useradd --system --uid 10001 --gid app --no-create-home --shell /usr/sbin/nologin app

WORKDIR /app
COPY --from=build --chown=app:app /workspace/extracted/dependencies/ ./
COPY --from=build --chown=app:app /workspace/extracted/spring-boot-loader/ ./
COPY --from=build --chown=app:app /workspace/extracted/snapshot-dependencies/ ./
COPY --from=build --chown=app:app /workspace/extracted/application/ ./

USER app

# Production by default. Platforms inject everything else (REDIS_URL, ...) as environment
# variables.
ENV SPRING_PROFILES_ACTIVE=prod \
    PORT=8080
EXPOSE 8080

# Used by Docker and Compose. Cloud Run ignores HEALTHCHECK and probes /actuator/health/*
# itself. It uses plain bash (/dev/tcp) because the JRE image has no curl, and adding a
# package only for this would add attack surface.
HEALTHCHECK --interval=15s --timeout=3s --start-period=30s --retries=3 \
    CMD ["bash", "-c", "exec 3<>/dev/tcp/127.0.0.1/${PORT} && printf 'GET /actuator/health/liveness HTTP/1.0\\r\\nHost: localhost\\r\\n\\r\\n' >&3 && grep -q '\"UP\"' <&3"]

# Exec form: the JVM is PID 1 and receives SIGTERM directly, so graceful shutdown works.
# MaxRAMPercentage sizes the heap from the container's memory limit, not the host's.
# ExitOnOutOfMemoryError crashes the JVM so the platform restarts it, instead of letting
# it limp on. Extra JVM flags can be passed at runtime with JAVA_TOOL_OPTIONS.
ENTRYPOINT ["java", "-XX:MaxRAMPercentage=75.0", "-XX:+ExitOnOutOfMemoryError", "org.springframework.boot.loader.launch.JarLauncher"]

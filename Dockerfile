# Build stage: compile with Gleam on the Erlang/OTP toolchain.
FROM ghcr.io/gleam-lang/gleam:v1.19.2-erlang-alpine AS build

WORKDIR /app

# Dependencies first so they cache across source changes.
# gcc/musl-dev: the esqlite NIF (SQLite) compiles C during `gleam deps download`.
RUN apk add --no-cache gcc musl-dev make
COPY gleam.toml manifest.toml ./
RUN gleam deps download

COPY src ./src
COPY test ./test
RUN gleam test
RUN gleam export erlang-shipment

# Runtime stage: OTP only, no build tooling.
FROM erlang:29-alpine

# CA certificates for the HTTPS calls to the translation provider.
RUN apk add --no-cache ca-certificates

RUN addgroup -S app && adduser -S app -G app \
    && mkdir -p /data && chown app:app /data

WORKDIR /app
COPY --from=build --chown=app:app /app/build/erlang-shipment ./shipment

USER app

ENV PORT=8080 \
    DATABASE=/data/trilingual.db

VOLUME ["/data"]
EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s \
    CMD wget -qO /dev/null http://127.0.0.1:"${PORT}"/ || exit 1

ENTRYPOINT ["/app/shipment/entrypoint.sh"]
CMD ["run"]

# =============================================================================
# You IAM — Dockerfile (multi-stage, production)
#
# Builds an Elixir release containing only the compiled binary, ERTS,
# and runtime config — no source code leaks into the final image.
#
# Usage (pre-built image):
#   docker pull ghcr.io/mandax/you:latest
#
#   docker run -d \
#     -e DATABASE_PATH=/data/you/prod.db \
#     -e SECRET_KEY_BASE=$(mix phx.gen.secret) \
#     -e PHX_HOST=you.example.com \
#     -v you-data:/data/you \
#     -p 4000:4000 \
#     ghcr.io/mandax/you:latest
#
# Or build from source:
#   docker build -t you:latest .
#
#   # Run migrations
#   docker exec <container> bin/migrate
#
#   # Bootstrap admin
#   docker exec <container> bin/you eval 'You.Release.bootstrap_admin("admin@example.com", "password")'
# =============================================================================

# ---- Build stage ----
FROM hexpm/elixir:1.19.5-erlang-28.5.0.1-alpine-3.21.7 AS builder

# build-base/git for native deps. The tailwind and esbuild hex packages
# download their own standalone binaries, so the image needs no Node.
RUN apk add --no-cache build-base git

WORKDIR /app

# Install Hex + Rebar (cached)
RUN mix local.hex --force && mix local.rebar --force

# Fetch dependencies (cached by mix.exs/mix.lock checksum)
COPY mix.exs mix.lock ./
RUN mix deps.get --only prod

# Copy the compile-time config before the deps compile, so a change to the
# application code does not compile the deps or download the asset tools again.
COPY config/config.exs config/prod.exs config/tailwind.sha256 config/
RUN MIX_ENV=prod mix deps.compile

# Download the tailwind and esbuild binaries (cached with the deps). Then stop
# the build when the Tailwind binary does not match a hash in
# config/tailwind.sha256: the download has no other integrity check.
RUN MIX_ENV=prod mix assets.setup
RUN grep "  $(ls _build/tailwind-*)\$" config/tailwind.sha256 > /tmp/tailwind.sha256 && \
  sha256sum -c /tmp/tailwind.sha256

# Copy the rest of the application
COPY assets assets
COPY lib lib
COPY priv priv
COPY config config
COPY rel rel

# Build assets in the image (compile → tailwind → esbuild → digest), so the
# CSS/JS bundles are produced here rather than committed. Then cut the release.
RUN MIX_ENV=prod mix assets.deploy
RUN MIX_ENV=prod mix release

# ---- Runtime stage ----
FROM alpine:3.21.7 AS runtime

# Runtime dependencies: SQLite (backup/restore), libstdc++ (ERTS), ncurses, bash, openssl
RUN apk add --no-cache \
  bash \
  libstdc++ \
  ncurses-libs \
  sqlite \
  openssl \
  curl \
  ca-certificates

# Create non-root user (UID 10001 to avoid conflicts with host UIDs)
RUN addgroup -g 10001 you && \
    adduser -D -u 10001 -G you you

# Create data and log directories with world-writable perms
# (these are typically volume mounts; 777 ensures any UID can write)
RUN mkdir -p /data/you /var/log/you && \
    chmod 777 /data/you /var/log/you

# Copy only the release artifact — no source code
COPY --from=builder /app/_build/prod/rel/you /app
RUN chown -R you:you /app

WORKDIR /app

EXPOSE 4000

ENV PORT=4000
ENV PHX_SERVER=true

HEALTHCHECK --interval=30s --timeout=10s --start-period=40s --retries=3 \
    CMD pgrep -f "beam.smp" > /dev/null || exit 1

USER you

ENTRYPOINT ["/app/bin/you"]
CMD ["start"]

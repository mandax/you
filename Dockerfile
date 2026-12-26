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
#     -v you-logs:/var/log/you \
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
# The two images have the same Alpine release, so the NIFs and the Erlang VM
# run on the musl and OpenSSL that they were built with. Update both together.
FROM hexpm/elixir:1.19.7-erlang-28.5.0.11-alpine-3.24.4@sha256:ca6bae4f678926d9c326c479081046124024c040795ca5bfe2cc5003a540ba35 AS builder

# build-base/git for native deps. The tailwind and esbuild hex packages
# download their own standalone binaries, so the image needs no Node.
RUN apk add --no-cache build-base git

WORKDIR /app
ENV MIX_ENV=prod

# Install Hex + Rebar (cached)
RUN mix local.hex --force && mix local.rebar --force

# Fetch dependencies (cached by mix.exs/mix.lock checksum)
COPY mix.exs mix.lock ./
RUN mix deps.get --only prod

# Copy the compile-time config before the deps compile, so a change to the
# application code does not compile the deps or download the asset tools again.
COPY config/config.exs config/prod.exs config/tailwind.sha256 config/
RUN mix deps.compile

# Download the tailwind and esbuild binaries (cached with the deps). Then stop
# the build when the Tailwind binary does not match a hash in
# config/tailwind.sha256: the download has no other integrity check.
RUN mix assets.setup
RUN grep "  $(ls _build/tailwind-*)\$" config/tailwind.sha256 > /tmp/tailwind.sha256 && \
  sha256sum -c /tmp/tailwind.sha256

COPY priv priv
COPY lib lib
RUN mix compile

# Build assets in the image (compile → tailwind → esbuild → digest), so the
# CSS/JS bundles are produced here rather than committed.
COPY assets assets
RUN mix assets.deploy

# Only the release reads these files, so a change to them compiles nothing.
# The image is public, so it does not keep the cookie of the build:
# rel/env.sh.eex always sets a cookie before the release looks for that file.
COPY config/runtime.exs config/
COPY rel rel
RUN mix release && rm _build/prod/rel/you/releases/COOKIE

# ---- Runtime stage ----
FROM alpine:3.24.4@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf AS runtime

# libstdc++, ncurses-libs and libcrypto3: the Erlang VM. sqlite: the backup
# command of docs/quickstart.md. curl: the health checks. `apk upgrade` gets
# the fixes that are newer than the pinned base image.
#
# The folders of the volumes belong to UID 10001, and a new named volume copies
# that owner.
RUN apk upgrade --no-cache && \
  apk add --no-cache \
    ca-certificates \
    curl \
    libcrypto3 \
    libstdc++ \
    ncurses-libs \
    sqlite && \
  addgroup -g 10001 you && \
  adduser -D -u 10001 -G you you && \
  install -d -o you -g you -m 0750 /data/you /var/log/you

WORKDIR /app

# Copy only the release artifact — no source code. Root owns it, so the app
# cannot change its own code.
COPY --from=builder /app/_build/prod/rel/you ./

ENV PORT=4000 \
    PHX_SERVER=true \
    RELEASE_TMP=/tmp \
    ERL_CRASH_DUMP=/tmp/erl_crash.dump

USER 10001:10001

EXPOSE 4000

HEALTHCHECK --interval=30s --timeout=10s --start-period=40s --retries=3 \
  CMD curl -fsS -o /dev/null "http://localhost:${PORT}/" || exit 1

ENTRYPOINT ["/app/bin/you"]
CMD ["start"]

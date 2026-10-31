# syntax=docker/dockerfile:1
# ReviewRelay (Elixir/Phoenix) – multi-stage build. Runtime image: Debian slim, runs as an unprivileged user.
ARG BUILDER_IMAGE=hexpm/elixir:1.19.2-erlang-28.1.1-debian-bookworm-20251020-slim
ARG RUNNER_IMAGE=debian:bookworm-20251020-slim

FROM ${BUILDER_IMAGE} AS build
RUN apt-get update -y && apt-get install -y --no-install-recommends build-essential git ca-certificates \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /app
ENV MIX_ENV=prod
RUN mix local.hex --force && mix local.rebar --force

COPY mix.exs mix.lock ./
RUN mix deps.get --only prod
COPY config/config.exs config/prod.exs config/
RUN mix deps.compile

COPY priv priv
COPY lib lib
COPY assets assets
RUN mix compile
RUN mix assets.setup && mix assets.deploy
COPY config/runtime.exs config/
COPY rel rel
RUN mix release

FROM ${RUNNER_IMAGE} AS runtime
RUN apt-get update -y \
    && apt-get install -y --no-install-recommends libstdc++6 openssl libncurses6 locales ca-certificates curl \
    && rm -rf /var/lib/apt/lists/* \
    && sed -i '/en_US.UTF-8/s/^# //g' /etc/locale.gen && locale-gen \
    && groupadd --system --gid 10001 reviewrelay \
    && useradd --system --uid 10001 --gid reviewrelay --home /app --shell /usr/sbin/nologin reviewrelay \
    && mkdir -p /data && chown reviewrelay:reviewrelay /data && chmod 700 /data
ENV LANG=en_US.UTF-8 LANGUAGE=en_US:en LC_ALL=en_US.UTF-8 \
    MIX_ENV=prod PORT=3100 REVIEWRELAY_DATA_DIR=/data HOME=/app \
    RELEASE_DISTRIBUTION=none
WORKDIR /app
COPY --from=build --chown=reviewrelay:reviewrelay /app/_build/prod/rel/reviewrelay ./
USER reviewrelay
VOLUME ["/data"]
EXPOSE 3100
HEALTHCHECK --interval=30s --timeout=5s --start-period=40s --retries=3 \
  CMD curl -fsS http://127.0.0.1:3100/api/health || exit 1
CMD ["/app/bin/server"]

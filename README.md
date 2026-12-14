# fpixel-infra

Multi-architecture Docker Compose infrastructure for **FPixel v3**, designed to run identically on:
- **Apple Silicon (`linux/arm64`)** — local development (e.g. M4 MacBook Air)
- **x86_64 (`linux/amd64`)** — production 16 GB VPS

## Architecture

- **Images**: Official multi-arch images (`mariadb:11.4`, `redis:7.4-alpine`) without a hardcoded `platform:` pin, so Docker automatically resolves the native host architecture.
- **Network**: Isolated bridge network `fpixel_net`. Host port bindings are restricted to `127.0.0.1` so database and cache ports are never exposed on public VPS interfaces.
- **Memory Limits**: Hard container caps via `mem_limit` (`2g` default for MariaDB with `1G` InnoDB buffer pool; `512m` default for Redis with `384mb` `maxmemory` headroom).
- **Persistence & Healthchecks**: Named volumes (`fpixel_mariadb_data`, `fpixel_redis_data`) and native healthchecks for MariaDB (`healthcheck.sh`) and Redis (`redis-cli ping`).

## Quickstart

1. Create your local environment file and replace all placeholder passwords:
   ```bash
   cp .env.example .env
   ```

2. Validate the Compose configuration:
   ```bash
   docker compose config
   ```

3. Start the core data services:
   ```bash
   docker compose up -d
   ```

4. Verify container health:
   ```bash
   docker compose ps
   ```

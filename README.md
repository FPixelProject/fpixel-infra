# fpixel-infra

Multi-architecture Docker Compose infrastructure for **FPixel v3**, designed to run identically on:
- **Apple Silicon (`linux/arm64`)** — local development (e.g. M4 MacBook Air)
- **x86_64 (`linux/amd64`)** — production 16 GB VPS

## Architecture & 16 GB VPS RAM Budget

All core services run on the isolated bridge network `fpixel_net` with explicit `mem_limit` caps and native healthchecks:

| Service | Container | Default `mem_limit` | Ports |
| :--- | :--- | :--- | :--- |
| `mariadb` | `fpixel-mariadb` | `2g` (`1G` InnoDB buffer) | `127.0.0.1:3306` |
| `redis` | `fpixel-redis` | `512m` (`384mb` `maxmemory`) | `127.0.0.1:6379` |
| `platform-core` | `fpixel-platform-core` | `512m` | `127.0.0.1:3000` |
| `velocity` | `fpixel-velocity` | `768m` (`512M` JVM heap) | `25565/tcp`, `19132/udp` |

Total core stack cap is **~3.75 GB**, leaving ~12 GB headroom on the 16 GB VPS for the Paper 26.3 v2 backend and future v3 game servers. MariaDB, Redis, and `platform-core` bind strictly to `127.0.0.1`.

## Local Quickstart

```bash
cp .env.example .env
# Replace all change_me_ secrets in .env
docker compose config
docker compose up -d
docker compose ps
```

---

## Local Offline Dev Stack (Vakantie / No-Internet Mode)

Om lokaal te ontwikkelen en echt in te loggen vanuit `fpixel-launcher` (`npm run tauri:dev`) zonder afhankelijkheid van de Fontys VPS:

```bash
cp .env.local.example .env.local
docker compose -f docker-compose.local.yml --env-file .env.local up -d --build
node scripts/seed-local.mjs --env-file .env.local
```

De seed maakt idempotent het `Jay_V0` (`OWNER`, `9.730` coins) account aan met Argon2id-wachtwoord uit `.env.local` plus twee voorbeeld Cloud Worlds (`Jay's Survival Base` en `Void Arena`).
- `platform-core`: `http://127.0.0.1:3000`
- `server-engine`: `ws://127.0.0.1:3001/ws` (`--max-old-space-size=384`)

---

## Fontys VPS Staging Stack

Voor de gedeelde Fontys/Educloud VPS gebruiken we een geïsoleerde staging-compose met persistente volumes (`staging_mariadb_data`, `staging_redis_data`, `staging_cloud_worlds`) en een strak geheugenbudget (~`2.25 GB` totaal):

```bash
cp .env.staging.example .env.staging
# Vul STAGING_SSH_HOST (nooit fpixel.nl!) en sterke staging secrets in
./scripts/deploy-staging.sh --check-only
./scripts/deploy-staging.sh --pull
```

`scripts/deploy-staging.sh` bevat een harde beveiligingscheck die direct weigert uit te rollen als `STAGING_SSH_HOST` naar `fpixel.nl` of `85.215.230.22` wijst (productie blijft onaangeraakt tot na Sprint 10).

---

## Livegang Stappenplan: v2 → v3 op de 16 GB VPS

### 1. Repositories side-by-side klonen
Zorg dat alle vier de repositories onder dezelfde hoofdmap staan (bijv. `/srv/fpixel/`):
```bash
mkdir -p /srv/fpixel && cd /srv/fpixel
git clone git@github.com:FPixelProject/fpixel-infra.git
git clone git@github.com:FPixelProject/fpixel-contracts.git
git clone git@github.com:FPixelProject/fpixel-platform-core.git
git clone git@github.com:FPixelProject/fpixel-proxy.git
```

### 2. Productie-secrets configureren (`.env`)
```bash
cd /srv/fpixel/fpixel-infra
cp .env.example .env
chmod 600 .env
```
Genereer sterke willekeurige waarden (`openssl rand -hex 32`) voor:
- `MARIADB_ROOT_PASSWORD`, `MARIADB_PASSWORD`, `REDIS_PASSWORD`
- `JWT_SECRET` (minimaal 32 tekens)
- `INTERNAL_V2_API_KEY` (gedeeld tussen `platform-core` en `velocity`)
- `VELOCITY_FORWARDING_SECRET`
- `YGGDRASIL_PRIVATE_KEY_PEM` (persistente RSA-2048 private key met `\n`-newlines zodat sessie-signatures stabiel blijven bij herstarts)
- Controleer `PAPER_V2_HOST` / `PAPER_V2_PORT` (standaard `host.docker.internal:25566`) en `QUARANTINE_HOST` / `QUARANTINE_PORT` (`host.docker.internal:25567`).

### 3. Stack uitrollen & health controleren
```bash
./scripts/deploy-vps.sh
```
Dit script valideert `.env` en `docker compose config`, bouwt de multi-arch images (`amd64` op VPS), start `mariadb`, `redis`, `platform-core` (die automatisch SQL-migraties `001`–`004` uitvoert) en `velocity`, en wacht tot alle 4 containers `healthy` zijn en `http://127.0.0.1:3000/health` `200 OK` teruggeeft.

### 4. Paper 26.3 v2-server koppelen aan Velocity & Floodgate
1. **Verwijder `Geyser-Spigot.jar`** van Paper 26.3 (Geyser draait voortaan op `fpixel-velocity`); laat **`floodgate-spigot.jar`** op Paper staan en zet `username-prefix: ""` in Paper's `plugins/floodgate/config.yml`.
2. **Deel Velocity `forwarding.secret`** in Paper `config/paper-global.yml`:
   ```yaml
   proxies:
     velocity:
       enabled: true
       online-mode: false
       secret: "<exact dezelfde waarde als VELOCITY_FORWARDING_SECRET in .env>"
   ```
   Zet `online-mode=false` in Paper's `server.properties` en beperk poort `25566` via firewall (`ufw`) tot `127.0.0.1` / Docker-bridge zodat niemand Velocity kan omzeilen.
3. **Kopieer Floodgate `key.pem`** vanuit het proxy-volume naar Paper 26.3:
   ```bash
   docker cp fpixel-velocity:/server/data/floodgate-key.pem /pad/naar/paper/plugins/floodgate/key.pem
   ```
   Herstart daarna Paper 26.3.

### 5. End-to-End `/register`, `/login` & `/claim` verificatie
1. Verbind met een Java- én een Bedrock-client naar `<vps-ip>:25565` (Java) en `<vps-ip>:19132` (Bedrock).
2. Verifieer dat chat, server-transfers en `/claim` geblokkeerd zijn zolang je in de lobby-quarantaine zit.
3. Voer `/register <email> <wachtwoord>` (of `/login <wachtwoord>`) uit; verifieer dat je wordt doorgelaten naar `v2-paper` en zonder `[Java]`/`[Bedrock]` of `.`-prefix in chat en tablist verschijnt.
4. Voer `/claim` uit en controleer in MariaDB of `linked_clients` is bijgewerkt:
   ```bash
   docker compose exec mariadb mariadb -u"${MARIADB_USER}" -p"${MARIADB_PASSWORD}" "${MARIADB_DATABASE}" \
     -e "SELECT fpixel_uuid, client_type, legacy_uuid, external_username FROM linked_clients;"
   ```

### 6. Verliesvrije v2 Data- & NBT-Migratie draaien (`migrate:v2`)
Draai vanuit `fpixel-platform-core` (of met dezelfde `.env` DB-variabelen) eerst altijd een **dry-run**:
```bash
cd /srv/fpixel/fpixel-platform-core
npm run migrate:v2 -- --source /pad/naar/Fpixel2 --dry-run
```
Controleer de gedetecteerde en ongeclaimde profielen, en voer daarna de echte, idempotente migratie uit naar `player_profiles_v3`, `player_inventories_v3` en `migration_vault_items`:
```bash
npm run migrate:v2 -- --source /pad/naar/Fpixel2
```

### 7. Automatische Dagelijkse Backups (Cron)
Plan een dagelijkse gecomprimeerde `mariadb-dump` met rotatie (standaard 14 dagen):
```cron
0 4 * * * /srv/fpixel/fpixel-infra/scripts/backup-db.sh >> /var/log/fpixel-backup.log 2>&1
```
Handmatig testen kan direct met:
```bash
./scripts/backup-db.sh
```

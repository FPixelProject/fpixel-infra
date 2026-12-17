#!/usr/bin/env node
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const infraDir = path.resolve(__dirname, "..");

function parseEnvFile(filePath) {
  if (!fs.existsSync(filePath)) return {};
  const result = {};
  const content = fs.readFileSync(filePath, "utf8");
  for (const rawLine of content.split(/\r?\n/)) {
    const line = rawLine.trim();
    if (!line || line.startsWith("#")) continue;
    const eqIdx = line.indexOf("=");
    if (eqIdx === -1) continue;
    const key = line.slice(0, eqIdx).trim();
    let val = line.slice(eqIdx + 1).trim();
    if ((val.startsWith('"') && val.endsWith('"')) || (val.startsWith("'") && val.endsWith("'"))) {
      val = val.slice(1, -1);
    }
    result[key] = val;
  }
  return result;
}

const explicitEnvArgIdx = process.argv.indexOf("--env-file");
const envFile =
  explicitEnvArgIdx !== -1 && process.argv[explicitEnvArgIdx + 1]
    ? path.resolve(process.cwd(), process.argv[explicitEnvArgIdx + 1])
    : fs.existsSync(path.join(infraDir, ".env.local"))
      ? path.join(infraDir, ".env.local")
      : path.join(infraDir, ".env.local.example");

const envFromFile = parseEnvFile(envFile);
const env = { ...envFromFile, ...process.env };

const platformPort = env.PLATFORM_CORE_PORT || "3000";
const enginePort = env.SERVER_ENGINE_PORT || "3001";
const platformBaseUrl = `http://127.0.0.1:${platformPort}`;
const engineBaseUrl = `http://127.0.0.1:${enginePort}`;

const dbName = env.MARIADB_DATABASE || "fpixel_core";
const dbUser = env.MARIADB_USER || "fpixel";
const dbPassword = env.MARIADB_PASSWORD || "fpixel_local_dev_db_pass";

const seedUsername = env.LOCAL_SEED_USERNAME || "Jay_V0";
const seedEmail = (env.LOCAL_SEED_EMAIL || "jay@fpixel.local").toLowerCase();
const seedPassword = env.LOCAL_SEED_PASSWORD || "FPixelLocalDev2026!";
const seedRank = (env.LOCAL_SEED_RANK || "OWNER").toUpperCase();
const seedCoins = Number.parseInt(env.LOCAL_SEED_COINS || "9730", 10) || 9730;

function sqlEscape(value) {
  return String(value).replace(/\\/g, "\\\\").replace(/'/g, "''");
}

function runMariaDbSql(sql) {
  const composeArgs = [
    "compose",
    "--project-directory",
    infraDir,
    "-f",
    path.join(infraDir, "docker-compose.local.yml"),
    "--env-file",
    envFile,
    "exec",
    "-T",
    "mariadb",
    "mariadb",
    `-u${dbUser}`,
    `-p${dbPassword}`,
    "-N",
    "-B",
    dbName,
  ];
  return execFileSync("docker", composeArgs, {
    input: sql,
    encoding: "utf8",
    stdio: ["pipe", "pipe", "pipe"],
  }).trim();
}

async function waitForHealth(url, label, timeoutMs = 60_000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    try {
      const res = await fetch(url);
      if (res.ok) {
        return;
      }
    } catch {
      // retry until deadline
    }
    await new Promise((r) => setTimeout(r, 1500));
  }
  throw new Error(`Timed out waiting for ${label} at ${url}`);
}

async function ensureSeedAccount() {
  const regRes = await fetch(`${platformBaseUrl}/auth/register`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      username: seedUsername,
      email: seedEmail,
      password: seedPassword,
      device_id: "local-dev-seeder",
      os: "macos",
    }),
  });

  if (regRes.status === 201) {
    const data = await regRes.json();
    console.log(`Created account '${seedUsername}' (${data.account.fpixel_uuid})`);
    return data.account.fpixel_uuid;
  }

  if (regRes.status === 409) {
    const loginRes = await fetch(`${platformBaseUrl}/auth/login`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        identifier: seedUsername,
        password: seedPassword,
        device_id: "local-dev-seeder",
        os: "macos",
      }),
    });

    if (loginRes.ok) {
      const data = await loginRes.json();
      console.log(`Account '${seedUsername}' already exists (${data.account.fpixel_uuid})`);
      return data.account.fpixel_uuid;
    }

    const existingUuid = runMariaDbSql(
      `SELECT fpixel_uuid FROM fpixel_accounts WHERE LOWER(username) = LOWER('${sqlEscape(seedUsername)}') OR LOWER(email) = LOWER('${sqlEscape(seedEmail)}') LIMIT 1;`,
    );
    if (existingUuid) {
      console.log(`Found existing account '${seedUsername}' (${existingUuid}) via MariaDB`);
      return existingUuid;
    }
  }

  const body = await regRes.text();
  throw new Error(`Failed to register/fetch seed account (${regRes.status}): ${body}`);
}

async function main() {
  console.log(`Using env file: ${envFile}`);
  console.log(`Waiting for local platform-core (${platformBaseUrl}) and server-engine (${engineBaseUrl})...`);
  await waitForHealth(`${platformBaseUrl}/health`, "platform-core");
  await waitForHealth(`${engineBaseUrl}/health`, "server-engine");

  const fpixelUuid = await ensureSeedAccount();

  const statsJson = JSON.stringify({
    bedwars: { wins: 12, kills: 48, deaths: 19 },
    tntrun: { wins: 7, games_played: 21 },
    sumo: { wins: 15, losses: 5 },
    murder_mystery: { wins: 4 },
    prop_hunt: { wins: 3 },
  });

  const survivalMembersJson = JSON.stringify([
    { fpixel_uuid: fpixelUuid, role: "owner" },
  ]);
  const arenaMembersJson = JSON.stringify([
    { fpixel_uuid: fpixelUuid, role: "owner" },
  ]);

  const sql = `
INSERT INTO player_profiles_v3 (
  fpixel_uuid, rank_id, rank_weight, coins, level, experience, stats_json, source_checksum
) VALUES (
  '${sqlEscape(fpixelUuid)}',
  '${sqlEscape(seedRank)}',
  100,
  ${seedCoins},
  42,
  1337,
  '${sqlEscape(statsJson)}',
  SHA2('fpixel-local-dev-seed', 256)
)
ON DUPLICATE KEY UPDATE
  rank_id = VALUES(rank_id),
  rank_weight = GREATEST(rank_weight, VALUES(rank_weight)),
  coins = GREATEST(coins, VALUES(coins));

INSERT INTO cloud_worlds (
  world_id, owner_fpixel_uuid, name, description, template_id, state, max_players, idle_sleep_seconds, members_json, storage_size_bytes
) VALUES
(
  '11111111-1111-4111-8111-111111111101',
  '${sqlEscape(fpixelUuid)}',
  'Jay''s Survival Base',
  'Local dev starter survival world',
  'survival_base',
  'sleeping',
  8,
  300,
  '${sqlEscape(survivalMembersJson)}',
  44040192
),
(
  '11111111-1111-4111-8111-111111111102',
  '${sqlEscape(fpixelUuid)}',
  'Void Arena',
  'Local dev void duel sandbox',
  'void_arena',
  'sleeping',
  8,
  300,
  '${sqlEscape(arenaMembersJson)}',
  12582912
)
ON DUPLICATE KEY UPDATE
  owner_fpixel_uuid = VALUES(owner_fpixel_uuid),
  name = VALUES(name),
  template_id = VALUES(template_id),
  members_json = VALUES(members_json);
`;

  runMariaDbSql(sql);

  console.log("");
  console.log("Local offline dev seed complete!");
  console.log("--------------------------------");
  console.log(`Username : ${seedUsername}`);
  console.log(`Email    : ${seedEmail}`);
  console.log(`Password : ${seedPassword}`);
  console.log(`UUID     : ${fpixelUuid}`);
  console.log(`Rank     : ${seedRank}`);
  console.log(`Coins    : ${seedCoins}`);
  console.log("Worlds   : Jay's Survival Base (survival_base), Void Arena (void_arena)");
}

main().catch((err) => {
  console.error("ERROR:", err instanceof Error ? err.message : err);
  process.exit(1);
});

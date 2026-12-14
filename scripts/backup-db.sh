#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INFRA_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
ENV_FILE="${INFRA_DIR}/.env"

if [ ! -f "${ENV_FILE}" ]; then
  echo "ERROR: ${ENV_FILE} not found. Copy .env.example to .env first." >&2
  exit 1
fi

set -a
# shellcheck disable=SC1090
source "${ENV_FILE}"
set +a

BACKUP_DIR="${BACKUP_DIR:-${INFRA_DIR}/backups}"
if [[ "${BACKUP_DIR}" != /* ]]; then
  BACKUP_DIR="${INFRA_DIR}/${BACKUP_DIR#./}"
fi
RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-14}"
DB_NAME="${MARIADB_DATABASE:-fpixel_core}"
DB_USER="${MARIADB_USER:-fpixel}"
DB_PASS="${MARIADB_PASSWORD:?MARIADB_PASSWORD must be set in .env}"

mkdir -p "${BACKUP_DIR}"

TIMESTAMP="$(date -u +%Y%m%dT%H%M%SZ)"
OUT_FILE="${BACKUP_DIR}/${DB_NAME}_${TIMESTAMP}.sql.gz"
TMP_FILE="${OUT_FILE}.tmp"

echo "Creating compressed MariaDB backup for '${DB_NAME}'..."
docker compose --project-directory "${INFRA_DIR}" exec -T mariadb \
  mariadb-dump \
  --single-transaction \
  --routines \
  --triggers \
  --events \
  --quick \
  -u"${DB_USER}" \
  -p"${DB_PASS}" \
  "${DB_NAME}" \
  | gzip -9 > "${TMP_FILE}"

gzip -t "${TMP_FILE}"
mv "${TMP_FILE}" "${OUT_FILE}"
chmod 600 "${OUT_FILE}"

if command -v sha256sum >/dev/null 2>&1; then
  sha256sum "${OUT_FILE}" > "${OUT_FILE}.sha256"
elif command -v shasum >/dev/null 2>&1; then
  shasum -a 256 "${OUT_FILE}" > "${OUT_FILE}.sha256"
fi

echo "Backup saved: ${OUT_FILE}"

# Rotate backups older than RETENTION_DAYS
find "${BACKUP_DIR}" -maxdepth 1 -type f \( -name "*.sql.gz" -o -name "*.sql.gz.sha256" \) -mtime "+${RETENTION_DAYS}" -delete
echo "Rotation complete (kept last ${RETENTION_DAYS} days)."

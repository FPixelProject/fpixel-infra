#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INFRA_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
ROOT_DIR="$(cd "${INFRA_DIR}/.." && pwd)"
ENV_FILE="${INFRA_DIR}/.env"

PULL_REPOS=false
SKIP_BACKUP=false
WAIT_TIMEOUT=90

while [ $# -gt 0 ]; do
  case "$1" in
    --pull)
      PULL_REPOS=true
      ;;
    --skip-backup)
      SKIP_BACKUP=true
      ;;
    --timeout)
      shift
      WAIT_TIMEOUT="${1:-90}"
      ;;
    *)
      echo "Usage: $0 [--pull] [--skip-backup] [--timeout <seconds>]" >&2
      exit 1
      ;;
  esac
  shift
done

if [ ! -f "${ENV_FILE}" ]; then
  echo "ERROR: ${ENV_FILE} not found. Run: cp .env.example .env and configure secrets." >&2
  exit 1
fi

if grep -q "change_me_" "${ENV_FILE}"; then
  echo "ERROR: ${ENV_FILE} still contains placeholder 'change_me_' values. Replace all secrets before deploying." >&2
  exit 1
fi

set -a
# shellcheck disable=SC1090
source "${ENV_FILE}"
set +a

if [ "${PULL_REPOS}" = true ]; then
  for repo in fpixel-infra fpixel-contracts fpixel-platform-core fpixel-proxy; do
    if [ -d "${ROOT_DIR}/${repo}/.git" ]; then
      echo "Updating ${repo} (ff-only)..."
      git -C "${ROOT_DIR}/${repo}" pull --ff-only
    fi
  done
fi

# Take a pre-deploy database backup if MariaDB is already running
if [ "${SKIP_BACKUP}" = false ] && [ "$(docker inspect -f '{{.State.Running}}' fpixel-mariadb 2>/dev/null || echo false)" = "true" ]; then
  "${SCRIPT_DIR}/backup-db.sh"
fi

echo "Validating Docker Compose configuration..."
docker compose --project-directory "${INFRA_DIR}" config --quiet

echo "Building multi-arch images ($(uname -m))..."
docker compose --project-directory "${INFRA_DIR}" build

echo "Starting FPixel v3 stack..."
docker compose --project-directory "${INFRA_DIR}" up -d --remove-orphans

SERVICES=(fpixel-mariadb fpixel-redis fpixel-platform-core fpixel-velocity)
DEADLINE=$(( $(date +%s) + WAIT_TIMEOUT ))

echo "Waiting up to ${WAIT_TIMEOUT}s for all services to become healthy..."
while true; do
  ALL_HEALTHY=true
  for svc in "${SERVICES[@]}"; do
    STATUS="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "${svc}" 2>/dev/null || echo "missing")"
    if [ "${STATUS}" != "healthy" ]; then
      ALL_HEALTHY=false
      break
    fi
  done

  if [ "${ALL_HEALTHY}" = true ]; then
    break
  fi

  if [ "$(date +%s)" -ge "${DEADLINE}" ]; then
    echo "ERROR: Timed out waiting for services to report healthy." >&2
    docker compose --project-directory "${INFRA_DIR}" ps
    exit 1
  fi
  sleep 3
done

API_PORT="${PLATFORM_CORE_PORT:-3000}"
if command -v curl >/dev/null 2>&1; then
  curl -fsS "http://127.0.0.1:${API_PORT}/health"
  echo ""
fi

docker compose --project-directory "${INFRA_DIR}" ps
echo "Deployment verified successfully."

#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INFRA_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
COMPOSE_FILE="${INFRA_DIR}/docker-compose.staging.yml"
ENV_FILE="${INFRA_DIR}/.env.staging"

CHECK_ONLY=false
PULL_REPOS=false
WAIT_TIMEOUT=90

while [ $# -gt 0 ]; do
  case "$1" in
    --env-file)
      shift
      ENV_FILE="${1:-}"
      ;;
    --check-only)
      CHECK_ONLY=true
      ;;
    --pull)
      PULL_REPOS=true
      ;;
    --timeout)
      shift
      WAIT_TIMEOUT="${1:-90}"
      ;;
    *)
      echo "Usage: $0 [--env-file <path>] [--check-only] [--pull] [--timeout <seconds>]" >&2
      exit 1
      ;;
  esac
  shift
done

if [ ! -f "${ENV_FILE}" ]; then
  echo "ERROR: ${ENV_FILE} not found. Run: cp .env.staging.example .env.staging and configure Fontys VPS staging values." >&2
  exit 1
fi

set -a
# shellcheck disable=SC1090
source "${ENV_FILE}"
set +a

STAGING_SSH_HOST="${STAGING_SSH_HOST:-}"
STAGING_REMOTE_DIR="${STAGING_REMOTE_DIR:-/home/student/fpixel3}"

if [ -z "${STAGING_SSH_HOST}" ]; then
  echo "ERROR: STAGING_SSH_HOST is not set in ${ENV_FILE}." >&2
  exit 1
fi

# Hard safety guard: never touch production fpixel.nl or production IP before Sprint 10 cutover
LOWER_HOST="$(printf '%s' "${STAGING_SSH_HOST}" | tr '[:upper:]' '[:lower:]')"
if printf '%s' "${LOWER_HOST}" | grep -qE '(^|[@.])fpixel\.nl$|fpixel\.nl|85\.215\.230\.22'; then
  echo "REFUSED: STAGING_SSH_HOST ('${STAGING_SSH_HOST}') points to production fpixel.nl / 85.215.230.22." >&2
  echo "Production remains untouched until after Sprint 10. Use your Fontys VPS staging host instead." >&2
  exit 1
fi

if printf '%s' "${LOWER_HOST}" | grep -q "example\.internal"; then
  echo "ERROR: STAGING_SSH_HOST ('${STAGING_SSH_HOST}') is still a placeholder. Set your real Fontys VPS staging SSH target." >&2
  exit 1
fi

if grep -q "change_me_" "${ENV_FILE}"; then
  echo "ERROR: ${ENV_FILE} still contains placeholder 'change_me_' values. Replace all secrets before deploying." >&2
  exit 1
fi

echo "Validating staging Docker Compose configuration..."
docker compose --project-directory "${INFRA_DIR}" -f "${COMPOSE_FILE}" --env-file "${ENV_FILE}" config --quiet

if [ "${CHECK_ONLY}" = true ]; then
  echo "Staging preflight check passed for target: ${STAGING_SSH_HOST}"
  exit 0
fi

echo "Deploying Fontys VPS staging stack to ${STAGING_SSH_HOST}:${STAGING_REMOTE_DIR}..."

if [ "${PULL_REPOS}" = true ]; then
  ssh -o BatchMode=yes "${STAGING_SSH_HOST}" bash -s -- "${STAGING_REMOTE_DIR}" <<'EOF'
set -euo pipefail
REMOTE_DIR="$1"
for repo in fpixel-infra fpixel-contracts fpixel-platform-core fpixel-server-engine; do
  if [ -d "${REMOTE_DIR}/${repo}/.git" ]; then
    echo "Updating ${repo}..."
    git -C "${REMOTE_DIR}/${repo}" pull --ff-only
  fi
done
EOF
fi

scp -q "${ENV_FILE}" "${STAGING_SSH_HOST}:${STAGING_REMOTE_DIR}/fpixel-infra/.env.staging"

ssh -o BatchMode=yes "${STAGING_SSH_HOST}" bash -s -- "${STAGING_REMOTE_DIR}" "${WAIT_TIMEOUT}" <<'EOF'
set -euo pipefail
REMOTE_DIR="$1"
WAIT_TIMEOUT="$2"
INFRA="${REMOTE_DIR}/fpixel-infra"

cd "${INFRA}"
chmod 600 .env.staging
docker compose --project-directory "${INFRA}" -f docker-compose.staging.yml --env-file .env.staging config --quiet
docker compose --project-directory "${INFRA}" -f docker-compose.staging.yml --env-file .env.staging build
docker compose --project-directory "${INFRA}" -f docker-compose.staging.yml --env-file .env.staging up -d --remove-orphans

SERVICES=(
  fpixel-staging-mariadb
  fpixel-staging-redis
  fpixel-staging-platform-core
  fpixel-staging-server-engine
)
DEADLINE=$(( $(date +%s) + WAIT_TIMEOUT ))

echo "Waiting up to ${WAIT_TIMEOUT}s for staging services to become healthy..."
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
    echo "ERROR: Timed out waiting for staging services to report healthy." >&2
    docker compose --project-directory "${INFRA}" -f docker-compose.staging.yml --env-file .env.staging ps
    exit 1
  fi
  sleep 3
done

docker compose --project-directory "${INFRA}" -f docker-compose.staging.yml --env-file .env.staging ps
echo "Fontys VPS staging deployment verified successfully."
EOF

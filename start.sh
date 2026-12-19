#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

WITH_BUILD=0
FORCE_RECREATE=0
SHOW_CREDS=0
TARGET_INPUT=""
CURRENT_STEP="init"
FAILED_SERVICES=0
STATUS_LINES=""

while [ "$#" -gt 0 ]; do
	case "$1" in
		--build) WITH_BUILD=1; shift ;;
		--recreate|--force-recreate) FORCE_RECREATE=1; shift ;;
		--show-creds) SHOW_CREDS=1; shift ;;
		-h|--help)
			echo "Usage: $0 [target_dir] [--build] [--recreate] [--show-creds]" >&2
			exit 0
			;;
		-*)
			echo "Error: unexpected argument: $1" >&2
			exit 1
			;;
		*)
			if [ -z "${TARGET_INPUT}" ]; then
				TARGET_INPUT="$1"
				shift
			else
				echo "Error: unexpected argument: $1" >&2
				exit 1
			fi
			;;
	esac
done

TARGET_INPUT="${TARGET_INPUT:-${TARGET_DIR:-${APP_DIR:-${PWD}}}}"
if [ ! -d "${TARGET_INPUT}" ]; then
	echo "Error: target directory not found: ${TARGET_INPUT}" >&2
	exit 1
fi
BASE_DIR="$(cd "${TARGET_INPUT}" && pwd)"
cd "${BASE_DIR}"

ENV_FILE="${BASE_DIR}/.env"
SCRIPT_ENV_FILE="${BASE_DIR}/scripts/.env"
COMPOSE_FILE="${BASE_DIR}/docker-compose.yml"
BUILD_SCRIPT="${SCRIPT_DIR}/build.sh"

on_error() {
	local exit_code="$?"
	echo "" >&2
	echo "Error: start.sh failed at step '${CURRENT_STEP}' (exit code: ${exit_code})." >&2
	exit "${exit_code}"
}
trap 'on_error' ERR

load_env_file() {
	local file="$1"
	if [ -f "${file}" ]; then
		local temp_env
		temp_env="$(mktemp)"
		tr -d '\r' < "${file}" > "${temp_env}"
		set -a
		# shellcheck disable=SC1090
		source "${temp_env}"
		set +a
		rm -f "${temp_env}"
	fi
}

[ -f "${ENV_FILE}" ] || { echo "Error: .env file not found at ${ENV_FILE}" >&2; exit 1; }
[ -f "${COMPOSE_FILE}" ] || { echo "Error: docker-compose.yml not found at ${COMPOSE_FILE}" >&2; exit 1; }

echo "Base dir      : ${BASE_DIR}"
echo "Env file      : ${ENV_FILE}"
echo "Compose file  : ${COMPOSE_FILE}"

CURRENT_STEP="load-env"
load_env_file "${ENV_FILE}"
if [ -L "${SCRIPT_ENV_FILE}" ] && [ ! -e "${SCRIPT_ENV_FILE}" ]; then
	echo "Note: skipping broken symlink ${SCRIPT_ENV_FILE}" >&2
else
	load_env_file "${SCRIPT_ENV_FILE}"
fi

for required in DOCKER_DB_CONTAINER_PATH DOCKER_RUNTIME_CONTAINER_PATH DOCKER_SERVER_CONTAINER_NGINX_PATH; do
	val="${!required:-}"
	if [ -z "${val}" ]; then
		echo "Error: Required environment variable '${required}' is not defined in env files" >&2
		exit 1
	fi
done

export DOCKER_DB_CONTAINER_PATH
export DOCKER_RUNTIME_CONTAINER_PATH
export DOCKER_SERVER_CONTAINER_NGINX_PATH

DOCKER_NETWORK_NAME="${DOCKER_NETWORK_NAME:-magi}"
MARIADB_DIR="${DOCKER_DB_CONTAINER_PATH%/}"
NGINX_DIR="${DOCKER_SERVER_CONTAINER_NGINX_PATH%/}"

record_service_status() {
	local label="$1"
	local container_name="$2"
	local state="missing"
	local health=""

	if docker inspect "${container_name}" >/dev/null 2>&1; then
		state="$(docker inspect -f '{{.State.Status}}' "${container_name}")"
		health="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "${container_name}")"
	fi

	if [ "${state}" = "running" ] && { [ -z "${health}" ] || [ "${health}" = "healthy" ]; }; then
		STATUS_LINES="${STATUS_LINES}  [OK]   ${label} (${container_name}) -> ${state}${health:+/${health}}\n"
	else
		FAILED_SERVICES=$((FAILED_SERVICES + 1))
		STATUS_LINES="${STATUS_LINES}  [FAIL] ${label} (${container_name}) -> ${state}${health:+/${health}}\n"
	fi
}

print_status_summary() {
	local db_container="${DOCKER_DB_CONTAINER_NAME:-db_mariadb_13.0.2}"
	local nginx_container="${DOCKER_SERVER_CONTAINER_NGINX_NAME:-server_nginx_1.30.1}"

	FAILED_SERVICES=0
	STATUS_LINES=""

	record_service_status "MariaDB" "${db_container}"
	record_service_status "Nginx" "${nginx_container}"

	while IFS= read -r svc_id; do
		[ -z "${svc_id}" ] && continue
		local svc_name
		svc_name="$(docker inspect -f '{{.Name}}' "${svc_id}" | sed 's|^/||')"
		record_service_status "Compose" "${svc_name}"
	done < <(docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" ps -q 2>/dev/null || true)

	echo ""
	echo "=========================================================="
	echo " Docker Services Status Summary"
	echo "=========================================================="
	printf '%b' "${STATUS_LINES}"
	echo "=========================================================="
}

if [ "${WITH_BUILD}" -eq 1 ]; then
	CURRENT_STEP="step-0-build"
	echo "==> [Step 0] Running ${BUILD_SCRIPT} for ${BASE_DIR}..."
	[ -x "${BUILD_SCRIPT}" ] || { echo "Error: build script not found or not executable at ${BUILD_SCRIPT}" >&2; exit 1; }
	"${BUILD_SCRIPT}" "${BASE_DIR}"
fi

CURRENT_STEP="step-1-network"
echo "==> [Step 1] Ensuring Docker network '${DOCKER_NETWORK_NAME}' exists..."
if ! docker network inspect "${DOCKER_NETWORK_NAME}" >/dev/null 2>&1; then
	docker network create "${DOCKER_NETWORK_NAME}"
	echo "Created network: ${DOCKER_NETWORK_NAME}"
else
	echo "Network '${DOCKER_NETWORK_NAME}' is ready."
fi

CURRENT_STEP="step-2-mariadb"
echo "==> [Step 2] Starting MariaDB service from ${MARIADB_DIR}..."
[ -f "${MARIADB_DIR}/docker-compose.yml" ] || { echo "Error: docker-compose.yml not found at ${MARIADB_DIR}" >&2; exit 1; }
docker compose -f "${MARIADB_DIR}/docker-compose.yml" up -d --remove-orphans

CURRENT_STEP="step-3-nginx"
echo "==> [Step 3] Starting Central Nginx service from ${NGINX_DIR}..."
[ -f "${NGINX_DIR}/docker-compose.yml" ] || { echo "Error: docker-compose.yml not found at ${NGINX_DIR}" >&2; exit 1; }
docker compose -f "${NGINX_DIR}/docker-compose.yml" up -d --remove-orphans

CURRENT_STEP="step-4-wordpress"
echo "==> [Step 4] Starting WordPress environment from ${BASE_DIR}..."
docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" config >/dev/null

up_args=(up -d --remove-orphans)
if [ "${FORCE_RECREATE}" -eq 1 ]; then
	up_args+=(--force-recreate)
fi
docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" "${up_args[@]}"

CURRENT_STEP="status-check"
print_status_summary

if [ "${FAILED_SERVICES}" -gt 0 ]; then
	echo "Error: ${FAILED_SERVICES} required Docker service(s) failed to start cleanly." >&2
	exit 1
fi

SITE_URL="${WP_HOME:-}"
ADMIN_USER="${WP_ADMIN_USER:-}"
ADMIN_PASS="${WP_ADMIN_PASSWORD:-}"

echo ""
echo "=========================================================="
echo " WordPress Development Environment is Ready! (ALL OK)"
echo "=========================================================="
echo " - Frontend URL : ${SITE_URL}"
echo " - Backend/Admin: ${SITE_URL}/wp-admin/"
echo " - Username     : ${ADMIN_USER}"
if [ "${SHOW_CREDS}" -eq 1 ]; then
	echo " - Password     : ${ADMIN_PASS}"
else
	echo " - Password     : (hidden; pass --show-creds to display)"
fi
echo "=========================================================="
echo ""

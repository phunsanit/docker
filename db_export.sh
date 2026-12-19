#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
cd "${BASE_DIR}"

ENV_FILE=".env"
BACKUP_ROOT="var/backup"

[ -f "${ENV_FILE}" ] || { echo "Error: .env file not found" >&2; exit 1; }
set -a
# shellcheck disable=SC1090
source "${ENV_FILE}"
set +a

DB_CONTAINER="${DOCKER_DB_CONTAINER_NAME:-db_mariadb_13.0.2}"
DB_NAME="${WP_DB_NAME:-app_db}"
DB_ROOT_PWD="${DB_ROOT_PASSWORD:-}"
TIMESTAMP="$(date +%Y%m%d_%H%M%S)"
TARGET_DIR="${BACKUP_ROOT}/dump_${DB_NAME}_${TIMESTAMP}"

[ -n "${DB_ROOT_PWD}" ] || { echo "Error: DB_ROOT_PASSWORD is empty" >&2; exit 1; }
mkdir -p "${TARGET_DIR}"

docker inspect "${DB_CONTAINER}" >/dev/null 2>&1 || { echo "Error: container ${DB_CONTAINER} does not exist" >&2; exit 1; }
[ "$(docker inspect -f '{{.State.Running}}' "${DB_CONTAINER}")" = "true" ] || { echo "Error: container ${DB_CONTAINER} is not running" >&2; exit 1; }

TABLES_RAW="$(docker exec -e MYSQL_PWD="${DB_ROOT_PWD}" "${DB_CONTAINER}" mariadb -N -B -e "SHOW TABLES;" "${DB_NAME}")"
[ -n "${TABLES_RAW}" ] || { echo "Error: no tables found in database ${DB_NAME}" >&2; exit 1; }

MANIFEST_FILE="${TARGET_DIR}/manifest.txt"
: > "${MANIFEST_FILE}"

while IFS= read -r TABLE_NAME; do
    [ -z "${TABLE_NAME}" ] && continue
    OUTPUT_FILE="${TARGET_DIR}/${TABLE_NAME}.sql"
    echo "Exporting table: ${TABLE_NAME} -> ${OUTPUT_FILE}"
    {
        echo "SET NAMES utf8mb4;"
        echo "SET FOREIGN_KEY_CHECKS=0;"
        echo "SET UNIQUE_CHECKS=0;"
        docker exec -e MYSQL_PWD="${DB_ROOT_PWD}" "${DB_CONTAINER}" \
            mariadb-dump --single-transaction --skip-lock-tables --routines --triggers --events --hex-blob \
            "${DB_NAME}" "${TABLE_NAME}"
        echo "SET UNIQUE_CHECKS=1;"
        echo "SET FOREIGN_KEY_CHECKS=1;"
    } > "${OUTPUT_FILE}"
    printf '%s\n' "${TABLE_NAME}.sql" >> "${MANIFEST_FILE}"
done <<< "${TABLES_RAW}"

echo "Backup completed in directory: ${TARGET_DIR}"

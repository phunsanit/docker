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

TARGET_INPUT=""
AUTO_YES="${CONFIRM_IMPORT:-0}"
SKIP_SNAPSHOT=0
DRY_RUN=0

while [ "$#" -gt 0 ]; do
    case "$1" in
        -y|--yes) AUTO_YES=1; shift ;;
        --skip-snapshot) SKIP_SNAPSHOT=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h|--help) echo "Usage: $0 [--yes|-y] [--skip-snapshot] [--dry-run] [dump_dir | file.sql | file.sql.gz]" >&2; exit 0 ;;
        *) [ -z "${TARGET_INPUT}" ] && TARGET_INPUT="$1" || { echo "Error: unexpected argument: $1" >&2; exit 1; }; shift ;;
    esac
done

[ -n "${DB_ROOT_PWD}" ] || { echo "Error: DB_ROOT_PASSWORD is empty" >&2; exit 1; }
[ -d "${BACKUP_ROOT}" ] || { echo "Error: backup directory ${BACKUP_ROOT} not found" >&2; exit 1; }

resolve_target() {
    local input_path="$1"
    if [ -z "${input_path}" ]; then
        local latest_dir=""
        for d in "${BACKUP_ROOT}"/dump_"${DB_NAME}"_*; do [ -d "${d}" ] && latest_dir="${d}"; done
        [ -n "${latest_dir}" ] && { printf '%s\n' "${latest_dir}"; return 0; }
        for d in "${BACKUP_ROOT}"/dump_*; do [ -d "${d}" ] && latest_dir="${d}"; done
        [ -n "${latest_dir}" ] && { printf '%s\n' "${latest_dir}"; return 0; }
        return 1
    fi
    [ -e "${input_path}" ] && { printf '%s\n' "${input_path}"; return 0; }
    [ -e "${BACKUP_ROOT}/${input_path}" ] && { printf '%s\n' "${BACKUP_ROOT}/${input_path}"; return 0; }
    return 1
}

TARGET_PATH="$(resolve_target "${TARGET_INPUT}" || true)"
[ -n "${TARGET_PATH}" ] && [ -e "${TARGET_PATH}" ] || { echo "Error: valid dump directory or .sql/.sql.gz file not found under ${BACKUP_ROOT}" >&2; exit 1; }

docker inspect "${DB_CONTAINER}" >/dev/null 2>&1 || { echo "Error: container ${DB_CONTAINER} does not exist" >&2; exit 1; }
[ "$(docker inspect -f '{{.State.Running}}' "${DB_CONTAINER}")" = "true" ] || { echo "Error: container ${DB_CONTAINER} is not running" >&2; exit 1; }

FILES_TO_IMPORT=()
if [ -d "${TARGET_PATH}" ]; then
    if [ -f "${TARGET_PATH}/manifest.txt" ]; then
        while IFS= read -r rel_file; do
            [ -z "${rel_file}" ] && continue
            [ -f "${TARGET_PATH}/${rel_file}" ] && FILES_TO_IMPORT+=("${TARGET_PATH}/${rel_file}")
        done < "${TARGET_PATH}/manifest.txt"
    fi
    if [ "${#FILES_TO_IMPORT[@]}" -eq 0 ]; then
        while IFS= read -r f; do
            [ -n "${f}" ] && FILES_TO_IMPORT+=("${f}")
        done < <(find "${TARGET_PATH}" -maxdepth 1 -type f \( -name "*.sql" -o -name "*.sql.gz" \) | sort)
    fi
else
    FILES_TO_IMPORT+=("${TARGET_PATH}")
fi
[ "${#FILES_TO_IMPORT[@]}" -gt 0 ] || { echo "Error: no .sql or .sql.gz files found in ${TARGET_PATH}" >&2; exit 1; }

TS_PRE="$(date +%Y%m%d_%H%M%S)"
PRE_SNAP_FILE="${BACKUP_ROOT}/pre_import_${DB_NAME}_${TS_PRE}.sql.gz"

echo "Target container : ${DB_CONTAINER}"
echo "Target database  : ${DB_NAME}"
echo "Source target    : ${TARGET_PATH}"
echo "Files to import  : ${#FILES_TO_IMPORT[@]}"
echo "Pre-import snap  : $([ "${SKIP_SNAPSHOT}" -eq 0 ] && printf '%s' "${PRE_SNAP_FILE}" || printf 'skipped')"

[ "${DRY_RUN}" -eq 1 ] && { echo "Dry-run mode: no changes made."; exit 0; }

if [ "${AUTO_YES}" != "1" ] && [ "${AUTO_YES}" != "true" ]; then
    [ -t 0 ] || { echo "Error: non-interactive import requires --yes (-y) or CONFIRM_IMPORT=1" >&2; exit 1; }
    echo ""
    echo "คำแนะนำ:"
    printf "  - พิมพ์ %s แล้วกด Enter เพื่อทำ pre-import snapshot และทับฐานข้อมูล\n" "${DB_NAME}"
    echo "  - พิมพ์อย่างอื่นหรือกด Ctrl+C เพื่อยกเลิก"
    printf "Type '%s' to overwrite database '%s' on container '%s': " "${DB_NAME}" "${DB_NAME}" "${DB_CONTAINER}"
    read -r REPLY_DB || REPLY_DB=""
    [ "${REPLY_DB}" = "${DB_NAME}" ] || { echo "Aborted." >&2; exit 1; }
fi

if [ "${SKIP_SNAPSHOT}" -eq 0 ]; then
    echo "Creating pre-import snapshot: ${PRE_SNAP_FILE}"
    if ! docker exec -e MYSQL_PWD="${DB_ROOT_PWD}" "${DB_CONTAINER}" \
        mariadb-dump --single-transaction --routines --triggers --events "${DB_NAME}" \
        | gzip -c > "${PRE_SNAP_FILE}"; then
        rm -f "${PRE_SNAP_FILE}"
        echo "Error: failed to create pre-import snapshot" >&2
        exit 1
    fi
fi

for file in "${FILES_TO_IMPORT[@]}"; do
    echo "Importing: ${file}"
    case "${file}" in
        *.sql.gz) gzip -dc "${file}" | docker exec -i -e MYSQL_PWD="${DB_ROOT_PWD}" "${DB_CONTAINER}" mariadb --init-command="SET FOREIGN_KEY_CHECKS=0; SET UNIQUE_CHECKS=0;" "${DB_NAME}" ;;
        *.sql)    docker exec -i -e MYSQL_PWD="${DB_ROOT_PWD}" "${DB_CONTAINER}" mariadb --init-command="SET FOREIGN_KEY_CHECKS=0; SET UNIQUE_CHECKS=0;" "${DB_NAME}" < "${file}" ;;
        *)        echo "Error: unsupported backup file extension: ${file}" >&2; exit 1 ;;
    esac
done

echo "Import completed (${#FILES_TO_IMPORT[@]} file(s)) from: ${TARGET_PATH}"

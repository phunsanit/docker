#!/usr/bin/env bash
set -euo pipefail

LOCAL_APP_PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${LOCAL_APP_PATH}/.env.prod"

if [[ ! -f "$ENV_FILE" ]]; then
    echo "Error: ไม่พบไฟล์คอนฟิก: $ENV_FILE" >&2
    exit 1
fi

temp_env=$(mktemp)
tr -d '\r' < "$ENV_FILE" > "$temp_env"
set -a
source "$temp_env"
set +a
rm -f "$temp_env"

if [[ "${SSH_HOST}" == "hostinger" || -z "${SSH_USER:-}" ]]; then
    TARGET_SSH="${SSH_HOST}"
else
    TARGET_SSH="${SSH_USER}@${SSH_HOST}"
fi
SSH_PORT_NUM="${SSH_PORT:-22}"

LOCAL_BACKUP_BASE="${LOCAL_APP_PATH}/var/backup"
if [[ -n "${1:-}" ]]; then
    BACKUP_DATE="$1"
    LOCAL_BACKUP_DIR="${LOCAL_BACKUP_BASE}/${BACKUP_DATE}"
else
    LOCAL_BACKUP_DIR=$(ls -td "${LOCAL_BACKUP_BASE}"/20* 2>/dev/null | head -n 1 || true)
    BACKUP_DATE=$(basename "${LOCAL_BACKUP_DIR:-}")
fi

if [[ -z "$LOCAL_BACKUP_DIR" || ! -d "$LOCAL_BACKUP_DIR" ]]; then
    echo "Error: ไม่พบไดเรกทอรีแบ็กอัป: ${LOCAL_BACKUP_DIR:-'(ไม่ได้ระบุ)'}" >&2
    exit 1
fi

REMOTE_BASE_PATH="/home/${SSH_USER:-ubuntu}"
REMOTE_BACKUP_DIR="${REMOTE_BASE_PATH}/backup/${BACKUP_DATE}"

WP_ROOT="${WP_ROOT:-/srv/www/plusmagi.com/pitt/712}"
TABLE_PREFIX="${WP_DB_PREFIX:-wp712_}"

echo "Loaded configuration from: $ENV_FILE"
echo "Target Host: $TARGET_SSH (Port: $SSH_PORT_NUM)"
echo "WordPress Root: $WP_ROOT"
echo "Table Prefix: $TABLE_PREFIX"
echo "Local Backup Directory: $LOCAL_BACKUP_DIR"

echo "[1/4] Syncing backup folder to ${TARGET_SSH}:${REMOTE_BACKUP_DIR}..."
ssh -p "${SSH_PORT_NUM}" "$TARGET_SSH" "mkdir -p '${REMOTE_BACKUP_DIR}'"
rsync -avzP -e "ssh -p ${SSH_PORT_NUM}" "${LOCAL_BACKUP_DIR}/" "${TARGET_SSH}:${REMOTE_BACKUP_DIR}/"

echo "[2/4] Resolving DB credentials and importing tables on ${TARGET_SSH}..."
ssh -p "${SSH_PORT_NUM}" "$TARGET_SSH" "bash -s" <<REMOTE_SCRIPT
set -eo pipefail

WP_CONFIG="${WP_ROOT}/wp-config.php"
TABLE_PREFIX="${TABLE_PREFIX}"
REMOTE_BACKUP_DIR="${REMOTE_BACKUP_DIR}"

if [ ! -f "\$WP_CONFIG" ]; then
    echo "Error: ไม่พบไฟล์ wp-config.php ที่: \$WP_CONFIG" >&2
    exit 1
fi

DB_NAME=\$(grep -E "define\(\s*'DB_NAME'" "\$WP_CONFIG" | cut -d\' -f4)
DB_USER=\$(grep -E "define\(\s*'DB_USER'" "\$WP_CONFIG" | cut -d\' -f4)
DB_PASS=\$(grep -E "define\(\s*'DB_PASSWORD'" "\$WP_CONFIG" | cut -d\' -f4)
DB_HOST=\$(grep -E "define\(\s*'DB_HOST'" "\$WP_CONFIG" | cut -d\' -f4)
DB_CHARSET=\$(grep -E "define\(\s*'DB_CHARSET'" "\$WP_CONFIG" | cut -d\' -f4)

DB_HOST=\${DB_HOST:-localhost}
DB_CHARSET=\${DB_CHARSET:-utf8}

if command -v mariadb >/dev/null 2>&1; then
    DB_CLIENT="mariadb"
else
    DB_CLIENT="mysql"
fi
echo "Using database client: \$DB_CLIENT (DB: \$DB_NAME)"

echo "Dropping old \${TABLE_PREFIX} tables..."
MYSQL_PWD="\$DB_PASS" \$DB_CLIENT -h"\$DB_HOST" -u"\$DB_USER" "\$DB_NAME" <<SQL_DROP
SET FOREIGN_KEY_CHECKS=0;
DROP TABLE IF EXISTS \`\${TABLE_PREFIX}term_relationships\`;
DROP TABLE IF EXISTS \`\${TABLE_PREFIX}termmeta\`;
DROP TABLE IF EXISTS \`\${TABLE_PREFIX}term_taxonomy\`;
DROP TABLE IF EXISTS \`\${TABLE_PREFIX}terms\`;
DROP TABLE IF EXISTS \`\${TABLE_PREFIX}postmeta\`;
DROP TABLE IF EXISTS \`\${TABLE_PREFIX}posts\`;
SET FOREIGN_KEY_CHECKS=1;
SQL_DROP

TABLES=(
    "terms"
    "term_taxonomy"
    "termmeta"
    "posts"
    "postmeta"
    "term_relationships"
)

echo "Importing table files into database..."
for tbl in "\${TABLES[@]}"; do
    FILE="\${REMOTE_BACKUP_DIR}/\${TABLE_PREFIX}\${tbl}.sql.gz"
    if [ -f "\$FILE" ]; then
        echo " -> Importing: \${TABLE_PREFIX}\${tbl}..."
        gzip -dc "\$FILE" | sed '/999999\\- enable the sandbox mode/d' | MYSQL_PWD="\$DB_PASS" \$DB_CLIENT \
            -h"\$DB_HOST" \
            -u"\$DB_USER" \
            --default-character-set="\$DB_CHARSET" \
            --init-command="SET FOREIGN_KEY_CHECKS=0; SET UNIQUE_CHECKS=0;" \
            "\$DB_NAME"
    else
        echo " -> Warning: File not found, skipping: \$FILE"
    fi
done

echo "Database import completed successfully!"
REMOTE_SCRIPT

echo "[3/4] Clearing WordPress cache on ${TARGET_SSH}..."
ssh -p "${SSH_PORT_NUM}" "$TARGET_SSH" "bash -s" <<REMOTE_CACHE_SCRIPT
set -e

WP_ROOT="${WP_ROOT}"

if command -v wp >/dev/null 2>&1; then
    echo "Flushing Cache via WP-CLI..."
    wp cache flush --path="\$WP_ROOT" 2>/dev/null || true
    wp transient delete --all --path="\$WP_ROOT" 2>/dev/null || true
fi

if [ -d "\${WP_ROOT}/wp-content/cache" ]; then
    echo "Purging accessible files in wp-content/cache/..."
    if sudo -n true 2>/dev/null; then
        sudo rm -rf "\${WP_ROOT}/wp-content/cache"/* || true
    else
        rm -rf "\${WP_ROOT}/wp-content/cache"/* 2>/dev/null || true
    fi
fi

echo "Cache purge process completed."
REMOTE_CACHE_SCRIPT

echo "[4/4] All sync, import, and cache clear operations completed successfully!"

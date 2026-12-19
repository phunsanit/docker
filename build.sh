#!/usr/bin/env bash
set -euo pipefail

# Resolve target project directory:
# 1) Explicit path argument if passed: build.sh /path/to/app
# 2) TARGET_DIR / APP_DIR env if set
# 3) Current working directory (steps up one level automatically if cwd is .../scripts)
EXPLICIT_TARGET="${1:-${TARGET_DIR:-${APP_DIR:-}}}"
TARGET_INPUT="${EXPLICIT_TARGET:-${PWD}}"
if [ ! -d "${TARGET_INPUT}" ]; then
    echo "Error: target directory not found: ${TARGET_INPUT}" >&2
    exit 1
fi
BASE_DIR="$(cd "${TARGET_INPUT}" && pwd)"

if [ -z "${EXPLICIT_TARGET}" ] && [ "$(basename "${BASE_DIR}")" = "scripts" ]; then
    PARENT_DIR="$(cd "${BASE_DIR}/.." && pwd)"
    if [ -f "${PARENT_DIR}/.env" ] || [ -f "${PARENT_DIR}/docker-compose.yml" ] || [ -d "${PARENT_DIR}/var" ] || [ -d "${PARENT_DIR}/config" ]; then
        BASE_DIR="${PARENT_DIR}"
    fi
fi
cd "${BASE_DIR}"

find_env_file() {
    local candidates=(
        "${ENV_FILE:-}"
        "${BASE_DIR}/config/.env"
        "${BASE_DIR}/env/.env"
        "${BASE_DIR}/etc/.env"
        "${BASE_DIR}/var/.env"
        "${BASE_DIR}/.env"
    )
    local c
    for c in "${candidates[@]}"; do
        [ -n "${c}" ] || continue
        case "${c}" in
            /*) ;;
            *)  c="${BASE_DIR}/${c#./}" ;;
        esac
        if [ -f "${c}" ]; then
            printf '%s\n' "${c}"
            return 0
        fi
    done

    # Fallback: check one level down inside immediate subdirectories
    local found=""
    found="$(find "${BASE_DIR}" -mindepth 2 -maxdepth 2 -name '.env' -type f 2>/dev/null | head -n 1 || true)"
    if [ -n "${found}" ] && [ -f "${found}" ]; then
        printf '%s\n' "${found}"
        return 0
    fi

    return 1
}

ENV_FILE="$(find_env_file || true)"
if [ -z "${ENV_FILE}" ] || [ ! -f "${ENV_FILE}" ]; then
    echo "Error: .env file not found under ${BASE_DIR} (checked config/.env, env/.env, etc/.env, var/.env, .env, and 1-level subdirs)" >&2
    exit 1
fi

LINUX_DIR="${BASE_DIR}/linux"
PHP_CONF_D_DIR="${LINUX_DIR}/etc/php/conf.d"
PHP_FPM_D_DIR="${LINUX_DIR}/etc/php/php-fpm.d"

CONFIG_DIR="${BASE_DIR}/config"
VAR_DIR="${BASE_DIR}/var"
WEB_ROOT_DIR="${VAR_DIR}/www/html"
BACKUP_DIR="${VAR_DIR}/backup"
LOGS_DIR="${VAR_DIR}/logs"
SHARED_SOCKET_DIR="$(cd "${BASE_DIR}/.." && pwd)/shared_socket"

set -a
# shellcheck disable=SC1090
source "${ENV_FILE}"
set +a

echo "Base dir      : ${BASE_DIR}"
echo "Env file      : ${ENV_FILE}"

DB_CONTAINER_NAME="${DOCKER_DB_CONTAINER_NAME:-db_mariadb_13.0.2}"
DB_DIR="${DOCKER_DB_CONTAINER_PATH:-$(cd "${BASE_DIR}/.." && pwd)/db_mariadb_13.0.2}"
DB_IMAGE="${DB_CONTAINER_NAME}:latest"
DB_FALLBACK_IMAGE="mariadb:13.0.2"

PHP_CONTAINER_NAME="${DOCKER_RUNTIME_CONTAINER_NAME:-runtime_php_8.5_dev}"
PHP_DIR="${DOCKER_RUNTIME_CONTAINER_PATH:-$(cd "${BASE_DIR}/.." && pwd)/runtime_php_8.5_dev}"
PHP_DF_NAME="${PHP_DOCKERFILE:-Dockerfile}"
PHP_IMAGE="${PHP_CONTAINER_NAME}:latest"

NGINX_DIR="${DOCKER_SERVER_CONTAINER_NGINX_PATH:-$(cd "${BASE_DIR}/.." && pwd)/server_nginx_alpine}"
NGINX_IMAGE="${NGINX_IMAGE:-nginx:alpine}"

WP_DOWNLOAD_URL="${WP_DOWNLOAD_URL:-${WP_CORE_DOWNLOAD_URL:-https://wordpress.org/latest.tar.gz}}"
WP_FORCE_DOWNLOAD="${WP_FORCE_DOWNLOAD:-false}"
WP_CONFIG_TEMPLATE="${WP_CONFIG_TEMPLATE:-${WEB_ROOT_DIR}/wp-config-sample.php}"
WP_CONFIG_OUT="${WP_CONFIG_FILE:-${WEB_ROOT_DIR}/wp-config.php}"
WP_SYNC_CONFIG_TO_WEBROOT="${WP_SYNC_CONFIG_TO_WEBROOT:-false}"
WP_FORCE_REGEN_SALTS="${WP_FORCE_REGEN_SALTS:-false}"

resolve_target_path() {
    local p="$1"
    case "${p}" in
        src/*|./src/*)
            p="${p#./src/}"
            p="${p#src/}"
            p="${WEB_ROOT_DIR}/${p}"
            ;;
    esac
    case "${p}" in
        /*) printf '%s\n' "${p}" ;;
        *)  printf '%s/%s\n' "${BASE_DIR}" "${p#./}" ;;
    esac
}

WP_CONFIG_TEMPLATE="$(resolve_target_path "${WP_CONFIG_TEMPLATE}")"
WP_CONFIG_OUT="$(resolve_target_path "${WP_CONFIG_OUT}")"

echo "Web root      : ${WEB_ROOT_DIR}"
echo "WP config out : ${WP_CONFIG_OUT}"

mkdir -p \
    "${WEB_ROOT_DIR}" \
    "${PHP_CONF_D_DIR}" \
    "${PHP_FPM_D_DIR}" \
    "${CONFIG_DIR}/db" \
    "${CONFIG_DIR}/nginx" \
    "${CONFIG_DIR}/php" \
    "${BACKUP_DIR}" \
    "${VAR_DIR}/db" \
    "${LOGS_DIR}/nginx" \
    "${LOGS_DIR}/php" \
    "${SHARED_SOCKET_DIR}"

is_truthy() {
    local val
    val="$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')"
    case "${val}" in
        1|true|yes|on) return 0 ;;
        *) return 1 ;;
    esac
}

download_wordpress() {
    if ! is_truthy "${WP_FORCE_DOWNLOAD}" && [ -f "${WEB_ROOT_DIR}/wp-includes/version.php" ]; then
        echo "WordPress exists: ${WEB_ROOT_DIR}"
        return 0
    fi

    local tmp_dir archive_path wp_src_dir
    tmp_dir="$(mktemp -d)"
    archive_path="${tmp_dir}/wordpress.tar.gz"

    echo "Downloading   : ${WP_DOWNLOAD_URL}"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL "${WP_DOWNLOAD_URL}" -o "${archive_path}"
    elif command -v wget >/dev/null 2>&1; then
        wget -qO "${archive_path}" "${WP_DOWNLOAD_URL}"
    else
        rm -rf "${tmp_dir}"
        echo "Error: curl or wget is required to download WordPress." >&2
        return 1
    fi

    tar -xzf "${archive_path}" -C "${tmp_dir}"
    wp_src_dir="${tmp_dir}/wordpress"
    if [ ! -d "${wp_src_dir}" ]; then
        rm -rf "${tmp_dir}"
        echo "Error: unexpected archive structure (missing wordpress/ directory)." >&2
        return 1
    fi

    if command -v rsync >/dev/null 2>&1; then
        rsync -a \
            --exclude='wp-content/' \
            --exclude='wp-config.php' \
            "${wp_src_dir}/" "${WEB_ROOT_DIR}/"
        if [ ! -d "${WEB_ROOT_DIR}/wp-content" ]; then
            rsync -a "${wp_src_dir}/wp-content/" "${WEB_ROOT_DIR}/wp-content/"
        fi
    else
        cp -R "${wp_src_dir}/." "${WEB_ROOT_DIR}/"
    fi

    rm -rf "${tmp_dir}"
    echo "Extracted to  : ${WEB_ROOT_DIR}"
}

generate_wp_config() {
    if [ ! -f "${WP_CONFIG_TEMPLATE}" ]; then
        echo "Error: wp-config template not found at ${WP_CONFIG_TEMPLATE}" >&2
        return 1
    fi

    mkdir -p "$(dirname "${WP_CONFIG_OUT}")" "${BACKUP_DIR}"

    if [ -f "${WP_CONFIG_OUT}" ]; then
        local ts
        ts="$(date +%Y%m%d_%H%M%S)"
        cp -p "${WP_CONFIG_OUT}" "${BACKUP_DIR}/wp-config.php.${ts}.bak"
        echo "Backup saved  : ${BACKUP_DIR}/wp-config.php.${ts}.bak"
    fi

    local tmp_file
    tmp_file="$(mktemp)"
    trap 'rm -f "${tmp_file:-}"' RETURN

    if command -v python3 >/dev/null 2>&1; then
        python3 - "${WP_CONFIG_TEMPLATE}" "${WP_CONFIG_OUT}" "${tmp_file}" <<'PY'
import os, re, secrets, string, sys

src_path, existing_out_path, dst_path = sys.argv[1], sys.argv[2], sys.argv[3]
content = open(src_path, "r", encoding="utf-8").read()
existing_content = open(existing_out_path, "r", encoding="utf-8").read() if os.path.isfile(existing_out_path) else ""

def env(key, default=""):
    v = os.environ.get(key)
    return v if (v is not None and v != "") else default

def is_truthy_py(val):
    return val.strip().lower() in ("1", "true", "yes", "on")

def to_bool_literal(key, default=False):
    raw = env(key, "")
    return ("true" if is_truthy_py(raw) else "false") if raw != "" else ("true" if default else "false")

def gen_salt(length=64):
    alphabet = string.ascii_letters + string.digits + "!@#$%^&*()-_=+[]{}|;:,.<>?"
    return "".join(secrets.choice(alphabet) for _ in range(length))

salt_length = int(env("WP_SALT_LENGTH", "64") or "64")
force_regen_salts = is_truthy_py(env("WP_FORCE_REGEN_SALTS", "false"))
salt_keys = ("AUTH_KEY","SECURE_AUTH_KEY","LOGGED_IN_KEY","NONCE_KEY","AUTH_SALT","SECURE_AUTH_SALT","LOGGED_IN_SALT","NONCE_SALT")

existing_salts = {}
for k in salt_keys:
    m = re.search(rf"define\s*\(\s*['\"]{re.escape(k)}['\"]\s*,\s*(['\"])(.*?)\1\s*\)\s*;", existing_content, re.I)
    if m:
        existing_salts[k] = m.group(2)

wp_home    = env("WP_HOME", "http://app_pitt.plusmagi.internal")
wp_siteurl = env("WP_SITEURL", wp_home)
wp_content = env("WP_CONTENT_URL", wp_siteurl.rstrip("/") + "/wp-content")
wp_plugin  = env("WP_PLUGIN_URL", wp_content.rstrip("/") + "/plugins")

replacements = {
    "DB_NAME": env("WP_DB_NAME", "app_db"),
    "DB_USER": env("WP_DB_USER", ""),
    "DB_PASSWORD": env("WP_DB_PASSWORD", ""),
    "DB_HOST": env("WP_DB_HOST", "db_mariadb_13.0.2:3306"),
    "DB_CHARSET": env("WP_DB_CHARSET", "utf8mb4"),
    "DB_COLLATE": env("WP_DB_COLLATE", ""),
    "WP_HOME": wp_home, "WP_SITEURL": wp_siteurl,
    "WP_CONTENT_URL": wp_content, "WP_PLUGIN_URL": wp_plugin,
    "WP_CONTENT_DIR": env("WP_CONTENT_DIR", "/var/www/html/wp-content"),
    "WP_PLUGIN_DIR": env("WP_PLUGIN_DIR", "/var/www/html/wp-content/plugins"),
    "WP_DEBUG": to_bool_literal("WP_DEBUG", False),
    "WP_DEBUG_LOG": to_bool_literal("WP_DEBUG_LOG", False),
    "WP_DEBUG_DISPLAY": to_bool_literal("WP_DEBUG_DISPLAY", False),
    "SCRIPT_DEBUG": to_bool_literal("SCRIPT_DEBUG", False),
    "CONCATENATE_SCRIPTS": to_bool_literal("CONCATENATE_SCRIPTS", False),
    "SAVEQUERIES": to_bool_literal("SAVEQUERIES", False),
    "DISABLE_WP_CRON": to_bool_literal("DISABLE_WP_CRON", False),
    "WP_ENVIRONMENT_TYPE": env("WP_ENVIRONMENT_TYPE", "production"),
    "WP_MEMORY_LIMIT": env("WP_MEMORY_LIMIT", "512M"),
    "WP_MAX_MEMORY_LIMIT": env("WP_MAX_MEMORY_LIMIT", "512M"),
    "FS_METHOD": env("FS_METHOD", "direct"),
}

raw_rev = env("WP_POST_REVISIONS", "").strip().lower()
replacements["WP_POST_REVISIONS"] = raw_rev if raw_rev in ("true", "false") or raw_rev.isdigit() else "false"

for k in salt_keys:
    ev = env("WP_" + k, "")
    replacements[k] = ev if ev != "" else (existing_salts[k] if (not force_regen_salts and existing_salts.get(k)) else gen_salt(salt_length))

bool_keys = {"WP_DEBUG","WP_DEBUG_LOG","WP_DEBUG_DISPLAY","SCRIPT_DEBUG","CONCATENATE_SCRIPTS","SAVEQUERIES","DISABLE_WP_CRON","WP_POST_REVISIONS"}
php_str = lambda s: "'" + s.replace("\\", "\\\\").replace("'", "\\'") + "'"

for k, v in replacements.items():
    content = content.replace("{{" + k + "}}", v).replace("__" + k + "__", v)
    lit = v if k in bool_keys else php_str(v)
    content = re.sub(rf"(define\s*\(\s*['\"]{re.escape(k)}['\"]\s*,\s*)(['\"].*?['\"]|true|false|\d+)(\s*\)\s*;)", rf"\g<1>{lit}\3", content, flags=re.I)

prefix = env("WP_DB_PREFIX", "wp712_")
content = re.sub(r"(\$table_prefix\s*=\s*)['\"][^'\"]*['\"](\s*;)", rf"\g<1>{php_str(prefix)}\2", content)

with open(dst_path, "w", encoding="utf-8") as f:
    f.write(content)
PY
    else
        cp "${WP_CONFIG_TEMPLATE}" "${tmp_file}"
    fi

    mv "${tmp_file}" "${WP_CONFIG_OUT}"
    echo "Generated     : ${WP_CONFIG_OUT}"

    local legacy_web_cfg="${LINUX_DIR}/var/www/html/wp-config.php"
    if is_truthy "${WP_SYNC_CONFIG_TO_WEBROOT}" && [ -d "${LINUX_DIR}/var/www/html/wp-includes" ] && [ "${WP_CONFIG_OUT}" != "${legacy_web_cfg}" ]; then
        if [ -f "${legacy_web_cfg}" ]; then
            local ts_web
            ts_web="$(date +%Y%m%d_%H%M%S)"
            cp -p "${legacy_web_cfg}" "${BACKUP_DIR}/web-wp-config.php.${ts_web}.bak"
        fi
        cp -p "${WP_CONFIG_OUT}" "${legacy_web_cfg}"
        echo "Synced        : ${legacy_web_cfg}"
    fi
}

build_or_ensure_image() {
    local target_img="$1" dockerfile_path="$2" build_context="$3" fallback_img="${4:-}"
    if [ "${FORCE_BUILD:-0}" != "1" ] && docker image inspect "${target_img}" >/dev/null 2>&1; then
        echo "Image exists  : ${target_img}"
        return 0
    fi
    if [ -n "${dockerfile_path}" ] && [ -f "${dockerfile_path}" ] && [ -d "${build_context}" ]; then
        echo "Building image: ${target_img} from ${dockerfile_path}"
        docker build -t "${target_img}" -f "${dockerfile_path}" "${build_context}"
        return 0
    fi
    if [ -n "${fallback_img}" ]; then
        if ! docker image inspect "${fallback_img}" >/dev/null 2>&1; then
            echo "Pulling image : ${fallback_img}"
            docker pull "${fallback_img}"
        fi
        if [ "${target_img}" != "${fallback_img}" ]; then
            docker tag "${fallback_img}" "${target_img}"
        fi
        return 0
    fi
    echo "Error: Image ${target_img} not found and no Dockerfile at ${dockerfile_path}" >&2
    return 1
}

download_wordpress
generate_wp_config
build_or_ensure_image "${DB_IMAGE}" "${DB_DIR}/Dockerfile" "${DB_DIR}" "${DB_FALLBACK_IMAGE}"

if [ -f "${PHP_DIR}/${PHP_DF_NAME}" ]; then
    build_or_ensure_image "${PHP_IMAGE}" "${PHP_DIR}/${PHP_DF_NAME}" "${PHP_DIR}" ""
elif [ -f "${PHP_DF_NAME}" ]; then
    build_or_ensure_image "${PHP_IMAGE}" "${PHP_DF_NAME}" "." ""
else
    build_or_ensure_image "${PHP_IMAGE}" "" "" ""
fi

if [ -f "${NGINX_DIR}/Dockerfile" ]; then
    build_or_ensure_image "${NGINX_IMAGE}" "${NGINX_DIR}/Dockerfile" "${NGINX_DIR}" "${NGINX_IMAGE}"
else
    build_or_ensure_image "${NGINX_IMAGE}" "" "" "${NGINX_IMAGE}"
fi

COMPOSE_FILE="${BASE_DIR}/docker-compose.yml"
if [ -f "${COMPOSE_FILE}" ]; then
    docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" config >/dev/null
    echo "Compose config: valid (${COMPOSE_FILE})"
fi

echo "DB image      : ${DB_IMAGE}"
echo "PHP image     : ${PHP_IMAGE}"
echo "Nginx image   : ${NGINX_IMAGE}"
echo "Compose file  : ${COMPOSE_FILE}"

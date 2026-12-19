#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATES_DIR="${SCRIPT_DIR}/templates"
SHARED_SCRIPTS_DIR="${SCRIPT_DIR}"

FORCE_OVERWRITE=0
BACKUP_EXISTING=1
TARGET_INPUT=""

usage() {
    cat <<EOF
Usage: $0 [target_dir] [--force] [--no-backup]

Creates a new WordPress project directory from templates and links scripts/.

Options:
  --force      Overwrite existing files inside target_dir (backs up first unless --no-backup)
  --no-backup  Do not create backups before replacing existing symlinks/files
  -h, --help   Show this help
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --force) FORCE_OVERWRITE=1; shift ;;
        --no-backup) BACKUP_EXISTING=0; shift ;;
        -h|--help) usage; exit 0 ;;
        -*)
            echo "Error: unknown option: $1" >&2
            usage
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

if [ -z "${TARGET_INPUT}" ]; then
    printf "Target folder (e.g. /Users/common/Docker/app_wordpress_site1): "
    IFS= read -r TARGET_INPUT
fi

TARGET_INPUT="${TARGET_INPUT#"${TARGET_INPUT%%[![:space:]]*}"}"
TARGET_INPUT="${TARGET_INPUT%"${TARGET_INPUT##*[![:space:]]}"}"

if [ -z "${TARGET_INPUT}" ]; then
    echo "Error: target folder cannot be empty." >&2
    exit 1
fi

case "${TARGET_INPUT}" in
    "~"/*) TARGET_INPUT="${HOME}/${TARGET_INPUT#\~/}" ;;
    "~")     TARGET_INPUT="${HOME}" ;;
esac

case "${TARGET_INPUT}" in
    /*) TARGET_DIR="${TARGET_INPUT}" ;;
    *)  TARGET_DIR="${PWD}/${TARGET_INPUT}" ;;
esac
TARGET_DIR="${TARGET_DIR%/}"

if [ ! -d "${TEMPLATES_DIR}" ]; then
    echo "Error: templates directory not found at ${TEMPLATES_DIR}" >&2
    exit 1
fi

mkdir -p "${TARGET_DIR}"
TARGET_DIR="$(cd "${TARGET_DIR}" && pwd)"

echo "Templates dir : ${TEMPLATES_DIR}"
echo "Target dir    : ${TARGET_DIR}"
echo "Scripts link  : ${TARGET_DIR}/scripts -> ${SHARED_SCRIPTS_DIR}"

backup_path() {
    local p="$1"
    [ "${BACKUP_EXISTING}" -eq 1 ] || return 0
    [ -e "${p}" ] || [ -L "${p}" ] || return 0
    local backup_root="${TARGET_DIR}/var/backup/init_$(date +%Y%m%d_%H%M%S)"
    mkdir -p "${backup_root}"
    mv "${p}" "${backup_root}/"
    echo "Backup saved  : ${backup_root}/$(basename "${p}")"
}

# Copy templates (including dotfiles) while preserving existing files unless --force
if command -v rsync >/dev/null 2>&1; then
    if [ "${FORCE_OVERWRITE}" -eq 1 ]; then
        rsync -a "${TEMPLATES_DIR}/" "${TARGET_DIR}/"
    else
        rsync -a --ignore-existing "${TEMPLATES_DIR}/" "${TARGET_DIR}/"
    fi
else
    shopt -s dotglob nullglob
    for item in "${TEMPLATES_DIR}"/*; do
        name="$(basename "${item}")"
        dest="${TARGET_DIR}/${name}"
        if [ -e "${dest}" ] || [ -L "${dest}" ]; then
            if [ "${FORCE_OVERWRITE}" -eq 1 ]; then
                backup_path "${dest}"
                cp -R "${item}" "${dest}"
            else
                echo "Skip exists   : ${dest}"
            fi
        else
            cp -R "${item}" "${dest}"
        fi
    done
    shopt -u dotglob nullglob
fi

# Create/refresh scripts symlink pointing to shared scripts directory
LINK_PATH="${TARGET_DIR}/scripts"
if [ -L "${LINK_PATH}" ]; then
    current_target="$(readlink "${LINK_PATH}")"
    if [ "${current_target}" != "${SHARED_SCRIPTS_DIR}" ]; then
        rm -f "${LINK_PATH}"
        ln -s "${SHARED_SCRIPTS_DIR}" "${LINK_PATH}"
        echo "Updated link  : ${LINK_PATH} -> ${SHARED_SCRIPTS_DIR}"
    else
        echo "Link exists   : ${LINK_PATH} -> ${SHARED_SCRIPTS_DIR}"
    fi
elif [ -e "${LINK_PATH}" ]; then
    if [ "${FORCE_OVERWRITE}" -eq 1 ]; then
        backup_path "${LINK_PATH}"
        ln -s "${SHARED_SCRIPTS_DIR}" "${LINK_PATH}"
        echo "Replaced link : ${LINK_PATH} -> ${SHARED_SCRIPTS_DIR}"
    else
        echo "Error: ${LINK_PATH} already exists and is not a symlink (use --force to back up and replace)." >&2
        exit 1
    fi
else
    ln -s "${SHARED_SCRIPTS_DIR}" "${LINK_PATH}"
    echo "Created link  : ${LINK_PATH} -> ${SHARED_SCRIPTS_DIR}"
fi

echo "Done."
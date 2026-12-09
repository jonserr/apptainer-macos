#!/usr/bin/env bash
# Validate shared filesystems and execute Apptainer inside Lima.
set -euo pipefail

HOST_HOME="$1"
USER_BINDPATH="$2"
USER_BIND="$3"
shift 3

# Disable automatic bind mounts during image builds.
if [[ "${1:-}" == "build" ]]; then
    unset APPTAINER_BINDPATH APPTAINER_BIND
    unset SINGULARITY_BINDPATH SINGULARITY_BIND
    export APPTAINER_TMPDIR=/var/tmp

    exec /usr/bin/apptainer "$@"
fi

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
MOUNTS_FILE="$SCRIPT_DIR/MOUNTS.txt"

MOUNTS=("$HOST_HOME" /private/tmp)

# Load optional mount paths.
if [[ -f "$MOUNTS_FILE" ]]; then
    while IFS= read -r path || [[ -n "$path" ]]; do
        path="${path%$'\r'}"
        [[ -z "${path//[[:space:]]/}" || "$path" == \#* ]] && continue
        MOUNTS+=("${path%/}")
    done < "$MOUNTS_FILE"
fi

# Validate read, write, and execute permissions.
for path in "${MOUNTS[@]}"; do
    mountpoint -q -- "$path" && [[ -r "$path" && -w "$path" && -x "$path" ]] ||
        { echo "Error: required guest mount unavailable or not RWX: $path" >&2; exit 1; }

    options="$(findmnt -n -o OPTIONS --mountpoint "$path")"

    case ",$options," in
        *,ro,*|*,noexec,*)
            echo "Error: guest mount is read-only or noexec: $path" >&2
            exit 1
            ;;
    esac
done

# Configure writable container bindings.
BIND_PATH="$(IFS=,; printf '%s' "${MOUNTS[*]}")"

export APPTAINER_BINDPATH="$BIND_PATH${USER_BINDPATH:+,$USER_BINDPATH}"
export APPTAINER_BIND="$USER_BIND"
export APPTAINER_TMPDIR=/var/tmp

exec /usr/bin/apptainer "$@"
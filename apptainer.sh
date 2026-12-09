#!/usr/bin/env bash
# Launch Apptainer from macOS through Lima.
set -euo pipefail

INSTANCE="apptainer-macos"
export PATH="$HOME/.local/opt/lima/current/bin:/opt/homebrew/bin:$PATH"

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
SETUP_SCRIPT="$SCRIPT_DIR/setup_lima.sh"
MOUNTS_FILE="$SCRIPT_DIR/MOUNTS.txt"
WORKDIR="$(pwd -P)"

MOUNTS=("$HOME" /private/tmp)
WORKDIR_SHARED=false

# Require Apple Silicon macOS.
[[ "$(uname -s)" == "Darwin" &&
    "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" == "1" ]] ||
    { echo "Error: Apple Silicon macOS is required." >&2; exit 1; }

[[ "$(uname -m)" == "arm64" ]] || exec /usr/bin/arch -arm64 /bin/bash "$0" "$@"

# Load optional mount paths.
if [[ -f "$MOUNTS_FILE" ]]; then
    while IFS= read -r path || [[ -n "$path" ]]; do
        path="${path%$'\r'}"
        [[ -z "${path//[[:space:]]/}" || "$path" == \#* ]] && continue
        MOUNTS+=("${path%/}")
    done < "$MOUNTS_FILE"
fi

# Validate host mounts and working directory.
for path in "${MOUNTS[@]}"; do
    [[ -d "$path" ]] || { echo "Error: mount unavailable: $path" >&2; exit 1; }

    if [[ "$path" == /Volumes/* ]]; then
        [[ "$(stat -f '%d' "$path")" != "$(stat -f '%d' /Volumes)" ]] ||
            { echo "Error: required volume is not mounted: $path" >&2; exit 1; }
    fi

    case "$WORKDIR" in
        "$path"|"$path"/*)
            WORKDIR_SHARED=true
            ;;
    esac
done

[[ "$WORKDIR_SHARED" == true ]] ||
    { echo "Error: working directory is not shared with Lima: $WORKDIR" >&2; exit 1; }

# Install Lima and Apptainer if unavailable.
if ! command -v limactl >/dev/null 2>&1 ||
    [[ "$(limactl list --quiet "$INSTANCE" 2>/dev/null)" != "$INSTANCE" ]]; then
    /bin/bash "$SETUP_SCRIPT" >&2
elif [[ "$(limactl list --format '{{ .Status }}' "$INSTANCE")" != "Running" ]]; then
    limactl start --tty=false "$INSTANCE" >&2
fi

exec limactl shell --workdir "$WORKDIR" "$INSTANCE" \
    /bin/bash "$SCRIPT_DIR/lima_helper.sh" \
    "$HOME" "${APPTAINER_BINDPATH:-}" "${APPTAINER_BIND:-}" "$@"
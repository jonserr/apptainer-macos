#!/usr/bin/env bash
# Install pinned Lima and Apptainer releases on Apple Silicon.
# https://github.com/lima-vm/lima/releases/tag/v2.3.1
# https://github.com/apptainer/apptainer/releases/tag/v1.6.0
# https://lima-vm.io/docs/reference/limactl_start/
# https://apptainer.org/docs/admin/main/installation.html
set -euo pipefail

LIMA_VERSION="2.3.1"
APPTAINER_VERSION="1.6.0"
LIMA_SHA256="79d2b6c357cfd1c4a93ead440d7f545c5b5e159d1c2090c4a2b418cfa4198bc1"

VM_DISK_GB=200
VM_MEMORY_GB=24
VM_CPUS=8

LIMA_ROOT="$HOME/.local/opt/lima"
LIMA_PREFIX="$LIMA_ROOT/$LIMA_VERSION"
LIMACTL="$LIMA_PREFIX/bin/limactl"
LIMA_CURRENT="$LIMA_ROOT/current"
LIMA_BIN="$LIMA_CURRENT/bin"

INSTANCE="apptainer-macos"

BIN_DIR="$HOME/.local/bin"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
APPTAINER_TARGET="$BIN_DIR/apptainer.sh"
APPTAINER_LINK="$BIN_DIR/apptainer"
MOUNTS_FILE="$SCRIPT_DIR/MOUNTS.txt"

MOUNTS=("$HOME" /private/tmp)
MOUNT_ARGS=()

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

if ! command -v brew >/dev/null && [[ ! -x /opt/homebrew/bin/brew ]]; then
    installer="$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
    /bin/bash -c "$installer"
fi

[[ ! -x /opt/homebrew/bin/brew ]] || eval "$(/opt/homebrew/bin/brew shellenv)"

installed_formulas="$(brew list --formula)"
if ! grep -Fxq squashfs <<< "$installed_formulas"; then
    brew install squashfs
fi

# Validate mount paths and configure writable mounts.
for path in "${MOUNTS[@]}"; do
    [[ "$path" == /* && "$path" != / && "$path" != *:* && "$path" != *,* && -d "$path" ]] ||
        { echo "Error: invalid mount directory: $path" >&2; exit 1; }

    if [[ "$path" == /Volumes/* ]]; then
        [[ "$(stat -f '%d' "$path")" != "$(stat -f '%d' /Volumes)" ]] ||
            { echo "Error: required volume is not mounted: $path" >&2; exit 1; }
    fi

    MOUNT_ARGS+=(--mount-only "$path:w")
done

# Install or update executable scripts.
mkdir -p "$BIN_DIR"

for name in apptainer.sh setup_lima.sh lima_helper.sh; do
    src="$SCRIPT_DIR/$name"
    dst="$BIN_DIR/$name"

    [[ -f "$src" && -r "$src" ]] || { echo "Error: cannot read $src" >&2; exit 1; }

    if [[ ! -e "$dst" ]]; then
        cp "$src" "$dst"
    elif cmp -s "$src" "$dst"; then
        : # Already identical.
    else
        status=$?
        [[ "$status" -eq 1 ]] || { echo "Error comparing $src and $dst" >&2; exit "$status"; }
        cp "$src" "$dst"
    fi

    [[ -x "$dst" ]] || chmod +x "$dst"
done

# Create or update the Apptainer symbolic link.
if [[ -L "$APPTAINER_LINK" && "$APPTAINER_LINK" -ef "$APPTAINER_TARGET" ]]; then
    : # Already linked correctly.
elif [[ -e "$APPTAINER_LINK" && ! -L "$APPTAINER_LINK" ]]; then
    echo "Error: $APPTAINER_LINK exists and is not a symbolic link." >&2
    exit 1
else
    ln -sfn "$APPTAINER_TARGET" "$APPTAINER_LINK"
fi

# Ensure the executable directory is on PATH.
PATH_ENTRY='export PATH="$HOME/.local/bin:$HOME/.local/opt/lima/current/bin:$PATH"'

for profile in "$HOME/.zshrc" "$HOME/.bashrc" "$HOME/.bash_profile"; do
    [[ -f "$profile" ]] || touch "$profile"
    grep -Fxq "$PATH_ENTRY" "$profile" || printf '\n%s\n' "$PATH_ENTRY" >> "$profile"
done

export PATH="$BIN_DIR:$LIMA_BIN:$PATH"

# Install the pinned Lima release if missing or mismatched.
if [[ ! -x "$LIMACTL" ]] ||
    [[ "$("$LIMACTL" --version 2>/dev/null)" != "limactl version $LIMA_VERSION" ]]; then
    echo "Installing Lima $LIMA_VERSION..."

    ARCHIVE="lima-$LIMA_VERSION-Darwin-arm64.tar.gz"
    URL="https://github.com/lima-vm/lima/releases/download/v$LIMA_VERSION/$ARCHIVE"
    TEMP_DIR="$(mktemp -d)"
    trap 'rm -rf -- "$TEMP_DIR"' EXIT

    curl -fsSL --retry 3 "$URL" -o "$TEMP_DIR/$ARCHIVE"
    printf '%s  %s\n' "$LIMA_SHA256" "$TEMP_DIR/$ARCHIVE" | shasum -a 256 -c -

    mkdir -p "$LIMA_PREFIX"
    tar -xzf "$TEMP_DIR/$ARCHIVE" -C "$LIMA_PREFIX"
fi

# Verify the installed Lima version.
[[ "$("$LIMACTL" --version)" == "limactl version $LIMA_VERSION" ]] ||
    { echo "Error: expected Lima $LIMA_VERSION." >&2; exit 1; }

# Expose Lima through a version-independent path.
[[ ! -e "$LIMA_ROOT/current" || -L "$LIMA_ROOT/current" ]] ||
    { echo "Error: $LIMA_ROOT/current is not a symbolic link." >&2; exit 1; }

[[ -L "$LIMA_ROOT/current" && "$(readlink "$LIMA_ROOT/current")" == "$LIMA_PREFIX" ]] ||
    ln -sfn "$LIMA_PREFIX" "$LIMA_ROOT/current"

# Create or update the Apptainer virtual machine.
INSTANCES="$("$LIMACTL" list --quiet)"

if ! grep -Fxq "$INSTANCE" <<< "$INSTANCES"; then
    "$LIMACTL" start --tty=false \
        --name="$INSTANCE" \
        --vm-type=vz \
        --arch=aarch64 \
        --disk="$VM_DISK_GB" \
        --memory="${VM_MEMORY_GB}G" \
         --cpus "$VM_CPUS" \
        --mount-type=virtiofs \
        "${MOUNT_ARGS[@]}" \
        template:apptainer
else
    CURRENT_MOUNTS="$("$LIMACTL" list "$INSTANCE" \
        --format '{{range .Config.Mounts}}{{.Location}}|{{.MountPoint}}|{{.Writable}}{{"\n"}}{{end}}' |
        sed '/^$/d' | sort)"

    EXPECTED_MOUNTS="$(for path in "${MOUNTS[@]}"; do
        printf '%s|%s|true\n' "$path" "$path"
    done | sort -u)"

    if [[ "$CURRENT_MOUNTS" != "$EXPECTED_MOUNTS" ]]; then
        echo "Updating Lima mount configuration..."

        if [[ "$("$LIMACTL" list --format '{{ .Status }}' "$INSTANCE")" == "Running" ]]; then
            "$LIMACTL" stop "$INSTANCE"
        fi

        "$LIMACTL" edit --tty=false "$INSTANCE" "${MOUNT_ARGS[@]}"
    fi

    if [[ "$("$LIMACTL" list --format '{{ .Status }}' "$INSTANCE")" != "Running" ]]; then
        "$LIMACTL" start --tty=false "$INSTANCE"
    fi
fi

# Synchronize the optional mount configuration.
if [[ -f "$MOUNTS_FILE" ]]; then
    if ! cmp -s "$MOUNTS_FILE" "$BIN_DIR/MOUNTS.txt"; then
        cp "$MOUNTS_FILE" "$BIN_DIR/MOUNTS.txt"
    fi
else
    rm -f "$BIN_DIR/MOUNTS.txt"
fi

# Check the installed Apptainer version.
CURRENT_APPTAINER_VERSION="$("$LIMACTL" shell --workdir / "$INSTANCE" \
    /usr/bin/apptainer --version 2>/dev/null || true)"

# Exit if both pinned versions are already installed.
if [[ "$CURRENT_APPTAINER_VERSION" == "apptainer version $APPTAINER_VERSION" ]]; then
    echo "Lima $LIMA_VERSION and Apptainer $APPTAINER_VERSION are already installed."
    exit 0
fi

# Install or update Apptainer to the pinned version.
echo "Installing Apptainer $APPTAINER_VERSION..."

"$LIMACTL" shell --workdir / "$INSTANCE" sudo apt-get update

PACKAGE_VERSION="$("$LIMACTL" shell --workdir / "$INSTANCE" apt-cache madison apptainer |
    awk -v v="$APPTAINER_VERSION" '{c=$3; sub(/^[0-9]+:/, "", c)} (c==v || index(c,v "-")==1 || index(c,v "+")==1) && !found++ {print $3}')"

[[ -n "$PACKAGE_VERSION" ]] ||
    { echo "Error: Apptainer $APPTAINER_VERSION is unavailable in the package repository." >&2; exit 1; }

"$LIMACTL" shell --workdir / "$INSTANCE" \
    sudo apt-get install -y --allow-downgrades "apptainer=$PACKAGE_VERSION"

# Verify the installed Apptainer version.
CURRENT_APPTAINER_VERSION="$("$LIMACTL" shell --workdir / "$INSTANCE" \
    /usr/bin/apptainer --version)"

[[ "$CURRENT_APPTAINER_VERSION" == "apptainer version $APPTAINER_VERSION" ]] ||
    { echo "Error: expected Apptainer $APPTAINER_VERSION, found $CURRENT_APPTAINER_VERSION." >&2; exit 1; }

echo "Successfully installed Lima $LIMA_VERSION and Apptainer $APPTAINER_VERSION."
exit 0

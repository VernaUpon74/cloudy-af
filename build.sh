#!/bin/bash

# Build script for Cloudy-af: Docker-based Tauri build + Flatpak or AppImage.
#
# Usage: ./build.sh [appimage|flatpak] [-y|-n] [--experimental|--skip]
#   -y / --experimental  enable experimental patches, skip prompts
#   -n / --skip          disable experimental patches, skip prompts
#   With no arguments the original interactive prompts are used.
#   Env: CLOUDY_TOOLBOX — toolbox container used for the AppImage deploy/pack
#        stage (default: arcticfox-build when it exists, else host mode).

set -e  # Exit on any error

BUILD_TARGET=""
ENABLE_PATCHES=""
ASSUME_YES=false
for arg in "$@"; do
    case "$arg" in
        appimage|flatpak) BUILD_TARGET="$arg" ;;
        --appimage)       BUILD_TARGET="appimage" ;;
        --flatpak)        BUILD_TARGET="flatpak" ;;
        --experimental|-y) ENABLE_PATCHES=true;  ASSUME_YES=true ;;
        --skip|--standard|-n) ENABLE_PATCHES=false; ASSUME_YES=true ;;
        -h|--help)
            sed -n '3,10p' "$0" | sed 's/^# \{0,1\}//'
            exit 0 ;;
        *) echo "Unknown argument: $arg (try --help)" >&2; exit 2 ;;
    esac
done

# Get the directory where this script is located
echo "================================================"
echo "BUILDING CLOUDY-AF APPLICATION"
echo "================================================"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" &> /dev/null && pwd)"
MAIN_REPO_DIR="$SCRIPT_DIR"

# Check if Docker is available and accessible
if command -v docker &> /dev/null; then
    echo "Docker is available ✓"
    # Test if we can access Docker daemon
    if ! docker info > /dev/null 2>&1; then
        # Fallback 1: rootless Podman docker-compatible socket — no docker
        # group membership or root daemon required.
        PODMAN_SOCK="/run/user/$(id -u)/podman/podman.sock"
        if command -v podman &> /dev/null; then
            systemctl --user enable --now podman.socket &> /dev/null
            if [ -S "$PODMAN_SOCK" ] && \
               DOCKER_HOST="unix://$PODMAN_SOCK" docker info > /dev/null 2>&1; then
                export DOCKER_HOST="unix://$PODMAN_SOCK"
                echo "Using rootless Podman socket ($DOCKER_HOST) ✓"
            fi
        fi
    fi

    if ! docker info > /dev/null 2>&1; then
        # Fallback 2: the user may have been added to the docker group AFTER
        # this login session started. Group membership only applies to new
        # sessions, but `sg docker` spawns a shell with the group active now.
        if ! id -nG | tr ' ' '\n' | grep -qx docker && \
           getent group docker | tr ',' '\n' | grep -qx "$USER"; then
            echo "You are in the docker group, but this shell session was started before"
            echo "the group was added. Re-running this script with the docker group active..."
            echo ""
            exec sg docker -c "\"$0\" $*"
        fi

        echo "Error: Cannot access Docker daemon or a Podman socket."
        echo "  - Rootless option (no root needed): install podman and re-run this script"
        echo "  - Docker option: sudo systemctl start docker && sudo usermod -aG docker $USER"
        exit 1
    fi
else
    echo "Error: Docker not found. Please install Docker to use this build script."
    exit 1
fi

# Prompt for build target (skipped when given on the command line)
if [ -n "$BUILD_TARGET" ]; then
    echo "Build target: $BUILD_TARGET"
else
    echo ""
    echo "Select build target:"
    echo "1) Flatpak (recommended for Linux desktop environments)"
    echo "2) AppImage (recommended for portable distribution)"
    if [ "$ASSUME_YES" = true ]; then
        BUILD_TARGET="flatpak"
        echo "Non-interactive mode: defaulting to Flatpak"
    else
        read -p "Enter choice (1 or 2): " build_choice

        case $build_choice in
            1)
                BUILD_TARGET="flatpak"
                echo "Selected: Flatpak build"
                ;;
            2)
                BUILD_TARGET="appimage"
                echo "Selected: AppImage build"
                ;;
            *)
                echo "Invalid choice. Defaulting to Flatpak."
                BUILD_TARGET="flatpak"
                ;;
        esac
    fi
fi

# Prompt for patches (skipped when --patches/--no-patches was given)
if [ -n "$ENABLE_PATCHES" ]; then
    echo "Experimental patches: $ENABLE_PATCHES"
else
    echo ""
    echo "Experimental patches support:"
    echo "WARNING: Experimental patches may cause instability or break functionality!"
    sleep 1
    echo "This option is intended for advanced users only."
    echo "Recovery Tool in FW Editor when device bootloops."
    sleep 2
    if [ "$ASSUME_YES" = true ]; then
        ENABLE_PATCHES=false
        echo "Non-interactive mode: patches disabled"
    else
        read -p "Enable experimental patches? (y/N): " patches_choice
        if [[ $patches_choice =~ ^[Yy]$ ]]; then
            ENABLE_PATCHES=true
        else
            ENABLE_PATCHES=false
        fi
    fi
fi

if [ "$ENABLE_PATCHES" = true ]; then
    echo "Experimental patches enabled ✓"
else
    echo "Experimental patches disabled"
fi

echo ""
echo "================================================"
echo "BUILD CONFIGURATION SUMMARY"
echo "================================================"
echo "Build Target: $BUILD_TARGET"
echo "Experimental Patches: $ENABLE_PATCHES"
echo "Repository Directory: $MAIN_REPO_DIR"
echo "Script Directory: $SCRIPT_DIR"
echo "================================================"

# --- Disk space check ---------------------------------------------------
# Ensures enough free space before a build; offers to clear caches if not.
# MIN_BUILD_SPACE_MB: minimum free MB required for the build to succeed.
check_disk_space() {
    local min_mb=${1:-5120}  # default 5 GB
    local mount_point="${2:-.}"

    local avail_kb
    avail_kb=$(df --output=avail "$mount_point" 2>/dev/null | tail -1 | tr -d ' ')
    if [ -z "$avail_kb" ]; then
        echo "WARNING: could not determine free disk space — skipping check."
        return 0
    fi

    local avail_mb=$((avail_kb / 1024))
    if [ "$avail_mb" -ge "$min_mb" ]; then
        echo "Free disk space: ${avail_mb} MB (>= ${min_mb} MB required) ✓"
        return 0
    fi

    echo ""
    echo "⚠  Low disk space: ${avail_mb} MB free, ${min_mb} MB required for this build."
    echo ""
    echo "The following caches can be cleared to reclaim space:"
    echo "  - pip cache           (~$(du -sm ~/.cache/pip 2>/dev/null | cut -f1 || echo 0) MB)"
    echo "  - npm cache           (~$(du -sm ~/.npm/_cacache 2>/dev/null | cut -f1 || echo 0) MB)"
    echo "  - cargo registry      (~$(du -sm ~/.cargo/registry 2>/dev/null | cut -f1 || echo 0) MB)"
    echo "  - flatpak-builder     (~$(du -sm .flatpak-builder 2>/dev/null | cut -f1 || echo 0) MB)"
    echo "  - flatpak cache       (~$(du -sm ~/.cache/flatpak 2>/dev/null | cut -f1 || echo 0) MB)"
    echo "  - node-gyp cache      (~$(du -sm ~/.cache/node-gyp 2>/dev/null | cut -f1 || echo 0) MB)"
    echo "  - electron cache      (~$(du -sm ~/.cache/electron 2>/dev/null | cut -f1 || echo 0) MB)"
    echo "  - uv cache            (~$(du -sm ~/.cache/uv 2>/dev/null | cut -f1 || echo 0) MB)"
    echo "  - playwright cache    (~$(du -sm ~/.cache/ms-playwright 2>/dev/null | cut -f1 || echo 0) MB)"
    echo ""

    if [ "$ASSUME_YES" = true ]; then
        echo "Non-interactive mode: clearing all caches..."
    else
        read -p "Clear these caches now? (Y/n): " clear_choice
        if [[ "$clear_choice" =~ ^[Nn]$ ]]; then
            echo "Aborting build — not enough free space."
            exit 1
        fi
    fi

    echo "Clearing caches..."
    rm -rf ~/.cache/pip
    rm -rf ~/.npm/_cacache
    rm -rf ~/.cargo/registry
    rm -rf .flatpak-builder
    rm -rf ~/.cache/flatpak
    rm -rf ~/.cache/node-gyp
    rm -rf ~/.cache/electron
    rm -rf ~/.cache/electron-builder
    rm -rf ~/.cache/uv
    rm -rf ~/.cache/ms-playwright
    echo "Caches cleared."

    # Re-check
    avail_kb=$(df --output=avail "$mount_point" 2>/dev/null | tail -1 | tr -d ' ')
    avail_mb=$((avail_kb / 1024))
    if [ "$avail_mb" -lt "$min_mb" ]; then
        echo "ERROR: still only ${avail_mb} MB free after clearing caches (need ${min_mb} MB)."
        echo "Free up disk space manually and try again."
        exit 1
    fi
    echo "Free disk space after cleanup: ${avail_mb} MB ✓"
}

# Set patches in local-flags.json
if [ "$ENABLE_PATCHES" = true ]; then
    echo '{"patches": true}' > "$MAIN_REPO_DIR/local-flags.json"
    echo "Enabled experimental patches in local-flags.json"
else
    echo '{"patches": false}' > "$MAIN_REPO_DIR/local-flags.json"
    echo "Disabled experimental patches in local-flags.json"
fi

# Create builds directory if it doesn't exist
BUILD_DIR="$MAIN_REPO_DIR/builds"
mkdir -p "$BUILD_DIR"

# Extract version (portable: python is not guaranteed; grep/sed are POSIX).
VERSION=$(grep -o '"version": *"[^"]*"' "$MAIN_REPO_DIR/package.json" | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
if [ -z "$VERSION" ]; then
    # Fall back to the Tauri config before any hardcoded default — a stale
    # default would silently mislabel release artifacts.
    VERSION=$(grep -o '"version": *"[^"]*"' "$MAIN_REPO_DIR/src-tauri/tauri.conf.json" | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
fi
if [ -z "$VERSION" ]; then
    echo "ERROR: could not determine app version from package.json" >&2
    exit 1
fi

echo "Version: $VERSION"
echo "Repository: $MAIN_REPO_DIR"

# Set default to local build unless explicitly requested
DOCKER_BUILD=1

if [ "$DOCKER_BUILD" = "1" ]; then
    echo "Using Docker build approach for consistent dependencies..."
    
    # The Tauri binary embeds dist/ at compile time (ADR-007 custom-protocol
    # build), so a stale dist/ means the AppImage silently ships old frontend
    # code (and ignores local-flags.json via the __CLOUDY_PATCHES__ vite
    # define). Rebuild dist/ whenever any frontend source is newer.
    cd "$MAIN_REPO_DIR"
    if [ ! -f dist/index.html ] || \
       [ -n "$(find src index.html vite.config.js public -newer dist/index.html -print -quit 2>/dev/null)" ]; then
        echo "dist/ is missing or stale — rebuilding frontend..."
        npm run build
    else
        echo "dist/ is up to date ($(stat -c '%y' dist/index.html | cut -d. -f1))"
    fi

    # Create temporary directory for the Docker build
    TEMP_DIR=$(mktemp -d)
    echo "Using temporary directory: $TEMP_DIR"
    
    # Copy source files to temp directory, replicating the repo layout:
    # tauri.conf.json references sibling paths (../dist, ../public,
    # ../resources, ../sidecar), so src-tauri must sit next to them.
    if [ -d "$MAIN_REPO_DIR/src-tauri" ]; then
        mkdir -p "$TEMP_DIR/src-tauri"
        cp -r "$MAIN_REPO_DIR/src-tauri/"* "$TEMP_DIR/src-tauri/"
        # The build context must not include local build artifacts
        # (target/ can be several GB).
        rm -rf "$TEMP_DIR/src-tauri/target" "$TEMP_DIR/src-tauri/gen"
        echo "Copied src-tauri to temp directory"
    else
        echo "Error: src-tauri directory not found in $MAIN_REPO_DIR"
        exit 1
    fi

    for dir in dist public resources sidecar; do
        if [ -d "$MAIN_REPO_DIR/$dir" ]; then
            cp -r "$MAIN_REPO_DIR/$dir" "$TEMP_DIR/"
            echo "Copied $dir to temp directory"
        else
            echo "Warning: $dir directory not found in $MAIN_REPO_DIR (referenced by tauri.conf.json)"
        fi
    done
    # cargo build only validates that resource paths exist — node_modules
    # is dead weight in the build context (hundreds of MB).
    rm -rf "$TEMP_DIR/sidecar/node_modules"
    echo "Note: dist/ is used as-is — run 'npm run build' first if frontend sources changed."

    # Copy package.json and local-flags.json
    if [ -f "$MAIN_REPO_DIR/package.json" ]; then
        cp "$MAIN_REPO_DIR/package.json" "$TEMP_DIR/"
        echo "Copied package.json to temp directory"
    fi

    if [ -f "$MAIN_REPO_DIR/local-flags.json" ]; then
        cp "$MAIN_REPO_DIR/local-flags.json" "$TEMP_DIR/"
        echo "Copied local-flags.json to temp directory"
    fi
    
    # Create Dockerfile for the build
    cat > "$TEMP_DIR/Dockerfile" << 'EOFDOCKER'
FROM debian:bookworm-slim AS build

RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential \
    pkg-config \
    libwebkit2gtk-4.1-dev \
    libjavascriptcoregtk-4.1-dev \
    libsoup-3.0-dev \
    libssl-dev \
    libudev-dev \
    curl \
    ca-certificates \
    file \
    && rm -rf /var/lib/apt/lists/*

RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs \
    | sh -s -- -y --profile minimal --default-toolchain stable
ENV PATH="/root/.cargo/bin:$PATH"

WORKDIR /app
COPY . .
WORKDIR /app/src-tauri
# tauri/custom-protocol is MANDATORY (ADR-007): without it the binary is a
# dev-mode build that loads the frontend from http://localhost:1420.
RUN cargo build --release --features tauri/custom-protocol

FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends \
    libwebkit2gtk-4.1-0 \
    libjavascriptcoregtk-4.1-0 \
    libsoup-3.0-0 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY --from=build /app/src-tauri/target/release/cloudy-af .
CMD ["./cloudy-af"]
EOFDOCKER
    
    # Build with Docker
    cd "$TEMP_DIR"
    echo "Building Docker image..."
    # --load: with the buildx container driver the image otherwise stays in
    # the build cache and docker run can't find it locally.
    docker build --load -t cloudy-af-build .
    
    # Extract the binary from the image. Use create+cp instead of a volume
    # mount: rootless podman + SELinux denies in-container writes to /output.
    echo "Extracting built binary..."
    CONTAINER_ID=$(docker create cloudy-af-build)
    docker cp "$CONTAINER_ID:/app/cloudy-af" "$TEMP_DIR/cloudy-af"
    docker rm "$CONTAINER_ID" > /dev/null
    
    # Copy the binary to original location for AppImage creation
    cd "$MAIN_REPO_DIR"
    mkdir -p "src-tauri/target/release/"
    cp "$TEMP_DIR/cloudy-af" "src-tauri/target/release/cloudy-af"
    
    # Clean up temp directory
    rm -rf "$TEMP_DIR"
    
    echo "Docker build completed successfully"
else
    echo "Using local build approach (requires all dependencies installed)"
fi

# Build the Tauri binary locally only when the Docker stage didn't already
# produce it — the host lacks the GTK/soup/dbus/udev dev libraries.
if [ "$DOCKER_BUILD" != "1" ]; then
    echo "Building fresh Tauri binary..."

    # Detect toolbox for cargo build — the host lacks GTK/soup dev libs.
    CARGO_TOOLBOX="${CLOUDY_TOOLBOX:-}"
    if [ -z "$CARGO_TOOLBOX" ] && command -v toolbox >/dev/null 2>&1; then
        if toolbox list -c 2>/dev/null | grep -q arcticfox-build; then
            CARGO_TOOLBOX="arcticfox-build"
        fi
    fi

    cd "$MAIN_REPO_DIR"
    if [ -n "$CARGO_TOOLBOX" ]; then
        echo "Building inside toolbox '$CARGO_TOOLBOX' (host lacks GTK dev libs)..."
        toolbox run -c "$CARGO_TOOLBOX" sh -c \
            "cd src-tauri && cargo build --release --features tauri/custom-protocol"
    else
        npm run tauri:build -- --no-bundle
    fi

    if [ $? -ne 0 ]; then
        echo "ERROR: Tauri build failed!"
        exit 1
    fi

    echo "✓ Tauri build completed successfully"
else
    echo "Skipping local Tauri build — using the Docker-built binary."
fi

# Create appropriate output based on user choice
echo "Creating $BUILD_TARGET..."

# Pre-build disk space check — AppImage needs ~5 GB, Flatpak needs ~5 GB.
if [ "$BUILD_TARGET" = "appimage" ]; then
    check_disk_space 5120 "$MAIN_REPO_DIR"
elif [ "$BUILD_TARGET" = "flatpak" ]; then
    check_disk_space 5120 "$MAIN_REPO_DIR"
fi

if [ "$BUILD_TARGET" = "appimage" ]; then
    # Real AppImage via linuxdeploy, following the documented procedure in
    # AGENTS.md: host GL/EGL stack EXCLUDED (NVIDIA webprocess crash fix),
    # node runtime bundled for the sidecar, `put` symlink fixed, PATH hook.
    
    # Check if binary exists
    if [ ! -f "$MAIN_REPO_DIR/src-tauri/target/release/cloudy-af" ]; then
        echo "ERROR: Tauri binary not found!"
        exit 1
    fi

    # Toolbox selection: CLOUDY_TOOLBOX env wins; default to the project's
    # arcticfox-build container; else auto-detect the only existing toolbox;
    # else fall back to running linuxdeploy on the host directly (works on
    # ordinary dev machines where libwebkit2gtk-4.1 is a system package).
    TOOLBOX_NAME="${CLOUDY_TOOLBOX:-}"
    if [ -z "$TOOLBOX_NAME" ] && command -v toolbox >/dev/null 2>&1; then
        if toolbox list -c 2>/dev/null | grep -q arcticfox-build; then
            TOOLBOX_NAME="arcticfox-build"
        else
            # Exactly one non-host toolbox? Use it. Zero or many: host mode.
            # NB: `toolbox list -c` prints a header row ("CONTAINER ID  CONTAINER
            # NAME  ..."), so counting AND the name column must skip it —
            # counting the header made this detector miss a single container
            # entirely (live-tested: exactly one toolbox -> host mode -> the
            # deploy stage below died calling `toolbox run -c ''`).
            N=$(toolbox list -c 2>/dev/null | tail -n +2 | grep -c .)
            if [ "$N" -eq 1 ]; then
                TOOLBOX_NAME=$(toolbox list -c 2>/dev/null | tail -n +2 | awk 'NR==1{print $2}')
            fi
        fi
    fi
    if [ -n "$TOOLBOX_NAME" ] && ! toolbox list -c 2>/dev/null | grep -q "$TOOLBOX_NAME"; then
        echo "ERROR: toolbox '$TOOLBOX_NAME' not found (CLOUDY_TOOLBOX=$CLOUDY_TOOLBOX)"
        exit 1
    fi

    # Prerequisite tools for linuxdeploy. Inside a toolbox they must exist
    # THERE (the host having them is not enough); try a dnf install
    # automatically, fail with clear instructions otherwise.
    # (gdk-pixbuf-query-loaders is deliberately NOT required: the gtk plugin
    # only warns when it is missing, and some distros ship it -64-suffixed.)
    check_tools() {
        local missing=""
        for t in desktop-file-validate update-desktop-database file; do
            command -v "$t" >/dev/null 2>&1 || missing="$missing $t"
        done
        [ -n "$missing" ] && { echo "$missing"; return 1; } || return 0
    }
    if [ -n "$TOOLBOX_NAME" ]; then
        if ! toolbox run -c "$TOOLBOX_NAME" sh -c "$(declare -f check_tools); check_tools" >/dev/null 2>&1; then
            echo "Installing linuxdeploy prerequisites into toolbox '$TOOLBOX_NAME'..."
            toolbox run -c "$TOOLBOX_NAME" sudo dnf install -y --quiet \
                desktop-file-utils gdk-pixbuf2 appstream file >/dev/null 2>&1 || true
            if ! toolbox run -c "$TOOLBOX_NAME" sh -c "$(declare -f check_tools); check_tools" >/dev/null 2>&1; then
                echo "ERROR: missing in toolbox '$TOOLBOX_NAME':$(toolbox run -c "$TOOLBOX_NAME" sh -c "$(declare -f check_tools); check_tools" 2>/dev/null)"
                echo "Install manually: toolbox run -c $TOOLBOX_NAME sudo dnf install desktop-file-utils gdk-pixbuf2 appstream file"
                exit 1
            fi
        fi
        echo "Toolbox '$TOOLBOX_NAME' prerequisites OK ✓"
    elif ! check_tools >/dev/null 2>&1; then
        echo "ERROR: missing on host:$(check_tools) — install desktop-file-utils gdk-pixbuf2 appstream file"
        exit 1
    fi

    # linuxdeploy tooling: auto-extract the cached AppImage if the extracted
    # tree is missing (previously this was a dead end requiring a manual
    # tauri bundler run first).
    SQ="$HOME/.cache/tauri/squashfs-root"
    if [ ! -x "$SQ/usr/bin/linuxdeploy" ]; then
        LD_APPIMG="$HOME/.cache/tauri/linuxdeploy-x86_64.AppImage"
        if [ -f "$LD_APPIMG" ]; then
            echo "Extracting linuxdeploy tooling from cached AppImage..."
            rm -rf "$SQ"
            (cd "$HOME/.cache/tauri" && APPIMAGE_EXTRACT_AND_RUN=1 "$LD_APPIMG" --appimage-extract >/dev/null)
        fi
        if [ ! -x "$SQ/usr/bin/linuxdeploy" ]; then
            echo "ERROR: linuxdeploy tooling not found at $SQ"
            echo "Provide $LD_APPIMG (download from https://github.com/linuxdeploy/linuxdeploy/releases),"
            echo "or run 'npm run tauri:build -- --bundles appimage' once (it extracts the tooling even on failure)."
            exit 1
        fi
        echo "linuxdeploy tooling ready at $SQ ✓"
    fi

    # Assemble a fresh AppDir (single-use — never re-run linuxdeploy on a
    # processed AppDir). NB: the work dir must be under $HOME — the toolbox
    # (arcticfox-build) that runs linuxdeploy shares the home dir but not /tmp.
    WORK_DIR=$(mktemp -d "$HOME/cloudy-af-appimage.XXXXXX")
    # Remove the work dir on any exit — including failures BEFORE the collect
    # stage below (a failed deploy otherwise leaves a ~200 MB AppDir behind).
    trap 'rm -rf "$WORK_DIR"' EXIT
    APPDIR="$WORK_DIR/Cloudy AF.AppDir"
    mkdir -p "$APPDIR/usr/bin" "$APPDIR/usr/lib/Cloudy AF" "$APPDIR/apprun-hooks"

    cp "$MAIN_REPO_DIR/src-tauri/target/release/cloudy-af" "$APPDIR/usr/bin/cloudy-af"

    # Resources, laid out as the Tauri bundler would (see tauri.conf.json).
    # NB: `[ -d x ] && cp` as a bare statement would trip `set -e` when the
    # dir is missing, hence the if form.
    if [ -f "$MAIN_REPO_DIR/public/default.afc.json" ]; then
        cp "$MAIN_REPO_DIR/public/default.afc.json" "$APPDIR/usr/lib/Cloudy AF/"
    fi
    if [ -d "$MAIN_REPO_DIR/public/i18n" ]; then
        cp -r "$MAIN_REPO_DIR/public/i18n" "$APPDIR/usr/lib/Cloudy AF/"
    fi
    for res in definitions patches firmware animations; do
        if [ -d "$MAIN_REPO_DIR/resources/$res" ]; then
            cp -r "$MAIN_REPO_DIR/resources/$res" "$APPDIR/usr/lib/Cloudy AF/"
        else
            echo "Warning: resources/$res not found, skipping"
        fi
    done
    # Bundle the node runtime + HID sidecar via the canonical script
    # (scripts/prepare-linux-sidecar.sh). It copies the host's patched
    # node_modules verbatim and REFUSES to bundle unless the node-hid mutex
    # patch is present in HID.cc AND the addon binary is newer than it —
    # the verification gate added 2026-09-12 after the AppImage flicker
    # analysis (an unpatched addon SIGABRTs → device indicator flicker).
    bash "$MAIN_REPO_DIR/scripts/prepare-linux-sidecar.sh"
    # Static official Node build (no libnode.so dependency); must be the real
    # x86_64 binary, not a symlink, or appimagetool arch detection breaks.
    cp "$MAIN_REPO_DIR/src-tauri/binaries/linux/node" "$APPDIR/usr/bin/node"
    cp -a "$MAIN_REPO_DIR/src-tauri/binaries/linux/sidecar" "$APPDIR/usr/lib/Cloudy AF/sidecar"

    # Smoke-test the bundled runtime now (before packaging) — a truncated or
    # corrupt 102 MB node binary otherwise only fails at first launch.
    if ! "$APPDIR/usr/bin/node" -e "process.stdout.write(process.version + '\n')"; then
        echo "ERROR: bundled node runtime failed to execute" >&2
        exit 1
    fi

    # Safety net for the `put` module: the canonical script preserves symlinks
    # verbatim. The host's link is the fixed relative one, but if npm install
    # ever restores an absolute/broken link, re-point it at the bundled
    # put-replacement so the AppImage sidecar can always load it.
    PUT_LINK="$APPDIR/usr/lib/Cloudy AF/sidecar/node_modules/put"
    if [ "$(readlink "$PUT_LINK" 2>/dev/null)" != "../put-replacement" ]; then
        rm -rf "$PUT_LINK"
        ln -s ../put-replacement "$PUT_LINK"
        echo "Re-pointed sidecar put symlink at bundled put-replacement"
    fi

    # Desktop file and icon.
    cat > "$APPDIR/Cloudy AF.desktop" << 'EOFDESKTOP'
[Desktop Entry]
Type=Application
Name=Cloudy AF
Comment=Arctic Fox configuration tool
Exec=cloudy-af
Icon=cloudy-af
Categories=Utility;
Terminal=false
StartupWMClass=org.cloudy.af
EOFDESKTOP
    cp "$MAIN_REPO_DIR/src-tauri/icons/icon.png" "$APPDIR/Cloudy AF.png"

    # linuxdeploy deploys the icon by the desktop entry's Icon= basename
    # ("cloudy-af") into usr/share/icons/hicolor/<size>/apps — "Cloudy AF.png"
    # (with a space) does not match and aborts the whole build. Provide the
    # lowercase name at the PNG's actual size (read from the IHDR header —
    # no ImageMagick dependency), as well as a 64x64 fallback slot.
    ICON_W=$(od -An -tu1 -j16 -N8 "$MAIN_REPO_DIR/src-tauri/icons/icon.png" \
        | awk '{print $1*16777216 + $2*65536 + $3*256 + $4}')
    ICON_H=$(od -An -tu1 -j16 -N8 "$MAIN_REPO_DIR/src-tauri/icons/icon.png" \
        | awk '{print $5*16777216 + $6*65536 + $7*256 + $8}')
    ICON_DIR="$APPDIR/usr/share/icons/hicolor/${ICON_W}x${ICON_H}/apps"
    mkdir -p "$ICON_DIR"
    cp "$MAIN_REPO_DIR/src-tauri/icons/icon.png" "$ICON_DIR/cloudy-af.png"
    mkdir -p "$APPDIR/usr/share/icons/hicolor/64x64/apps"
    cp "$MAIN_REPO_DIR/src-tauri/icons/icon.png" \
        "$APPDIR/usr/share/icons/hicolor/64x64/apps/cloudy-af.png"

    # WebKit helper processes. Tauri's WebKitWebView spawns
    # WebKitNetworkProcess/WebKitWebProcess/WebKitGPUProcess at runtime from
    # usr/libexec/webkit2gtk-4.1 — linuxdeploy's gtk plugin does NOT bundle
    # them, so without this step the AppImage dies at startup with
    # "Failed to spawn child process .../WebKitNetworkProcess
    # (No such file or directory)". Copy them (and jsc/MiniBrowser, which the
    # known-good build ships) from the build environment — on Fedora the
    # helpers are in /usr/libexec/webkit2gtk-4.1 (the injected-bundle .so
    # stays in /usr/lib64/webkit2gtk-4.1 and is found via the library rpath).
    if [ -n "$TOOLBOX_NAME" ]; then
        echo "Bundling WebKit helper processes from toolbox..."
        toolbox run -c "$TOOLBOX_NAME" sh -c "
            set -e
            mkdir -p '$APPDIR/usr/libexec/webkit2gtk-4.1'
            cp -a /usr/libexec/webkit2gtk-4.1/. '$APPDIR/usr/libexec/webkit2gtk-4.1/' 2>/dev/null || \
            cp -a /usr/lib64/webkit2gtk-4.1/. '$APPDIR/usr/libexec/webkit2gtk-4.1/'
        "
    else
        for d in /usr/libexec/webkit2gtk-4.1 /usr/lib64/webkit2gtk-4.1 \
                 /usr/lib/x86_64-linux-gnu/webkit2gtk-4.1; do
            if [ -f "$d/WebKitNetworkProcess" ]; then
                mkdir -p "$APPDIR/usr/libexec/webkit2gtk-4.1"
                cp -a "$d/." "$APPDIR/usr/libexec/webkit2gtk-4.1/"
                break
            fi
        done
    fi
    WEBKIT_HELPERS="$APPDIR/usr/libexec/webkit2gtk-4.1/WebKitNetworkProcess"
    if [ ! -f "$WEBKIT_HELPERS" ]; then
        echo "WARNING: WebKit helper processes not found — the AppImage will fail at startup."
        echo "  Install the WebKit 4.1 runtime in the build environment (toolbox: sudo dnf install webkit2gtk4.1)."
    else
        echo "WebKit helpers bundled ✓ ($(ls "$APPDIR/usr/libexec/webkit2gtk-4.1" | tr '\n' ' '))"
        # The helpers' own library lookups must resolve against the AppDir
        # libs, and WEBKIT_EXEC_PATH points WebKit at the bundled directory
        # (the library otherwise builds a relative ./../libexec path that
        # does not exist once extracted).
        # Live-tested 2026-12-30 on a flatpak-centric host (no system
        # webkit2gtk-4.1): APPDIR is NOT always exported by the launcher
        # (desktop files, --appimage-extract-and-run) — without the fallback
        # WEBKIT_EXEC_PATH becomes "/usr/libexec/..." and the app dies with
        # "Failed to spawn child process ././/libexec/...". The helpers are
        # copied verbatim (no linuxdeploy rpath), so without
        # LD_LIBRARY_PATH they fail with "libwebkit2gtk-4.1.so.0: cannot
        # open shared object file". cd into the AppDir so the RELATIVE
        # Fedora WebKit paths (././/libexec, ././/lib64) resolve from any
        # launch cwd.
        cat > "$APPDIR/apprun-hooks/zz-webkit-helpers.sh" << 'EOFWBK'
# APPDIR is derived unconditionally from THIS file's BASH_SOURCE path using
# pure parameter expansion — no $0, no realpath/dirname lookups (the gtk
# plugin hook sources first and pre-sets APPDIR from a launcher-dependent
# $0, and ${APPDIR:-...} guards kept that junk under
# --appimage-extract-and-run).
_DIR="${BASH_SOURCE[0]}"           # <AppDir>/apprun-hooks/zz-webkit-helpers.sh
_DIR="${_DIR%/*}"                  # <AppDir>/apprun-hooks
export APPDIR="${_DIR%/*}"         # <AppDir>
# Honored by WebKit < 2.52 bundles; harmless otherwise.
export WEBKIT_EXEC_PATH="${APPDIR}/usr/libexec/webkit2gtk-4.1"
export LD_LIBRARY_PATH="${APPDIR}/usr/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
cd "${APPDIR}"
# WebKitGTK 2.52+ resolves the helper and injected-bundle directories ONLY
# from strings byte-patched into libwebkit2gtk at build time (upstream
# removed WEBKIT_EXEC_PATH). Create this launch's /tmp targets for the
# patched constants:
mkdir -p /tmp 2>/dev/null || true
ln -sfn "${APPDIR}/usr/libexec/webkit2gtk-4.1" "/tmp/.cloudy-af-wk-helpers."
ln -sfn "${APPDIR}/usr/lib64/webkit2gtk-4.1/injected-bundle" "/tmp/.cloudy-af-wk-injbundle............."
# Same reasoning as the Lutris AppImage: WebKit's own bubblewrap sandbox
# cannot reach FUSE-mounted AppDir filesystems, so the helpers would fail
# right after spawn on bwrap-enabled hosts — and an AppImage is already an
# unconfined user-space process.
export WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS=1
EOFWBK
        chmod +x "$APPDIR/apprun-hooks/zz-webkit-helpers.sh"

        # The Fedora WebKit build embeds a hardcoded relative helper path
        # "././/libexec/webkit2gtk-4.1" in the library.  At AppImage runtime
        # the helpers live under usr/libexec/ — create a root-level symlink
        # so the relative path resolves.  Same for the injected-bundle .so
        # (hardcoded at "././/lib64/webkit2gtk-4.1/injected-bundle/").
        ln -sfn usr/libexec "$APPDIR/libexec"
        ln -sfn usr/lib64   "$APPDIR/lib64"
        # Copy the injected-bundle .so into the expected lib64 subtree so
        # the symlink above resolves to a real file at runtime. On a
        # flatpak-centric host the .so exists only inside the build
        # toolbox (the shipped 1.2.1 silently shipped WITHOUT the bundle:
        # WebKit logged "Error loading the injected bundle" at launch),
        # so source it from the toolbox exactly like the helpers above.
        IB_DST="$APPDIR/usr/lib64/webkit2gtk-4.1/injected-bundle"
        if [ -n "$TOOLBOX_NAME" ]; then
            toolbox run -c "$TOOLBOX_NAME" sh -c "
                set -e
                mkdir -p '$IB_DST'
                cp -a /usr/lib64/webkit2gtk-4.1/injected-bundle/. '$IB_DST/' 2>/dev/null || \
                cp -a /usr/lib/x86_64-linux-gnu/webkit2gtk-4.1/injected-bundle/. '$IB_DST/'
            "
        else
            for _ib_dir in /usr/lib64/webkit2gtk-4.1/injected-bundle \
                           /usr/lib/x86_64-linux-gnu/webkit2gtk-4.1/injected-bundle; do
                if [ -f "$_ib_dir/libwebkit2gtkinjectedbundle.so" ]; then
                    mkdir -p "$IB_DST"
                    cp -a "$_ib_dir/." "$IB_DST/"
                    break
                fi
            done
            unset _ib_dir
        fi
        if [ ! -f "$IB_DST/libwebkit2gtkinjectedbundle.so" ]; then
            echo "WARNING: libwebkit2gtkinjectedbundle.so not found — WebKit degrades and warns at launch."
        else
            echo "Injected bundle bundled ✓"
        fi
    fi

    # PATH hook so the runtime finds the bundled node. Same unconditional
    # BASH_SOURCE APPDIR derivation as the webkit hook (gtk-hook poisoning
    # + $0 unreliability apply here too).
    cat > "$APPDIR/apprun-hooks/zz-cloudy-af.sh" << 'EOFHOOK'
_DIR="${BASH_SOURCE[0]}"
_DIR="${_DIR%/*}"
APPDIR="${_DIR%/*}"
export PATH="$APPDIR/usr/bin:$PATH"
EOFHOOK
    chmod +x "$APPDIR/apprun-hooks/zz-cloudy-af.sh"

    # Run linuxdeploy with the GL/EGL stack EXCLUDED — the AppImage must use
    # the host's GL drivers (NVIDIA WebKitWebProcess crash fix).
    #
    # Run INSIDE the build toolbox (CLOUDY_TOOLBOX, default arcticfox-build):
    # linuxdeploy must find the GLib/WebKit 4.1 shared objects it deploys
    # into the AppDir, and on a flatpak-centric host those exist only in the
    # toolbox — on such hosts ldconfig has no libwebkit2gtk-4.1 at all and
    # linuxdeploy aborts with "Could not find dependency:
    # libwebkit2gtk-4.1.so.0" (one of the bugs that broke AppImage builds).
    # Requires desktop-file-utils/gdk-pixbuf2/appstream inside the toolbox.
    # Host mode (no toolbox) runs the same command directly — previously the
    # unconditional `toolbox run -c ""` made host mode permanently broken.
    # Deploy ONLY (no --output appimage): the WebKit helper-path byte-patch
    # below must run between dependency deployment and final packing
    # (WebKitGTK 2.52+ resolves helper/injected-bundle paths exclusively from
    # strings compiled into libwebkit2gtk — upstream removed the
    # WEBKIT_EXEC_PATH override — so the packed .so must be patched in place,
    # lutris-style, and the AppRun hooks point the patched /tmp paths at the
    # AppDir at every launch).
    echo "Deploying dependencies (in toolbox: ${TOOLBOX_NAME:-<host>})..."
    if [ -n "$TOOLBOX_NAME" ]; then
        toolbox run -c "$TOOLBOX_NAME" sh -c "
            set -e
            PATH='/usr/bin:$SQ/usr/bin:$HOME/.cache/tauri' LD_LIBRARY_PATH='$SQ/usr/lib' \
            APPIMAGE_EXTRACT_AND_RUN=1 \
            '$SQ/usr/bin/linuxdeploy' --plugin gtk \
                --exclude-library 'libGL*' --exclude-library 'libEGL*' \
                --exclude-library 'libGLES*' --exclude-library 'libgbm*' \
                --exclude-library 'libdrm*' \
                --appdir '$APPDIR' -e '$APPDIR/usr/bin/cloudy-af' \
                --desktop-file='$APPDIR/Cloudy AF.desktop' \
                --icon-file='$APPDIR/Cloudy AF.png' \
                -d '$APPDIR/Cloudy AF.desktop' -i '$APPDIR/Cloudy AF.png'
        "
    else
        PATH="/usr/bin:$SQ/usr/bin:$HOME/.cache/tauri" \
        LD_LIBRARY_PATH="$SQ/usr/lib" \
        APPIMAGE_EXTRACT_AND_RUN=1 \
        "$SQ/usr/bin/linuxdeploy" --plugin gtk \
            --exclude-library 'libGL*' --exclude-library 'libEGL*' \
            --exclude-library 'libGLES*' --exclude-library 'libgbm*' \
            --exclude-library 'libdrm*' \
            --appdir "$APPDIR" -e "$APPDIR/usr/bin/cloudy-af" \
            --desktop-file="$APPDIR/Cloudy AF.desktop" \
            --icon-file="$APPDIR/Cloudy AF.png" \
            -d "$APPDIR/Cloudy AF.desktop" -i "$APPDIR/Cloudy AF.png"
    fi

    # --- WebKitGTK helper-path byte-patch ----------------------------------
    # libwebkit2gtk spawns WebKitNetworkProcess/WebKitWebProcess/WebKitGPUProcess
    # from "/usr/libexec/webkit2gtk-4.1" and loads the injected bundle from
    # "/usr/lib64/webkit2gtk-4.1/injected-bundle/" — both compiled in, and
    # WebKitGTK 2.52+ IGNORES WEBKIT_EXEC_PATH. Patch both strings to same-
    # length /tmp paths (technique proven by the Lutris AppImage, July 2026);
    # the AppRun hook symlinks those /tmp names into this AppDir at launch.
    # The build FAILS if the expected strings are absent or not fully
    # replaceable — a later WebKitGTK layout change must not slip through
    # silently and re-ship a broken artifact.
    python3 - "$APPDIR" << 'EOFWKPM'
import os, sys
appdir = sys.argv[1]
OLD_HELPERS = b"/usr/libexec/webkit2gtk-4.1"               # 27 bytes
OLD_BUNDLE = b"/usr/lib64/webkit2gtk-4.1/injected-bundle/" # 42 bytes
NEW_HELPERS = b"/tmp/.cloudy-af-wk-helpers."               # 27 (trailing dot is a legal dir char)
NEW_BUNDLE = b"/tmp/.cloudy-af-wk-injbundle............./" # 42
assert len(NEW_HELPERS) == len(OLD_HELPERS) == 27, "helpers path length changed"
assert len(NEW_BUNDLE) == len(OLD_BUNDLE) == 42, "bundle path length changed"
patched = []
for root, _, files in os.walk(os.path.join(appdir, "usr")):
    for f in files:
        p = os.path.join(root, f)
        try:
            if os.path.getsize(p) < 1_000_000:
                continue
            with open(p, "rb") as fh:
                data = fh.read()
        except OSError:
            continue
        ndata = data
        for old, new in ((OLD_HELPERS, NEW_HELPERS), (OLD_BUNDLE, NEW_BUNDLE)):
            total, standalone = ndata.count(old), ndata.count(old + b"\x00")
            if total != standalone:
                sys.exit(f"FATAL: {p}: embedded inside a longer path: {old!r}")
            if standalone:
                ndata = ndata.replace(old + b"\x00", new + b"\x00")
        if ndata != data:
            with open(p, "wb") as fh:
                fh.write(ndata)
            patched.append(os.path.relpath(p, appdir))
wk = os.path.join(appdir, "usr/lib/libwebkit2gtk-4.1.so.0")
data = open(wk, "rb").read()
assert OLD_HELPERS not in data and OLD_BUNDLE not in data, "patch left old strings behind"
assert NEW_HELPERS in data and NEW_BUNDLE in data, "patched strings missing"
for rel in patched:
    print(f"  patched: {rel}")
print(f"WebKit helper paths byte-patched in {len(patched)} file(s)")
EOFWKPM

    # The WebKit helpers are separate executables: give each an $ORIGIN
    # rpath so they find the bundled libs even if the spawning environment
    # loses LD_LIBRARY_PATH (helpers live two levels under usr/).
    for helper in "$APPDIR/usr/libexec/webkit2gtk-4.1"/*; do
        "$SQ/usr/bin/patchelf" --set-rpath '$ORIGIN/../../lib' "$helper" 2>/dev/null || true
    done

    # Pack (appimagetool ships inside the cached linuxdeploy AppImage).
    echo "Packing AppImage (in toolbox: ${TOOLBOX_NAME:-<host>})..."
    if [ -n "$TOOLBOX_NAME" ]; then
        toolbox run -c "$TOOLBOX_NAME" sh -c "
            set -e
            cd '$WORK_DIR'
            APPIMAGE_EXTRACT_AND_RUN=1 ARCH=x86_64 \
            '$SQ/plugins/linuxdeploy-plugin-appimage/usr/bin/appimagetool' '$APPDIR'
        "
    else
        ( cd "$WORK_DIR" && APPIMAGE_EXTRACT_AND_RUN=1 ARCH=x86_64 \
          "$SQ/plugins/linuxdeploy-plugin-appimage/usr/bin/appimagetool" "$APPDIR" )
    fi

    # Remove the work dir on any exit (a failed deploy otherwise leaves a
    # ~200 MB AppDir under $HOME).
    trap 'rm -rf "$WORK_DIR"' EXIT

    # Underscored, spaceless name — the README documents this exact asset
    # name, and both GitHub release assets use it (dots or underscore).
    # A literal space breaks the type-2 runtime's extract-and-run re-exec.
    APPIMAGE_NAME="Cloudy_AF-${VERSION}-x86_64.AppImage"
    # appimagetool (invoked by the linuxdeploy appimage plugin) writes the
    # output relative to its own working directory — which is NOT necessarily
    # $WORK_DIR (observed: the repo root). Search everywhere it can land, and
    # never rely on a single assumed location.
    PRODUCED=$(find "$WORK_DIR" "$MAIN_REPO_DIR" -maxdepth 1 -name '*.AppImage' \
        -newermt "-10 minutes" 2>/dev/null | head -1)
    if [ -z "$PRODUCED" ]; then
        echo "ERROR: appimagetool produced no AppImage (looked in $WORK_DIR and $MAIN_REPO_DIR)"
        exit 1
    fi
    cp "$PRODUCED" "$BUILD_DIR/$APPIMAGE_NAME"
    # Don't leave a stray copy in the repo root when it landed there.
    case "$PRODUCED" in
        "$MAIN_REPO_DIR"/*) rm -f "$PRODUCED" ;;
    esac

    echo "✓ AppImage created: $BUILD_DIR/$APPIMAGE_NAME"
    echo "  Verify on this host (no FUSE): APPIMAGE_EXTRACT_AND_RUN=1 \"$BUILD_DIR/$APPIMAGE_NAME\""
    
elif [ "$BUILD_TARGET" = "flatpak" ]; then
    # Create Flatpak build
    echo "Building Flatpak bundle..."

    # Check if flatpak-builder is available
    if ! command -v flatpak-builder &> /dev/null; then
        echo "ERROR: flatpak-builder not found. Install with: sudo dnf install flatpak-builder"
        exit 1
    fi

    if [ ! -f "flatpak/org.cloudy.af-local.yml" ]; then
        echo "ERROR: flatpak manifest not found at flatpak/org.cloudy.af-local.yml"
        exit 1
    fi

    # The manifest packages the pre-built host binary — fail loudly if a
    # previous run (or the AppImage flow's target-dir cleanup) removed it.
    if [ ! -f "$MAIN_REPO_DIR/src-tauri/target/release/cloudy-af" ]; then
        echo "ERROR: Tauri binary not found at src-tauri/target/release/cloudy-af."
        echo "Build it first: './build.sh appimage' (its Docker stage produces the"
        echo "binary and keeps it), or the docker cargo recipe in BUILDING.md —"
        echo "then re-run './build.sh flatpak'."
        exit 1
    fi

    echo "Step 1/2: Cleaning flatpak builder cache..."
    rm -rf build-dir .flatpak-builder

    echo "Step 2/3: Building Flatpak repo..."
    flatpak-builder --force-clean --disable-rofiles-fuse --repo=repo build-dir \
        flatpak/org.cloudy.af-local.yml || { echo "FAIL: flatpak-builder"; exit 1; }

    echo "Step 3/3: Exporting Flatpak bundle..."
    flatpak build-bundle --runtime-repo=https://flathub.org/repo/flathub.flatpakrepo repo \
        "$BUILD_DIR/cloudy-af-$VERSION.flatpak" org.cloudy.af \
        || { echo "FAIL: build-bundle"; exit 1; }

    echo "Cleaning up flatpak build cache..."
    rm -rf build-dir .flatpak-builder repo

    echo "✓ Flatpak bundle created: $BUILD_DIR/cloudy-af-$VERSION.flatpak"
fi

echo ""
echo "================================================"
echo "BUILD COMPLETE!"
echo "================================================"
if [ "$BUILD_TARGET" = "appimage" ]; then
    # The AppImage is x86_64 (= amd64); deb/rpm-style name variants are not
    # produced by this script. Keep this listing in sync with the actual
    # artifact name written by the pack stage above.
    echo "Files created:"
    echo "  - $BUILD_DIR/Cloudy_AF-${VERSION}-x86_64.AppImage"
    echo "================================================"

    # Verify file exists
    if [ -f "$BUILD_DIR/Cloudy_AF-${VERSION}-x86_64.AppImage" ]; then
        echo "✓ Verification: AppImage exists and is $(du -h "$BUILD_DIR/Cloudy_AF-${VERSION}-x86_64.AppImage" | cut -f1)"
    fi
elif [ "$BUILD_TARGET" = "flatpak" ]; then
    echo "Files created:"
    echo "  - $BUILD_DIR/cloudy-af-$VERSION.flatpak"
    echo "================================================"

    # Verify file exists
    if [ -f "$BUILD_DIR/cloudy-af-$VERSION.flatpak" ]; then
        echo "✓ Verification: Flatpak bundle exists and is $(du -h "$BUILD_DIR/cloudy-af-$VERSION.flatpak" | cut -f1)"
    fi
else
    echo "No specific build target selected"
fi

echo ""
echo "Build script completed successfully!"

# --- Final cleanup ---
# Remove Docker build artifacts and cargo target (no longer needed once the
# package has been produced).  Keeps ~2.5 G from lingering after every build.
if [ "$DOCKER_BUILD" = "1" ]; then
    docker rmi cloudy-af-build 2>/dev/null || true
    # Keep the release binary itself: the Flatpak manifest packages the
    # pre-built host binary (src-tauri/target/release/cloudy-af), and
    # deleting the whole target dir here used to break every subsequent
    # './build.sh flatpak' with a confusing "Command 'cloudy-af' not found"
    # (the manifest's install then failed silently).
    CLOUDY_BIN="$MAIN_REPO_DIR/src-tauri/target/release/cloudy-af"
    CLOUDY_BIN_KEEP=""
    if [ -f "$CLOUDY_BIN" ]; then
        CLOUDY_BIN_KEEP=$(mktemp -d "$HOME/.cloudy-af-bin.XXXXXX")
        cp "$CLOUDY_BIN" "$CLOUDY_BIN_KEEP/cloudy-af"
    fi
    rm -rf "$MAIN_REPO_DIR/src-tauri/target"
    if [ -n "$CLOUDY_BIN_KEEP" ]; then
        mkdir -p "$MAIN_REPO_DIR/src-tauri/target/release"
        cp "$CLOUDY_BIN_KEEP/cloudy-af" "$CLOUDY_BIN"
        rm -rf "$CLOUDY_BIN_KEEP"
    fi
    echo "Cleaned Docker image + cargo target (kept release binary)"
fi
# Flatpak build artifacts
rm -rf "$MAIN_REPO_DIR/build-dir" "$MAIN_REPO_DIR/.flatpak-builder" "$MAIN_REPO_DIR/repo"

# --- Post-build: udev rules for device passthrough ---
echo ""
echo "================================================"
echo "DEVICE ACCESS (udev rules)"
echo "================================================"
echo "To allow non-root USB access for Arctic Fox / Nuvoton / STM devices,"
echo "copy and paste the following command into your terminal:"
echo ""
echo "  sudo tee /etc/udev/rules.d/50-cloudy-af.rules > /dev/null <<'EOF'"
echo '# Cloudy AF — ALL known ArcticFox devices (Nuvoton line 0416:5020, STM32 line 0483:5750)'
echo 'SUBSYSTEM=="hidraw", ATTRS{idVendor}=="0416", ATTRS{idProduct}=="5020", TAG+="uaccess", MODE="0660"'
echo 'SUBSYSTEM=="hidraw", ATTRS{idVendor}=="0483", ATTRS{idProduct}=="5750", TAG+="uaccess", MODE="0660"'
echo 'SUBSYSTEM=="usb", ATTR{idVendor}=="0416", ATTR{idProduct}=="5020", TAG+="uaccess", MODE="0660"'
echo 'SUBSYSTEM=="usb", ATTR{idVendor}=="0483", ATTR{idProduct}=="5750", TAG+="uaccess", MODE="0660"'
echo "EOF"
echo "  sudo udevadm control --reload-rules && sudo udevadm trigger"
echo ""
echo "(Identical to flatpak/50-cloudy-af.rules in the repo; uaccess grants the"
echo "active seat user access, no plugdev group needed.)"
echo ""
echo "udevadm trigger re-applies the rule to an already-attached device; re-plug it anyway if the app does not detect it."
echo ""

#!/bin/sh
# install-lockscreen.sh — Swap the downloaded macOS Aerial Lock Screen video
# with the looping 5120x1440 HEVC animated wallpaper (SIP-safe, with backup).
#
# Usage:
#   sh install-lockscreen.sh [--restore]

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(CDPATH= cd -- "$SCRIPT_DIR/../../.." && pwd)"
SOURCE_MOV="$REPO_ROOT/wallpapers/5120x1440-wallpaper-animated.mov"
AERIAL_DIR="$HOME/Library/Application Support/com.apple.wallpaper/aerials/videos"

RESTORE=0
if [ "${1:-}" = "--restore" ]; then
    RESTORE=1
elif [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
    printf 'Usage: %s [--restore]\n' "$0"
    printf 'Installs wallpapers/5120x1440-wallpaper-animated.mov as the macOS Aerial Lock Screen.\n'
    printf 'Use --restore to put back Apple'\''s original .mov.orig backup.\n'
    exit 0
fi

if [ ! -d "$AERIAL_DIR" ]; then
    printf 'Error: Aerials video directory not found: %s\n' "$AERIAL_DIR" >&2
    printf 'Open System Settings -> Wallpaper, select and download any Aerial first.\n' >&2
    exit 1
fi

# Find the active downloaded Aerial .mov (newest .mov file in aerials/videos)
TARGET_MOV=""
for f in "$AERIAL_DIR"/*.mov; do
    if [ -f "$f" ]; then
        if [ -z "$TARGET_MOV" ] || [ "$f" -nt "$TARGET_MOV" ]; then
            TARGET_MOV="$f"
        fi
    fi
done

if [ -z "$TARGET_MOV" ]; then
    printf 'Error: no downloaded Aerial .mov found in %s\n' "$AERIAL_DIR" >&2
    printf 'Download any built-in Aerial in System Settings -> Wallpaper first.\n' >&2
    exit 1
fi

BACKUP_MOV="${TARGET_MOV}.orig"

if [ "$RESTORE" -eq 1 ]; then
    if [ ! -f "$BACKUP_MOV" ]; then
        printf 'Error: backup not found at %s\n' "$BACKUP_MOV" >&2
        exit 1
    fi
    chflags nouchg "$TARGET_MOV" 2>/dev/null || true
    cp -p "$BACKUP_MOV" "$TARGET_MOV"
    chmod 600 "$TARGET_MOV"
    killall WallpaperAgent 2>/dev/null || true
    printf 'Restored original Aerial video from %s\n' "$BACKUP_MOV"
    exit 0
fi

if [ ! -f "$SOURCE_MOV" ]; then
    printf 'Error: animated wallpaper video not found: %s\n' "$SOURCE_MOV" >&2
    exit 1
fi

if [ ! -f "$BACKUP_MOV" ]; then
    printf 'Backing up original Aerial video to %s...\n' "$BACKUP_MOV"
    cp -p "$TARGET_MOV" "$BACKUP_MOV"
else
    printf 'Keeping existing original backup at %s.\n' "$BACKUP_MOV"
fi

# Preserve macOS LastETag xattr if present so WallpaperAerialsExtension does not re-download
SAVED_ETAG=""
if command -v xattr >/dev/null 2>&1; then
    SAVED_ETAG="$(xattr -p LastETag "$TARGET_MOV" 2>/dev/null || true)"
fi

chflags nouchg "$TARGET_MOV" 2>/dev/null || true
cp "$SOURCE_MOV" "$TARGET_MOV"
chmod 600 "$TARGET_MOV"

if [ -n "$SAVED_ETAG" ] && command -v xattr >/dev/null 2>&1; then
    xattr -w LastETag "$SAVED_ETAG" "$TARGET_MOV" 2>/dev/null || true
fi

killall WallpaperAgent 2>/dev/null || true

printf 'Installed Lock Screen Aerial: %s\n' "$TARGET_MOV"
printf 'Original backup preserved at: %s\n' "$BACKUP_MOV"

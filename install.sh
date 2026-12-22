#!/bin/sh
# POSIX installer: symlinks .lua from repo to mpv config and copies .conf if missing

set -e

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
MPV_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/mpv"

mkdir -p "$MPV_DIR/scripts" "$MPV_DIR/script-opts"

for lua in "$SCRIPT_DIR"/*.lua; do
    [ -f "$lua" ] || continue
    base="$(basename "$lua")"
    ln -sf "$lua" "$MPV_DIR/scripts/$base"
    printf 'Linked: %s -> %s/scripts/%s
' "$lua" "$MPV_DIR" "$base"
done

for conf in "$SCRIPT_DIR"/*.conf; do
    [ -f "$conf" ] || continue
    base="$(basename "$conf")"
    if [ ! -f "$MPV_DIR/script-opts/$base" ]; then
        cp "$conf" "$MPV_DIR/script-opts/$base"
        printf 'Copied default config: %s/script-opts/%s
' "$MPV_DIR" "$base"
    else
        printf 'Kept existing config: %s/script-opts/%s
' "$MPV_DIR" "$base"
    fi
done

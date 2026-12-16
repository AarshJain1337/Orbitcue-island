#!/bin/sh
set -eu
umask 077

if [ "$#" -gt 1 ]; then
    printf '%s\n' 'Usage: open-codex-shared.sh [codex://threads/…]' >&2
    exit 64
fi

link=${1:-}
case "$link" in
    ''|codex://threads/*|codex://new\?*) ;;
    *) printf '%s\n' 'Use a Codex chat link.' >&2; exit 64 ;;
esac

app=${NOVA_CODEX_APP:-/Applications/ChatGPT.app}
if [ ! -d "$app" ]; then
    printf '%s\n' 'Install ChatGPT Desktop in /Applications first.' >&2
    exit 1
fi

codex_home=${CODEX_HOME:-"$HOME/.codex"}
socket="$codex_home/app-server-control/app-server-control.sock"
if [ -n "${NOVA_CODEX_CLI:-}" ]; then
    "$NOVA_CODEX_CLI" app-server daemon start >/dev/null
fi
if [ ! -S "$socket" ]; then
    printf '%s\n' 'Start the local daemon with codex app-server daemon start, then retry.' >&2
    exit 1
fi

# Node's WebSocket transport treats a colon as the separator after the socket path.
socket=$(/bin/realpath "$socket")
case "$socket" in
    *[!A-Za-z0-9/._-]*)
        printf '%s\n' 'The resolved Codex socket path contains characters this transport cannot use.' >&2
        exit 1 ;;
esac

if [ "$(/usr/bin/stat -f '%u:%Lp' "$socket")" != "$(/usr/bin/id -u):600" ]; then
    printf '%s\n' 'The Codex socket must belong to your user with mode 600.' >&2
    exit 1
fi

profile="$HOME/Library/Application Support/Nova Island/Codex Shared Profile"
mkdir -p "$profile"
# Desktop uses the localhost authority to select a direct connection. The
# WebSocket client still connects to the Unix socket below.
set -- -n -a "$app" \
    --env "CODEX_HOME=$codex_home" \
    --env "CODEX_ELECTRON_USER_DATA_PATH=$profile" \
    --env "CODEX_APP_SERVER_WS_URL=ws+unix://localhost$socket:/" \
    --env CODEX_APP_SERVER_FORCE_CLI=0
if [ -n "$link" ]; then set -- "$@" -u "$link"; fi
exec /usr/bin/open "$@" --args "--user-data-dir=$profile"

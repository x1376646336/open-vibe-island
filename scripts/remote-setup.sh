#!/usr/bin/env bash
#
# Open Island — remote SSH setup
#
# Deploys the Python hook client to a remote server and configures
# Claude Code (and optionally Codex CLI) to use it.  Also prints
# the SSH config snippet needed for Unix socket forwarding.
#
# Usage:
#   ./scripts/remote-setup.sh [options] user@host
#
# Options:
#   -p, --port <port>         SSH port (default: 22)
#   -i, --identity <path>     SSH identity key path
#       --source <agent>      claude | codex | all (default: claude)
#       --socket <path>       Remote socket path (default: /tmp/open-island-<local_uid>.sock)
#   -h, --help                Show help
#
# Prerequisites:
#   - SSH access to the remote host
#   - Python 3.6+ on the remote host
#   - Claude Code / Codex CLI installed on the remote host

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
HOOK_SCRIPT="$SCRIPT_DIR/open-island-hooks.py"
REMOTE_BIN_DIR=".local/bin"
LOCAL_UID=$(id -u)
SOCKET_NAME="open-island-${LOCAL_UID}.sock"
REMOTE_SOCKET_PATH="/tmp/$SOCKET_NAME"
SSH_PORT=""
SSH_IDENTITY=""
SOURCE_SCOPE="claude"
REMOTE=""

while [ $# -gt 0 ]; do
    case "$1" in
        -p|--port)
            SSH_PORT="${2:?Missing value for $1}"
            shift 2
            ;;
        -i|--identity)
            SSH_IDENTITY="${2:?Missing value for $1}"
            shift 2
            ;;
        --source)
            SOURCE_SCOPE="${2:?Missing value for $1}"
            shift 2
            ;;
        --socket)
            REMOTE_SOCKET_PATH="${2:?Missing value for $1}"
            shift 2
            ;;
        -h|--help)
            sed -n '2,23p' "$0"
            exit 0
            ;;
        -*)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
        *)
            if [ -n "$REMOTE" ]; then
                echo "Unexpected argument: $1" >&2
                exit 1
            fi
            REMOTE="$1"
            shift
            ;;
    esac
done

if [ -z "$REMOTE" ]; then
    echo "Usage: $0 [--port <port>] [--identity <key>] [--source claude|codex|all] user@host" >&2
    exit 1
fi

case "$SOURCE_SCOPE" in
    claude|codex|all) ;;
    *)
        echo "Invalid --source '$SOURCE_SCOPE' (expected claude, codex, or all)" >&2
        exit 1
        ;;
esac

SSH_OPTS=()
SCP_OPTS=()
if [ -n "$SSH_PORT" ]; then
    SSH_OPTS+=(-p "$SSH_PORT")
    SCP_OPTS+=(-P "$SSH_PORT")
fi
if [ -n "$SSH_IDENTITY" ]; then
    SSH_OPTS+=(-i "$SSH_IDENTITY")
    SCP_OPTS+=(-i "$SSH_IDENTITY")
fi

echo "==> Deploying open-island-hooks.py to $REMOTE ..."
ssh "${SSH_OPTS[@]}" "$REMOTE" "mkdir -p ~/$REMOTE_BIN_DIR"
scp "${SCP_OPTS[@]}" "$HOOK_SCRIPT" "$REMOTE:~/$REMOTE_BIN_DIR/open-island-hooks.py"
ssh "${SSH_OPTS[@]}" "$REMOTE" "chmod +x ~/$REMOTE_BIN_DIR/open-island-hooks.py"

merge_remote_hooks() {
    local settings_rel="$1"
    local hooks_json="$2"
    ssh "${SSH_OPTS[@]}" "$REMOTE" "python3 -c \"
import json, os, sys

settings_path = os.path.expanduser('$settings_rel')
os.makedirs(os.path.dirname(settings_path), exist_ok=True)

existing = {}
if os.path.exists(settings_path):
    with open(settings_path) as f:
        existing = json.load(f)

new_hooks = json.loads(sys.stdin.read())

def entry_commands(entry):
    if not isinstance(entry, dict):
        return []
    cmds = []
    if isinstance(entry.get('command'), str):
        cmds.append(entry['command'])
    for hook in entry.get('hooks', []):
        if isinstance(hook, dict) and isinstance(hook.get('command'), str):
            cmds.append(hook['command'])
    return cmds

# Merge per-event and deduplicate nested hook commands cleanly.
if not isinstance(existing.get('hooks'), dict):
    existing['hooks'] = {}

for event, entries in new_hooks['hooks'].items():
    cur = existing['hooks'].get(event, [])
    if not isinstance(cur, list):
        cur = []
    seen_cmds = set()
    deduped = []
    for item in cur + entries:
        cmds = entry_commands(item)
        if cmds and all(c in seen_cmds for c in cmds):
            continue
        seen_cmds.update(cmds)
        deduped.append(item)
    existing['hooks'][event] = deduped

with open(settings_path, 'w') as f:
    json.dump(existing, f, indent=2)
    f.write('\n')

print('Updated ' + settings_path)
\"" <<< "$hooks_json"
}

if [ "$SOURCE_SCOPE" = "claude" ] || [ "$SOURCE_SCOPE" = "all" ]; then
    echo ""
    echo "==> Configuring Claude Code hooks on $REMOTE ..."
    CLAUDE_CMD="OPEN_ISLAND_SOCKET_PATH=$REMOTE_SOCKET_PATH python3 ~/.local/bin/open-island-hooks.py --source claude"
    CLAUDE_ENTRY="{\"matcher\": \"\", \"hooks\": [{\"type\": \"command\", \"command\": \"$CLAUDE_CMD\"}]}"
    CLAUDE_JSON=$(cat <<ENDJSON
{
  "hooks": {
    "PreToolUse": [$CLAUDE_ENTRY],
    "PostToolUse": [$CLAUDE_ENTRY],
    "Notification": [$CLAUDE_ENTRY],
    "SessionStart": [$CLAUDE_ENTRY],
    "SessionEnd": [$CLAUDE_ENTRY],
    "Stop": [$CLAUDE_ENTRY],
    "UserPromptSubmit": [$CLAUDE_ENTRY],
    "PermissionRequest": [$CLAUDE_ENTRY],
    "SubagentStart": [$CLAUDE_ENTRY],
    "SubagentStop": [$CLAUDE_ENTRY]
  }
}
ENDJSON
)
    merge_remote_hooks "~/.claude/settings.json" "$CLAUDE_JSON"
fi

if [ "$SOURCE_SCOPE" = "codex" ] || [ "$SOURCE_SCOPE" = "all" ]; then
    echo ""
    echo "==> Configuring Codex CLI hooks on $REMOTE ..."
    CODEX_CMD="OPEN_ISLAND_SOCKET_PATH=$REMOTE_SOCKET_PATH python3 ~/.local/bin/open-island-hooks.py --source codex"
    CODEX_ENTRY="{\"matcher\": \"\", \"hooks\": [{\"type\": \"command\", \"command\": \"$CODEX_CMD\"}]}"
    CODEX_JSON=$(cat <<ENDJSON
{
  "hooks": {
    "SessionStart": [$CODEX_ENTRY],
    "UserPromptSubmit": [$CODEX_ENTRY],
    "Stop": [$CODEX_ENTRY]
  }
}
ENDJSON
)
    merge_remote_hooks "~/.codex/hooks.json" "$CODEX_JSON"
fi

echo ""
echo "==> Checking remote StreamLocalBindUnlink configuration ..."
UNLINK_CHECK=$(ssh "${SSH_OPTS[@]}" "$REMOTE" "grep -hi '^StreamLocalBindUnlink' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf 2>/dev/null | tail -n 1 || true")
if echo "$UNLINK_CHECK" | grep -qi "yes"; then
    echo "OK: $UNLINK_CHECK"
else
    echo "NOTE: Could not verify 'StreamLocalBindUnlink yes' on $REMOTE."
    echo "      Ensure /etc/ssh/sshd_config contains 'StreamLocalBindUnlink yes' so reconnects do not fail."
fi

SSH_EXTRA_FLAGS=""
[ -n "$SSH_PORT" ] && SSH_EXTRA_FLAGS="$SSH_EXTRA_FLAGS -p $SSH_PORT"
[ -n "$SSH_IDENTITY" ] && SSH_EXTRA_FLAGS="$SSH_EXTRA_FLAGS -i $SSH_IDENTITY"

echo ""
echo "==> Done!"
echo ""
echo "Add to your local ~/.ssh/config:"
echo ""
echo "  Host ${REMOTE##*@}"
[ -n "$SSH_PORT" ] && echo "      Port $SSH_PORT"
[ -n "$SSH_IDENTITY" ] && echo "      IdentityFile $SSH_IDENTITY"
echo "      RemoteForward $REMOTE_SOCKET_PATH /tmp/$SOCKET_NAME"
echo ""
echo "Or connect directly with:"
echo ""
echo "  ssh${SSH_EXTRA_FLAGS} -o ExitOnForwardFailure=yes -R ${REMOTE_SOCKET_PATH}:/tmp/${SOCKET_NAME} $REMOTE"
echo ""

#!/bin/sh
set -eu

# Portable Pi harness bootstrapper.
# Links base config (~/.config/pi) plus an optional host/machine overlay:
#   1. $PI_OVERLAY_DIR (if set)
#   2. ~/.config/pi-$(hostname -s) (if present)
#
# Flags:
#   --dry-run     Print actions without modifying files
#   --no-install  Skip running `pi update --extensions`

DRY_RUN=0
DO_INSTALL=1

for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    --no-install) DO_INSTALL=0 ;;
    -h|--help)
      sed -n '3,11p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "Unknown flag: $arg" >&2
      exit 2
      ;;
  esac
done

BASE="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
HOST_SHORT="$(hostname -s 2>/dev/null || hostname)"
PROJ_DIR="${PROJ_DIR:-$HOME/proj}"
AGENT_DIR="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}"
SKILLS_DIR="$HOME/.agents/skills"
EXT_DIR="$AGENT_DIR/extensions"
PI_LENS_DIR="$HOME/.pi-lens"
LOCAL_BIN="$HOME/.local/bin"

if [ -n "${PI_OVERLAY_DIR:-}" ]; then
  OVERLAY="$PI_OVERLAY_DIR"
elif [ -d "$HOME/.config/pi-$HOST_SHORT" ]; then
  OVERLAY="$HOME/.config/pi-$HOST_SHORT"
else
  OVERLAY=""
fi

run() {
  if [ "$DRY_RUN" -eq 1 ]; then
    printf '[dry-run]'
    for a in "$@"; do printf ' %s' "$a"; done
    printf '\n'
  else
    "$@"
  fi
}

link_dir_entries() {
  src_dir="$1"
  dst_dir="$2"
  [ -d "$src_dir" ] || return 0
  for item in "$src_dir"/*; do
    [ -e "$item" ] || [ -L "$item" ] || continue
    name="$(basename "$item")"
    run ln -sfn "$item" "$dst_dir/$name"
  done
}

merge_json() {
  out_file="$1"
  shift
  if ! command -v jq >/dev/null 2>&1; then
    echo "error: jq is required to merge $out_file" >&2
    exit 1
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "[dry-run] jq -s merge $* -> $out_file"
    return 0
  fi
  tmp="$(mktemp "${out_file}.XXXXXX")"
  jq -s 'reduce .[] as $item ({}; . * $item)' "$@" > "$tmp"
  mv "$tmp" "$out_file"
}

echo "base:    $BASE"
echo "overlay: ${OVERLAY:-<none>}"
echo "target:  $AGENT_DIR"

run mkdir -p "$AGENT_DIR" "$EXT_DIR" "$SKILLS_DIR" "$LOCAL_BIN"

# 1. Skills (base first, then overlay overrides)
link_dir_entries "$BASE/skills" "$SKILLS_DIR"
if [ -n "$OVERLAY" ] && [ -d "$OVERLAY/skills" ]; then
  link_dir_entries "$OVERLAY/skills" "$SKILLS_DIR"
fi

# 2. Extensions (project-backed, then base, then overlay overrides)
if [ -f "$PROJ_DIR/agent-dbus/pi-extension/agent-dbus.ts" ]; then
  run ln -sfn "$PROJ_DIR/agent-dbus/pi-extension/agent-dbus.ts" "$EXT_DIR/agent-dbus.ts"
else
  echo "warn: missing $PROJ_DIR/agent-dbus/pi-extension/agent-dbus.ts" >&2
fi
link_dir_entries "$BASE/extensions" "$EXT_DIR"
if [ -n "$OVERLAY" ] && [ -d "$OVERLAY/extensions" ]; then
  link_dir_entries "$OVERLAY/extensions" "$EXT_DIR"
fi

# 3. Optional pi shim
if [ -n "$OVERLAY" ] && [ -f "$OVERLAY/pi-shim" ]; then
  run ln -sfn "$OVERLAY/pi-shim" "$LOCAL_BIN/pi"
fi

# 4. Optional pi-lens config
if [ -n "$OVERLAY" ] && [ -f "$OVERLAY/pi-lens.config.json" ]; then
  run mkdir -p "$PI_LENS_DIR"
  run ln -sfn "$OVERLAY/pi-lens.config.json" "$PI_LENS_DIR/config.json"
elif [ -f "$BASE/pi-lens.config.json" ]; then
  run mkdir -p "$PI_LENS_DIR"
  run ln -sfn "$BASE/pi-lens.config.json" "$PI_LENS_DIR/config.json"
fi

# 5. Merge settings.json (+ optional overlay), preserving existing runtime fields
#    when AGENT_DIR/settings.json already exists.
if [ -f "$BASE/settings.json" ]; then
  if [ "$AGENT_DIR/settings.json" -ef "$BASE/settings.json" ]; then
    echo "skip settings.json merge (target is the same file as base)"
  elif [ -f "$AGENT_DIR/settings.json" ] && [ -n "$OVERLAY" ] && [ -f "$OVERLAY/settings.overlay.json" ]; then
    merge_json "$AGENT_DIR/settings.json" "$AGENT_DIR/settings.json" "$BASE/settings.json" "$OVERLAY/settings.overlay.json"
  elif [ -f "$AGENT_DIR/settings.json" ]; then
    merge_json "$AGENT_DIR/settings.json" "$AGENT_DIR/settings.json" "$BASE/settings.json"
  elif [ -n "$OVERLAY" ] && [ -f "$OVERLAY/settings.overlay.json" ]; then
    merge_json "$AGENT_DIR/settings.json" "$BASE/settings.json" "$OVERLAY/settings.overlay.json"
  else
    run cp "$BASE/settings.json" "$AGENT_DIR/settings.json"
  fi
fi

# 6. Merge mcp.base.json + optional mcp.overlay.json -> AGENT_DIR/mcp.json
if [ -f "$BASE/mcp.base.json" ]; then
  if [ -n "$OVERLAY" ] && [ -f "$OVERLAY/mcp.overlay.json" ]; then
    merge_json "$AGENT_DIR/mcp.json" "$BASE/mcp.base.json" "$OVERLAY/mcp.overlay.json"
  else
    run cp "$BASE/mcp.base.json" "$AGENT_DIR/mcp.json"
  fi
fi

# 7. Reconcile Pi packages from settings.json
if [ "$DO_INSTALL" -eq 1 ]; then
  run env PI_DIRECT=1 pi update --extensions
fi

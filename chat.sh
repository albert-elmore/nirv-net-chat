#!/usr/bin/env bash
set -u

CONFIG_DIR="${HOME}/.config/nchat"
CONFIG_FILE="${CONFIG_DIR}/config"

mkdir -p "$CONFIG_DIR"

# shellcheck disable=SC1090
[[ -f "$CONFIG_FILE" ]] && source "$CONFIG_FILE"

API_BASE="${API_BASE:-https://api.chat.nirv.network}"
ROOM="${ROOM:-main}"
ALIAS="${ALIAS:-$(hostname)}"
CLIENT_ID="${CLIENT_ID:-$(hostname)}"
POLL_SECONDS="${POLL_SECONDS:-3}"
COLOR_MODE="${COLOR_MODE:-auto}"   # auto | always | never

state_file() {
  printf '%s/state-%s\n' "$CONFIG_DIR" "$ROOM"
}

get_last_ts() {
  local sf
  sf="$(state_file)"
  if [[ -f "$sf" ]]; then
    cat "$sf"
  else
    echo "0"
  fi
}

set_last_ts() {
  local sf
  sf="$(state_file)"
  printf '%s\n' "$1" > "$sf"
}

now_ms() {
  local sec
  sec="$(date +%s)"
  printf '%s000\n' "$sec"
}

colors_enabled() {
  case "$COLOR_MODE" in
    always) return 0 ;;
    never) return 1 ;;
    *)
      [[ -t 1 ]] && [[ -z "${NO_COLOR:-}" ]]
      ;;
  esac
}

ansi_reset() { printf '\033[0m'; }
ansi_dim() { printf '\033[2m'; }
ansi_url() { printf '\033[38;5;33m'; }

# After Enter, the prompt and typed text stay on the previous line.
# Erase that line so the server echo is the only copy of the message.
clear_submitted_input_line() {
  if [[ -t 1 ]]; then
    printf '\033[1A\033[2K'
  fi
}

alias_color_code() {
  local alias="$1"
  case "$alias" in
    "!@#$%^") printf '39' ;;
    "OzoneBeyyy") printf '108' ;;
    "fizzbuzz3000") printf '108' ;;
    *)
      local sum=0 i ch
      local palette=(110 117 150 180 186 108 145 81 75)
      for (( i=0; i<${#alias}; i++ )); do
        printf -v ch '%d' "'${alias:i:1}"
        sum=$((sum + ch))
      done
      printf '%s' "${palette[$((sum % ${#palette[@]}))]}"
      ;;
  esac
}

colorize_alias() {
  local alias="$1"
  if colors_enabled; then
    printf '\033[38;5;%sm%s\033[0m' "$(alias_color_code "$alias")" "$alias"
  else
    printf '%s' "$alias"
  fi
}

colorize_ts() {
  local ts="$1"
  if colors_enabled; then
    printf '%s%s%s' "$(ansi_dim)" "$ts" "$(ansi_reset)"
  else
    printf '%s' "$ts"
  fi
}

colorize_text() {
  local text="$1"
  if colors_enabled && [[ "$text" =~ ^https?:// ]]; then
    printf '%s%s%s' "$(ansi_url)" "$text" "$(ansi_reset)"
  else
    printf '%s' "$text"
  fi
}

format_ts() {
  local ts="$1"
  if [[ "$ts" =~ ^[0-9]+$ ]]; then
    if command -v gdate >/dev/null 2>&1; then
      gdate -d "@$((ts / 1000))" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || printf '%s' "$ts"
    else
      date -r "$((ts / 1000))" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || printf '%s' "$ts"
    fi
  else
    printf '%s' "$ts"
  fi
}

print_message_json_stream() {
  jq -c '.messages // [] | sort_by(.ts)[]'
}

print_pretty_message() {
  local msg="$1"
  local ts alias text human_ts
  ts="$(printf '%s\n' "$msg" | jq -r '.ts // 0')"
  alias="$(printf '%s\n' "$msg" | jq -r '.alias // "anon"')"
  text="$(printf '%s\n' "$msg" | jq -r '.text // ""')"
  human_ts="$(format_ts "$ts")"

  printf '[%s] %s: %s\n' \
    "$(colorize_ts "$human_ts")" \
    "$(colorize_alias "$alias")" \
    "$(colorize_text "$text")"
}

api_get() {
  local url="$1"
  local tmp status body
  tmp="$(mktemp)"

  status="$(curl -sS -o "$tmp" -w '%{http_code}' "$url" 2>/dev/null || echo "000")"
  body="$(cat "$tmp" 2>/dev/null)"
  rm -f "$tmp"

  [[ "$status" == "200" ]] || return 1
  printf '%s\n' "$body"
}

fetch_recent() {
  local limit="${1:-50}"
  local before
  before=$(( $(now_ms) + 1 ))
  api_get "$API_BASE/messages?room=$ROOM&before=$before&limit=$limit"
}

fetch_since() {
  local since="${1:-0}"
  local limit="${2:-100}"
  api_get "$API_BASE/messages?room=$ROOM&since=$since&limit=$limit"
}

extract_newest_ts() {
  jq -r '.messages // [] | sort_by(.ts) | (.[-1].ts // 0)'
}

cmd_read() {
  local limit="${1:-20}"
  local res
  res="$(fetch_recent "$limit")" || {
    echo "error: failed to fetch recent messages" >&2
    return 1
  }

  while IFS= read -r msg; do
    print_pretty_message "$msg"
  done < <(printf '%s\n' "$res" | print_message_json_stream)
}

cmd_send() {
  local msg="$*"
  if [[ -z "$msg" ]]; then
    echo "error: no message text provided" >&2
    return 1
  fi

  curl -sS -X POST "$API_BASE/messages" \
    -H "Content-Type: application/json" \
    -d "$(jq -nc \
      --arg room "$ROOM" \
      --arg alias "$ALIAS" \
      --arg text "$msg" \
      --arg client_id "$CLIENT_ID" \
      '{room:$room, alias:$alias, text:$text, client_id:$client_id}')" \
    >/dev/null || {
      echo "error: failed to send message" >&2
      return 1
    }
}

cmd_post() {
  echo "posting to room: $ROOM as alias: $ALIAS"
  echo "Enter message (Ctrl+C to quit):"
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    cmd_send "$line"
  done
}

anchor_live() {
  local res last_ts
  if res="$(fetch_recent 20)"; then
    last_ts="$(printf '%s\n' "$res" | extract_newest_ts 2>/dev/null)"
    [[ -n "$last_ts" && "$last_ts" != "null" ]] || last_ts="0"
    printf '%s\n' "$last_ts"
    return 0
  fi

  last_ts="$(get_last_ts)"
  if [[ -n "$last_ts" && "$last_ts" != "0" ]]; then
    printf '%s\n' "$last_ts"
    return 0
  fi

  printf '%s\n' "$(now_ms)"
  return 0
}

poll_loop() {
  local last_ts="$1"
  local res ts newest_ts poll_since

  while true; do
    if [[ "$last_ts" =~ ^[0-9]+$ ]]; then
      poll_since=$((last_ts + 1))
    else
      poll_since="$last_ts"
    fi

    res="$(fetch_since "$poll_since" 100)" || {
      sleep "$POLL_SECONDS"
      continue
    }

    newest_ts="$last_ts"

    while IFS= read -r msg; do
      print_pretty_message "$msg"
      ts="$(printf '%s\n' "$msg" | jq -r '.ts // 0')"
      if [[ "$ts" =~ ^[0-9]+$ ]] && [[ "$ts" -gt "$newest_ts" ]]; then
        newest_ts="$ts"
      fi
    done < <(printf '%s\n' "$res" | print_message_json_stream)

    if [[ "$newest_ts" != "$last_ts" ]]; then
      last_ts="$newest_ts"
      set_last_ts "$last_ts"
    fi

    sleep "$POLL_SECONDS"
  done
}

cmd_follow() {
  local live_only="${1:-0}"
  local last_ts newest_ts res ts

  echo "following room: $ROOM"

  if [[ "$live_only" == "1" ]]; then
    last_ts="$(anchor_live)" || {
      echo "error: failed to anchor live mode" >&2
      return 1
    }
    set_last_ts "$last_ts"
  else
    last_ts="$(get_last_ts)"
    if [[ -z "$last_ts" || "$last_ts" == "0" ]]; then
      res="$(fetch_recent 50)" || {
        echo "error: failed to fetch recent messages" >&2
        return 1
      }

      newest_ts="0"
      while IFS= read -r msg; do
        print_pretty_message "$msg"
        ts="$(printf '%s\n' "$msg" | jq -r '.ts // 0')"
        if [[ "$ts" =~ ^[0-9]+$ ]] && [[ "$ts" -gt "$newest_ts" ]]; then
          newest_ts="$ts"
        fi
      done < <(printf '%s\n' "$res" | print_message_json_stream)

      last_ts="$newest_ts"
      set_last_ts "$last_ts"
    fi
  fi

  poll_loop "$last_ts"
}

chat_help() {
  cat <<'EOF'
available commands:
  /help          show this help
  /nick [name]   show or set your nickname
  /read          show the latest 10 messages
  /quit          exit chat (also /exit)
EOF
}

set_chat_nick() {
  local new_nick="$1"

  # Trim surrounding whitespace
  new_nick="${new_nick#"${new_nick%%[![:space:]]*}"}"
  new_nick="${new_nick%"${new_nick##*[![:space:]]}"}"

  if [[ -z "$new_nick" ]]; then
    echo "nick: $ALIAS"
    return 0
  fi

  ALIAS="$new_nick"
  echo "nick set to: $ALIAS"
}

cmd_chat() {
  local last_ts poller_pid line cmd arg

  echo "chat mode: $ROOM as $ALIAS"
  echo "type /help for commands"

  last_ts="$(anchor_live)" || {
    echo "error: failed to anchor chat mode" >&2
    return 1
  }
  set_last_ts "$last_ts"

  poll_loop "$last_ts" &
  poller_pid=$!

  trap 'kill "$poller_pid" 2>/dev/null' EXIT INT TERM

  while true; do
    printf '> '
    IFS= read -r line || break
    clear_submitted_input_line

    cmd="${line%% *}"
    if [[ "$line" == *" "* ]]; then
      arg="${line#* }"
    else
      arg=""
    fi

    case "$cmd" in
      /quit|/exit)
        break
        ;;
      /help)
        chat_help
        ;;
      /nick)
        set_chat_nick "$arg"
        ;;
      /read)
        cmd_read 10
        ;;
      "")
        ;;
      /*)
        echo "unknown command: $cmd"
        echo "type /help for a list of commands"
        ;;
      *)
        cmd_send "$line"
        ;;
    esac
  done

  kill "$poller_pid" 2>/dev/null
  wait "$poller_pid" 2>/dev/null
  trap - EXIT INT TERM
}

cmd_reset_state() {
  rm -f "$CONFIG_DIR"/state-*
  echo "cleared saved follow state"
}

usage() {
  cat <<'EOF'
usage:
  chat.sh read [limit]
  chat.sh send "message text"
  chat.sh post
  chat.sh follow
  chat.sh live
  chat.sh chat
  chat.sh reset-state

commands:
  read         show most recent messages (default 20)
  send         send a single message
  post         prompt for messages interactively
  follow       show recent history once, then continue following
  live         follow only new messages from now forward
  chat         live chat mode with input prompt
  reset-state  clear saved follow timestamps

config file:
  ~/.config/nchat/config

example config:
  API_BASE="https://api.chat.nirv.network"
  ROOM="main"
  ALIAS="albert"
  CLIENT_ID="albert-m1"
  POLL_SECONDS="3"
  COLOR_MODE="auto"
EOF
}

main() {
  local cmd="${1:-}"
  case "$cmd" in
    read)
      shift
      cmd_read "${1:-20}"
      ;;
    send)
      shift
      cmd_send "$@"
      ;;
    post)
      cmd_post
      ;;
    follow)
      cmd_follow 0
      ;;
    live)
      cmd_follow 1
      ;;
    chat)
      cmd_chat
      ;;
    reset-state)
      cmd_reset_state
      ;;
    ""|-h|--help|help)
      usage
      ;;
    *)
      echo "error: unknown command: $cmd" >&2
      usage
      return 1
      ;;
  esac
}

main "$@"

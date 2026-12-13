#!/usr/bin/env bash
# Read-only verification driver for the live home server gateway.
# Never starts, stops, restarts, or writes to any service. See ../SKILL.md.
set -euo pipefail

DOCKERDIR="${VERIFY_DOCKERDIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)}"
ENV_FILE="$DOCKERDIR/.env"
CPA_CONFIG="$DOCKERDIR/secrets/cli-proxy-api-config.yaml"
NEWAPI_TOKEN_FILE="$DOCKERDIR/secrets/new-api-verify-token"

env_get() { # read KEY from .env without sourcing it
  { grep -E "^$1=" "$ENV_FILE" 2>/dev/null || true; } | tail -1 | cut -d= -f2- | sed -E 's/^"(.*)"$/\1/'
}

DOMAIN="$(env_get DOMAINNAME_1)"
LAN_IP="$(env_get LAN_IP)"; LAN_IP="${LAN_IP:-192.168.0.13}"
TS_IP="$(env_get TAILSCALE_DNS_IP)"; TS_IP="${TS_IP:-100.99.167.18}"
TRAEFIK_PORT="$(env_get TRAEFIK_PORT)"; TRAEFIK_PORT="${TRAEFIK_PORT:-8080}"
TRAEFIK_API="http://127.0.0.1:$TRAEFIK_PORT/api"
ASR_URL="${VERIFY_ASR_URL:-http://192.168.0.160:8000}"
ASR_SSH="${VERIFY_ASR_SSH:-desktop}"
ASR_SAMPLE_URL="https://isv-data.oss-cn-hangzhou.aliyuncs.com/ics/MaaS/ASR/test_audio/BAC009S0764W0121.wav"
RUN="${VERIFY_RUN:-}"

die() { echo "ERROR: $*" >&2; exit 2; }
[ -n "$DOMAIN" ] || die "DOMAINNAME_1 missing from $ENV_FILE"

need_run() {
  [ -n "$RUN" ] || die "VERIFY_RUN is not set. Run: eval \"\$($0 init)\""
  mkdir -p "$RUN"
}

# Evidence file prefix: <run>/<HHMMSS-mmm>-<label>
artifact() { need_run; echo "$RUN/$(date +%H%M%S-%3N)-$(printf '%s' "$*" | tr -c 'A-Za-z0-9._-' '_' | cut -c1-60)"; }
log() { need_run; printf '%s\t%s\n' "$(date -Is)" "$*" | tee -a "$RUN/log.tsv" >/dev/null; }

fqdn() { # "cliproxy" -> cliproxy.<domain>, "@" -> <domain>, FQDN unchanged
  case "$1" in
    @) echo "$DOMAIN" ;;
    *.*) echo "$1" ;;
    *) echo "$1.$DOMAIN" ;;
  esac
}

cpa_key() { # $1 = api | strata. Prints the key to stdout only; never log it.
  [ -r "$CPA_CONFIG" ] || die "cannot read $CPA_CONFIG"
  python3 -I - "$CPA_CONFIG" "$1" <<'PY'
import sys, yaml
c = yaml.safe_load(open(sys.argv[1]))
print(c["api-keys"][0] if sys.argv[2] == "api" else c["openai-compatibility"][0]["api-key-entries"][0]["api-key"])
PY
}

gw_host() {
  case "$1" in
    cliproxy) echo "cliproxy.$DOMAIN" ;;
    newapi) echo "llm.$DOMAIN" ;;
    *) die "unknown gateway: $1" ;;
  esac
}

gw_key() {
  case "$1" in
    cliproxy) cpa_key api ;;
    newapi)
      [ -r "$NEWAPI_TOKEN_FILE" ] || die "cannot read $NEWAPI_TOKEN_FILE"
      tr -d '\n' < "$NEWAPI_TOKEN_FILE" ;;
    *) die "unknown gateway: $1" ;;
  esac
}

prom_url() {
  local ip
  ip="$(docker inspect prometheus --format '{{(index .NetworkSettings.Networks "t3_proxy").IPAddress}}' 2>/dev/null)" || return 1
  echo "http://$ip:9090"
}

cmd_init() {
  local dir="$DOCKERDIR/.pi/artifacts/verify/$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$dir"
  echo "export VERIFY_RUN=$dir"
}

cmd_doctor() {
  local fail=0 line
  ok() { echo "OK    $*"; }
  bad() { echo "FAIL  $*"; fail=1; }

  for c in socket-proxy traefik oauth pihole cli-proxy-api new-api tailscale-dns prometheus; do
    line="$(docker inspect "$c" --format '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}no-healthcheck{{end}} {{.Config.Image}}' 2>/dev/null)" \
      || { bad "container $c: missing"; continue; }
    case "$line" in running\ unhealthy*|running\ starting*) bad "container $c: $line" ;; running*) ok "container $c: $line" ;; *) bad "container $c: $line" ;; esac
  done

  local want got
  want="$(cd "$DOCKERDIR" && docker compose -f docker-compose-infrastructure.yml --profile all config --format json 2>/dev/null | jq -r '.services.traefik.image')"
  got="$(docker inspect traefik --format '{{.Config.Image}}' 2>/dev/null || true)"
  [ "$want" = "$got" ] && ok "traefik image matches compose ($got)" || bad "traefik image running=$got compose=$want (pending recreate?)"

  if line="$(curl -sf -m 5 "$TRAEFIK_API/overview")"; then
    line="$(echo "$line" | jq -r '"routers=\(.http.routers.total) router_errors=\(.http.routers.errors) mw_errors=\(.http.middlewares.errors)"')"
    case "$line" in *router_errors=0\ mw_errors=0) ok "traefik api $(curl -s -m 5 "$TRAEFIK_API/version" | jq -r .Version) $line" ;; *) bad "traefik api $line" ;; esac
  else
    bad "traefik api unreachable at $TRAEFIK_API"
  fi

  for f in docker-compose-infrastructure.yml docker-compose-app.yml; do
    (cd "$DOCKERDIR" && docker compose -f "$f" --profile all config --quiet 2>/dev/null) && ok "compose config $f" || bad "compose config $f"
  done

  line="$(dig +short +time=2 +tries=1 "traefik.$DOMAIN" @127.0.0.1 | tail -1)"
  [ "$line" = "$LAN_IP" ] && ok "pihole resolves traefik.$DOMAIN -> $line" || bad "pihole resolves traefik.$DOMAIN -> '${line}' (want $LAN_IP)"

  line="$(echo | openssl s_client -connect 127.0.0.1:443 -servername "traefik.$DOMAIN" 2>/dev/null | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2)"
  if [ -n "$line" ]; then
    local days=$(( ($(date -d "$line" +%s) - $(date +%s)) / 86400 ))
    [ "$days" -gt 7 ] && ok "tls cert *.$DOMAIN expires in ${days}d" || bad "tls cert expires in ${days}d"
  else
    bad "tls handshake on 127.0.0.1:443 failed"
  fi

  cpa_key api >/dev/null 2>&1 && ok "cliproxy api key readable" || bad "cliproxy api key unreadable ($CPA_CONFIG)"

  [ -r "$NEWAPI_TOKEN_FILE" ] && ok "new-api verify token readable" || bad "new-api verify token unreadable ($NEWAPI_TOKEN_FILE)"

  local p
  if p="$(prom_url)" && line="$(curl -sf -m 5 "$p/api/v1/query" --data-urlencode 'query=up{job="traefik"}' | jq -r '.data.result[0].value[1]')" && [ "$line" = 1 ]; then
    ok "prometheus at $p scrapes traefik"
  else
    bad "prometheus query up{job=traefik} failed"
  fi

  [ -n "$RUN" ] && { mkdir -p "$RUN"; log "doctor fail=$fail"; }
  return $fail
}

cmd_route() { # route <host> [path] [internal|external|tailscale|http]
  local host path ep url out code
  host="$(fqdn "${1:?host}")"; path="${2:-/}"; ep="${3:-internal}"
  local -a extra=()
  case "$ep" in
    internal) url="https://$host$path" ;;
    external) url="https://$host:444$path"; extra=(--resolve "$host:444:127.0.0.1") ;;
    tailscale) url="https://$host$path"; extra=(--resolve "$host:443:$TS_IP") ;;
    http) url="http://$host$path" ;;
    *) die "entrypoint must be internal|external|tailscale|http" ;;
  esac
  out="$(artifact "route-$host$path-$ep")"
  code="$(curl -sS -m 15 "${extra[@]}" -o "$out.body" -D "$out.headers" \
    -w '%{http_code}\t%{redirect_url}\tssl_verify=%{ssl_verify_result}' "$url" || true)"
  head -c 4096 "$out.body" > "$out.body.tmp" && mv "$out.body.tmp" "$out.body"
  local sec=0
  for h in strict-transport-security x-frame-options x-content-type-options referrer-policy permissions-policy x-robots-tag; do
    grep -qi "^$h:" "$out.headers" && sec=$((sec + 1))
  done
  echo -e "$url\t$code\tsecure_headers=$sec/6\tevidence=$out.*"
  log "route $url $code secure_headers=$sec/6"
}

cmd_router() { # router <name@provider>
  local out; out="$(artifact "router-$1")"
  curl -sf -m 5 "$TRAEFIK_API/http/routers/$1" | tee "$out.json" | jq -c '{name,rule,entryPoints,middlewares,service,status}'
  log "router $1"
}

cmd_routers() {
  local out; out="$(artifact routers)"
  curl -sf -m 5 "$TRAEFIK_API/http/routers?per_page=500" > "$out.json"
  jq -r '.[] | select(.provider != "internal") | [.name, (.entryPoints | join(",")), ((.middlewares // ["NONE"]) | join(",")), .status] | @tsv' "$out.json" | column -t | tee "$out.txt"
  log "routers $(jq length "$out.json")"
}

cmd_dns() { # dns <name> [server] [type]
  local name srv type out
  name="$(fqdn "${1:?name}")"; srv="${2:-127.0.0.1}"; type="${3:-A}"
  out="$(artifact "dns-$name-$srv-$type")"
  dig "$name" "$type" "@$srv" +time=3 +tries=1 > "$out.txt" || true
  local status ans
  status="$(grep -oE 'status: [A-Z]+' "$out.txt" | cut -d' ' -f2)"
  ans="$(dig +short "$name" "$type" "@$srv" +time=3 +tries=1 | paste -sd, -)"
  echo -e "$name\t$type\t@$srv\t${status:-NO_ANSWER}\t${ans:-<empty>}\tevidence=$out.txt"
  log "dns $name $type @$srv ${status:-NO_ANSWER} ${ans:-<empty>}"
}

gw_models() {
  local gw="$1" out code url key=""; shift
  out="$(artifact "$gw-models")"; url="https://$(gw_host "$gw")/v1/models"
  if [ "${1:-}" = "--nokey" ]; then
    code="$(curl -sS -m 15 -o "$out.json" -w '%{http_code}' "$url")"
  else
    key="$(gw_key "$gw")"
    code="$(curl -sS -m 15 -o "$out.json" -w '%{http_code}' -H @<(printf 'Authorization: Bearer %s\n' "$key") "$url")"
  fi
  echo "http=$code evidence=$out.json"
  jq -r 'if .data then (if .data == [] then "0 models" else (.data | group_by(.owned_by) | map("\(.[0].owned_by): \(length) models") | .[]) end) else tostring end' "$out.json"
  log "$gw models ${1:-withkey} http=$code"
}

gw_chat() {
  local gw="$1" model="${2:?model}" stream=false out code key
  key="$(gw_key "$gw")"
  [ "${3:-}" = "--stream" ] && stream=true
  out="$(artifact "$gw-chat-$model-$stream")"
  jq -n --arg m "$model" --argjson s "$stream" \
    '{model:$m, stream:$s, max_tokens:1024, messages:[{role:"user", content:"Reply with exactly: PONG"}]}' > "$out.request.json"
  code="$(curl -sS -N -m 180 -o "$out.response" -w '%{http_code} %{time_total}s' \
    -H @<(printf 'Authorization: Bearer %s\n' "$key") -H 'Content-Type: application/json' \
    --data @"$out.request.json" "https://$(gw_host "$gw")/v1/chat/completions")"
  echo "http=$code evidence=$out.*"
  if $stream; then
    grep '^data: ' "$out.response" | grep -v '\[DONE\]' | sed 's/^data: //' \
      | jq -rj '.choices[0].delta.content // empty' ; echo
    grep -c '^data: ' "$out.response" | sed 's/^/sse_events=/'; grep -q '^data: \[DONE\]' "$out.response" && echo "done=yes" || echo "done=no"
  else
    jq -c '{model, content: .choices[0].message.content, finish: .choices[0].finish_reason, usage: .usage.total_tokens, error}' "$out.response"
  fi
  log "$gw chat $model stream=$stream http=$code"
}

cmd_models() { gw_models cliproxy "$@"; }
cmd_chat() { gw_chat cliproxy "$@"; }
cmd_newapi_models() { gw_models newapi "$@"; }
cmd_newapi_chat() { gw_chat newapi "$@"; }

cmd_newapi_messages() { # newapi-messages <model>
  local model="${1:?model}" out code key
  key="$(gw_key newapi)"
  out="$(artifact "newapi-messages-$model")"
  jq -n --arg m "$model" \
    '{model:$m, max_tokens:1024, messages:[{role:"user", content:"Reply with exactly: PONG"}]}' > "$out.request.json"
  code="$(curl -sS -m 180 -o "$out.response" -w '%{http_code} %{time_total}s' \
    -H @<(printf 'x-api-key: %s\n' "$key") -H 'anthropic-version: 2023-06-01' -H 'Content-Type: application/json' \
    --data @"$out.request.json" "https://$(gw_host newapi)/v1/messages")"
  echo "http=$code evidence=$out.*"
  jq -c '{type, content: .content[0].text, stop: .stop_reason, error}' "$out.response"
  log "newapi messages $model http=$code"
}

cmd_newapi_audio() { # newapi-audio <model> [wav|mp3|m4a|webm]
  local model="${1:?model}" fmt="${2:-wav}" out code key
  key="$(gw_key newapi)"
  out="$(artifact "newapi-audio-$model-$fmt")"
  # 2 s 16 kHz mono 440 Hz tone, generated at run time so the repo holds no binary fixture.
  python3 -I - "$out.wav" <<'PY'
import math, struct, sys, wave
w = wave.open(sys.argv[1], "wb"); w.setnchannels(1); w.setsampwidth(2); w.setframerate(16000)
w.writeframes(b"".join(struct.pack("<h", int(8000 * math.sin(2 * math.pi * 440 * i / 16000))) for i in range(32000)))
w.close()
PY
  [ "$fmt" = wav ] || ffmpeg -y -loglevel error -i "$out.wav" "$out.$fmt" || die "ffmpeg cannot encode $fmt"
  code="$(curl -sS -m 120 -o "$out.response" -w '%{http_code} %{time_total}s' \
    -H @<(printf 'Authorization: Bearer %s\n' "$key") \
    -F "file=@$out.$fmt" --form-string "model=$model" "https://$(gw_host newapi)/v1/audio/transcriptions")"
  echo "http=$code evidence=$out.*"
  jq -c '{text, error}' "$out.response" 2>/dev/null || head -c 300 "$out.response"; echo
  log "newapi audio $model $fmt http=$code"
}

cmd_strata() { # direct read-only probe of the AI Server model list
  local out code; out="$(artifact strata-models)"
  code="$(curl -sS -m 10 -o "$out.json" -w '%{http_code}' -H @<(printf 'Authorization: Bearer %s\n' "$(cpa_key strata)") http://192.168.0.160:11433/v1/models || true)"
  echo "http=$code evidence=$out.json"
  jq -r '.data[]? | "\(.id)\t\(.status.value // "-")"' "$out.json" 2>/dev/null || true
  log "strata http=$code"
}

cmd_prom() { # prom '<promql>'
  local p out; p="$(prom_url)" || die "prometheus container IP not found"
  out="$(artifact prom)"
  curl -sf -m 10 "$p/api/v1/query" --data-urlencode "query=${1:?promql}" > "$out.json"
  echo "query: $1" > "$out.query"
  jq -r '.data.result[] | "\(.metric | del(.__name__) | to_entries | map("\(.key)=\(.value)") | join(","))\t\(.value[1])"' "$out.json"
  log "prom $1"
}

cmd_compose() { # compose-level read-only status
  local out; out="$(artifact compose)"
  (cd "$DOCKERDIR" && {
    docker compose -f docker-compose-infrastructure.yml --profile all ps --format '{{.Service}}\t{{.State}}\t{{.Health}}' traefik socket-proxy oauth pihole tailscale-dns
    docker compose -f docker-compose-app.yml ps --format '{{.Service}}\t{{.State}}\t{{.Health}}' cli-proxy-api new-api
  }) | tee "$out.txt"
  log "compose ps"
}

cmd_asr_health() {
  local out code mcode
  out="$(artifact asr-health)"
  code="$(curl -sS -m 10 -o "$out.health.json" -w '%{http_code}' "$ASR_URL/health" || true)"
  mcode="$(curl -sS -m 10 -o "$out.models.json" -w '%{http_code}' "$ASR_URL/v1/models" || true)"
  echo "health_http=$code models_http=$mcode evidence=$out.*"
  jq -c '{status, device, models_loaded, corrector: .corrector.enabled, opencc}' "$out.health.json" 2>/dev/null || cat "$out.health.json"
  jq -r '.data[]? | "\(.id)\tready=\(.ready)"' "$out.models.json" 2>/dev/null || true
  log "asr-health health_http=$code models_http=$mcode"
}

cmd_asr_transcribe() {
  local wav="" correct=false verbose=false arg
  for arg in "$@"; do
    case "$arg" in
      --correct) correct=true ;;
      --verbose) verbose=true ;;
      *) wav="$arg" ;;
    esac
  done
  if [ -z "$wav" ]; then
    wav="$RUN/asr-sample.wav"
    if [ ! -s "$wav" ]; then
      if [ -s /tmp/asr-sample.wav ]; then
        cp /tmp/asr-sample.wav "$wav"
      else
        curl -fsSL -m 60 -o "$wav" "$ASR_SAMPLE_URL"
      fi
    fi
  fi
  [ -r "$wav" ] || die "cannot read audio file: $wav"
  local out code model="sensevoice"
  $correct && model="sensevoice-correct"
  out="$(artifact "asr-transcribe-corr_${correct}")"
  local -a form=(-F "file=@$wav" -F "model=$model")
  $verbose && form+=(-F "response_format=verbose_json")
  code="$(curl -sS -m 180 -o "$out.response.json" -w '%{http_code} %{time_total}s' \
    "${form[@]}" "$ASR_URL/v1/audio/transcriptions")"
  echo "http=$code model=$model verbose=$verbose evidence=$out.response.json"
  jq -c 'if has("raw_text") or has("duration") then {text, raw_text, model, duration} else . end' "$out.response.json" 2>/dev/null || cat "$out.response.json"
  log "asr-transcribe model=$model verbose=$verbose http=$code"
}

cmd_asr_correct() {
  local text="${1:?text}" out code
  out="$(artifact asr-correct)"
  jq -n --arg t "$text" '{text:$t}' > "$out.request.json"
  code="$(curl -sS -m 180 -o "$out.response.json" -w '%{http_code} %{time_total}s' \
    -H 'Content-Type: application/json' --data @"$out.request.json" "$ASR_URL/v1/correct")"
  echo "http=$code evidence=$out.*"
  jq -c '{source, text}' "$out.response.json" 2>/dev/null || cat "$out.response.json"
  log "asr-correct http=$code"
}

cmd_asr_logs() {
  local lines="${1:-30}" out
  out="$(artifact asr-logs)"
  ssh "$ASR_SSH" "docker logs --tail $lines funasr-api 2>&1" | grep -E '\[(asr|correct|opencc)' | tee "$out.txt" || true
  log "asr-logs tail=$lines"
}

case "${1:-}" in
  init|doctor|route|router|routers|dns|models|chat|strata|prom|compose) c="$1"; shift; "cmd_$c" "$@" ;;
  newapi-models|newapi-chat|newapi-messages|newapi-audio|asr-health|asr-transcribe|asr-correct|asr-logs) c="${1//-/_}"; shift; "cmd_$c" "$@" ;;
  *) echo "usage: $0 {init|doctor|route|router|routers|dns|models|chat|newapi-models|newapi-chat|newapi-messages|newapi-audio|strata|prom|compose|asr-health|asr-transcribe|asr-correct|asr-logs} ..." >&2; exit 2 ;;
esac

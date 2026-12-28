#!/bin/sh
set -eu

SCRIPT_DIRECTORY=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
FINANPY_ROOT='/srv/finanpy'
CONFIGURATION_FILE="$FINANPY_ROOT/finanpy.env"
WEB_SERVICE='finanpy_web'
MIGRATE_SERVICE='finanpy_migrate'
TRAEFIK_SERVICE='urbanlive-edge_traefik'
TUNNEL_SERVICE='finanpy-edge_cloudflared'

. "$SCRIPT_DIRECTORY/load-env.sh"

case "$#:${3:-}" in
  2:|3:--private-rehearsal) ;;
  *) echo 'Usage: deploy-stack.sh <release-directory> <digest> [--private-rehearsal]' >&2; exit 1 ;;
esac
release_directory=$1
release_image=$2
deploy_mode=${3:-}
validate_finanpy_image "$release_image" || { echo 'Invalid image digest.' >&2; exit 1; }
case "$release_directory" in "$FINANPY_ROOT"/releases/*) ;; *) echo 'Invalid release directory.' >&2; exit 1 ;; esac

load_env_file "$CONFIGURATION_FILE"
FINANPY_IMAGE=$release_image
export FINANPY_IMAGE
stack_file="$release_directory/deploy/swarm/finanpy.yml"
edge_file="$release_directory/deploy/swarm/finanpy-edge.yml"
[ -r "$stack_file" ] && [ -r "$edge_file" ] || { echo 'Release manifests are not readable.' >&2; exit 1; }

[ "$(docker info --format '{{.Swarm.LocalNodeState}}')" = active ] || { echo 'Docker Swarm is not active.' >&2; exit 1; }
docker network inspect edge >/dev/null 2>&1 || { echo 'Required network is missing: edge' >&2; exit 1; }
for secret in finanpy_django_secret_key finanpy_postgres_password finanpy_cloudflared_tunnel_token; do
  docker secret inspect "$secret" >/dev/null 2>&1 || { echo "Required secret is missing: $secret" >&2; exit 1; }
done

edge_task_address() {
  task_ids=$(docker service ps --no-trunc -q --filter desired-state=running "$1") || return 1
  # A single running task is required. A VIP is shared and conceals the peer.
  set -- $task_ids
  [ "$#" -eq 1 ] || return 1
  task=$(docker inspect --type task --format \
    '{{.Status.State}}{{range .NetworksAttachments}}{{if eq .Network.Spec.Name "edge"}}{{range .Addresses}} {{.}}{{end}}{{end}}{{end}}' "$1") || return 1
  set -- $task
  [ "$#" -eq 2 ] && [ "$1" = running ] || return 1
  python3 -c 'import ipaddress, sys; print(ipaddress.IPv4Interface(sys.argv[1]).ip)' "$2"
}

FINANPY_TRAEFIK_ADDRESS=$(edge_task_address "$TRAEFIK_SERVICE") || {
  echo "Cannot identify a single running edge task for $TRAEFIK_SERVICE." >&2
  exit 1
}
AUTH_TRUSTED_PROXY_NETWORKS="$FINANPY_TRAEFIK_ADDRESS/32"
export FINANPY_TRAEFIK_ADDRESS AUTH_TRUSTED_PROXY_NETWORKS

existing_web=false
if previous_web_image=$(docker service inspect --format \
  '{{.Spec.TaskTemplate.ContainerSpec.Image}}' "$WEB_SERVICE" 2>/dev/null); then
  existing_web=true
fi
previous_tunnel_hosts=$(docker service inspect \
  --format '{{json .Spec.TaskTemplate.ContainerSpec.Hosts}}' "$TUNNEL_SERVICE" 2>/dev/null || true)

docker stack deploy --with-registry-auth --resolve-image always -c "$edge_file" finanpy-edge
for attempt in $(seq 1 60); do
  tunnel_state=$(docker service inspect --format \
    '{{if .UpdateStatus}}{{.UpdateStatus.State}}{{else}}initial{{end}}' "$TUNNEL_SERVICE")
  case "$tunnel_state" in
    paused|rollback_*) echo "Tunnel rollout stopped: $tunnel_state." >&2; exit 1 ;;
    initial|completed)
      if tunnel_address=$(edge_task_address "$TUNNEL_SERVICE"); then break; fi
      ;;
  esac
  sleep 2
done
[ -n "${tunnel_address:-}" ] && [ "$tunnel_address" != "$FINANPY_TRAEFIK_ADDRESS" ] || {
  echo "Cannot identify a distinct running edge task for $TUNNEL_SERVICE." >&2
  exit 1
}
FINANPY_TUNNEL_NETWORK="$tunnel_address/32"
export FINANPY_TUNNEL_NETWORK

public_https_ready() {
  curl --silent --show-error --fail --max-time 5 "https://$1$2" |
    grep -Eq '^\{"ready":[[:space:]]*true\}$'
}

if [ "$existing_web" = true ] && [ "$deploy_mode" != --private-rehearsal ]; then
  origin_ready=false
  for attempt in $(seq 1 12); do
    if public_https_ready finanpy.com.br '/health/readiness/?tunnel=1'; then
      origin_ready=true
      break
    fi
    sleep 2
  done
  if [ "$origin_ready" = false ]; then
    current_tunnel_hosts=$(docker service inspect \
      --format '{{json .Spec.TaskTemplate.ContainerSpec.Hosts}}' "$TUNNEL_SERVICE")
    if [ -n "$previous_tunnel_hosts" ] && [ "$previous_tunnel_hosts" != "$current_tunnel_hosts" ]; then
      docker service rollback --detach=true "$TUNNEL_SERVICE" || true
    fi
    echo 'Public HTTPS did not recover after the Tunnel update. Migration was not started.' >&2
    exit 1
  fi
fi

if [ "$existing_web" = false ]; then
  docker stack deploy --with-registry-auth --resolve-image always -c "$stack_file" finanpy
  docker service scale --detach=true "$WEB_SERVICE=0"
fi

previous_migrations=$(docker service ps --no-trunc -q "$MIGRATE_SERVICE")
docker service update --image "$FINANPY_IMAGE" --force --update-monitor 0s --detach=true "$MIGRATE_SERVICE"
docker service scale --detach=true "$MIGRATE_SERVICE=1"

attempt=1
while [ "$attempt" -le 60 ]; do
  migrations=$(docker service ps --no-trunc -q "$MIGRATE_SERVICE")
  for task_id in $migrations; do
    if printf '%s\n' "$previous_migrations" | grep -Fxq "$task_id"; then
      continue
    fi
    task=$(docker inspect --type task \
      --format '{{.Spec.ContainerSpec.Image}} {{.Status.State}}' "$task_id" 2>/dev/null) || continue
    case "$task" in
      "$FINANPY_IMAGE complete") break 2 ;;
      "$FINANPY_IMAGE failed"|"$FINANPY_IMAGE rejected")
        docker service scale --detach=true "$MIGRATE_SERVICE=0" || true
        echo "FinanPy migration did not complete: task=$task_id state=${task##* }." >&2
        exit 1
        ;;
    esac
  done
  sleep 2
  attempt=$((attempt + 1))
done
if [ "$attempt" -gt 60 ]; then
  docker service scale --detach=true "$MIGRATE_SERVICE=0" || true
  echo "FinanPy migration timed out for $FINANPY_IMAGE." >&2
  exit 1
fi
docker service scale --detach=true "$MIGRATE_SERVICE=0"

docker stack deploy --with-registry-auth --resolve-image always -c "$stack_file" finanpy

check_readiness() {
  docker exec "$1" python -c "import urllib.request; request=urllib.request.Request('http://127.0.0.1:8000/health/readiness/', headers={'X-Forwarded-Proto': 'https'}); urllib.request.urlopen(request, timeout=5)"
}

check_public_readiness() {
  [ "$deploy_mode" != --private-rehearsal ] || return 0
  for host in finanpy.com.br www.finanpy.com.br; do
    probe_path='/health/readiness/?promotion=1'
    redirect=$(curl --silent --show-error --max-time 5 --output /dev/null \
      --write-out '%{response_code} %{redirect_url}' "http://$host$probe_path") || return 1
    case "$redirect" in
      "301 https://$host$probe_path"|"308 https://$host$probe_path") ;;
      *) return 1 ;;
    esac
    public_https_ready "$host" "$probe_path" || return 1
  done
}

attempt=1
while [ "$attempt" -le 60 ]; do
  update_state=$(docker service inspect --format '{{if .UpdateStatus}}{{.UpdateStatus.State}}{{else}}initial{{end}}' "$WEB_SERVICE")
  case "$update_state" in
    paused|rollback_*)
      echo "FinanPy web rollout stopped: $update_state for $FINANPY_IMAGE." >&2
      exit 1
      ;;
    initial|completed) ;;
    *)
      sleep 2
      attempt=$((attempt + 1))
      continue
      ;;
  esac
  containers=$(docker ps --filter "label=com.docker.swarm.service.name=$WEB_SERVICE" --filter status=running --format '{{.ID}}')
  for container_id in $containers; do
    candidate=$(docker inspect --format '{{.Config.Image}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$container_id" 2>/dev/null) || continue
    if [ "$candidate" = "$FINANPY_IMAGE healthy" ] && check_readiness "$container_id" && check_public_readiness; then
      echo "FinanPy release is ready: $FINANPY_IMAGE"
      exit 0
    fi
  done
  sleep 2
  attempt=$((attempt + 1))
done
docker service ps --no-trunc --format '{{.ID}} {{.Image}} {{.CurrentState}}' "$WEB_SERVICE" >&2
if [ "$existing_web" = true ] && [ "$previous_web_image" != "$FINANPY_IMAGE" ]; then
  current_web_image=$(docker service inspect --format '{{.Spec.TaskTemplate.ContainerSpec.Image}}' "$WEB_SERVICE")
  if [ "$current_web_image" = "$FINANPY_IMAGE" ]; then
    docker service rollback --detach=true "$WEB_SERVICE" || true
  fi
fi
echo "FinanPy web did not become healthy and ready for $FINANPY_IMAGE." >&2
exit 1

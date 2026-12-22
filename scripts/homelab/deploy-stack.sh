#!/bin/sh
set -eu

SCRIPT_DIRECTORY=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
FINANPY_ROOT='/srv/finanpy'
CONFIGURATION_FILE="$FINANPY_ROOT/finanpy.env"
WEB_SERVICE='finanpy_web'
MIGRATE_SERVICE='finanpy_migrate'

. "$SCRIPT_DIRECTORY/load-env.sh"

[ "$#" -eq 2 ] || { echo 'Usage: deploy-stack.sh <release-directory> <digest>' >&2; exit 1; }
release_directory=$1
FINANPY_IMAGE=$2
validate_finanpy_image "$FINANPY_IMAGE" || { echo 'Invalid image digest.' >&2; exit 1; }
case "$release_directory" in "$FINANPY_ROOT"/releases/*) ;; *) echo 'Invalid release directory.' >&2; exit 1 ;; esac

load_env_file "$CONFIGURATION_FILE"
[ -n "${AUTH_TRUSTED_PROXY_NETWORKS:-}" ] || {
  echo 'Set AUTH_TRUSTED_PROXY_NETWORKS to the verified Traefik peers before deploying.' >&2
  exit 1
}
export FINANPY_IMAGE
stack_file="$release_directory/deploy/swarm/finanpy.yml"
edge_file="$release_directory/deploy/swarm/finanpy-edge.yml"
[ -r "$stack_file" ] && [ -r "$edge_file" ] || { echo 'Release manifests are not readable.' >&2; exit 1; }

[ "$(docker info --format '{{.Swarm.LocalNodeState}}')" = active ] || { echo 'Docker Swarm is not active.' >&2; exit 1; }
docker network inspect edge >/dev/null 2>&1 || { echo 'Required network is missing: edge' >&2; exit 1; }
for secret in finanpy_django_secret_key finanpy_postgres_password finanpy_cloudflared_tunnel_token; do
  docker secret inspect "$secret" >/dev/null 2>&1 || { echo "Required secret is missing: $secret" >&2; exit 1; }
done

docker stack deploy --with-registry-auth --resolve-image always -c "$edge_file" finanpy-edge
if ! docker service inspect "$WEB_SERVICE" >/dev/null 2>&1; then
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
    if [ "$candidate" = "$FINANPY_IMAGE healthy" ] && check_readiness "$container_id"; then
      echo "FinanPy release is ready: $FINANPY_IMAGE"
      exit 0
    fi
  done
  sleep 2
  attempt=$((attempt + 1))
done
docker service ps --no-trunc --format '{{.ID}} {{.Image}} {{.CurrentState}}' "$WEB_SERVICE" >&2
echo "FinanPy web did not become healthy and ready for $FINANPY_IMAGE." >&2
exit 1

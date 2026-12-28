#!/bin/sh
set -eu

sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
mkdir -p "$sandbox/bin" "$sandbox/releases/test/deploy/swarm"
touch "$sandbox/finanpy.env" \
  "$sandbox/releases/test/deploy/swarm/finanpy.yml" \
  "$sandbox/releases/test/deploy/swarm/finanpy-edge.yml"
cp scripts/homelab/load-env.sh "$sandbox"
sed "s|^FINANPY_ROOT=.*|FINANPY_ROOT='$sandbox'|" \
  scripts/homelab/deploy-stack.sh > "$sandbox/deploy-stack.sh"

export TEST_ROOT="$sandbox"
export TEST_IMAGE="ghcr.io/melojrx/finanpyv2@sha256:$(printf '%064d' 1)"
printf '%s\n' 'FINANPY_IMAGE=unexpected-image' > "$sandbox/finanpy.env"
cat > "$sandbox/bin/sleep" <<'STUB'
#!/bin/sh
exit 0
STUB
cat > "$sandbox/bin/docker" <<'STUB'
#!/bin/sh
case "$1 $2" in
  'info --format') echo active ;;
  'service ps')
    case "$*" in
      *urbanlive-edge_traefik)
        [ ! -e "$TEST_ROOT/no-proxy" ] && echo traefik-task
        exit 0 ;;
      *finanpy-edge_cloudflared)
        [ -e "$TEST_ROOT/edge-deployed" ] && echo tunnel-task
        exit 0 ;;
    esac
    if [ ! -e "$TEST_ROOT/migrating" ]; then
      echo old-migration
    else
      echo new-migration
      echo old-migration
    fi
    ;;
  'service scale')
    case "$*" in *migrate=1*) touch "$TEST_ROOT/migrating" ;; esac
    ;;
  'inspect --type')
    case "${6}" in
      traefik-task) echo 'running 192.0.2.5/24' ;;
      tunnel-task) echo 'running 192.0.2.6/24' ;;
      new-migration) echo "$TEST_IMAGE complete" ;;
      *) exit 91 ;;
    esac
    ;;
  'stack deploy')
    case "$*" in
      *' finanpy-edge')
        [ "$FINANPY_TRAEFIK_ADDRESS" = 192.0.2.5 ] || exit 95
        touch "$TEST_ROOT/edge-deployed" ;;
      *' finanpy')
        [ -e "$TEST_ROOT/migrating" ] &&
          [ "$AUTH_TRUSTED_PROXY_NETWORKS" = 192.0.2.5/32 ] &&
          [ "$FINANPY_TUNNEL_NETWORK" = 192.0.2.6/32 ] &&
          [ "$FINANPY_IMAGE" = "$TEST_IMAGE" ] &&
          touch "$TEST_ROOT/web-deployed" ;;
    esac
    ;;
  'ps --filter')
    echo old-web
    echo new-web
    ;;
  'inspect --format')
    case "$4" in
      old-web) echo 'old-image healthy' ;;
      new-web) echo "$TEST_IMAGE healthy" ;;
      *) exit 92 ;;
    esac
    ;;
  'exec new-web') echo "$2" >> "$TEST_ROOT/readiness" ;;
  'exec old-web') echo "$2" >> "$TEST_ROOT/readiness"; exit 93 ;;
  'service inspect')
    case "${4:-}" in
      *ContainerSpec.Image*)
        if [ -e "$TEST_ROOT/web-deployed" ]; then echo "$TEST_IMAGE"; else echo old-image; fi ;;
      *) echo completed ;;
    esac
    ;;
  'service rollback') echo "$4" >> "$TEST_ROOT/rolled-back" ;;
  'network inspect'|'secret inspect'|'service update') ;;
  *) exit 94 ;;
esac
STUB
cat > "$sandbox/bin/curl" <<'STUB'
#!/bin/sh
for arg do url=$arg; done
case "$url" in
  *tunnel=1) echo '{"ready": true}' ;;
  *promotion=1) [ ! -e "$TEST_ROOT/public-down" ] || exit 22 ;;
esac
case "$url" in
  *tunnel=1) ;;
  http://*) printf '301 https://%s' "${url#http://}" ;;
  https://*) echo '{"ready": true}' ;;
  *) exit 23 ;;
esac
STUB
chmod +x "$sandbox/bin/docker" "$sandbox/bin/sleep" "$sandbox/bin/curl"
touch "$sandbox/no-proxy"
if PATH="$sandbox/bin:$PATH" \
  sh "$sandbox/deploy-stack.sh" "$sandbox/releases/test" "$TEST_IMAGE" > "$sandbox/blocked" 2>&1; then
  echo 'Promotion unexpectedly accepted a missing Traefik task.' >&2
  exit 1
fi
grep -Fq 'urbanlive-edge_traefik' "$sandbox/blocked"
test ! -e "$sandbox/edge-deployed"
test ! -e "$sandbox/migrating"
mv "$sandbox/no-proxy" "$sandbox/checked-no-proxy"
PATH="$sandbox/bin:$PATH" sh "$sandbox/deploy-stack.sh" "$sandbox/releases/test" "$TEST_IMAGE"
test "$(cat "$sandbox/readiness")" = new-web

mv "$sandbox/migrating" "$sandbox/first-migration"
mv "$sandbox/web-deployed" "$sandbox/first-web-deployed"
touch "$sandbox/public-down"
if PATH="$sandbox/bin:$PATH" sh "$sandbox/deploy-stack.sh" "$sandbox/releases/test" "$TEST_IMAGE"; then
  echo 'Promotion unexpectedly accepted an unavailable public route.' >&2
  exit 1
fi
test -e "$sandbox/rolled-back"

mv "$sandbox/migrating" "$sandbox/second-migration"
mv "$sandbox/rolled-back" "$sandbox/previous-rollback"
if PATH="$sandbox/bin:$PATH" sh "$sandbox/deploy-stack.sh" "$sandbox/releases/test" "$TEST_IMAGE"; then
  echo 'Promotion unexpectedly accepted an unavailable public route on retry.' >&2
  exit 1
fi
test ! -e "$sandbox/rolled-back"

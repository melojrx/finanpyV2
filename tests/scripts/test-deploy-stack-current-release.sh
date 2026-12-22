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
cat > "$sandbox/bin/sleep" <<'STUB'
#!/bin/sh
exit 0
STUB
cat > "$sandbox/bin/docker" <<'STUB'
#!/bin/sh
case "$1 $2" in
  'info --format') echo active ;;
  'service ps')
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
    [ "${6}" = new-migration ] || exit 91
    echo "$TEST_IMAGE complete"
    ;;
  'stack deploy')
    case "$*" in
      *' finanpy') [ -e "$TEST_ROOT/migrating" ] ;;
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
  'service inspect') [ "${3:-}" != --format ] || echo completed ;;
  'network inspect'|'secret inspect'|'service update') ;;
  *) exit 94 ;;
esac
STUB
chmod +x "$sandbox/bin/docker" "$sandbox/bin/sleep"
if AUTH_TRUSTED_PROXY_NETWORKS= PATH="$sandbox/bin:$PATH" \
  sh "$sandbox/deploy-stack.sh" "$sandbox/releases/test" "$TEST_IMAGE" > "$sandbox/blocked" 2>&1; then
  echo 'Promotion unexpectedly accepted missing proxy configuration.' >&2
  exit 1
fi
grep -Fq 'AUTH_TRUSTED_PROXY_NETWORKS' "$sandbox/blocked"
test ! -e "$sandbox/migrating"
printf '%s\n' 'AUTH_TRUSTED_PROXY_NETWORKS=192.0.2.5/32' > "$sandbox/finanpy.env"
PATH="$sandbox/bin:$PATH" sh "$sandbox/deploy-stack.sh" "$sandbox/releases/test" "$TEST_IMAGE"
test "$(cat "$sandbox/readiness")" = new-web

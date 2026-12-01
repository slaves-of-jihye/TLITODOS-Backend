#!/bin/sh
# Runs on the TLITODOS Docker host (Proxmox CT 101) as root; Jenkins pipes it over SSH:
#   ssh root@tlitodos.internal.parafara.cloud sh -s -- <image tag> < deploy/deploy.sh
# The image must already be loaded, and /opt/tlitodos/compose.yaml and app.env written. Starts the tag as the
# Compose project tlitodos-candidate on a spare port and waits for its health check (GET /ping); only then
# moves the project tlitodos (host :80) to the tag. When that fails, the previous tag is started again and
# the script fails.
set -eu

tag=${1:?image tag required}
dir=/opt/tlitodos
current_file=$dir/current-tag
wait_timeout=120

compose() {
    # $1 project, $2 image tag, $3 host port, then docker compose arguments.
    project=$1 image_tag=$2 host_port=$3
    shift 3
    IMAGE_TAG=$image_tag HOST_PORT=$host_port docker compose --project-name "$project" \
        --project-directory "$dir" --file "$dir/compose.yaml" "$@"
}

logs_and_down() {
    # $1 project, $2 tag: print why it failed, then remove it.
    echo "Health check failed for $1 ($2); last log lines:" >&2
    compose "$1" "$2" 18080 logs --no-color --tail 100 >&2 || true
}

[ -f "$dir/app.env" ] || { echo "Missing $dir/app.env" >&2; exit 1; }
docker image inspect "tlitodos-backend:$tag" > /dev/null

echo "Testing candidate tlitodos-backend:$tag on :18080"
compose tlitodos-candidate "$tag" 18080 down --remove-orphans > /dev/null 2>&1 || true
if ! compose tlitodos-candidate "$tag" 18080 up --detach --wait --wait-timeout "$wait_timeout"; then
    logs_and_down tlitodos-candidate "$tag"
    compose tlitodos-candidate "$tag" 18080 down > /dev/null 2>&1 || true
    exit 1
fi
compose tlitodos-candidate "$tag" 18080 down > /dev/null

previous=$(cat "$current_file" 2> /dev/null || true)
# One-time switch from the plain docker run container of the first deployment.
if docker container inspect tlitodos > /dev/null 2>&1; then
    [ -n "$previous" ] || previous=$(docker container inspect --format '{{.Config.Image}}' tlitodos | sed 's/^tlitodos-backend://')
    docker rm --force tlitodos > /dev/null
fi

echo "Moving tlitodos from ${previous:-nothing} to $tag"
if ! compose tlitodos "$tag" 80 up --detach --wait --wait-timeout "$wait_timeout"; then
    logs_and_down tlitodos "$tag"
    if [ -n "$previous" ] && docker image inspect "tlitodos-backend:$previous" > /dev/null 2>&1; then
        compose tlitodos "$previous" 80 up --detach --wait --wait-timeout "$wait_timeout" || true
        echo "Rolled back to tlitodos-backend:$previous" >&2
    fi
    exit 1
fi
printf '%s\n' "$tag" > "$current_file"

# Keep the running image and the newest other tag; remove older ones.
docker image ls tlitodos-backend --format '{{.Repository}}:{{.Tag}}' |
    grep -vxF "tlitodos-backend:$tag" | tail -n +2 | xargs -r docker image rm > /dev/null || true
echo "Deployed tlitodos-backend:$tag"

#!/bin/sh
# Runs on the TLITODOS Docker host (Proxmox CT 101) as root; Jenkins pipes it over SSH:
#   ssh root@tlitodos.internal.parafara.cloud sh -s -- <image> < deploy/deploy.sh
# The image must already be loaded and /opt/tlitodos/app.env written. Starts the image as a candidate on a
# spare port and checks GET /ping; only then replaces the running container "tlitodos" (host :80). When the
# new container fails its check, the previous one is started again and the script fails.
set -eu

image=${1:?image reference required}
env_file=/opt/tlitodos/app.env
name=tlitodos
port=80
candidate_port=18080

run() {
    # $1 container name, $2 host port, $3 restart policy. Same hardening as the former Kubernetes pod.
    docker run --detach --name "$1" --restart "$3" \
        --env-file "$env_file" \
        --env TZ=Asia/Seoul \
        --env UPLOAD_DIR=/app/uploads \
        --env FORWARDED_ALLOW_IPS=10.42.10.0,127.0.0.1 \
        --volume /opt/tlitodos/uploads:/app/uploads \
        --read-only --tmpfs /tmp:size=256m \
        --cap-drop ALL --security-opt no-new-privileges \
        --publish "$2:8080" \
        "$image" > /dev/null
}

healthy() {
    # GET /ping must answer the JSON string "pong" within about 60 seconds.
    i=0
    while [ "$i" -lt 30 ]; do
        if [ "$(curl --silent --max-time 3 "http://127.0.0.1:$1/ping" 2> /dev/null)" = '"pong"' ]; then
            return 0
        fi
        i=$((i + 1))
        sleep 2
    done
    return 1
}

fail() {
    # $1 container whose logs explain the failure; it is removed.
    echo "Health check failed for $1; last log lines:" >&2
    docker logs --tail 100 "$1" >&2 || true
    docker rm --force "$1" > /dev/null
    exit 1
}

[ -f "$env_file" ] || { echo "Missing $env_file" >&2; exit 1; }
docker image inspect "$image" > /dev/null

echo "Testing candidate $image on :$candidate_port"
docker rm --force "$name-candidate" > /dev/null 2>&1 || true
run "$name-candidate" "$candidate_port" no
healthy "$candidate_port" || fail "$name-candidate"
docker rm --force "$name-candidate" > /dev/null

echo "Replacing $name"
docker rm --force "$name-previous" > /dev/null 2>&1 || true
if docker container inspect "$name" > /dev/null 2>&1; then
    docker stop "$name" > /dev/null
    docker rename "$name" "$name-previous"
fi
run "$name" "$port" unless-stopped
if ! healthy "$port"; then
    if docker container inspect "$name-previous" > /dev/null 2>&1; then
        docker logs --tail 100 "$name" >&2 || true
        docker rm --force "$name" > /dev/null
        docker rename "$name-previous" "$name"
        docker start "$name" > /dev/null
        echo "Rolled back to the previous container" >&2
        exit 1
    fi
    fail "$name"
fi
docker rm --force "$name-previous" > /dev/null 2>&1 || true

# Keep the running image and the newest other tag; remove older ones.
repository=${image%:*}
docker image ls "$repository" --format '{{.Repository}}:{{.Tag}}' |
    grep -vxF "$image" | tail -n +2 | xargs -r docker image rm > /dev/null || true
echo "Deployed $image"

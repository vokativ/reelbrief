#!/bin/bash
# Test ReelBrief's Linux desktop shell on other distributions and desktops with containers only.
#
#   run.sh [build|compositors|all] [id ...]     default: all, every id
#   run.sh report                               rebuild results/<date>.md from the last results
#   run.sh clean                                remove the containers and the images this script made
#
# build ids:       arch fedora ubuntu2404 ubuntu2604 debian13 tumbleweed mint22
# compositor ids:  kde gnome sway x11
# `all <id>...` runs the listed ids from both groups. Results: results/<id>/ and results/<date>.md.
# See README.md for what each check proves and what it cannot.
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
SRC=$(cd "$HERE/../.." && pwd)               # cross-platform/desktop, mounted read-only
RES=$HERE/results
PREFIX=reelbrief-distro
BUILD_IDS=(arch fedora ubuntu2404 ubuntu2604 debian13 tumbleweed mint22)
COMP_IDS=(kde gnome sway x11)
BUILD_TIMEOUT=${BUILD_TIMEOUT:-2400}         # per container, seconds
COMP_TIMEOUT=${COMP_TIMEOUT:-2700}
export JOBS=${JOBS:-2}

log() { printf '\033[1m== %s\033[0m\n' "$*"; }
contains() { local x=$1; shift; local y; for y in "$@"; do [ "$x" = "$y" ] && return 0; done; return 1; }

# Build the image for an id (a compositor image starts FROM the build image of its distro, built first).
ensure_image() {
    local id=$1 file="$HERE/images/$1.Dockerfile" base
    base=$(sed -n "s#^FROM $PREFIX/##p" "$file" | head -1)
    if [ -n "$base" ]; then ensure_image "$base" || return 1; fi
    log "image $PREFIX/$id"
    # The context is empty on purpose: nothing from the working tree gets baked into an image.
    docker build ${REFRESH:+--no-cache} -t "$PREFIX/$id" - < "$file" > "$RES/.image-$id.log" 2>&1 \
        || { echo "image build failed, see $RES/.image-$id.log"; tail -15 "$RES/.image-$id.log"; return 1; }
}

# run_container <id> <script> <timeout>: source read-only, results writable, build dir inside the container.
run_container() {
    # Unique per invocation: two checkouts (or two runs) must not remove each other's containers.
    local id=$1 script=$2 limit=$3 name="$PREFIX-$1-$$" dev=() fixtures=()
    # KWin and mutter need a DRM render node even when headless. Only the compositor containers get it; the build
    # matrix and the offscreen tests never touch a GPU.
    if [ "$script" = compositor.sh ] && [ -e /dev/dri/renderD128 ]; then dev=(--device /dev/dri/renderD128); fi
    if [ -d "$SRC/../fixtures" ]; then fixtures=(-v "$SRC/../fixtures:/fixtures:ro"); fi
    rm -rf "${RES:?}/$id"; mkdir -p "$RES/$id"
    docker rm -f "$name" > /dev/null 2>&1
    log "run $id ($script, limit ${limit}s)"
    timeout -k 30 "$limit" docker run --rm --name "$name" --label "$PREFIX=1" --cpus 2 --memory 8g "${dev[@]}" "${fixtures[@]}" \
        -v "$SRC:/src:ro" -v "$HERE/container:/container:ro" -v "$RES/$id:/out" \
        -e ID="$id" -e JOBS="$JOBS" -e LANG=C.UTF-8 -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
        "$PREFIX/$id" bash -c '/container/$0; rc=$?; chown -R "$HOST_UID:$HOST_GID" /out; exit $rc' "$script" \
        > "$RES/$id/container.log" 2>&1
    local rc=$?
    docker rm -f "$name" > /dev/null 2>&1
    if [ $rc -ne 0 ]; then
        echo "container $id exited $rc (124/137 = timeout)"
        printf 'RUN_RC=%s\n' "$rc" >> "$RES/$id/summary.env"
    fi
    return 0
}

run_group() { # run_group <kind> <script> <timeout> <id>...
    local kind=$1 script=$2 limit=$3; shift 3
    local id
    for id in "$@"; do
        if ! ensure_image "$id"; then
            mkdir -p "$RES/$id"
            printf 'KIND=%s\nID=%s\nBUILD=image-failed\nDATE=%s\n' "$kind" "$id" "$(date -u +%FT%TZ)" > "$RES/$id/summary.env"
            continue
        fi
        run_container "$id" "$script" "$limit"
    done
}

cmd=${1:-all}; [ $# -gt 0 ] && shift
ids=("$@")
select_ids() { # select_ids <id>... : those of the arguments (or all when none were given) that belong to this group
    if [ ${#ids[@]} -eq 0 ]; then printf '%s\n' "$@"; return; fi
    local x; for x in "$@"; do contains "$x" "${ids[@]}" && echo "$x"; done
}

mkdir -p "$RES"
case $cmd in
    build|compositors|all)
        for x in "${ids[@]}"; do
            contains "$x" "${BUILD_IDS[@]}" "${COMP_IDS[@]}" || { echo "unknown id: $x" >&2; exit 64; }
        done
        command -v docker > /dev/null || { echo "docker is required" >&2; exit 1; }
        if [ "$cmd" != compositors ]; then
            mapfile -t sel < <(select_ids "${BUILD_IDS[@]}")
            [ ${#sel[@]} -gt 0 ] && run_group build build.sh "$BUILD_TIMEOUT" "${sel[@]}"
        fi
        if [ "$cmd" != build ]; then
            mapfile -t sel < <(select_ids "${COMP_IDS[@]}")
            [ ${#sel[@]} -gt 0 ] && run_group compositor compositor.sh "$COMP_TIMEOUT" "${sel[@]}"
        fi
        python3 "$HERE/report.py" "$RES" ;;
    report) python3 "$HERE/report.py" "$RES" ;;
    clean)
        docker ps -aq --filter "label=$PREFIX=1" | xargs -r docker rm -f
        # desktop images first: they are built FROM the distro images
        for i in "${COMP_IDS[@]}" "${BUILD_IDS[@]}"; do docker rmi "$PREFIX/$i" > /dev/null 2>&1; done
        docker images --format '{{.Repository}}' | grep "^$PREFIX/" || true ;;
    *) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 64 ;;
esac

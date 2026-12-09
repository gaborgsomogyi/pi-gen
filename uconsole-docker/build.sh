#!/bin/bash
#
# Build the uConsole Raspberry Pi OS images with pi-gen inside Docker, on
# Linux or macOS. On Windows use build.ps1 or build.cmd instead. See
# README.md.
#
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(dirname "$HERE")"
IMAGE_TAG="pi-gen"
WORKDIR="$REPO/work"
DEPLOYDIR="$REPO/deploy"
CONFIG="$REPO/config"
DISK_SIZE_GB=32
FRESH=1

usage() {
	cat <<EOF
Usage: $0 [--workdir DIR] [--deploy DIR] [--config FILE] [--disk-size GB] [--continue]

Runs pi-gen's build.sh in a privileged Docker container.

  --workdir, -w DIR   Folder for the work disk image (pi-gen-work.ext4),
                      default: $WORKDIR
  --deploy, -d DIR    Folder for the finished images,
                      default: $DEPLOYDIR
  --config, -c FILE   pi-gen config file, default: $CONFIG
  --disk-size, -s GB  Size of the work disk in GiB (default: $DISK_SIZE_GB)
  --continue          Keep the previous work disk instead of starting from
                      an empty one (like pi-gen's CONTINUE=1)
  --help, -h          Show this help
EOF
}

while [ $# -gt 0 ]; do
	case "$1" in
	--workdir | -w | --deploy | -d | --config | -c | --disk-size | -s)
		if [ $# -lt 2 ]; then
			echo "$1 needs a value" >&2
			exit 1
		fi
		case "$1" in
		--workdir | -w) WORKDIR="$2" ;;
		--deploy | -d) DEPLOYDIR="$2" ;;
		--config | -c) CONFIG="$2" ;;
		--disk-size | -s) DISK_SIZE_GB="$2" ;;
		esac
		shift
		;;
	--continue) FRESH=0 ;;
	--help | -h)
		usage
		exit 0
		;;
	*)
		echo "Unknown argument: $1" >&2
		usage
		exit 1
		;;
	esac
	shift
done

if ! [[ "$DISK_SIZE_GB" =~ ^[0-9]+$ ]] || [ "$DISK_SIZE_GB" -lt 1 ]; then
	echo "--disk-size must be a whole number of GiB, got: $DISK_SIZE_GB" >&2
	exit 1
fi
if [ ! -f "$CONFIG" ]; then
	echo "Config file not found: $CONFIG" >&2
	exit 1
fi
if ! command -v docker >/dev/null 2>&1; then
	echo "docker not found. Install Docker Desktop (macOS) or Docker Engine (Linux)." >&2
	exit 1
fi
if ! docker info >/dev/null 2>&1; then
	echo "Docker isn't running, or this user can't reach it ('docker info' failed)." >&2
	exit 1
fi

mkdir -p "$WORKDIR" "$DEPLOYDIR"
WORKDIR="$(cd "$WORKDIR" && pwd)"
DEPLOYDIR="$(cd "$DEPLOYDIR" && pwd)"
CONFIG="$(cd "$(dirname "$CONFIG")" && pwd)/$(basename "$CONFIG")"

echo "== Building the $IMAGE_TAG container image =="
docker build --build-arg BASE_IMAGE=debian:trixie -t "$IMAGE_TAG" "$REPO"

GIT_HASH="$(git -C "$REPO" rev-parse HEAD 2>/dev/null || true)"

TTY_ARGS=()
if [ -t 0 ] && [ -t 1 ]; then
	TTY_ARGS=(-it)
fi
# On Linux the container's root-owned output would land in the user's
# folders as root-owned files; hand them back to the caller instead.
OWNER_ARGS=()
if [ "$(uname -s)" = Linux ]; then
	OWNER_ARGS=(-e "OUTPUT_OWNER=$(id -u):$(id -g)")
fi

echo "== Running the build =="
echo "Work disk: $WORKDIR/pi-gen-work.ext4"
echo "Images:    $DEPLOYDIR"
docker run --rm --init --privileged \
	${TTY_ARGS[@]+"${TTY_ARGS[@]}"} \
	${OWNER_ARGS[@]+"${OWNER_ARGS[@]}"} \
	-e "GIT_HASH=$GIT_HASH" \
	-v "$WORKDIR:/host-work" \
	-v "$DEPLOYDIR:/pi-gen/deploy" \
	-v "$CONFIG:/config:ro" \
	"$IMAGE_TAG" \
	bash -c "tr -d '\r' < /pi-gen/uconsole-docker/in-container.sh > /tmp/in-container.sh && exec bash /tmp/in-container.sh $DISK_SIZE_GB $FRESH"

echo "Images are in $DEPLOYDIR"

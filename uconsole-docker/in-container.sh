#!/bin/bash
#
# Runs inside the pi-gen container started by build.sh / build.ps1 in this
# folder: prepares the work disk, makes sure arm64 programs can run, then
# runs pi-gen's own build.sh.
#
# Usage: in-container.sh <work disk size in GiB> <fresh: 1 or 0>
#   fresh=1 starts from an empty work disk, fresh=0 keeps the previous one
#   (pi-gen's CONTINUE=1 behaviour).
#
# Expected mounts:
#   /host-work      host folder holding the work disk image
#   /pi-gen/deploy  host folder for the finished images
#   /config         the pi-gen config file
#
set -euo pipefail

DISK_SIZE_GB="$1"
FRESH="$2"
DISK_IMG=/host-work/pi-gen-work.ext4
WORK=/pi-gen/work
DEPLOY=/pi-gen/deploy
GIB=$((1024 * 1024 * 1024))
LOOP=""
MOUNTED=0

cleanup() {
	local rc=$?
	set +e
	if [ "$MOUNTED" = 1 ]; then
		cp "$WORK"/*/build.log "$DEPLOY"/ 2>/dev/null
		echo "Work disk usage: $(df -h --output=used,size "$WORK" | tail -n 1 | awk '{print $1 " of " $2}')"
		# pi-gen unmounts its own chroot mounts; this also covers the ones a
		# failed build leaves behind.
		umount -R "$WORK" 2>/dev/null || umount -R -l "$WORK"
	fi
	[ -n "$LOOP" ] && losetup -d "$LOOP"
	# OUTPUT_OWNER (uid:gid) hands the results to the calling user instead
	# of leaving them root-owned on Linux hosts.
	if [ -n "${OUTPUT_OWNER:-}" ]; then
		chown "$OUTPUT_OWNER" /host-work "$DISK_IMG" 2>/dev/null
		chown -R "$OUTPUT_OWNER" "$DEPLOY" 2>/dev/null
	fi
	exit "$rc"
}
trap cleanup EXIT

cd /pi-gen

git config --global --add safe.directory /pi-gen

# A text file checked out on Windows without this repo's .gitattributes in
# effect has CRLF line endings, which bash rejects and which would also end
# up in files copied into the image. git ls-files --eol shows each file's
# line endings in the index (i/) and the working tree (w/); every LF text
# file must be LF in the working tree too, unless its attributes ask for
# CRLF (the .cmd wrappers).
crlf="$(git ls-files --eol | awk -F '\t' '{ split($1, f, " ") } f[1] == "i/lf" && f[2] != "w/lf" && $1 !~ /eol=crlf/ { print "  " $2 }')"
if [ -n "$crlf" ]; then
	cat >&2 <<EOF
These files in the pi-gen checkout have Windows (CRLF) line endings:
$crlf
Re-check them out with the repo's .gitattributes in effect (commit or stash
your changes first):
  git rm -r --cached -q . && git reset --hard
EOF
	exit 1
fi

# File modes don't survive every route into the image (Docker on Windows
# makes every file 755), and pi-gen depends on them: it runs NN-run.sh only
# when executable, and copies stage files into the OS with their modes.
# Restore each tracked file's mode from git's index.
echo "== Restoring file modes from the git index =="
git ls-files -s -z | while IFS= read -r -d '' entry; do
	mode="${entry%% *}"
	path="${entry#*$'\t'}"
	[ -f "$path" ] && [ ! -L "$path" ] || continue
	case "$mode" in
	100755) chmod 755 "$path" ;;
	100644) chmod 644 "$path" ;;
	esac
done

# The stages chroot into an arm64 root filesystem. Off arm64 that needs a
# qemu-aarch64 binfmt handler with the F (fix-binary) flag, so the
# interpreter is found from inside the chroot. Docker Desktop has one
# registered already; elsewhere this container registers its own, as
# pi-gen's build-docker.sh does. It stays registered until the host reboots.
arm64_handler_ok() {
	local entry
	for entry in /proc/sys/fs/binfmt_misc/*; do
		case "$(basename "$entry")" in
		register | status) continue ;;
		esac
		if grep -qx enabled "$entry" 2>/dev/null &&
			grep -q '^magic 7f454c460201010000000000000000000200b700' "$entry" 2>/dev/null &&
			grep -q '^flags: .*F' "$entry" 2>/dev/null; then
			return 0
		fi
	done
	return 1
}
case "$(uname -m)" in
aarch64 | arm64) ;;
*)
	[ -e /proc/sys/fs/binfmt_misc/status ] ||
		mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc
	if ! arm64_handler_ok; then
		echo "== Registering this container's qemu-aarch64 with the host kernel =="
		if [ -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]; then
			echo -1 >/proc/sys/fs/binfmt_misc/qemu-aarch64
		fi
		cat /usr/lib/binfmt.d/qemu-aarch64.conf >/proc/sys/fs/binfmt_misc/register
		if ! arm64_handler_ok; then
			echo "Could not set up arm64 emulation (binfmt_misc qemu-aarch64)." >&2
			exit 1
		fi
	fi
	;;
esac

# pi-gen's work data is whole root filesystems, which need a Linux
# filesystem (case-sensitive names, device nodes, ownership, capabilities)
# and lots of small-file I/O. It lives on an ext4 disk image kept in the
# host folder and attached here as a loop device.
mkdir -p /host-work
WANT_BYTES=$((DISK_SIZE_GB * GIB))
check_space() { # <bytes needed>
	local avail
	avail=$(df -B1 --output=avail /host-work | tail -n 1 | tr -d ' ')
	if [ "$avail" -lt "$1" ]; then
		echo "Not enough free space for the work disk: need $(((${1} + GIB - 1) / GIB)) GiB, $((avail / GIB)) GiB available." >&2
		echo "Use --workdir on a bigger drive or a smaller --disk-size." >&2
		exit 1
	fi
}
if [ "$FRESH" = 1 ] || [ ! -f "$DISK_IMG" ]; then
	echo "== Creating a fresh ${DISK_SIZE_GB} GiB work disk =="
	rm -f "$DISK_IMG"
	check_space "$WANT_BYTES"
	truncate -s "$WANT_BYTES" "$DISK_IMG"
	mkfs.ext4 -q -F -L pi-gen-work "$DISK_IMG"
else
	HAVE_BYTES=$(stat -c %s "$DISK_IMG")
	echo "== Reusing the existing work disk ($((HAVE_BYTES / GIB)) GiB) =="
	if [ "$HAVE_BYTES" -lt "$WANT_BYTES" ]; then
		echo "Growing it to ${DISK_SIZE_GB} GiB"
		check_space $((WANT_BYTES - HAVE_BYTES))
		truncate -s "$WANT_BYTES" "$DISK_IMG"
		e2fsck -f -y "$DISK_IMG" || [ $? -le 1 ]
		resize2fs "$DISK_IMG"
	fi
fi

for attempt in 1 2 3 4 5; do
	dev="$(losetup -f)"
	# A container's /dev is populated once at start, so a loop device the
	# kernel adds later has no node here yet.
	[ -b "$dev" ] || mknod "$dev" b 7 "${dev#/dev/loop}" 2>/dev/null || true
	if losetup "$dev" "$DISK_IMG"; then
		LOOP="$dev"
		break
	fi
done
if [ -z "$LOOP" ]; then
	echo "Could not attach a loop device to $DISK_IMG" >&2
	exit 1
fi
mkdir -p "$WORK"
mount "$LOOP" "$WORK"
MOUNTED=1

tr -d '\r' </config >/tmp/pi-gen-config

# Packages that record the machine's name at install time (ssl-cert's
# snakeoil certificate) would otherwise get the container ID. Give the
# container the image's own host name, read the way build.sh reads it.
TARGET_HOSTNAME="$(
	set +u
	[ -f /pi-gen/config ] && . /pi-gen/config
	. /tmp/pi-gen-config
	echo "${TARGET_HOSTNAME:-raspberrypi}"
)"
hostname "$TARGET_HOSTNAME"
echo "Build host name: $(hostname)"

echo "== Running pi-gen =="
./build.sh -c /tmp/pi-gen-config

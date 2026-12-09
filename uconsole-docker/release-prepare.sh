#!/bin/bash
#
# Runs inside the pi-gen-release container for release.sh / release.ps1,
# on the finished images in /data (the deploy folder).
#
#   release-prepare.sh commit <image>...
#       Print the commit the images were built from, read from the
#       "Generated using pi-gen" line of their .info files. Fails unless
#       every image has one and they all agree.
#   release-prepare.sh prepare <tag> <owner/repo> <commit> <image>...
#       Write /data/release/<tag>/: the numbered parts of images too big
#       for one GitHub release file, SHA256SUMS, notes.md, and assets.txt
#       listing every file to upload (paths relative to /data).
#
set -euo pipefail
cd /data

# GitHub release files must each be under 2 GiB; bigger ones go up in
# 2000 MiB parts named .001, .002, ... which 7-Zip opens as one file.
LIMIT_BYTES=$((2 * 1024 * 1024 * 1024))
PART_SIZE=2000M

info_of() { echo "${1%.img}.info"; }

images_commit() {
	local img info commit first=""
	for img in "$@"; do
		info="$(info_of "$img")"
		if [ ! -f "$info" ]; then
			echo "$img has no $info, so it isn't a finished pi-gen build. Rebuild it." >&2
			return 1
		fi
		commit="$(sed -n 's/^Generated using pi-gen, [^,]*, \([0-9a-f]\{40\}\), .*/\1/p' "$info")"
		if [ -z "$commit" ]; then
			echo "$info doesn't record the commit it was built from. Rebuild from a git checkout." >&2
			return 1
		fi
		if [ -n "$first" ] && [ "$commit" != "$first" ]; then
			echo "The images come from different commits ($first and $commit). Rebuild them from one commit." >&2
			return 1
		fi
		first="$commit"
	done
	echo "$first"
}

# Smallest common microSD size, in GB, with room for the image: cards hold
# a little less than their nominal size, so 95% of it must fit the image.
card_gb() {
	local bytes="$1" gb
	for gb in 8 16 32 64 128 256; do
		if [ $((gb * 950000000)) -ge "$bytes" ]; then
			echo "$gb"
			return
		fi
	done
	echo 512
}

describe() { # <image> -> what it is
	case "$1" in
	*-lite.img) echo "Raspberry Pi OS Lite, without a desktop" ;;
	*) echo "Raspberry Pi OS with desktop" ;;
	esac
}

prepare() {
	local tag="$1" repo="$2" commit="$3"
	shift 3
	local out="release/$tag" img bz info part kernel="" card=0 count=$#
	local intro="" windows="" linux=""
	rm -rf "$out"
	mkdir -p "$out"
	: >"$out/assets.txt"
	: >"$out/SHA256SUMS"
	for img in "$@"; do
		bz="$img.bz2"
		info="$(info_of "$img")"
		# pbzip2 gives the .bz2 the image's modification time without the
		# fraction of a second, so compare whole seconds.
		if [ ! -f "$bz" ] || [ "$(stat -c %Y "$bz")" -lt "$(stat -c %Y "$img")" ]; then
			echo "== Compressing $img =="
			pbzip2 -k -f "$img"
		fi
		# The checksum is of the .img: that is what people end up with on
		# every system, including 7-Zip on Windows, which goes straight
		# from the parts to the .img.
		echo "== Checksumming $img =="
		sha256sum "$img" >>"$out/SHA256SUMS"

		[ -n "$kernel" ] || kernel="$(awk '$2 == "uconsole-kernel-cm4-rpi" {sub(/-.*/, "", $3); print $3}' "$info")"
		[ "$(card_gb "$(stat -c %s "$img")")" -gt "$card" ] && card="$(card_gb "$(stat -c %s "$img")")"

		if [ "$count" -gt 1 ]; then
			windows+="$(describe "$img"):"$'\n'
			linux+="    # $(describe "$img")"$'\n'
		fi
		if [ "$(stat -c %s "$bz")" -ge "$LIMIT_BYTES" ]; then
			echo "== Splitting $bz into ${PART_SIZE}iB parts =="
			split -b "$PART_SIZE" -d -a 3 --numeric-suffixes=1 "$bz" "$out/$bz."
			local parts=()
			for part in "$out/$bz."[0-9][0-9][0-9]; do
				parts+=("$(basename "$part")")
				echo "$part" >>"$out/assets.txt"
			done
			windows+="1. Download the ${#parts[@]} files $bz.001 to .$(printf '%03d' ${#parts[@]}) into one folder."$'\n'
			windows+="2. Open $bz.001 with 7-Zip and extract it. You get $img."$'\n'
			linux+="    cat $bz.0* | bunzip2 > $img"$'\n'
		else
			echo "$bz" >>"$out/assets.txt"
			windows+="1. Download $bz."$'\n'
			windows+="2. Open it with 7-Zip and extract it. You get $img."$'\n'
			linux+="    bunzip2 -k $bz"$'\n'
		fi
		windows+="3. Write the .img to the card with Raspberry Pi Imager (\"Use custom\")"$'\n'
		windows+="   or balenaEtcher."$'\n'
		[ "$count" -gt 1 ] && windows+=$'\n'
		echo "$info" >>"$out/assets.txt"
		linux+="    sha256sum -c SHA256SUMS --ignore-missing"$'\n'
		linux+="    sudo dd if=$img of=/dev/sdX bs=4M status=progress conv=fsync"$'\n'
		[ "$count" -gt 1 ] && linux+=$'\n'
		intro+="- $(describe "$img"): $img"$'\n'
	done
	echo "$out/SHA256SUMS" >>"$out/assets.txt"

	{
		if [ "$count" -gt 1 ]; then
			echo "Raspberry Pi OS for the ClockworkPi uConsole with a CM4:"
			echo
			printf '%s' "$intro"
		else
			echo "$(describe "$1") for the ClockworkPi uConsole with a CM4."
		fi
		echo
		echo "Built with pi-gen, with ClockworkPi's uConsole kernel ($kernel) for the"
		echo "screen, keyboard and battery. You need a microSD card of $card GB or more."
		echo
		# $(...) drops every trailing newline, so each section ends cleanly.
		echo "### Windows"
		printf '%s\n\n' "$(printf '%s' "$windows")"
		echo "### Linux"
		printf '%s\n\n' "$(printf '%s' "$linux")"
		if [ "$count" -gt 1 ]; then
			echo "The .info files list how each image was built and every installed package."
		else
			echo "The .info file lists how the image was built and every installed package."
		fi
	} >"$out/notes.md"

	# OUTPUT_OWNER (uid:gid) hands the new files to the calling user instead
	# of leaving them root-owned on Linux hosts.
	if [ -n "${OUTPUT_OWNER:-}" ]; then
		chown -R "$OUTPUT_OWNER" release
		for img in "$@"; do chown "$OUTPUT_OWNER" "$img.bz2"; done
	fi
	echo "== Release files ready in /data/$out =="
}

case "${1:-}" in
commit)
	shift
	images_commit "$@"
	;;
prepare)
	shift
	prepare "$@"
	;;
*)
	echo "Usage: $0 commit <image>... | prepare <tag> <owner/repo> <commit> <image>..." >&2
	exit 1
	;;
esac

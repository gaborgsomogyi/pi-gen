#!/bin/bash -e

IMG_FILE="${STAGE_WORK_DIR}/${IMG_FILENAME}${IMG_SUFFIX}.img"
INFO_FILE="${STAGE_WORK_DIR}/${IMG_FILENAME}${IMG_SUFFIX}.info"
SBOM_FILE="${STAGE_WORK_DIR}/${IMG_FILENAME}${IMG_SUFFIX}.sbom"
OS_JSON_FILE="${STAGE_WORK_DIR}/${IMG_FILENAME}${IMG_SUFFIX}.os.json"

on_chroot <<- EOF
	update-initramfs -k all -c
	if hash hardlink 2>/dev/null; then
		hardlink -t /usr/share/doc
	fi
	if [ -f /usr/lib/systemd/system/apt-listchanges.service ]; then
		rm /etc/apt/apt.conf.d/20listchanges
		systemctl disable apt-listchanges.timer
		apt-get -y purge apt-listchanges
	fi
	install -m 755 -o systemd-timesync -g systemd-timesync -d /var/lib/systemd/timesync
	install -m 644 -o systemd-timesync -g systemd-timesync /dev/null /var/lib/systemd/timesync/clock
EOF

if [ -f "${ROOTFS_DIR}/etc/initramfs-tools/update-initramfs.conf" ]; then
	sed -i 's/^update_initramfs=.*/update_initramfs=yes/' "${ROOTFS_DIR}/etc/initramfs-tools/update-initramfs.conf"
	sed -i 's/^MODULES=.*/MODULES=dep/' "${ROOTFS_DIR}/etc/initramfs-tools/initramfs.conf"
fi

if [ -d "${ROOTFS_DIR}/home/${FIRST_USER_NAME}/.config" ]; then
	chmod 700 "${ROOTFS_DIR}/home/${FIRST_USER_NAME}/.config"
fi

rm -f "${ROOTFS_DIR}/usr/bin/qemu-aarch64-static"

if [ "${USE_QEMU}" != "1" ]; then
	if [ -e "${ROOTFS_DIR}/etc/ld.so.preload.disabled" ]; then
		mv "${ROOTFS_DIR}/etc/ld.so.preload.disabled" "${ROOTFS_DIR}/etc/ld.so.preload"
	fi
fi

rm -f "${ROOTFS_DIR}/etc/network/interfaces.dpkg-old"

rm -f "${ROOTFS_DIR}/etc/apt/sources.list~"
rm -f "${ROOTFS_DIR}/etc/apt/trusted.gpg~"

rm -f "${ROOTFS_DIR}/etc/passwd-"
rm -f "${ROOTFS_DIR}/etc/group-"
rm -f "${ROOTFS_DIR}/etc/shadow-"
rm -f "${ROOTFS_DIR}/etc/gshadow-"
rm -f "${ROOTFS_DIR}/etc/subuid-"
rm -f "${ROOTFS_DIR}/etc/subgid-"

rm -f "${ROOTFS_DIR}"/var/cache/debconf/*-old
rm -f "${ROOTFS_DIR}"/var/lib/dpkg/*-old

rm -f "${ROOTFS_DIR}"/usr/share/icons/*/icon-theme.cache

rm -f "${ROOTFS_DIR}/var/lib/dbus/machine-id"

echo "uninitialized" > "${ROOTFS_DIR}/etc/machine-id"

ln -nsf /proc/mounts "${ROOTFS_DIR}/etc/mtab"

find "${ROOTFS_DIR}/var/log/" -type f -exec cp /dev/null {} \;

rm -f "${ROOTFS_DIR}/root/.vnc/private.key"
rm -f "${ROOTFS_DIR}/etc/vnc/updateid"


	echo -n "Configuring Desktop: "
	if [[ -d "${ROOTFS_DIR}/etc/xdg/labwc-greeter" ]]; then
               for d in "${ROOTFS_DIR}/home/"* ; do
                       owner_id=$(stat -c '%u' "$d")
                       mkdir -p "$d/.config"
                       cp -rf files/user/.* "$d/" || echo "cp failed"
                       chown -R $owner_id "$d/.config"
		       chown -R $owner_id "$d/.local"
		       mkdir -p "${ROOTFS_DIR}/etc/skel/.config"
                       cp -r files/user/.config/* "${ROOTFS_DIR}/etc/skel/.config/"
                   sed -i '1 a wlr-randr --output DSI-1 --transform 270 &' "${ROOTFS_DIR}/etc/xdg/labwc-greeter/autostart"
                   sed -i '2 a wlr-randr --output DSI-2 --transform 270 &' "${ROOTFS_DIR}/etc/xdg/labwc-greeter/autostart"
               done
                       echo "Done"
	else
		echo "Skipped"
	fi
	
	echo -n "Configuring labwc user session rotation: "
	if [[ -f "${ROOTFS_DIR}/etc/xdg/labwc/autostart" ]]; then
		sed -i '1 a wlr-randr --output DSI-1 --transform 270 &' "${ROOTFS_DIR}/etc/xdg/labwc/autostart"
		sed -i '2 a wlr-randr --output DSI-2 --transform 270 &' "${ROOTFS_DIR}/etc/xdg/labwc/autostart"
		echo "Done"
	else
		echo "Skipped"
	fi

	echo -n "Configuring Wayfire: "
	if [[ -d "${ROOTFS_DIR}/etc/wayfire" ]]; then
		sed -i '1 a binding_light_up=KEY_BRIGHTNESSUP' "${ROOTFS_DIR}/etc/wayfire/template.ini"
		sed -i '2 a command_light_up=rpi-backlight up' "${ROOTFS_DIR}/etc/wayfire/template.ini"
		sed -i '3 a binding_light_down=KEY_BRIGHTNESSDOWN' "${ROOTFS_DIR}/etc/wayfire/template.ini"
		sed -i '4 a command_light_down=rpi-backlight down' "${ROOTFS_DIR}/etc/wayfire/template.ini"
		echo "Done"
	else
		echo "Skipped"
	fi


cat << EOF > ${ROOTFS_DIR}/etc/modprobe.d/blacklist-qmi.conf
blacklist qmi_wwan
blacklist cdc_wdm
EOF


    echo -n "Configuring X11 Screen Rotation: "
    if [[ -d "${ROOTFS_DIR}/etc/X11" ]]; then
        echo "xrandr --output DSI-1 --transform 270" > "${ROOTFS_DIR}/etc/X11/Xsession.d/100custom_xrandr"
        echo "xrandr --output DSI-2 --transform 270" >> "${ROOTFS_DIR}/etc/X11/Xsession.d/100custom_xrandr"
        echo "Done"
    else
        echo "Skipped"
    fi



update_issue "$(basename "${EXPORT_DIR}")"
install -m 644 "${ROOTFS_DIR}/etc/rpi-issue" "${ROOTFS_DIR}/boot/firmware/issue.txt"
if ! [ -L "${ROOTFS_DIR}/boot/issue.txt" ]; then
	ln -s firmware/issue.txt "${ROOTFS_DIR}/boot/issue.txt"
fi

cp "$ROOTFS_DIR/etc/rpi-issue" "$INFO_FILE"

{
	if [ -f "$ROOTFS_DIR/usr/share/doc/raspberrypi-kernel/changelog.Debian.gz" ]; then
		firmware=$(zgrep "firmware as of" \
			"$ROOTFS_DIR/usr/share/doc/raspberrypi-kernel/changelog.Debian.gz" | \
			head -n1 | sed  -n 's|.* \([^ ]*\)$|\1|p')
		printf "\nFirmware: https://github.com/raspberrypi/firmware/tree/%s\n" "$firmware"

		kernel="$(curl -s -L "https://github.com/raspberrypi/firmware/raw/$firmware/extra/git_hash")"
		printf "Kernel: https://github.com/raspberrypi/linux/tree/%s\n" "$kernel"

		uname="$(curl -s -L "https://github.com/raspberrypi/firmware/raw/$firmware/extra/uname_string7")"
		printf "Uname string: %s\n" "$uname"
	fi

	printf "\nPackages:\n"
	dpkg -l --root "$ROOTFS_DIR"
} >> "$INFO_FILE"


if hash syft 2>/dev/null; then
	syft scan dir:"${ROOTFS_DIR}" \
		--base-path="${ROOTFS_DIR}" \
		--source-name="${IMG_NAME}${IMG_SUFFIX}" \
		--source-version="${IMG_DATE}" \
		-o spdx-json="${SBOM_FILE}"
fi

# Newest installed kernel (e.g. 6.18.60) and Debian version (e.g. "13 (trixie)")
KERNEL_VERSION="$(find "${ROOTFS_DIR}/lib/modules" -mindepth 1 -maxdepth 1 -printf '%f\n' | \
	sed -n 's/^\([0-9]\+\.[0-9][0-9.]*\).*/\1/p' | sort -V | tail -n 1)"
DEBIAN_VERSION="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "${ROOTFS_DIR}/usr/lib/os-release")"

# Prefer fstrim (holes -> sparse bmap); fall back to zerofree if discard is unsupported.
if fstrim -v "${ROOTFS_DIR}"; then
	unmount "${ROOTFS_DIR}"
else
	ROOT_DEV="$(awk "\$2 == \"${ROOTFS_DIR}\" {print \$1}" /etc/mtab)"
	unmount "${ROOTFS_DIR}"
	zerofree "${ROOT_DEV}"
fi

unmount_image "${IMG_FILE}"

RAW_SHA256="${STAGE_WORK_DIR}/raw.sha256"
DOWNLOAD_SHA256="${STAGE_WORK_DIR}/download.sha256"
SHA256_FIFO="${STAGE_WORK_DIR}/sha256.fifo"

# Write the download with the given command (stdin to stdout), hashing the
# raw image and the download from the same single pass over each
compress_and_hash() {
	local out="$1"
	shift
	rm -f "${SHA256_FIFO}"
	mkfifo "${SHA256_FIFO}"
	sha256sum < "${SHA256_FIFO}" > "${RAW_SHA256}" &
	local pid=$!
	(
		set -o pipefail
		tee "${SHA256_FIFO}" < "${IMG_FILE}" | "$@" | tee "${out}" | sha256sum > "${DOWNLOAD_SHA256}"
	)
	wait "${pid}"
	rm -f "${SHA256_FIFO}"
}

mkdir -p "${DEPLOY_DIR}"

rm -f "${DEPLOY_DIR}/${ARCHIVE_FILENAME}${IMG_SUFFIX}.*"
rm -f "${DEPLOY_DIR}/${IMG_FILENAME}${IMG_SUFFIX}.img"

case "${DEPLOY_COMPRESSION}" in
zip)
	DOWNLOAD_FILE="${DEPLOY_DIR}/${ARCHIVE_FILENAME}${IMG_SUFFIX}.zip"
	pushd "${STAGE_WORK_DIR}" > /dev/null
	zip -"${COMPRESSION_LEVEL}" \
	"${DOWNLOAD_FILE}" "$(basename "${IMG_FILE}")"
	popd > /dev/null
	# zip stores the file name, so it cannot read the image from a pipe
	sha256sum "${IMG_FILE}" > "${RAW_SHA256}"
	sha256sum "${DOWNLOAD_FILE}" > "${DOWNLOAD_SHA256}"
	;;
gz)
	DOWNLOAD_FILE="${DEPLOY_DIR}/${ARCHIVE_FILENAME}${IMG_SUFFIX}.img.gz"
	compress_and_hash "${DOWNLOAD_FILE}" \
	pigz -"${COMPRESSION_LEVEL}" --stdout
	;;
xz)
	DOWNLOAD_FILE="${DEPLOY_DIR}/${ARCHIVE_FILENAME}${IMG_SUFFIX}.img.xz"
	compress_and_hash "${DOWNLOAD_FILE}" \
	xz --compress --threads 0 --memlimit-compress=50% -"${COMPRESSION_LEVEL}" --stdout
	;;
none | *)
	DOWNLOAD_FILE="${DEPLOY_DIR}/$(basename "${IMG_FILE}")"
	compress_and_hash "${DOWNLOAD_FILE}" cat
;;
esac

# Imager os_list fields for this image; the URL is added at deploy time
cat > "${OS_JSON_FILE}" <<- EOF
	{
	  "image_filename": "$(basename "${DOWNLOAD_FILE}")",
	  "release_date": "${IMG_DATE}",
	  "extract_size": $(stat -c %s "${IMG_FILE}"),
	  "extract_sha256": "$(cut -d' ' -f1 "${RAW_SHA256}")",
	  "image_download_size": $(stat -c %s "${DOWNLOAD_FILE}"),
	  "image_download_sha256": "$(cut -d' ' -f1 "${DOWNLOAD_SHA256}")",
	  "kernel_version": "${KERNEL_VERSION}",
	  "debian_version": "${DEBIAN_VERSION}"
	}
EOF
rm -f "${RAW_SHA256}" "${DOWNLOAD_SHA256}"

if [ -f "${SBOM_FILE}" ]; then
	xz -c "${SBOM_FILE}" > "$DEPLOY_DIR/image_$(basename "${SBOM_FILE}").xz"
fi
cp "$INFO_FILE" "$DEPLOY_DIR/"
cp "$OS_JSON_FILE" "$DEPLOY_DIR/"

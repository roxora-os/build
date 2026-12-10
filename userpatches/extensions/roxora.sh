# shellcheck shell=bash
# SPDX-License-Identifier: GPL-2.0
# Copyright (c) 2026 Ga Hing Woo <gahing@gahingwoo.com>
#
# Roxora: keep Armbian's hardware layer (kernel, device tree, U-Boot, firmware
# and the hardware parts of the board support package) and give the image a
# stock Ubuntu userspace.
#
# What is kept and what is removed is listed in userpatches/roxora/*.list and
# explained in docs/bsp-classification.md. verify/verify-image.sh reads the same
# lists, so the build and the check cannot drift apart.
#
# Enabled by build.sh through ENABLE_EXTENSIONS=roxora.

# Variables set here are read by armbian/build (SC2034), hook and maintainer
# script functions are called indirectly (SC2317), and dpkg-query format
# strings are single-quoted on purpose (SC2016).
# shellcheck disable=SC2034,SC2317,SC2016

declare -g ROXORA_DIR="${USERPATCHES_PATH}/roxora"
# cli, gnome-minimal or gnome (boards.conf); build.sh passes it.
declare -g ROXORA_FLAVOR="${ROXORA_FLAVOR:-cli}"

# Where the hardware-layer packages come from (HW_REPO, HW_REPO_ORIGIN, ...).
# shellcheck source=userpatches/roxora/hardware-repo.conf
source "${ROXORA_DIR}/hardware-repo.conf"

# Roxora's apt repository and the versions of Roxora's packages
# (ROXORA_REPO_URI, ROXORA_RELEASE, HWTOOL_VERSION, ...).
# shellcheck source=userpatches/roxora/roxora-repo.conf
source "${ROXORA_DIR}/roxora-repo.conf"

# The edge kernel is built from one Linux stable release, edge-kernel.ref
# (build.sh passes it as ROXORA_EDGE_KERNEL), not from the head of Linux's
# stable branch, which moves on its own: the kernel patches of armbian/build
# at armbian.ref were made for one release and stop applying when a later one
# takes them in. armbian/build lets a hook here lock the release
# (config/sources/mainline-kernel.conf.sh); its own default, the stable
# branch, runs at 900.
function mainline_kernel_decide_version__600_roxora_edge_kernel() {
	[[ "${BRANCH}" == edge ]] || return 0
	[[ "${ROXORA_EDGE_KERNEL:-}" =~ ^v([0-9]+\.[0-9]+)\.[0-9]+$ ]] ||
		exit_with_error "Roxora: no edge kernel release (edge-kernel.ref); build with build.sh"
	[[ "${BASH_REMATCH[1]}" == "${KERNEL_MAJOR_MINOR}" ]] ||
		exit_with_error "Roxora: edge-kernel.ref names ${ROXORA_EDGE_KERNEL}, but armbian/build at armbian.ref builds Linux ${KERNEL_MAJOR_MINOR} for edge; set the ${KERNEL_MAJOR_MINOR} release its patches are for"
	declare -g KERNELBRANCH="tag:${ROXORA_EDGE_KERNEL}"
	display_alert "Roxora" "edge kernel from Linux ${ROXORA_EDGE_KERNEL} (edge-kernel.ref)" "info"
}

# The hook above runs only when nothing else chose the kernel source; an edge
# build that ends up with another one stops here.
function extension_finish_config__roxora_edge_kernel() {
	[[ "${BRANCH}" == edge ]] || return 0
	[[ "${KERNELBRANCH}" == "tag:${ROXORA_EDGE_KERNEL:-}" ]] ||
		exit_with_error "Roxora: the edge kernel is '${KERNELBRANCH}', not tag:${ROXORA_EDGE_KERNEL:-} from edge-kernel.ref"
}

# A column of releases.conf for the image's Ubuntu release (2 VERSION,
# 3 PREVIOUS, 4 ARMBIAN).
function roxora_release_field() {
	declare value
	# shellcheck disable=SC2153 # RELEASE is armbian/build's
	value="$(awk -v r="${RELEASE}" -v c="${1}" '!/^[[:space:]]*(#|$)/ && $1 == r { print $c }' "${ROXORA_DIR}/releases.conf")"
	[[ -n "${value}" ]] || exit_with_error "Roxora: ${RELEASE} is not in userpatches/roxora/releases.conf"
	echo "${value}"
}

# The Armbian release the image's hardware layer comes with: the suite of
# the hardware repository (releases.conf).
function roxora_hw_suite() {
	roxora_release_field 4
}

# The apt pin for the hardware repository, from its template.
function roxora_render_pin() {
	sed -e "s/@ORIGIN@/${HW_REPO_ORIGIN}/g" "${ROXORA_DIR}/apt/roxora-hardware.pref.in"
}

# Print a list file without comments and blank lines.
function roxora_list() {
	sed -e 's/#.*//' -e 's/[[:space:]]*$//' -e '/^$/d' "${ROXORA_DIR}/${1}"
}

# A path list whose entries are removed: every entry must be an absolute path
# below the root, with no "..", no whitespace and no characters beyond those
# of file names and glob patterns. A bad entry stops the build instead of
# reaching rm.
function roxora_path_list() {
	declare line
	while read -r line; do
		if [[ ! "${line}" =~ ^/[A-Za-z0-9._+@:/*?-]+$ || "${line}" =~ (^|/)\.\.(/|$) || "${line}" =~ ^/+\**$ ]]; then
			exit_with_error "Roxora: bad path '${line}' in ${1}"
		fi
		echo "${line}"
	done < <(roxora_list "${1}")
}

# Armbian versions the BSP package by hashing the source of the
# post_family_tweaks_bsp hooks. The BSP filter reads bsp-remove.list at run
# time, so fold the list's hash into the name of an empty hook: a change to the
# list then changes the package version, and a stale cached BSP is not reused.
eval "function post_family_tweaks_bsp__roxora_zz_list_$(sha256sum "${ROXORA_DIR}/bsp-remove.list" | cut -c1-16)() { :; }"

function extension_prepare_config__roxora() {
	display_alert "Roxora" "${BOARD} ${BRANCH} ${RELEASE} ${ROXORA_FLAVOR} ${ROXORA_VERSION:-dev}" "info"

	if [[ ${#roxora_missing_overrides[@]} -gt 0 ]]; then
		exit_with_error "Roxora: armbian/build no longer defines ${roxora_missing_overrides[*]}; review the armbian-config override"
	fi

	[[ "${ROXORA_FLAVOR}" =~ ^(cli|gnome-minimal|gnome)$ ]] ||
		exit_with_error "Roxora: unknown flavor '${ROXORA_FLAVOR}' (cli, gnome-minimal, gnome)"
	if ! awk -v b="${BOARD}" -v br="${BRANCH}" -v r="${RELEASE}" -v f="${ROXORA_FLAVOR}" \
		'!/^[[:space:]]*(#|$)/ && $1 == b && $2 == br && $3 == r && $4 == f { found = 1 } END { exit !found }' \
		"${ROXORA_DIR}/boards.conf"; then
		exit_with_error "Roxora: ${BOARD} ${BRANCH} ${RELEASE} ${ROXORA_FLAVOR} is not in boards.conf"
	fi
	# Every Ubuntu release of boards.conf is in releases.conf.
	roxora_release_field 4 > /dev/null
	if [[ ${#roxora_missing_functions[@]} -gt 0 ]]; then
		exit_with_error "Roxora: armbian/build no longer defines ${roxora_missing_functions[*]}; review the release overrides"
	fi
	if roxora_foreign_release; then
		[[ -f "${SRC}/config/distributions/${RELEASE}/support" ]] ||
			exit_with_error "Roxora: ${RELEASE} needs Roxora's release definition in config/distributions; build with build.sh"
		display_alert "Roxora" "Ubuntu ${RELEASE} (not defined by armbian/build), hardware layer of Armbian's $(roxora_hw_suite)" "info"
		# do_extra_configuration takes any codename it does not know for Debian.
		declare -g DISTRIBUTION="Ubuntu"
	fi
	# Armbian's own desktop support (its desktop packages and settings) is
	# never used: a desktop flavor is Ubuntu's desktop on the same base.
	[[ "${BUILD_MINIMAL}" == "yes" && "${BUILD_DESKTOP}" == "no" ]] ||
		exit_with_error "Roxora builds on Armbian's minimal image only (BUILD_MINIMAL=yes BUILD_DESKTOP=no)"

	# Ubuntu's own base-files and /etc/os-release, not armbian-base-files.
	declare -g KEEP_ORIGINAL_OS_RELEASE="yes"
	# No root autologin on the consoles; stock Ubuntu has none.
	declare -g CONSOLE_AUTOLOGIN="no"
	# Stock Ubuntu images are UTC; Armbian copies the build host's zone.
	declare -g TZDATA="Etc/UTC"
	# armbian-config is not in the image, so there is no tuning profile to apply.
	declare -g TUNING_PROFILE="none"
	declare -g PLYMOUTH="no"
	# Headers only where a board needs them for DKMS (the ROCK 4D Wi-Fi
	# extension turns them back on); they are updated with the kernel.
	declare -g INSTALL_HEADERS="no"
	# Hostname is the board name (Armbian's default, kept on purpose).
	declare -g HOST="${BOARD}"

	# First boot is handled by cloud-init, as on Ubuntu's preinstalled server
	# images: it regenerates the SSH host keys and grows the root partition.
	# The default user is created when the image is built. unattended-upgrades installs security updates
	# automatically, as on Ubuntu's server images.
	declare pkg
	declare -a extra=(cloud-init cloud-guest-utils unattended-upgrades)
	# Wi-Fi on a command line image: NetworkManager, for its nmtui and nmcli.
	# As Ubuntu packages it, NetworkManager manages only Wi-Fi and mobile
	# broadband unless netplan makes it the renderer
	# (/usr/lib/NetworkManager/conf.d/10-globally-managed-devices.conf), so
	# wired Ethernet stays with systemd-networkd and cloud-init's netplan
	# file, as before. Installed without its recommended packages, as
	# everything in this list is. The desktop flavors get NetworkManager, with
	# those, from Ubuntu's desktop metapackage instead.
	[[ "${ROXORA_FLAVOR}" == cli ]] && extra+=(network-manager)
	for pkg in "${extra[@]}"; do
		EXTRA_PACKAGES_IMAGE+=("${pkg}")
		EXTRA_PACKAGES_IMAGE_REFS+=("extension_prepare_config__roxora:${BASH_SOURCE[0]}:${LINENO}")
	done

	# Armbian leaves /home out when it copies the root file system into the
	# image; the default user's home directory is made at build time.
	declare -g INCLUDE_HOME_DIR=yes

	if [[ "${ROXORA_UEFI:-no}" == yes ]]; then
		[[ "${BOOTCONFIG}" == none && "${IMAGE_PARTITION_TABLE}" == gpt ]] ||
			exit_with_error "Roxora: UEFI board ${BOARD} must have BOOTCONFIG=none and a GPT partition table"
		[[ -n "${ROXORA_UEFI_SERIAL:-}" ]] ||
			exit_with_error "Roxora: UEFI board ${BOARD} does not set ROXORA_UEFI_SERIAL"
		display_alert "Roxora" "UEFI image: GRUB from Ubuntu, no U-Boot, device tree from the firmware" "info"
		# Armbian's GRUB support adds these; Ubuntu's server image has none of
		# them. cloud-init grows the root partition at the first boot.
		remove_packages cloud-initramfs-growroot busybox efivar
	fi
}

# Drop the distro-layer parts of the board support package before it is built,
# so they are never installed. Runs with ${destination} as the package root.
function post_family_tweaks_bsp__roxora_hardware_only() {
	: "${destination:?destination is not set}"
	display_alert "Roxora" "removing distro-layer files from the BSP package" "info"

	declare pattern path
	while read -r pattern; do
		# shellcheck disable=SC2086 # the pattern is a glob on purpose
		for path in "${destination}"${pattern}; do
			[[ -e "${path}" || -L "${path}" ]] || continue
			rm -rf "${path}"
		done
	done < <(roxora_path_list bsp-remove.list)
	# Leave no empty directories behind.
	find "${destination}" -mindepth 1 -depth -type d -not -path "${destination}/DEBIAN*" -empty -delete

	# The BSP maintainer scripts mix boot-related steps with distro defaults.
	# Replace them with the boot-related steps only. These functions are
	# rendered into the package after this hook returns.
	declare fn
	for fn in board_side_bsp_cli_preinst board_side_bsp_cli_postinst_base board_side_bsp_cli_postinst_finish board_side_bsp_cli_postrm; do
		declare -F "${fn}" > /dev/null ||
			exit_with_error "Roxora: armbian/build no longer defines ${fn}; review the BSP override"
	done
	function board_side_bsp_cli_preinst() {
		# Keep Armbian's initramfs compression: it is part of the boot path
		# (uInitrd is made by /etc/initramfs/post-update.d/99-uboot).
		sed -i "s/^COMPRESS=.*/COMPRESS=gzip/" /etc/initramfs-tools/initramfs.conf
	}
	function board_side_bsp_cli_postinst_base() {
		# Avoid the "waiting for suspend/resume device" boot delay.
		if [[ -f "/etc/initramfs-tools/initramfs.conf" ]]; then
			if ! grep --quiet "RESUME=none" /etc/initramfs-tools/initramfs.conf; then
				echo "RESUME=none" >> /etc/initramfs-tools/initramfs.conf
			fi
		fi
	}
	function board_side_bsp_cli_postinst_finish() {
		# Groups the BSP udev rules refer to.
		for group in i2c gpio spi; do
			getent group "${group}" > /dev/null || groupadd --system "${group}" || true
		done
		[[ -f /lib/systemd/system/armbian-led-state.service ]] &&
			systemctl --no-reload enable armbian-led-state.service > /dev/null 2>&1
		return 0
	}
	function board_side_bsp_cli_postrm() {
		if [[ remove == "$1" ]] || [[ abort-install == "$1" ]]; then
			systemctl disable armbian-led-state.service > /dev/null 2>&1
		fi
		return 0
	}
}

# armbian/build enables some extensions for every build
# (lib/functions/configuration/main-config.sh) whose hooks Roxora replaces:
# - armbian-config adds a second apt source, github.armbian.com/configng,
#   whose origin is not "Armbian" and so escapes the pin, and installs
#   armbian-config from it. armbian-config is distro layer.
# - armbian-firstrun-gui installs Armbian's first-run wizard from the
#   Armbian repository. Distro layer; the pin already leaves it without a
#   candidate, and cloud-init does the first-boot setup.
# - fake-hwclock-load-fix replaces Ubuntu's fake-hwclock 0.14build1 (26.04)
#   with a copy it patches and builds itself. The image keeps Ubuntu's
#   package, and its fix comes from Ubuntu.
# ENABLE_EXTENSIONS are sourced after those extensions, so these definitions
# replace their hooks and nothing is added or installed. If armbian/build
# renames them, these definitions would replace nothing, so record now whether
# the originals exist; extension_prepare_config__roxora stops the build if not.
roxora_missing_overrides=()
for roxora_fn in custom_apt_repo__add_armbian-github-repo post_armbian_repo_customize_image__install_armbian-config \
	post_armbian_repo_customize_image__install_armbian_firstrun_gui post_family_tweaks__fake_hwclock_load_fix; do
	declare -F "${roxora_fn}" > /dev/null || roxora_missing_overrides+=("${roxora_fn}")
done
unset roxora_fn
function custom_apt_repo__add_armbian-github-repo() {
	display_alert "Roxora" "not adding the armbian-config repository" "info"
}
function post_armbian_repo_customize_image__install_armbian-config() {
	display_alert "Roxora" "not installing armbian-config" "info"
}
function post_armbian_repo_customize_image__install_armbian_firstrun_gui() {
	display_alert "Roxora" "not installing armbian-firstrun-gui" "info"
}
function post_family_tweaks__fake_hwclock_load_fix() {
	display_alert "Roxora" "keeping Ubuntu's fake-hwclock" "info"
}

# The TaishanPi 3M board file installs Rockchip's camera 3A server
# (camera-engine-rkaiq-rk3576) from the Armbian repository on the vendor
# kernel. Like charsiu, it is not in the image: the pin gives it priority 500
# so that "apt install" finds it and keeps it updated. The board file is
# sourced before this extension, so this definition replaces its hook.
if [[ "${BOARD}" == lckfb-taishanpi-3m ]]; then
	declare -F post_customize_image__lckfb_taishanpi_3m_camera > /dev/null ||
		roxora_missing_overrides+=(post_customize_image__lckfb_taishanpi_3m_camera)
	function post_customize_image__lckfb_taishanpi_3m_camera() {
		display_alert "Roxora" "not installing camera-engine-rkaiq-rk3576 (apt install finds it)" "info"
	}
fi

# --- Ubuntu releases that armbian/build does not define ----------------------
#
# For a release whose ARMBIAN column in releases.conf names another release
# (Ubuntu 26.10, stonking, follows Armbian's resolute), build.sh puts
# Roxora's release definition (userpatches/roxora/distributions/<release>)
# into the checkout's config/distributions/, which is what armbian/build
# reads for the release's support status and architectures. What armbian/build
# decides from a fixed list of Ubuntu codenames is done here instead:
# - the distribution is Ubuntu (do_extra_configuration; set again in
#   extension_prepare_config__roxora, which runs right after);
# - the Ubuntu archive key for mmdebstrap is the one fetch_distro_keyring
#   fetches for the Armbian release (wrapped below);
# - the Ubuntu apt source, which create_sources_list_and_deploy_repo_key
#   writes only for the codenames it knows, and the hardware repository's
#   suite (custom_apt_repo__roxora_0_release_sources).
function roxora_foreign_release() {
	[[ "$(roxora_hw_suite)" != "${RELEASE}" ]]
}

roxora_missing_functions=()
if declare -F fetch_distro_keyring > /dev/null; then
	eval "$(declare -f fetch_distro_keyring | sed '1s/^fetch_distro_keyring /roxora_armbian_fetch_distro_keyring /')"
	function fetch_distro_keyring() {
		declare release="${1}"
		if [[ "${release}" == "${RELEASE}" ]] && roxora_foreign_release; then
			release="$(roxora_hw_suite)"
			display_alert "Roxora" "Ubuntu archive key for ${RELEASE}: the one armbian/build fetches for ${release}" "info"
		fi
		roxora_armbian_fetch_distro_keyring "${release}"
	}
else
	roxora_missing_functions+=(fetch_distro_keyring)
fi

# armbian/build makes its armbian-base-files package (not installed in
# Roxora's images, KEEP_ORIGINAL_OS_RELEASE=yes, but built for every image)
# from the release's base-files, which it finds in a list that Armbian
# publishes for the releases it knows. For another release, read the
# package's file name from the Ubuntu archive's index instead, and set what
# the original sets: found_package_filename, found_package_down_url and
# found_package_version.
if declare -F apt_find_upstream_package_version_and_download_url > /dev/null; then
	eval "$(declare -f apt_find_upstream_package_version_and_download_url | sed '1s/^apt_find_upstream_package_version_and_download_url /roxora_armbian_apt_find_upstream_package_version_and_download_url /')"
	function apt_find_upstream_package_version_and_download_url() {
		if ! roxora_foreign_release; then
			roxora_armbian_apt_find_upstream_package_version_and_download_url "$@"
			return
		fi
		declare name="${1}" mirror="${UBUNTU_MIRROR%/}" path
		# The whole index is read (no early exit), so that no stage of the
		# pipe fails on a closed pipe.
		# shellcheck disable=SC2153 # ARCH is armbian/build's
		path="$(curl -fsSL --max-time 120 "http://${mirror}/dists/${RELEASE}/main/binary-${ARCH}/Packages.xz" | xz -dc |
			awk -v p="${name}" '$1 == "Package:" { found = ($2 == p) } found && $1 == "Filename:" && !done { print $2; done = 1 }')" || return 1
		[[ "${path}" == pool/*/"${name}_"*"_${ARCH}.deb" ]] || return 1
		found_package_filename="${path##*/}"
		found_package_down_url="http://${mirror}/${path}"
		found_package_version="${found_package_filename#"${name}_"}"
		found_package_version="${found_package_version%"_${ARCH}.deb"}"
		display_alert "Roxora" "${name} of Ubuntu ${RELEASE}: ${found_package_version} (${found_package_down_url})" "info"
	}
else
	roxora_missing_functions+=(apt_find_upstream_package_version_and_download_url)
fi

# create_sources_list_and_deploy_repo_key runs "ln -fs
# armbian-archive-keyring.gpg /usr/share/keyrings/armbian.gpg" in the
# chroot at every stage. On Ubuntu 26.10 (its ln is rust-coreutils 0.12)
# that failed in CI with "No such file or directory" at the image-early
# stage, where the link was there already (the root file system stage had
# made it without trouble). For a release Armbian does not define, remove
# the link first; the call makes it again.
if declare -F create_sources_list_and_deploy_repo_key > /dev/null; then
	eval "$(declare -f create_sources_list_and_deploy_repo_key | sed '1s/^create_sources_list_and_deploy_repo_key /roxora_armbian_create_sources_list_and_deploy_repo_key /')"
	function create_sources_list_and_deploy_repo_key() {
		if roxora_foreign_release && [[ -n "${3:-}" && -L "${3%/}/usr/share/keyrings/armbian.gpg" ]]; then
			rm -f "${3%/}/usr/share/keyrings/armbian.gpg"
		fi
		roxora_armbian_create_sources_list_and_deploy_repo_key "$@"
	}
else
	roxora_missing_functions+=(create_sources_list_and_deploy_repo_key)
fi

# install_distribution_agnostic runs, right after the post_family_tweaks
# hooks, "chown root:messagebus" and "chmod u+s" on
# /usr/lib/dbus-1.0/dbus-daemon-launch-helper, whether it exists or not.
# Ubuntu 26.10 has dbus-broker and no dbus-daemon, so the file is not there
# and the build stopped. An empty stand-in lets those two commands pass; it
# is removed again in the first customize_image hook, and so is its
# directory if it was made for it.
declare -g ROXORA_DBUS_STANDIN=""
function post_family_tweaks__roxora_zz_dbus_helper_standin() {
	declare helper="${SDCARD}/usr/lib/dbus-1.0/dbus-daemon-launch-helper"
	[[ -e "${helper}" || -L "${helper}" ]] && return 0
	display_alert "Roxora" "no dbus-daemon-launch-helper (no dbus-daemon): empty stand-in for armbian/build's chown" "info"
	ROXORA_DBUS_STANDIN="file"
	[[ -d "${SDCARD}/usr/lib/dbus-1.0" ]] || ROXORA_DBUS_STANDIN="dir"
	install -D -m 0755 /dev/null "${helper}"
}
function post_customize_image__roxora_0_dbus_helper_standin() {
	[[ -n "${ROXORA_DBUS_STANDIN}" ]] || return 0
	display_alert "Roxora" "removing the dbus-daemon-launch-helper stand-in" "info"
	rm -f "${SDCARD}/usr/lib/dbus-1.0/dbus-daemon-launch-helper"
	[[ "${ROXORA_DBUS_STANDIN}" == dir ]] && rmdir "${SDCARD}/usr/lib/dbus-1.0"
	return 0
}

function custom_apt_repo__roxora_0_release_sources() {
	roxora_foreign_release || return 0
	declare hw_suite
	hw_suite="$(roxora_hw_suite)"
	display_alert "Roxora" "Ubuntu ${RELEASE}: Ubuntu's apt source, hardware repository suite ${hw_suite} (${CUSTOM_REPO_WHEN})" "info"
	# The source armbian/build writes for the Ubuntu releases it knows.
	cat > "${SDCARD}/etc/apt/sources.list.d/ubuntu.sources" <<- SOURCES
		Types: deb
		URIs: http://${UBUNTU_MIRROR}
		Suites: ${RELEASE} ${RELEASE}-security ${RELEASE}-updates ${RELEASE}-backports
		Components: main restricted universe multiverse
		Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
	SOURCES
	# Armbian's repository has no suite for the release: the hardware layer
	# comes from the Armbian release's suite, and so do the -utils and
	# -desktop components the source list names (pinned to -1 below).
	declare f
	for f in "${SDCARD}"/etc/apt/sources.list.d/armbian.sources "${SDCARD}"/etc/apt/sources.list.d/armbian.sources.disabled; do
		[[ -f "${f}" ]] || continue
		sed -i -e "s/^Suites: ${RELEASE}\$/Suites: ${hw_suite}/" \
			-e "/^Components:/s/ ${RELEASE}-/ ${hw_suite}-/g" "${f}"
	done
}

# Pin the hardware repository. Its source list stays, because kernel, DTB,
# U-Boot and firmware updates come from it; everything else it publishes is
# never installed or upgraded from there. The pin is in place from the rootfs
# stage on: Armbian's noble-utils component publishes newer versions of Ubuntu
# packages (base-files among them) that the rootfs upgrade would otherwise
# take. The rootfs cache id includes this hook, so a rootfs built this way is
# never mixed up with Armbian's own. hardware-repo.conf says which repository
# that is; with HW_REPO other than "armbian" its source list replaces
# Armbian's in the image.
function custom_apt_repo__roxora_pin_armbian() {
	display_alert "Roxora" "pinning the hardware repository ${HW_REPO_ORIGIN} (${CUSTOM_REPO_WHEN})" "info"
	mkdir -p "${SDCARD}/etc/apt/preferences.d"
	roxora_render_pin > "${SDCARD}/etc/apt/preferences.d/roxora-hardware.pref"

	[[ "${HW_REPO}" == armbian ]] && return 0
	[[ "${CUSTOM_REPO_WHEN}" == image* ]] || return 0
	[[ -n "${HW_REPO_URI}" && -n "${HW_REPO_KEY}" ]] ||
		exit_with_error "Roxora: HW_REPO=${HW_REPO} needs HW_REPO_URI and HW_REPO_KEY in hardware-repo.conf"
	install -D -m 0644 "${ROXORA_DIR}/apt/${HW_REPO_KEY}" "${SDCARD}/usr/share/keyrings/${HW_REPO_KEY}"
	cat > "${SDCARD}/etc/apt/sources.list.d/roxora-hardware.sources" <<- SOURCES
		Types: deb
		URIs: ${HW_REPO_URI}
		Suites: ${HW_REPO_SUITES:-$(roxora_hw_suite)}
		Components: ${HW_REPO_COMPONENTS}
		Signed-By: /usr/share/keyrings/${HW_REPO_KEY}
	SOURCES
	rm -f "${SDCARD}"/etc/apt/sources.list.d/armbian.sources*
}

# Roxora's apt repository, from the last apt setup on (image-late), when the
# hardware repository is enabled too: the key, the source and its pin, as
# roxora-release ships them. The packages are installed from it after the
# image is customized (post_repo_customize_image__roxora_tools_packages);
# roxora-release then owns these files, and Armbian's armbian.sources, which
# must be what the package ships for it.
function custom_apt_repo__roxora_repo() {
	[[ "${CUSTOM_REPO_WHEN}" == image-late ]] || return 0
	display_alert "Roxora" "adding Roxora's apt repository ${ROXORA_REPO_URI} (${RELEASE})" "info"
	declare gpg_home
	gpg_home="$(mktemp -d)"
	gpg --homedir "${gpg_home}" --batch --dearmor < "${ROXORA_DIR}/apt/roxora-archive-keyring.asc" > "${SDCARD}/usr/share/keyrings/roxora-archive-keyring.gpg"
	rm -rf "${gpg_home}"
	sed -e "s|@URI@|${ROXORA_REPO_URI}|g" -e "s/@SUITE@/${RELEASE}/g" "${ROXORA_DIR}/apt/roxora.sources.in" > "${SDCARD}/etc/apt/sources.list.d/roxora.sources"
	sed -e "s/@HOST@/${ROXORA_REPO_HOST}/g" "${ROXORA_DIR}/apt/roxora.pref.in" > "${SDCARD}/etc/apt/preferences.d/roxora.pref"
	if [[ "${HW_REPO}" == armbian ]] &&
		! cmp -s <(sed -e "s/@SUITE@/$(roxora_hw_suite)/g" "${ROXORA_DIR}/apt/armbian.sources.in") "${SDCARD}/etc/apt/sources.list.d/armbian.sources"; then
		exit_with_error "Roxora: Armbian wrote another armbian.sources than roxora-release ships (apt/armbian.sources.in)" \
			"$(cat "${SDCARD}/etc/apt/sources.list.d/armbian.sources" 2> /dev/null)"
	fi
}

# The desktop flavors seed snaps with "snap prepare-image", run on the build
# host.
function add_host_dependencies__roxora_snapd() {
	[[ "${ROXORA_FLAVOR:-cli}" == cli ]] && return 0
	EXTRA_BUILD_DEPS+=("snapd")
}

# Seed cloud-init for the first boot and create the default account.
function post_customize_image__roxora_cloud_init() {
	display_alert "Roxora" "seeding cloud-init" "info"
	# cloud-init's settings, /etc/cloud/cloud.cfg.d/99-roxora.cfg (and
	# 99-roxora-desktop.cfg on a desktop), come with the release packages.
	install -d -m 0755 "${SDCARD}/var/lib/cloud/seed/nocloud"
	install -m 0644 "${ROXORA_DIR}/cloud-init/user-data" "${SDCARD}/var/lib/cloud/seed/nocloud/user-data"
	# A desktop has no network seed: NetworkManager runs the network there
	# (see post_repo_customize_image__roxora_task_desktop).
	if [[ "${ROXORA_FLAVOR}" == cli ]]; then
		install -m 0644 "${ROXORA_DIR}/cloud-init/network-config" "${SDCARD}/var/lib/cloud/seed/nocloud/network-config"
	fi
	sed -e "s/@HOSTNAME@/${HOST}/g" "${ROXORA_DIR}/cloud-init/meta-data" > "${SDCARD}/var/lib/cloud/seed/nocloud/meta-data"

	# Default account: user "roxora", password "roxora", which must be changed
	# at the first login (console and SSH). Groups are those Ubuntu gives its
	# default user, plus video and render for the GPU and the NPU
	# (/dev/accel/accel0 belongs to render), where they exist. cloud-init is
	# told not to add another user (users: [] in user-data).
	declare -a groups=()
	declare group
	for group in adm cdrom dip plugdev sudo video render; do
		chroot_sdcard_with_stdout getent group "${group}" > /dev/null && groups+=("${group}")
	done
	chroot_sdcard useradd --create-home --shell /bin/bash --groups "$(
		IFS=,
		echo "${groups[*]}"
	)" roxora
	chroot_sdcard "echo roxora:roxora | chpasswd"
	chroot_sdcard chage --lastday 0 roxora

	# Like Ubuntu: root has no password; the default user uses sudo.
	chroot_sdcard usermod -p "'*'" root

	# The system font directories, which snaps need to see the system's
	# fonts, come with roxora-release.
}

# Undo what Armbian changed in Ubuntu's own packages and remove the files it
# added outside any package. Runs with all repositories enabled, so the
# original package files can be fetched.
function post_repo_customize_image__roxora_restore_ubuntu() {
	display_alert "Roxora" "restoring stock Ubuntu files" "info"

	# Installed by Armbian on every Ubuntu image to hide Ubuntu Pro messages.
	if chroot_sdcard_with_stdout dpkg-query -W -f='${Status}' fake-ubuntu-advantage-tools 2> /dev/null | grep -q 'ok installed'; then
		chroot_sdcard_apt_get purge fake-ubuntu-advantage-tools
	fi

	# Should not be installed at all (see the overrides below); remove it if a
	# future armbian/build installs it some other way.
	if chroot_sdcard_with_stdout dpkg-query -W -f='${Status}' armbian-config 2> /dev/null | grep -q 'ok installed'; then
		chroot_sdcard_apt_get purge armbian-config
	fi

	# Any other Armbian-built package outside the hardware layer is replaced by
	# Ubuntu's version, which the pin makes the candidate. A rootfs from a cache
	# built without the pin carries Armbian's base-files, for example.
	# apt picks the candidate by priority before version: Ubuntu's version
	# (500) wins over the installed Armbian one (100 from dpkg status, -1
	# from the pinned repository), so installing the package name downgrades.
	declare -a armbian_pkgs=()
	mapfile -t armbian_pkgs < <(roxora_armbian_distro_packages)
	if [[ ${#armbian_pkgs[@]} -gt 0 ]]; then
		display_alert "Roxora" "replacing Armbian builds of ${armbian_pkgs[*]} with Ubuntu's" "info"
		chroot_sdcard_apt_get install --allow-downgrades "${armbian_pkgs[@]}"
		mapfile -t armbian_pkgs < <(roxora_armbian_distro_packages)
		[[ ${#armbian_pkgs[@]} -eq 0 ]] ||
			exit_with_error "Roxora: no Ubuntu version replaces these Armbian packages" "${armbian_pkgs[*]}"
	fi

	# root's dotfiles as base-files installs them.
	install -m 0644 "${SDCARD}/usr/share/base-files/dot.bashrc" "${SDCARD}/root/.bashrc"
	install -m 0644 "${SDCARD}/usr/share/base-files/dot.profile" "${SDCARD}/root/.profile"

	# Files Armbian created outside any package.
	roxora_remove_listed "${SDCARD}" rootfs-remove.list

	# fetch_distro_keyring copies every file of the newest ubuntu-keyring
	# (Armbian's latest-ubuntu-keyring.deb, from Ubuntu's development
	# release) into the rootfs, and the release then installs its own
	# ubuntu-keyring over it. A keyring that only the newer package has
	# (ubuntu-cdimage-keyring.gpg, December 2026) is left belonging to no
	# package. Remove every Ubuntu keyring no installed package owns.
	declare keyring
	for keyring in "${SDCARD}"/usr/share/keyrings/ubuntu-* "${SDCARD}"/etc/apt/trusted.gpg.d/ubuntu-*; do
		[[ -e "${keyring}" || -L "${keyring}" ]] || continue
		chroot_sdcard_with_stdout dpkg-query -S "${keyring#"${SDCARD}"}" > /dev/null 2>&1 && continue
		display_alert "Roxora" "removing ${keyring#"${SDCARD}"}, which no package owns (fetch_distro_keyring)" "info"
		rm -f "${keyring}"
	done

	# Stock Ubuntu ships apt's archive cache directories; Armbian's cleanup
	# removes them.
	roxora_apt_cache_dirs

	# Package files Armbian edited or deleted. dpkg --verify reports them; the
	# packages they belong to are reinstalled with --force-confmiss so that
	# deleted conffiles come back as shipped.
	declare -a changed=() packages=()
	declare path
	mapfile -t changed < <(roxora_dpkg_changed_files early)
	if [[ ${#changed[@]} -gt 0 ]]; then
		display_alert "Roxora" "restoring ${#changed[@]} changed package files" "info"
		for path in "${changed[@]}"; do
			# Conffiles have to be absent for --force-confmiss to restore them.
			rm -f "${SDCARD}${path}"
		done
		mapfile -t packages < <(chroot_sdcard_with_stdout dpkg-query -S "${changed[@]}" 2> /dev/null | sed 's/: .*//; s/, /\n/g' | sort -u)
		chroot_sdcard_apt_get -o Dpkg::Options::=--force-confmiss -o Dpkg::Options::=--force-confnew \
			install --reinstall "${packages[@]}"
	fi
	mapfile -t changed < <(roxora_dpkg_changed_files early)
	[[ ${#changed[@]} -eq 0 ]] || exit_with_error "Roxora: package files still differ from Ubuntu" "${changed[*]}"

	# Files Armbian edits that dpkg --verify does not cover: configuration
	# generated from a template at install time, and file modes.
	# sshd_config: "PermitRootLogin yes" and "PubkeyAuthentication yes";
	# the template is what ucf recorded when openssh-server was installed.
	install -m 0644 "${SDCARD}/usr/share/openssh/sshd_config" "${SDCARD}/etc/ssh/sshd_config"
	# nsswitch.conf: Armbian rewrites the hosts line.
	install -m 0644 "${SDCARD}/usr/share/libc-bin/nsswitch.conf" "${SDCARD}/etc/nsswitch.conf"
	# Armbian removes the execute bit from every motd script to hide the
	# message until its first-login wizard has run; that wizard is not in
	# Roxora, and Ubuntu ships the scripts executable.
	chmod +x "${SDCARD}"/etc/update-motd.d/*

	# Armbian seeds debconf so that unattended-upgrades does not turn on
	# automatic updates. Ubuntu's default is on.
	if [[ -f "${SDCARD}/usr/share/unattended-upgrades/20auto-upgrades" ]]; then
		chroot_sdcard 'echo "unattended-upgrades unattended-upgrades/enable_auto_updates boolean true" | debconf-set-selections'
		chroot_sdcard DEBIAN_FRONTEND=noninteractive dpkg-reconfigure -f noninteractive unattended-upgrades
	fi

	# Armbian disables Ubuntu's motd news timer; reinstalling base-files puts
	# the files back but not the enablement.
	if [[ -f "${SDCARD}/usr/lib/systemd/system/motd-news.timer" ]]; then
		chroot_sdcard systemctl --no-reload enable motd-news.timer
	fi

	# Ubuntu defaults Armbian's package lists replace. From 26.04 Ubuntu keeps
	# time with chrony; Armbian installs systemd-timesyncd, which chrony
	# replaces. (Armbian also installs initramfs-tools where Ubuntu 26.04 uses
	# dracut; that one stays: the boot path's uInitrd is made by an
	# initramfs-tools hook.)
	declare -a ubuntu_defaults=()
	mapfile -t ubuntu_defaults < <(roxora_list ubuntu-defaults.list | awk -v r="${RELEASE}" '$1 == r { $1 = ""; print substr($0, 2) }' | tr ' ' '\n' | sed '/^$/d')
	if [[ ${#ubuntu_defaults[@]} -gt 0 ]]; then
		display_alert "Roxora" "installing Ubuntu ${RELEASE} defaults: ${ubuntu_defaults[*]}" "info"
		chroot_sdcard_apt_get install "${ubuntu_defaults[@]}"
	fi

	# File capabilities (ping's cap_net_raw) do not survive Armbian's rootfs
	# cache, and dpkg --verify does not see them. Run again the part of each
	# package's postinst that sets them, the way dpkg runs it.
	declare postinst pkg version arch
	for postinst in "${SDCARD}"/var/lib/dpkg/info/*.postinst; do
		grep -q setcap "${postinst}" || continue
		pkg="$(basename "${postinst}" .postinst)"
		version="$(chroot_sdcard_with_stdout dpkg-query -W -f '${Version}' "${pkg}")"
		arch="$(chroot_sdcard_with_stdout dpkg-query -W -f '${Architecture}' "${pkg}")"
		display_alert "Roxora" "setting file capabilities again: ${pkg}" "info"
		# The environment dpkg gives maintainer scripts; dpkg-maintscript-helper
		# (called by some postinsts, iproute2's on 26.04) needs it.
		chroot_sdcard DEBIAN_FRONTEND=noninteractive DPKG_MAINTSCRIPT_PACKAGE="${pkg%%:*}" \
			DPKG_MAINTSCRIPT_PACKAGE_REFCOUNT=1 DPKG_MAINTSCRIPT_ARCH="${arch}" DPKG_MAINTSCRIPT_NAME=postinst \
			DPKG_ADMINDIR=/var/lib/dpkg DPKG_ROOT= "/var/lib/dpkg/info/${pkg}.postinst" configure "${version}"
	done
}

# Remove the paths of a list file (roxora_path_list) below a root directory.
# The lists name files written outside any package; a path that an installed
# package ships stays (ubuntu-pro-client, which Ubuntu's desktop depends on,
# ships the 20apt-esm-hook.conf that Armbian otherwise leaves behind empty).
function roxora_remove_listed() {
	declare root="${1}" pattern path
	while read -r pattern; do
		# shellcheck disable=SC2086 # the pattern is a glob on purpose
		for path in "${root}"${pattern}; do
			[[ -e "${path}" || -L "${path}" ]] || continue
			chroot "${root}" dpkg-query -S "${path#"${root}"}" > /dev/null 2>&1 && continue
			display_alert "Roxora" "removing ${path#"${root}"}" "info"
			rm -rf -- "${path}"
		done
	done < <(roxora_path_list "${2}")
}

# Installed packages built by Armbian that are not hardware layer.
function roxora_armbian_distro_packages() {
	chroot_sdcard_with_stdout dpkg-query -W -f='${db:Status-Abbrev} ${Package} ${Maintainer}\n' |
		awk 'tolower($0) ~ /armbian/ && $1 ~ /^ii/ { print $2 }' | while read -r pkg; do
		[[ "${pkg}" =~ ^(linux-image|linux-dtb|linux-headers|linux-u-boot|armbian-firmware|armbian-bsp-cli)- ]] ||
			[[ "${pkg}" == armbian-firmware ]] || echo "${pkg}"
	done
}

function roxora_apt_cache_dirs() {
	install -d -m 0755 "${SDCARD}/var/cache/apt/archives"
	install -d -m 0700 "${SDCARD}/var/cache/apt/archives/partial"
	chroot "${SDCARD}" chown _apt:root /var/cache/apt/archives/partial
}

# The image's apt list directory as apt ships it (Armbian copies the lists in
# from the host cache).
function roxora_apt_lists_dir() {
	install -d -m 0755 "${SDCARD}/var/lib/apt/lists"
	install -d -m 0700 "${SDCARD}/var/lib/apt/lists/partial"
	chroot "${SDCARD}" chown _apt:root /var/lib/apt/lists/partial
}

# Package files that differ from what the package shipped, minus hardware-layer
# packages and the files Roxora changes on purpose (keep-modified.list).
# With "early", also skip /var/lib/apt/lists: during the build Armbian mounts
# the host's apt list cache there, and the image gets its own copy later.
function roxora_dpkg_changed_files() {
	declare -a keep=()
	mapfile -t keep < <(roxora_list keep-modified.list)
	# Early, Armbian's build-time stand-ins are still in place: the fake
	# start-stop-daemon and initctl it puts in /sbin while the image is built
	# (on Ubuntu 26.04 they overwrite dpkg's own /usr/sbin/start-stop-daemon
	# through the /sbin symlink, which dpkg needs to run). Armbian removes them
	# at the end; the late check restores and checks them.
	[[ "${1:-}" == early ]] && keep+=("/var/lib/apt/lists" "/var/lib/apt/lists/*"
		"/sbin/start-stop-daemon" "/usr/sbin/start-stop-daemon" "/sbin/initctl" "/usr/sbin/initctl")
	chroot_sdcard_with_stdout dpkg --verify 2> /dev/null |
		awk '{ print $NF }' | sort -u | while read -r path; do
		declare owner
		owner="$(chroot_sdcard_with_stdout dpkg-query -S "${path}" 2> /dev/null | head -1 | sed 's/: .*//')"
		[[ "${owner}" =~ ^(linux-image|linux-dtb|linux-headers|linux-u-boot|armbian-firmware|armbian-bsp-cli) ]] && continue
		declare k skip=no
		for k in "${keep[@]}"; do
			# shellcheck disable=SC2053 # glob match on purpose
			[[ "${path}" == ${k} ]] && skip=yes && break
		done
		[[ "${skip}" == yes ]] || echo "${path}"
	done
}

# Armbian's post_debootstrap_tweaks runs after the step above: it edits
# /usr/bin/tzselect, removes the start-stop-daemon diversion (leaving a binary
# that differs from dpkg's) and the apt archive cache directories are gone by
# then. Fetch the packages those files come from while the repositories are
# still reachable, and put the shipped files back at the very end.
declare -g -a ROXORA_LATE_PACKAGES=("dpkg" "libc-bin")
declare -g ROXORA_LATE_DEBS=""

# The desktop flavors: Ubuntu's GNOME desktop on the image built so far.
# Runs after the Ubuntu files are restored (the hooks of one hook point run
# in the order of their names) and before Roxora's tools are installed.
function post_repo_customize_image__roxora_task_desktop() {
	[[ "${ROXORA_FLAVOR}" == cli ]] && return 0
	declare meta="ubuntu-desktop-minimal"
	[[ "${ROXORA_FLAVOR}" == gnome ]] && meta="ubuntu-desktop"
	display_alert "Roxora" "desktop: installing ${meta} with its recommended packages" "info"
	# The metapackage with its Recommends, as "apt install ${meta}" gives on
	# a running system. Its firefox and thunderbird packages only install
	# the snaps of the same name, and skip that where no snapd runs, as here;
	# the snaps are seeded below instead.
	chroot_sdcard_apt_get -o APT::Install-Recommends=true install "${meta}"
	# On 26.04 the desktop's terminal is Ptyxis, and apport-gtk depends on
	# "gnome-terminal | x-terminal-emulator". apt sometimes takes the first
	# alternative although Ptyxis provides the second (seen on the ROCK 4D
	# image and not on the UEFI one), which leaves two terminals where
	# Ubuntu's image has one. Where the metapackage names Ptyxis and not
	# gnome-terminal, take gnome-terminal out again.
	declare meta_deps
	meta_deps="$(chroot_sdcard_with_stdout dpkg-query -W -f '${Depends}, ${Recommends}' "${meta}")"
	if grep -qw ptyxis <<< "${meta_deps}" && ! grep -qw gnome-terminal <<< "${meta_deps}" &&
		chroot_sdcard_with_stdout dpkg-query -W -f '${db:Status-Abbrev}' gnome-terminal 2> /dev/null | grep -q '^ii'; then
		display_alert "Roxora" "desktop: removing gnome-terminal, Ptyxis is the terminal" "info"
		chroot_sdcard_apt_get purge gnome-terminal gnome-terminal-data
	fi
	declare pkg
	for pkg in "${meta}" gdm3 gnome-shell network-manager snapd fonts-noto-cjk; do
		chroot_sdcard_with_stdout dpkg-query -W -f '${db:Status-Abbrev}' "${pkg}" 2> /dev/null | grep -q '^ii' ||
			exit_with_error "Roxora: ${meta} did not bring ${pkg}"
	done

	# NetworkManager runs every network device, through the netplan file of
	# ubuntu-settings. Armbian enabled systemd-networkd for the command line
	# image; Ubuntu's systemd package does not enable it (netplan starts it
	# when a configuration asks for it), and its wait-online service would
	# hold every boot for two minutes waiting for links it does not manage.
	grep -qs '^[[:space:]]*renderer:[[:space:]]*NetworkManager' "${SDCARD}/usr/lib/netplan/00-network-manager-all.yaml" ||
		exit_with_error "Roxora: ubuntu-settings no longer makes NetworkManager the netplan renderer"
	chroot_sdcard systemctl --no-reload disable systemd-networkd.service systemd-networkd-wait-online.service

	# The groups Ubuntu's desktop adds to its first user.
	declare group
	for group in lpadmin users; do
		chroot_sdcard_with_stdout getent group "${group}" > /dev/null && chroot_sdcard usermod --append --groups "${group}" roxora
	done

	roxora_seed_snaps
}

# Seed the snaps of userpatches/roxora/desktop/snaps.list the way Ubuntu's
# image builds do: a classic seed under /var/lib/snapd/seed with the
# generic-classic model, which snapd installs at the first boot without a
# network. The fonts are installed by then, so snapd gives the snaps the
# system's font directories.
function roxora_seed_snaps() {
	declare -a wanted=() snaps=() args=()
	mapfile -t wanted < <(roxora_list desktop/snaps.list | awk -v r="${RELEASE}" -v f="${ROXORA_FLAVOR}" \
		'$1 == r && ($2 == "gnome-minimal" || $2 == f) { print $3 "=" $4 }')
	[[ ${#wanted[@]} -gt 0 ]] || exit_with_error "Roxora: desktop/snaps.list has no snaps for ${RELEASE} ${ROXORA_FLAVOR}"
	command -v snap > /dev/null || exit_with_error "Roxora: the snap command is missing on the build host (install snapd)"
	# Bases and content snaps the listed snaps need today.
	# shellcheck disable=SC2153 # ARCH is armbian/build's
	mapfile -t snaps < <(python3 "${ROXORA_DIR}/desktop/snap-closure.py" "${ARCH}" "${wanted[@]}")
	[[ ${#snaps[@]} -ge ${#wanted[@]} ]] || exit_with_error "Roxora: could not resolve the snaps to seed"
	display_alert "Roxora" "desktop: seeding snaps ${snaps[*]}" "info"
	declare snap
	for snap in "${snaps[@]}"; do
		args+=("--snap=${snap}")
	done
	declare seed="${SDCARD}/var/lib/snapd/seed"
	[[ ! -e "${seed}/seed.yaml" && ! -e "${SDCARD}/var/lib/snapd/state.json" ]] ||
		exit_with_error "Roxora: the image already has a snap seed or snapd state"
	run_host_command_logged snap prepare-image --classic --arch="${ARCH}" --channel=stable "${args[@]}" \
		"${ROXORA_DIR}/desktop/generic-classic.model" "${SDCARD}"
	[[ -s "${seed}/seed.yaml" ]] || exit_with_error "Roxora: snap prepare-image wrote no ${seed#"${SDCARD}"}/seed.yaml"
	chown -R root:root "${seed}"
	run_host_command_logged snap debug validate-seed "${seed}/seed.yaml"
	for snap in "${snaps[@]}"; do
		grep -q "^- name: ${snap%%=*}\$" "${seed}/seed.yaml" || exit_with_error "Roxora: ${snap%%=*} is not in the snap seed"
	done
}

# Roxora's packages, from Roxora's apt repository (roxora-repo.conf) at the
# versions given there: the keyring, hwtool (and in the desktop flavors its
# GTK app and Roxora Imager) and the wallpapers. The release packages of
# this commit, roxora-release and the flavor's package, are built here by
# packages/build.sh, the script roxora-os/apt runs at the release's tag to
# publish them; their dependencies come from the repositories. They take
# over the configuration files the image has so far (the apt sources and
# pins, cloud-init's settings), which must be exactly what they ship.
# Runs after the Ubuntu files are restored, so dpkg --verify sees them as
# installed, and before the late packages are fetched.
function post_repo_customize_image__roxora_tools_packages() {
	declare out="${SDCARD}/tmp/roxora-packages"
	display_alert "Roxora" "release packages ${ROXORA_RELEASE} (${ROXORA_FLAVOR}), hwtool ${HWTOOL_VERSION}, wallpapers ${WALLPAPERS_VERSION}" "info"
	run_host_command_logged bash "${ROXORA_DIR}/packages/build.sh" --suite "${RELEASE}" --flavor "${ROXORA_FLAVOR}" --out "${out}"
	declare flavor_pkg=roxora-cli
	[[ "${ROXORA_FLAVOR}" == cli ]] || flavor_pkg="roxora-desktop-${ROXORA_FLAVOR}"
	declare release_deb flavor_deb
	release_deb="$(cd "${out}" && echo roxora-release_*_all.deb)"
	flavor_deb="$(cd "${out}" && echo "${flavor_pkg}"_*_all.deb)"
	[[ -f "${out}/${release_deb}" && -f "${out}/${flavor_deb}" ]] ||
		exit_with_error "Roxora: packages/build.sh wrote no roxora-release or ${flavor_pkg}"
	declare -a want=("roxora-archive-keyring=${KEYRING_VERSION}" "roxora-hwtool=${HWTOOL_VERSION}" "roxora-wallpapers=${WALLPAPERS_VERSION}")
	[[ "${ROXORA_FLAVOR}" == cli ]] || want+=("roxora-hwtool-gtk=${HWTOOL_VERSION}" "roxora-imager=${IMAGER_VERSION}")
	chroot_sdcard_apt_get install "${want[@]}" "/tmp/roxora-packages/${release_deb}" "/tmp/roxora-packages/${flavor_deb}"
	rm -rf "${out}"

	declare entry pkg version
	for entry in "${want[@]}" "roxora-release=${release_deb#*_}" "${flavor_pkg}=${flavor_deb#*_}"; do
		pkg="${entry%%=*}" version="${entry#*=}"
		version="${version%_all.deb}"
		[[ "$(chroot_sdcard_with_stdout dpkg-query -W -f '${db:Status-Abbrev}${Version}' "${pkg}")" == "ii ${version}" ]] ||
			exit_with_error "Roxora: ${pkg} ${version} is not installed"
	done
	# The packages' configuration files are as they ship them: what the
	# image had there was taken over, not kept.
	declare changed
	changed="$(chroot_sdcard_with_stdout dpkg --verify roxora-release "${flavor_pkg}" roxora-archive-keyring 2>&1 || true)"
	[[ -z "${changed}" ]] || exit_with_error "Roxora: Roxora's packages do not have their files as shipped" "${changed}"
}

function post_repo_customize_image__roxora_zz_fetch_late_packages() {
	ROXORA_LATE_DEBS="$(mktemp -d)"
	add_cleanup_handler roxora_cleanup_late_debs
	# Through Armbian's apt wrapper: it mounts the package lists the chroot
	# otherwise does not have.
	mkdir -p "${SDCARD}/tmp/roxora-late/partial"
	chroot_sdcard_apt_get --download-only -o Dir::Cache::archives=/tmp/roxora-late \
		install --reinstall "${ROXORA_LATE_PACKAGES[@]}"
	mv "${SDCARD}"/tmp/roxora-late/*.deb "${ROXORA_LATE_DEBS}/"
	rm -rf "${SDCARD}/tmp/roxora-late"
}

function roxora_cleanup_late_debs() {
	[[ -n "${ROXORA_LATE_DEBS}" ]] && rm -rf "${ROXORA_LATE_DEBS}"
	return 0
}

function post_post_debootstrap_tweaks__roxora_restore_late() {
	display_alert "Roxora" "restoring files changed after customization" "info"

	roxora_apt_cache_dirs
	roxora_apt_lists_dir

	declare -a changed=()
	mapfile -t changed < <(roxora_dpkg_changed_files)
	declare path deb owner unpacked
	unpacked="$(mktemp -d)"
	for deb in "${ROXORA_LATE_DEBS}"/*.deb; do
		dpkg-deb -x "${deb}" "${unpacked}"
	done
	for path in "${changed[@]}"; do
		owner="$(chroot "${SDCARD}" dpkg-query -S "${path}" 2> /dev/null | head -1 | sed 's/: .*//')"
		if [[ " ${ROXORA_LATE_PACKAGES[*]} " == *" ${owner%%:*} "* && -f "${unpacked}${path}" ]]; then
			display_alert "Roxora" "restoring ${path} from ${owner}" "info"
			cp -a "${unpacked}${path}" "${SDCARD}${path}"
		fi
	done
	rm -rf "${unpacked}"

	mapfile -t changed < <(roxora_dpkg_changed_files)
	[[ ${#changed[@]} -eq 0 ]] || exit_with_error "Roxora: package files still differ from Ubuntu" "${changed[*]}"

	# No SSH host keys in the image: every board would share them, and anyone
	# could read the private keys from the download. cloud-init creates them
	# at the first boot, as on Ubuntu's cloud images.
	rm -f "${SDCARD}"/etc/ssh/ssh_host_*
}

# --- UEFI images (ROXORA_UEFI=yes, userpatches/roxora/uefi/board.inc) --------
#
# The firmware passes the device tree, so the linux-dtb package is not
# installed: it puts a directory at /boot/dtb-<version>, and Ubuntu's
# /etc/grub.d/10_linux would then write a "devicetree" line for it into
# grub.cfg at the next kernel update. The kernel package carries the same
# device trees in /usr/lib/linux-image-<version>/. The list of packages to
# build or download is already made when these hooks run.
function pre_install_kernel_debs__roxora_uefi_no_dtb_package() {
	[[ "${ROXORA_UEFI:-no}" == yes ]] || return 0
	display_alert "Roxora" "UEFI image: not installing linux-dtb" "info"
	declare -g ROXORA_SAVED_KERNEL_BUILD_DTBS="${KERNEL_BUILD_DTBS:-yes}"
	declare -g KERNEL_BUILD_DTBS=no
}

function post_install_kernel_debs__roxora_uefi_no_dtb_package() {
	[[ "${ROXORA_UEFI:-no}" == yes ]] || return 0
	declare -g KERNEL_BUILD_DTBS="${ROXORA_SAVED_KERNEL_BUILD_DTBS}"
}

# GRUB updates come from the Ubuntu archive. On upgrade, grub-efi-arm64 runs
# grub-install again: it also refreshes EFI/BOOT/BOOTAA64.EFI (Ubuntu's
# default), and with update_nvram false it writes no firmware boot entry.
# Boot entries written from Linux do not reach edk2-rk3576, and its runtime
# services fault when Linux tries.
function post_customize_image__roxora_uefi_grub_debconf() {
	[[ "${ROXORA_UEFI:-no}" == yes ]] || return 0
	display_alert "Roxora" "UEFI image: GRUB updates without NVRAM writes" "info"
	chroot_sdcard "printf '%s\n' 'grub-efi-arm64 grub2/update_nvram boolean false' 'grub-efi-arm64 grub2/no_efi_extra_removable boolean false' | debconf-set-selections"
}

# Armbian's GRUB support (extensions/grub.sh) has just written its settings
# to /etc/default/grub.d/98-armbian.cfg (Armbian's name in the menu and the
# EFI directory, its wallpaper and fonts, console arguments without a baud
# rate). Replace them with Roxora's; the rest is /etc/default/grub as Ubuntu
# ships it. update-grub runs after this, and again on every kernel update.
function grub_early_config__roxora_settings() {
	: "${MOUNT:?MOUNT is not set}"
	# Rockchip's BSP kernel puts the debug UART behind its FIQ debugger
	# (CONFIG_FIQ_DEBUGGER=y in linux-rk35xx-vendor.config) as ttyFIQ0; with
	# a mainline device tree it is ttyS0. The kernel uses the consoles that
	# exist.
	declare consoles="console=${ROXORA_UEFI_SERIAL}"
	[[ "${BRANCH}" == vendor* ]] && consoles="console=ttyFIQ0 ${consoles}"
	display_alert "Roxora" "GRUB settings: ${consoles}" "info"
	rm -f "${MOUNT}/etc/default/grub.d/98-armbian.cfg"
	sed -e "s/@CONSOLES@/${consoles}/g" "${ROXORA_DIR}/uefi/grub.cfg.in" > "${MOUNT}/etc/default/grub.d/90-roxora.cfg"
}

# grub.sh copies its wallpaper and font after the hook above; nothing reads
# them now. rootfs-remove.list lists them, so verify-image.sh checks they are
# gone.
function grub_pre_install__roxora_no_artwork() {
	: "${MOUNT:?MOUNT is not set}"
	roxora_remove_listed "${MOUNT}" rootfs-remove.list
	# Armbian's partitioning writes a U-Boot environment with the root file
	# system type whenever the root is not the first partition, boot script
	# or not (lib/functions/image/partitioning.sh). Nothing reads it here.
	rm -f "${MOUNT}/boot/armbianEnv.txt"

	# The device tree hook (below) is installed after the kernel; run it once
	# for the kernel in the image, with the EFI system partition mounted.
	display_alert "Roxora" "UEFI image: copying the kernel's ${BOOT_SOC} device trees to the EFI system partition" "info"
	chroot_custom "${MOUNT}" 'for d in /usr/lib/linux-image-*/; do v="${d%/}"; /etc/kernel/postinst.d/zz-roxora-efi-dtb "${v##*/linux-image-}"; done'
	compgen -G "${MOUNT}/boot/efi/dtb/rockchip/${BOOT_SOC}-*.dtb" > /dev/null ||
		exit_with_error "Roxora: no ${BOOT_SOC} device trees on the EFI system partition"
}

# Keep Armbian's device trees for the SoC on the EFI system partition, for the
# firmware's device tree override (userpatches/roxora/uefi/efi-dtb.in). Every
# kernel installation and update runs /etc/kernel/postinst.d.
function post_customize_image__roxora_uefi_efi_dtb_hook() {
	[[ "${ROXORA_UEFI:-no}" == yes ]] || return 0
	[[ -n "${BOOT_SOC:-}" ]] || exit_with_error "Roxora: UEFI board ${BOARD} does not set BOOT_SOC"
	display_alert "Roxora" "UEFI image: kernel hook for ${BOOT_SOC} device trees on the EFI system partition" "info"
	mkdir -p "${SDCARD}/etc/kernel/postinst.d"
	sed -e "s/@SOC@/${BOOT_SOC}/g" "${ROXORA_DIR}/uefi/efi-dtb.in" > "${SDCARD}/etc/kernel/postinst.d/zz-roxora-efi-dtb"
	chmod 0755 "${SDCARD}/etc/kernel/postinst.d/zz-roxora-efi-dtb"
}

# Armbian writes /etc/fstab while it partitions the image, after every other
# hook, and puts /tmp on a tmpfs. Ubuntu keeps /tmp on the root filesystem.
function pre_umount_final_image__roxora_tmp_on_disk() {
	: "${MOUNT:?MOUNT is not set}"
	display_alert "Roxora" "keeping /tmp on the root filesystem" "info"
	sed -i '\|^tmpfs[[:space:]]\+/tmp[[:space:]]|d' "${MOUNT}/etc/fstab"
}

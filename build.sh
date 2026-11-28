#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
# Copyright (c) 2026 Ga Hing Woo <gahing@gahingwoo.com>
#
# Build a Roxora image.
#
#   ./build.sh BOARD=radxa-rock-4d BRANCH=edge RELEASE=noble [FLAVOR=cli] [VERSION=2026.11.0] [ARGS...]
#
# FLAVOR is cli (the default), gnome-minimal or gnome, as listed in boards.conf.
#
# Clones armbian/build at the commit in armbian.ref into cache/armbian-build
# (once), copies userpatches/ into it, and runs its compile.sh with the roxora
# extension enabled. The edge kernel is built from the Linux release in
# edge-kernel.ref. Any other KEY=VALUE arguments are passed to compile.sh.
#
# The finished image is written to
# output/roxora-<board>-<release>-<branch>-<version>.img.xz with a .sha256 file;
# a desktop image has its flavor before the version (...-edge-gnome-<version>).
#
# Armbian's build needs root (it uses sudo) or Docker.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ARMBIAN_URL="https://github.com/armbian/build.git"
CHECKOUT="${ROOT}/cache/armbian-build"
OUTPUT="${ROOT}/output"

die() {
	echo "build.sh: $*" >&2
	exit 1
}

usage() {
	sed -n '5,20s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"
	exit "${1:-0}"
}

BOARD="${BOARD:-}"
BRANCH="${BRANCH:-}"
RELEASE="${RELEASE:-}"
FLAVOR="${FLAVOR:-cli}"
VERSION="${VERSION:-dev}"
extensions="roxora"
passthrough=()

for arg in "$@"; do
	case "${arg}" in
		-h | --help) usage 0 ;;
		BOARD=*) BOARD="${arg#*=}" ;;
		BRANCH=*) BRANCH="${arg#*=}" ;;
		RELEASE=*) RELEASE="${arg#*=}" ;;
		FLAVOR=*) FLAVOR="${arg#*=}" ;;
		VERSION=*) VERSION="${arg#*=}" ;;
		ENABLE_EXTENSIONS=* | EXT=*) extensions="${extensions},${arg#*=}" ;;
		ROXORA_EDGE_KERNEL=* | KERNELBRANCH=*) die "${arg%%=*} is fixed by Roxora (the edge kernel's Linux release is in edge-kernel.ref)" ;;
		BUILD_MINIMAL=* | BUILD_DESKTOP=*) die "${arg%%=*} is fixed by Roxora (a desktop image is FLAVOR=gnome-minimal or FLAVOR=gnome)" ;;
		*=*) passthrough+=("${arg}") ;;
		*) die "unknown argument '${arg}' (try --help)" ;;
	esac
done

[[ -n "${BOARD}" && -n "${BRANCH}" && -n "${RELEASE}" ]] || usage 1
[[ "${VERSION}" =~ ^[0-9A-Za-z.+~-]+$ ]] || die "VERSION '${VERSION}' has characters that do not belong in a file name"

# The combination must be listed in boards.conf.
if ! awk -v b="${BOARD}" -v br="${BRANCH}" -v r="${RELEASE}" -v f="${FLAVOR}" \
	'!/^[[:space:]]*(#|$)/ && $1 == b && $2 == br && $3 == r && $4 == f { found = 1 } END { exit !found }' \
	"${ROOT}/boards.conf"; then
	die "${BOARD} ${BRANCH} ${RELEASE} ${FLAVOR} is not listed in boards.conf"
fi

# A desktop root file system (several GiB with its seeded snaps) is built on
# disk; Armbian would otherwise build it in memory when the host has enough
# for a command line image.
flavor_args=()
suffix=""
if [[ "${FLAVOR}" != cli ]]; then
	flavor_args+=(FORCE_USE_RAMDISK=no)
	suffix="-${FLAVOR}"
fi

ref="$(tr -d '[:space:]' < "${ROOT}/armbian.ref")"
[[ "${ref}" =~ ^[0-9a-f]{40}$ ]] || die "armbian.ref does not hold a full commit SHA"
# The Linux stable release of the edge kernel: the one the kernel patches of
# armbian/build at armbian.ref apply to (docs/architecture.md).
edge_kernel="$(tr -d '[:space:]' < "${ROOT}/edge-kernel.ref")"
[[ "${edge_kernel}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "edge-kernel.ref does not hold a Linux stable release tag (vX.Y.Z)"

# Get armbian/build at the pinned commit, or check the one we already have.
if [[ ! -d "${CHECKOUT}/.git" ]]; then
	echo "build.sh: fetching armbian/build ${ref}"
	mkdir -p "${CHECKOUT}"
	git -C "${CHECKOUT}" init -q
	git -C "${CHECKOUT}" fetch -q --depth 1 "${ARMBIAN_URL}" "${ref}"
	git -C "${CHECKOUT}" -c advice.detachedHead=false checkout -q FETCH_HEAD
fi
head="$(git -C "${CHECKOUT}" rev-parse HEAD)"
if [[ "${head}" != "${ref}" ]]; then
	die "cache/armbian-build is at ${head}, armbian.ref wants ${ref}; remove cache/armbian-build and run again"
fi
if [[ -n "$(git -C "${CHECKOUT}" status --porcelain --untracked-files=normal)" ]]; then
	die "cache/armbian-build has local changes; remove cache/armbian-build and run again"
fi

# Roxora's userpatches replace whatever is in the checkout. Armbian ignores
# userpatches/ in git, so this does not make the checkout dirty.
rm -rf "${CHECKOUT}/userpatches"
cp -a "${ROOT}/userpatches" "${CHECKOUT}/userpatches"
cp "${ROOT}/boards.conf" "${CHECKOUT}/userpatches/roxora/boards.conf"

# An Ubuntu release that armbian/build does not define: its ARMBIAN column
# in userpatches/roxora/releases.conf names another release. For a build of
# such a release, the checkout gets
# - the release definition armbian/build reads from config/distributions/,
#   Roxora's userpatches/roxora/distributions/<release>;
# - the package lists of the Armbian release under the release's name
#   (config/cli/<release>, config/optional/architectures/*/_config/cli/<release>),
#   copied as they are: the image has the packages a build of the Armbian
#   release has.
# What is added is listed in .git/roxora-added and removed again before the
# next build; .git/info/exclude names it, so it is no local change of the
# checkout.
armbian_release="$(awk -v r="${RELEASE}" '!/^[[:space:]]*(#|$)/ && $1 == r { print $4 }' "${ROOT}/userpatches/roxora/releases.conf")"
[[ -n "${armbian_release}" ]] || die "${RELEASE} is not in userpatches/roxora/releases.conf"
added="${CHECKOUT}/.git/roxora-added"
if [[ -f "${added}" ]]; then
	while read -r path; do
		[[ "${path}" =~ ^config/[A-Za-z0-9._/-]+$ && "${path}" != *..* ]] || die "bad path '${path}' in ${added}"
		rm -rf "${CHECKOUT:?}/${path}"
	done < "${added}"
	rm -f "${added}"
fi
add_to_checkout() { # <source> <path in the checkout>
	cp -a "$1" "${CHECKOUT}/$2"
	echo "$2" >> "${added}"
	mkdir -p "${CHECKOUT}/.git/info"
	grep -qxF "/$2" "${CHECKOUT}/.git/info/exclude" 2> /dev/null || echo "/$2" >> "${CHECKOUT}/.git/info/exclude"
}
for def in "${ROOT}"/userpatches/roxora/distributions/*/; do
	[[ -d "${def}" ]] || continue
	def="$(basename "${def}")"
	if git -C "${CHECKOUT}" ls-files --error-unmatch "config/distributions/${def}" > /dev/null 2>&1; then
		die "armbian/build defines ${def} itself now; remove userpatches/roxora/distributions/${def} and set ARMBIAN to ${def} in releases.conf"
	fi
done
if [[ "${armbian_release}" != "${RELEASE}" ]]; then
	[[ -d "${ROOT}/userpatches/roxora/distributions/${RELEASE}" ]] ||
		die "${RELEASE} follows Armbian's ${armbian_release} (releases.conf), but userpatches/roxora/distributions/${RELEASE} is missing"
	add_to_checkout "${ROOT}/userpatches/roxora/distributions/${RELEASE}" "config/distributions/${RELEASE}"
	mapfile -t lists < <(git -C "${CHECKOUT}" ls-tree -r --name-only HEAD config | awk -F/ -v a="${armbian_release}" '
		{ for (i = 1; i < NF; i++) if ($i == "cli" && $(i + 1) == a) { p = $1; for (j = 2; j <= i + 1; j++) p = p "/" $j; print p } }' | sort -u)
	[[ ${#lists[@]} -gt 0 ]] || die "armbian/build has no package lists for ${armbian_release}"
	for path in "${lists[@]}"; do
		add_to_checkout "${CHECKOUT}/${path}" "${path%/*}/${RELEASE}"
	done
	echo "build.sh: Ubuntu ${RELEASE} is not defined by armbian/build; Roxora's definition, the package lists and hardware packages of Armbian's ${armbian_release}:"
	sed 's/^/build.sh:   /' "${added}"
elif [[ -d "${ROOT}/userpatches/roxora/distributions/${RELEASE}" ]]; then
	die "userpatches/roxora/distributions/${RELEASE} is there, but releases.conf says Armbian defines ${RELEASE}"
fi

stamp="$(mktemp)"
trap 'rm -f "${stamp}"' EXIT

(
	cd "${CHECKOUT}"
	./compile.sh build \
		BOARD="${BOARD}" BRANCH="${BRANCH}" RELEASE="${RELEASE}" \
		BUILD_MINIMAL=yes BUILD_DESKTOP=no KERNEL_CONFIGURE=no \
		ENABLE_EXTENSIONS="${extensions}" ROXORA_VERSION="${VERSION}" \
		ROXORA_EDGE_KERNEL="${edge_kernel}" \
		ROXORA_FLAVOR="${FLAVOR}" COMPRESS_OUTPUTIMAGE=sha,xz EXPERT=yes \
		"${flavor_args[@]}" \
		"${passthrough[@]}"
)

# Pick up the image this run produced and give it Roxora's name.
built="$(find "${CHECKOUT}/output/images" -maxdepth 1 -name '*.img.xz' -newer "${stamp}" -printf '%T@ %p\n' 2> /dev/null |
	sort -n | awk 'END { print $2 }')"
[[ -n "${built}" ]] || die "compile.sh finished but no new image is in cache/armbian-build/output/images"

name="roxora-${BOARD}-${RELEASE}-${BRANCH}${suffix}-${VERSION}.img.xz"
mkdir -p "${OUTPUT}"
cp -f "${built}" "${OUTPUT}/${name}"
(cd "${OUTPUT}" && sha256sum "${name}" > "${name}.sha256")

echo "build.sh: ${OUTPUT}/${name}"

#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
# Copyright (c) 2026 Ga Hing Woo <gahing@gahingwoo.com>
#
# Check edge-kernel.ref against armbian.ref:
# - it is a release tag of Linux's stable tree;
# - armbian/build at armbian.ref builds that Linux version (major.minor) for
#   the edge branch of the boards' family, so its kernel patches are for it.
# Whether the patches apply to that release is shown by the image builds
# (they fail when one does not). The newest stable release of the same
# version is printed as a notice, to tell when there is one to move to.
#
# Run from the repository root: .github/scripts/check-edge-kernel.sh

set -euo pipefail

STABLE="https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git"
FAMILY_INC="config/sources/families/include/rockchip64_common.inc"

ref="$(tr -d '[:space:]' < armbian.ref)"
tag="$(tr -d '[:space:]' < edge-kernel.ref)"
[[ "${ref}" =~ ^[0-9a-f]{40}$ ]] || {
	echo "armbian.ref does not hold a full commit SHA" >&2
	exit 1
}
[[ "${tag}" =~ ^v([0-9]+\.[0-9]+)\.[0-9]+$ ]] || {
	echo "edge-kernel.ref: '${tag}' is not a Linux stable release tag (vX.Y.Z)" >&2
	exit 1
}
version="${BASH_REMATCH[1]}"

tags="$(git ls-remote --tags --refs "${STABLE}" "refs/tags/v${version}.*")"
grep -q "refs/tags/${tag}\$" <<< "${tags}" || {
	echo "edge-kernel.ref: ${tag} is not a tag of ${STABLE}" >&2
	exit 1
}
echo "edge-kernel.ref: ${tag} is a tag of Linux's stable tree"

inc="$(curl -fsSL --retry 3 "https://raw.githubusercontent.com/armbian/build/${ref}/${FAMILY_INC}")"
armbian="$(awk '/^[[:space:]]*edge\)/ { e = 1 } e && /KERNEL_MAJOR_MINOR=/ { gsub(/.*KERNEL_MAJOR_MINOR="|".*/, ""); print; exit }' <<< "${inc}")"
[[ -n "${armbian}" ]] || {
	echo "no KERNEL_MAJOR_MINOR for edge in ${FAMILY_INC} at ${ref}; check how armbian/build sets the edge kernel" >&2
	exit 1
}
if [[ "${armbian}" != "${version}" ]]; then
	echo "edge-kernel.ref names ${tag}, but armbian/build ${ref:0:12} builds Linux ${armbian} for edge; set the ${armbian} release its patches are for" >&2
	exit 1
fi
echo "armbian/build ${ref:0:12} builds Linux ${armbian} for edge, as edge-kernel.ref"

newest="$(sed -n 's|.*refs/tags/||p' <<< "${tags}" | sort -V | tail -1)"
if [[ "${newest}" != "${tag}" ]]; then
	echo "::notice::Linux ${newest} is out; the edge kernel is ${tag}. Moving to it goes with an armbian.ref whose patches are for it (docs/architecture.md)."
fi

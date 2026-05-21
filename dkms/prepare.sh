#!/bin/bash
# DKMS PRE_BUILD for bc250-amdgpu.
#
# Stages the target kernel's drivers/gpu/drm/amd/ subtree into the DKMS build
# directory and applies the BC-250 40 CU patch to gfx_v10_0.c. The full amd/
# tree is needed because amdgpu's Kbuild references sibling directories
# (display, pm, include) via relative paths.
#
# Invoked by DKMS as: PRE_BUILD="prepare.sh ${kernelver} ${kernel_source_dir}"
set -euo pipefail

KVER="${1:-}"
KSRC="${2:-}"

if [[ -z "${KVER}" || -z "${KSRC}" ]]; then
    echo "[bc250-amdgpu] usage: prepare.sh <kernelver> <kernel_source_dir>" >&2
    exit 1
fi

HERE="$(cd "$(dirname "$0")" && pwd)"
PATCH="${HERE}/patch/bc250-40cu-amdgpu.patch"

if [[ ! -f "${PATCH}" ]]; then
    echo "[bc250-amdgpu] patch not found: ${PATCH}" >&2
    exit 1
fi

if [[ ! -d "${KSRC}/drivers/gpu/drm/amd/amdgpu" ]]; then
    echo "[bc250-amdgpu] amd source not found under ${KSRC}/drivers/gpu/drm/amd/" >&2
    echo "[bc250-amdgpu] make sure matching kernel headers (linux-cachyos-headers / linux-headers-${KVER}) are installed" >&2
    exit 1
fi

# Clean any prior staging
rm -rf "${HERE}/amd"

echo "[bc250-amdgpu] staging amd/ from ${KSRC}/drivers/gpu/drm/amd/ ..."
# Always do a full recursive copy. Hardlinks (cp -al) are unsafe here because
# when KSRC is itself a symlink into another tree (e.g. an extracted kernel
# tarball staged into the headers dir), patch -p6 will modify the original
# tarball file via the hardlink, which then poisons subsequent runs with
# "Reversed patch detected".
cp -r --dereference "${KSRC}/drivers/gpu/drm/amd" "${HERE}/amd"

# Patch paths in bc250-40cu-amdgpu.patch are `a/drivers/gpu/drm/amd/amdgpu/gfx_v10_0.c`.
# From inside `amdgpu/`, that's 6 leading components to strip.
echo "[bc250-amdgpu] applying ${PATCH} ..."
(
    cd "${HERE}/amd/amdgpu"
    patch -p6 --batch < "${PATCH}"
)

if ! grep -q 'bc250_cc_write_mode' "${HERE}/amd/amdgpu/gfx_v10_0.c"; then
    echo "[bc250-amdgpu] patch applied but bc250_cc_write_mode symbol not found in staged source" >&2
    exit 1
fi

echo "[bc250-amdgpu] sources prepared for kernel ${KVER}"

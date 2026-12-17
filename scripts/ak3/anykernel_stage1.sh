### AnyKernel3 Ramdisk Mod Script
## STAGE 1 - kernel only: identical flow to the KyroKernel zip that already works on this phone
## (split_boot + flash_boot on boot), only the Image is the new 5.15.178 build.

### AnyKernel setup
properties() { '
kernel.string=M5A 5.15.178 GKI - STAGE 1 (kernel only)
do.devicecheck=0
do.modules=0
do.systemless=0
do.cleanup=1
do.cleanuponabort=0
device.name1=
device.name2=
supported.versions=
supported.patchlevels=
supported.vendorpatchlevels=
'; }

BLOCK=boot
IS_SLOT_DEVICE=1
RAMDISK_COMPRESSION=auto
PATCH_VBMETA_FLAG=auto

. tools/ak3-core.sh

split_boot
ui_print "- $(strings "${AKHOME}"/Image 2>/dev/null | grep -E -m1 'Linux version.*#' | awk '{print $3}')"
flash_boot

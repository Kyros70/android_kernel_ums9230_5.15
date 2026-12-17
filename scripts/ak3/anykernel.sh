### AnyKernel3 Ramdisk Mod Script
## FreeYond M5A (UMS9230 / 1H10) - Linux 5.15.178 GKI + Unisoc vendor modules
## Flashes ACTIVE SLOT ONLY: boot (kernel swap, ROM ramdisk kept), vendor_boot (DTB + modules), dtbo, vendor_dlkm.
## vbmeta is NOT touched (verification must already be disabled).
## Adapted from Seuj09/android_kernel_ums9230_5.15 scripts/pack_anykernel3.sh without the AVB footer parts.

properties() { '
kernel.string=M5A 5.15.178 GKI
do.devicecheck=0
do.modules=0
do.systemless=0
do.cleanup=1
do.cleanuponabort=0
device.name1=M5A
device.name2=ums9230
supported.versions=
supported.patchlevels=
'; }

BLOCK=boot;
IS_SLOT_DEVICE=1;
RAMDISK_COMPRESSION=auto;
PATCH_VBMETA_FLAG=0;
NO_VBMETA_PARTITION_PATCH=1;

. tools/ak3-core.sh;
. "$AKHOME/m5a-lib.sh";

ui_print " ";
ui_print "==============================================";
ui_print " FreeYond M5A - Linux 5.15 GKI";
ui_print " Target active slot: ${SLOT:-single}";
ui_print " vbmeta and the inactive slot are NOT touched";

ui_print "==============================================";

find_part_block() {
  local name="$1" p;
  for p in \
    "/dev/block/by-name/${name}${SLOT}" \
    "/dev/block/bootdevice/by-name/${name}${SLOT}" \
    "/dev/block/mapper/${name}${SLOT}" \
    "/dev/block/by-name/${name}" \
    "/dev/block/bootdevice/by-name/${name}" \
    "/dev/block/mapper/${name}"; do
    if [ -e "$p" ]; then
      echo "$p";
      return 0;
    fi;
  done;
  return 1;
}

write_block_img() {
  local img="$1" blk="$2" label="$3" isro imgsz blksz dd_err;
  imgsz=$(wc -c < "$img");
  blksz=$(blockdev --getsize64 "$blk" 2>/dev/null || wc -c < "$blk");
  if [ "$imgsz" -gt "$blksz" ]; then
    abort "$label image ($imgsz B) exceeds partition ($blksz B)!";
  fi;
  isro=$(blockdev --getro "$blk" 2>/dev/null || echo 0);
  blockdev --setrw /dev/block/by-name/super 2>/dev/null || true;
  blockdev --setrw /dev/block/bootdevice/by-name/super 2>/dev/null || true;
  blockdev --setrw "$blk" 2>/dev/null || true;
  dd_err=$(dd if="$img" of="$blk" bs=4096 2>&1) || abort "Failed writing $label to $blk: $dd_err";
  sync;
  [ "$isro" = "1" ] && blockdev --setro "$blk" 2>/dev/null || true;
}

chmod 755 "$BIN/ak3_avbfooter" 2>/dev/null || true;

# bisect switches (files inside the zip): stage = 2 (+vendor_boot) | 3 (+dtbo) | 4 (+vendor_dlkm), footer = magiskboot | stamp
STAGE=$(cat "$AKHOME/stage" 2>/dev/null || echo 4);
FOOTER=$(cat "$AKHOME/footer" 2>/dev/null || echo magiskboot);
ui_print " Stage: $STAGE  footer mode: $FOOTER";

export M5A_KERNEL="$AKHOME/Image" M5A_DTB="$AKHOME/m5a_dtb.img" M5A_MODDIR="$AKHOME/m5a_modules/vendor_boot";

if [ "$STAGE" -ge 4 ]; then
# ============================================================================
# [0/4] Pre-flight vendor_dlkm${SLOT} (ensure RW mapping + 4KB write probe)
# ============================================================================
VD_IMG_SZ=$(wc -c < "$AKHOME/vendor_dlkm.img");
VD_REPLACE=0;
probe_block_rw() {
  local b="$1" err;
  blockdev --setrw /dev/block/by-name/super 2>/dev/null || true;
  blockdev --setrw /dev/block/bootdevice/by-name/super 2>/dev/null || true;
  blockdev --setrw "$b" 2>/dev/null || true;
  dd if="$b" of="$AKHOME/_vd_probe" bs=4096 count=1 2>/dev/null || return 1;
  [ -s "$AKHOME/_vd_probe" ] || return 1;
  err=$(dd if="$AKHOME/_vd_probe" of="$b" bs=4096 count=1 conv=notrunc 2>&1) || {
    rm -f "$AKHOME/_vd_probe";
    ui_print "  -> Write probe on $b failed: $err";
    return 1;
  };
  rm -f "$AKHOME/_vd_probe";
  return 0;
}

umount /vendor_dlkm 2>/dev/null || true;
[ -x "$BIN/httools_static" ] && "$BIN/httools_static" umount vendor_dlkm 2>/dev/null || true;
blockdev --setrw /dev/block/by-name/super 2>/dev/null || true;
blockdev --setrw /dev/block/bootdevice/by-name/super 2>/dev/null || true;
VD_BLK=$(find_part_block vendor_dlkm || true);
VD_BLK_SZ=0;
[ -n "$VD_BLK" ] && VD_BLK_SZ=$(blockdev --getsize64 "$VD_BLK" 2>/dev/null || echo 0);

# 1. Always unmap -> resize (if needed) -> map RW via lptools_static BEFORE touching boot!
#    (Stock XOS 13 OrangeFox maps vendor_dlkm with DM_READONLY_FLAG so blockdev --setrw
#    alone lets open() pass but rejects actual dd writes!)
if [ -x "$BIN/lptools_static" ]; then
  [ -e /dev/block/mapper/vendor_dlkm-verity ] && "$BIN/lptools_static" unmap vendor_dlkm-verity 2>/dev/null || true;
  if "$BIN/lptools_static" unmap "vendor_dlkm${SLOT}" 2>/dev/null || [ -z "$VD_BLK" ]; then
    if [ "$VD_IMG_SZ" -gt "$VD_BLK_SZ" ]; then
      ui_print "  -> Resizing logical vendor_dlkm${SLOT} ($VD_BLK_SZ -> $VD_IMG_SZ)...";
      "$BIN/lptools_static" unlimited-group 2>/dev/null || true;
      "$BIN/lptools_static" resize "vendor_dlkm${SLOT}" "$VD_IMG_SZ" 2>/dev/null || true;
    fi;
    ui_print "  -> Mapping vendor_dlkm${SLOT} RW via lptools...";
    "$BIN/lptools_static" map "vendor_dlkm${SLOT}" 2>/dev/null || true;
    VD_BLK=$(find_part_block vendor_dlkm || true);
  fi;
fi;

# 2. Verify size + actual REQ_OP_WRITE via idempotent 4KB read/write-back probe
VD_RW_OK=0;
if [ -n "$VD_BLK" ]; then
  VD_BLK_SZ=$(blockdev --getsize64 "$VD_BLK" 2>/dev/null || echo 0);
  if [ "$VD_IMG_SZ" -le "$VD_BLK_SZ" ] && probe_block_rw "$VD_BLK"; then
    VD_RW_OK=1;
  fi;
fi;

# 3. Fallback (LP_PARTITION_ATTR_READONLY persisted / busy or undersized super partition):
#    Allocate a fresh RW logical partition vendor_dlkm_ak3 in super now, probe it,
#    and atomically replace vendor_dlkm${SLOT} ONLY in [4/4] after writing vendor_dlkm.img!
if [ "$VD_RW_OK" = "0" ] && [ -x "$BIN/lptools_static" ]; then
  ui_print "  -> Falling back to fresh RW super partition (vendor_dlkm_ak3)...";
  "$BIN/lptools_static" remove vendor_dlkm_ak3 2>/dev/null || true;
  "$BIN/lptools_static" clear-cow 2>/dev/null || true;
  "$BIN/lptools_static" unlimited-group 2>/dev/null || true;
  if "$BIN/lptools_static" create vendor_dlkm_ak3 "$VD_IMG_SZ"; then
    "$BIN/lptools_static" unmap vendor_dlkm_ak3 2>/dev/null || true;
    if "$BIN/lptools_static" map vendor_dlkm_ak3; then
      VD_BLK="/dev/block/mapper/vendor_dlkm_ak3";
      if [ -e "$VD_BLK" ] && probe_block_rw "$VD_BLK"; then
        VD_RW_OK=1;
        VD_REPLACE=1;
        ui_print "  -> Fresh RW vendor_dlkm_ak3 ready ($VD_IMG_SZ bytes)!";
      fi;
    fi;
  fi;
fi;

if [ "$VD_RW_OK" = "0" ]; then
  [ -x "$BIN/lptools_static" ] && "$BIN/lptools_static" remove vendor_dlkm_ak3 2>/dev/null || true;
  abort "vendor_dlkm${SLOT} is not writable (blk=${VD_BLK:-none}, sz=${VD_BLK_SZ:-0}, need=${VD_IMG_SZ})! Nothing was modified — flash vendor_dlkm.img via fastbootd or reboot recovery.";
fi;
fi;

# ============================================================================
# [1/4] boot${SLOT}: swap ONLY the kernel Image (keep the ROM's ramdisk: stock / GSI / Magisk)
# ============================================================================
ui_print " ";
ui_print "[1/4] Patching boot${SLOT} (kernel only)...";
BOOT_BLK=$(find_part_block boot) || abort "boot${SLOT} block device not found!";
ui_print "  -> $BOOT_BLK";
dd if="$BOOT_BLK" of="$AKHOME/boot_orig.img" bs=1048576 || abort "Failed dumping boot${SLOT}!";
m5a_patch_boot "$AKHOME/boot_orig.img" "$AKHOME/boot_new.img" || abort "Failed patching boot${SLOT} (code $?)! Nothing written to boot.";
BOOT_SZ=$(blockdev --getsize64 "$BOOT_BLK" 2>/dev/null || wc -c < "$BOOT_BLK");
if [ "$FOOTER" = "stamp" ]; then ash "$BIN/ak3_avbfooter" "$AKHOME/boot_new.img" boot "$BOOT_SZ" || abort "AVB footer failed on boot${SLOT}! Nothing written to boot."; fi;
write_block_img "$AKHOME/boot_new.img" "$BOOT_BLK" "boot${SLOT}";
rm -f "$AKHOME/boot_orig.img" "$AKHOME/boot_new.img";
ui_print "  -> boot${SLOT} flashed!";

if [ "$STAGE" -ge 2 ]; then
# ============================================================================
# [2/4] vendor_boot${SLOT}: new DTB, 5.15 first-stage modules, fstab avb stripped
# ============================================================================
ui_print " ";
ui_print "[2/4] Patching vendor_boot${SLOT} (DTB + modules)...";
VBOOT_BLK=$(find_part_block vendor_boot) || abort "vendor_boot${SLOT} block device not found!";
ui_print "  -> $VBOOT_BLK";
dd if="$VBOOT_BLK" of="$AKHOME/vb_orig.img" bs=1048576 || abort "Failed dumping vendor_boot${SLOT}!";
m5a_patch_vendor_boot "$AKHOME/vb_orig.img" "$AKHOME/vb_new.img" || abort "Failed patching vendor_boot${SLOT} (code $?)! Nothing written to vendor_boot.";
VBOOT_SZ=$(blockdev --getsize64 "$VBOOT_BLK" 2>/dev/null || wc -c < "$VBOOT_BLK");
if [ "$FOOTER" = "stamp" ]; then ash "$BIN/ak3_avbfooter" "$AKHOME/vb_new.img" vendor_boot "$VBOOT_SZ" || abort "AVB footer failed on vendor_boot${SLOT}! Nothing written to vendor_boot."; fi;
write_block_img "$AKHOME/vb_new.img" "$VBOOT_BLK" "vendor_boot${SLOT}";
rm -f "$AKHOME/vb_orig.img" "$AKHOME/vb_new.img";
ui_print "  -> vendor_boot${SLOT} flashed ($M5A_PATCHED ramdisk(s) updated)!";
fi;

if [ "$STAGE" -ge 3 ]; then
# ============================================================================
# [3/4] dtbo${SLOT}: M5A board table (ids 0x1900,0x1100,0x4900,0x4100,0x6100,0x1100; lk boots index 1)
# ============================================================================
ui_print " ";
ui_print "[3/4] Flashing dtbo${SLOT}...";
DTBO_BLK=$(find_part_block dtbo) || abort "dtbo${SLOT} block device not found!";
write_block_img "$AKHOME/dtbo.img" "$DTBO_BLK" "dtbo${SLOT}";
ui_print "  -> dtbo${SLOT} flashed!";
fi;

if [ "$STAGE" -ge 4 ]; then
# ============================================================================
# [4/4] vendor_dlkm${SLOT}: Flash EROFS 5.15 modules image
# ============================================================================
ui_print " ";
ui_print "[4/4] Flashing vendor_dlkm${SLOT} (EROFS 5.15 modules)...";
if [ "$VD_REPLACE" = "1" ]; then
  write_block_img "$AKHOME/vendor_dlkm.img" "$VD_BLK" "vendor_dlkm_ak3";
  "$BIN/lptools_static" replace vendor_dlkm_ak3 "vendor_dlkm${SLOT}" || abort "Failed replacing vendor_dlkm${SLOT} in super!";
  ui_print "  -> vendor_dlkm${SLOT} replaced & flashed cleanly in super!";
elif [ -n "$VD_BLK" ]; then
  write_block_img "$AKHOME/vendor_dlkm.img" "$VD_BLK" "vendor_dlkm${SLOT}";
  ui_print "  -> vendor_dlkm${SLOT} flashed cleanly!";
else
  ui_print "  !! WARNING: vendor_dlkm${SLOT} block device not mapped in this recovery.";
  ui_print "  !! Flash vendor_dlkm.img via fastbootd: fastboot flash vendor_dlkm${SLOT} vendor_dlkm.img";
fi;
fi;

ui_print " ";
ui_print "==============================================";
ui_print " M5A 5.15 flash COMPLETE (slot ${SLOT:-single})!";
ui_print " Reboot to System. If it does not boot, reflash your stock images.";
ui_print "==============================================";

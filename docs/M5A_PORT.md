# FreeYond M5A on 5.15 (UMS9230, Android 13 stock vendor)

Base: Seuj09/android_kernel_ums9230_5.15, branch x6525-5.15 at db6708f (last commit before the PulseCore
tweaks) + abf8cd1's fuel-gauge fallback. Same approach as the X6525 port: Realme 5.15.178 GKI + patches that
let a stock 5.4-era vendor run on 5.15 (ION -> dma_heap bridge, GSP DRM ioctl ABI, Wi-Fi INI fallback,
camera ABI, VPU cache sync).

## What is M5A-specific
- `arch/arm64/boot/dts/sprd/ums9230-m5a-overlay.dts`: board data converted from the stock 5.4 dtbo entry 1
  of the M5A firmware (panels incl. icnl9916 huayin_new/hlt/lide, chipone_tddi + focaltech touch,
  chipone fingerprint, bq2560x + eta6937 chargers, flash, 5 camera sensor nodes, thermal, audio PA, keys,
  pin muxes, reserved-memory incl. widevine@df400000). SoC-generic 5.15 parts (WCN, dmabuf heaps, agdsp,
  type-C, audiodsp-mem 0x89000000) follow the X6525 overlay. Board id 0x1100, hardware ums9230_1h10.
- `arch/arm64/configs/sprd_gki_m5a.fragment`: X6525 fragment with BQ2560X + ETA6937 instead of AW32257.
- `scripts/build_m5a_515.sh`: X6525 build script without the omnivision/silead/goodix modules; camera
  sources come from Kyros70/android_kernel_ums9230 (identical to the X6525 ones); DTBO table uses the
  stock M5A ids (0x1900,0x1100,0x4900,0x4100,0x6100,0x1100; lk boots index 1).
- `prebuilt/a35-5.15/`: icnl9916-tddi.ko (touch) and chipone_fp.ko (fingerprint) from INOI A35's 5.15
  vendor_dlkm. No 5.15 source exists. The build rewrites their vermagic and logs CRC mismatches to
  `dist/logs/prebuilt_modules_check.txt`.

## Verified offline
- Overlay compiles and merges (fdtoverlay) onto this tree's base DTB and onto INOI A35's own base DTB.
- Memory map matches the stock 5.4 DT except audiodsp-mem (overridden) and cma_share (not in 5.15).
- No node that is enabled on stock is disabled in the merge (battery / charger-manager fixed).
- DTBO table and the changed CI gate checks pass against a locally built table.

## Not verified (needs CI and a device)
- The kernel + module build itself.
- Prebuilt touch/fingerprint module CRCs against the new kernel (see the CRC log).
- Camera sensor nodes, charger and flash behaviour; first boot.

## Images
`scripts/pack_m5a_images.py` (run by the workflow) builds `images/`: boot_a.img (stock M5A boot.img, kernel replaced),
vendor_boot_a.img (stock vendor_boot, /lib/modules and the DTB replaced), dtbo_a.img, vendor_dlkm_a.img, plus
FLASH.txt and SHA256SUMS.txt. Stock inputs come from Kyros70/temp (branch m5a dump/boot.img, release m5a-dump-1).

## AnyKernel3 zip (TWRP)
`scripts/pack_m5a_anykernel3.py` builds `M5A-5.15.178-AK3-runN.zip` from dist/ and osm0sis/AnyKernel3. On the device, for the
ACTIVE slot only: boot (only the kernel is swapped, the ROM ramdisk stays), vendor_boot (new DTB + lib/modules, avb stripped
from fstabs, panic=5), dtbo, and vendor_dlkm (lptools preflight/resize/replace from Seuj's flow). vbmeta is never touched, so
verification must already be disabled. The patch functions (`scripts/ak3/m5a-lib.sh`) were tested with magiskboot against the
stock M5A boot/vendor_boot: kernel swapped, ramdisk identical, 148 modules injected, fstab avb removed.

## Image sizes and AVB footers (important)
The Unisoc bootloader sizes boot / vendor_boot / dtbo from the AVB footer at the END of the partition, even with vbmeta
verification disabled. Stock M5A boot has original_image_size=39723008; writing a bigger kernel over it without a fresh footer
makes the bootloader load a truncated kernel -> instant bootloop with no pstore entry. Every boot/vendor_boot/dtbo we produce is
therefore padded to the exact partition size (64 MiB / 100 MiB / 8 MiB) and stamped with `scripts/ak3/ak3_avbfooter`
(Seuj09's POSIX stamper: unsigned SHA-256 hash descriptor + AVBf footer). vendor_boot cmdline gets `panic=5 ignore_loglevel`
so console-ramoops records the whole boot log.

## Bisecting a bootloop (staged zips)
The workflow builds one zip per stage. Flash them in order, each from recovery, and stop at the first one that loops:
- S1 kernel only: the same split_boot/flash_boot flow as the KyroKernel zip (AnyKernel3 zeroes the partition and magiskboot
  rewrites the AVB footer, keeping the signed stock vbmeta block). Everything else stays stock.
- S2 adds vendor_boot (new DTB + modules, cmdline panic=5 ignore_loglevel), S3 adds dtbo, S4 adds vendor_dlkm.
- footer mode: default `magiskboot` (proven for boot); `stamp` uses ak3_avbfooter's unsigned footers.
After a failed boot go back to recovery and save /sys/fs/pstore (dmesg-ramoops-*, console-ramoops-*).

## DTBO layout (probable cause of the instant bootloop)
Stock M5A dtbo: 6 entries, table id == the blob's sprd,board_id, and every blob has its OWN sprd,sc-id
("1h10 go", "1h10 1000", "4h10 go", "4h10 1000", "6h10 1000", "7h10 1000"); ids 0x1100 appear twice (entries 1 and 5), so LK
must tell them apart by sc-id. mkdtboimg with N copies of one blob (what the build script did, and what the 21-entry X6525
table does) gives six entries that all claim 0x1100 / "1h10 1000" under different table ids.
`scripts/dtbo_tools.py` keeps the stock table and replaces only entry 1; `scripts/make_m5a_dtbo.py` does that for any overlay.
Verified: replacing entry 1 with its own stock blob reproduces the stock dtbo byte for byte.

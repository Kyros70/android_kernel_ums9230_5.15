# m5a-lib.sh - pure functions used by anykernel.sh (no block-device access, so they can be unit-tested
# with any magiskboot). Caller provides ui_print/abort. Environment:
#   M5A_KERNEL  raw 5.15 Image          M5A_DTB     wrapped DTB (mkdtboimg table) for vendor_boot
#   M5A_MODDIR  dir with lib/modules payload (.ko + modules.* metadata)

# AnyKernel3 ships magiskboot in $BIN; use it when it is not already on PATH
if [ -n "$BIN" ] && [ -x "$BIN/magiskboot" ]; then magiskboot() { "$BIN/magiskboot" "$@"; }; fi

# m5a_patch_boot <in boot.img> <out boot.img> : swap ONLY the kernel, keep the ROM's ramdisk/header
m5a_patch_boot() {
  local in="$1" out="$2" w rc
  w="$(mktemp -d 2>/dev/null)" || { w="${TMPDIR:-/tmp}/m5a_boot.$$"; mkdir -p "$w"; }
  cp -f "$in" "$w/boot.img" || return 1
  ( cd "$w" || exit 1
    magiskboot unpack -n -h boot.img; rc=$?
    case $rc in 0|2) ;; *) exit 11;; esac
    [ -f kernel ] || exit 12
    cp -f "$M5A_KERNEL" kernel || exit 13
    magiskboot repack -n boot.img new-boot.img || exit 14 ) || { rc=$?; rm -rf "$w"; return $rc; }
  cp -f "$w/new-boot.img" "$out"; rc=$?; rm -rf "$w"; return $rc
}

# m5a_patch_cpio_file <cpio or compressed cpio> : replace lib/modules and strip avb from fstabs in place.
# echoes nothing; returns 0 and sets M5A_PATCHED=1 when the archive had lib/modules and was updated.
m5a_patch_cpio_file() {
  local cpio_f="$1" bname raw_f comp dec_out m6 has_lm=0 touched=0 fst_tmp ent fpath mf fcnt=0
  bname="$(basename "$cpio_f")"; fst_tmp="$(dirname "$cpio_f")/fst_tmp"
  m6="$(dd if="$cpio_f" bs=6 count=1 2>/dev/null || true)"
  comp=""; raw_f="$cpio_f"
  if [ "$m6" != "070701" ]; then
    raw_f="${cpio_f}.raw"
    dec_out="$(magiskboot decompress "$cpio_f" "$raw_f" 2>&1)" || { rm -f "$raw_f"; return 0; }
    comp="$(printf '%s\n' "$dec_out" | sed -n 's;.*Detected format:[[:space:]]*\[\{0,1\}\([^][:space:]]*\).*;\1;p' | head -n1)"
    m6="$(dd if="$raw_f" bs=6 count=1 2>/dev/null || true)"
    if [ "$m6" != "070701" ]; then rm -f "$raw_f"; return 0; fi
    [ -n "$comp" ] || { ui_print "  !! cannot parse compression of $bname: $dec_out"; return 1; }
  fi
  magiskboot cpio "$raw_f" "exists lib/modules" 2>/dev/null && has_lm=1
  ui_print "  -> ramdisk $bname (fmt=${comp:-raw}, lib/modules=$has_lm)"
  rm -rf "$fst_tmp"; mkdir -p "$fst_tmp"; set --
  if [ "$has_lm" = "1" ]; then
    set -- "$@" "rm -r lib/modules" "mkdir 0755 lib/modules"
    for mf in "$M5A_MODDIR"/*; do
      [ -f "$mf" ] && set -- "$@" "add 0644 lib/modules/$(basename "$mf") $mf"
    done
    touched=1
  fi
  for ent in $(magiskboot cpio "$raw_f" "ls first_stage_ramdisk" 2>/dev/null | awk '{print $NF}'); do
    case "$ent" in *fstab.*)
      case "$ent" in first_stage_ramdisk/*) fpath="$ent" ;; *) fpath="first_stage_ramdisk/$ent" ;; esac
      fcnt=$((fcnt + 1))
      if magiskboot cpio "$raw_f" "extract $fpath $fst_tmp/f_$fcnt" 2>/dev/null; then
        sed -i -e 's/,avb_keys=[^,[:space:]]*//g' -e 's/,avb=[^,[:space:]]*//g' \
               -e 's/,avb\([,[:space:]]\|$\)/\1/g' -e 's/avb=[^,[:space:]]*,//g' -e 's/avb_keys=[^,[:space:]]*,//g' "$fst_tmp/f_$fcnt"
        set -- "$@" "add 0644 $fpath $fst_tmp/f_$fcnt"; touched=1
      fi;;
    esac
  done
  if [ "$touched" = "1" ]; then
    magiskboot cpio "$raw_f" "$@" || { ui_print "  !! cpio patch failed on $bname"; return 1; }
    [ -n "$comp" ] && { magiskboot compress="$comp" "$raw_f" "$cpio_f" || return 1; }
    [ "$has_lm" = "1" ] && M5A_PATCHED=$((M5A_PATCHED + 1))
  fi
  rm -rf "$fst_tmp"; [ "$raw_f" != "$cpio_f" ] && rm -f "$raw_f"
  return 0
}

# m5a_patch_vendor_boot <in> <out> : new DTB, new /lib/modules, fstab avb stripped, panic=5 ignore_loglevel on the cmdline
# (ignore_loglevel makes console-ramoops record the whole boot log, not just emergencies).
m5a_patch_vendor_boot() {
  local in="$1" out="$2" w rc c
  w="$(mktemp -d 2>/dev/null)" || { w="${TMPDIR:-/tmp}/m5a_vb.$$"; mkdir -p "$w"; }
  cp -f "$in" "$w/vendor_boot.img" || return 1
  M5A_PATCHED=0
  cd "$w" || return 1
  magiskboot unpack -n -h vendor_boot.img; rc=$?
  case $rc in 0|3) ;; *) cd - >/dev/null; rm -rf "$w"; return 31;; esac
  cp -f "$M5A_DTB" dtb || { cd - >/dev/null; rm -rf "$w"; return 32; }
  if [ -f header ]; then
    grep -q 'cmdline=.*panic=' header || sed -i 's|^cmdline=\(.*\)|cmdline=\1 panic=5|' header
    grep -q 'cmdline=.*ignore_loglevel' header || sed -i 's|^cmdline=\(.*\)|cmdline=\1 ignore_loglevel|' header
  fi
  if [ -d vendor_ramdisk ]; then
    for c in vendor_ramdisk/*; do [ -f "$c" ] && m5a_patch_cpio_file "$w/$c"; done
  elif [ -f ramdisk.cpio ]; then m5a_patch_cpio_file "$w/ramdisk.cpio"
  fi
  if [ "$M5A_PATCHED" -eq 0 ]; then cd - >/dev/null; rm -rf "$w"; return 33; fi
  magiskboot repack -n vendor_boot.img new-vendor_boot.img || { cd - >/dev/null; rm -rf "$w"; return 34; }
  cd - >/dev/null; cp -f "$w/new-vendor_boot.img" "$out"; rc=$?; rm -rf "$w"; return $rc
}

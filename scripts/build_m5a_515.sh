#!/usr/bin/env bash
set -euo pipefail

# FreeYond M5A (UMS9230 / 1H10 board, Android 13 stock vendor) - Linux 5.15.178 GKI + Vendor Modules Builder
# Derived from Seuj09/android_kernel_ums9230_5.15 scripts/build_m5a_515.sh (m5a-5.15 branch)
# Expected workspace layout:
#   $ROOT_DIR/common   -> Kyros70/android_kernel_ums9230_5.15 (branch m5a-5.15)
#   $ROOT_DIR/modules  -> symlink or copy of companion repo's bsp/modules
#   $CLANG_DIR         -> AOSP clang-r450784e directory

ROOT_DIR="${ROOT_DIR:-$(cd "$(dirname "$0")/../.." && pwd)}"
KERNEL_DIR="${KERNEL_DIR:-$ROOT_DIR/common}"
MODULES_DIR="${MODULES_DIR:-$ROOT_DIR/modules}"
OUT_DIR="${OUT_DIR:-$ROOT_DIR/out}"
DIST_DIR="${DIST_DIR:-$ROOT_DIR/dist}"
CLANG_DIR="${CLANG_DIR:-$ROOT_DIR/clang}"
MKDTBOIMG="${MKDTBOIMG:-$ROOT_DIR/tools/mkdtboimg.py}"
LTO_MODE="${LTO_MODE:-thin}"
USE_CCACHE="${USE_CCACHE:-0}"
DTBO_ONLY="${DTBO_ONLY:-0}"
JOBS="${JOBS:-$(nproc)}"

export PATH="$CLANG_DIR/bin:$PATH"
export ARCH=arm64
export SUBARCH=arm64
export LLVM=1
export LLVM_IAS=1

# Unisoc 5.15 BSP environment variables required by in-tree DT & external Kbuilds
export BSP_KERNEL_VERSION="kernel5.15"
export BSP_BUILD_DT_OVERLAY="y"
export BSP_BUILD_ANDROID_OS="y"
export BSP_BUILD_FAMILY="qogirl6"
export BSP_MODULE_DISP_VERSION="ums9230"
export BSP_BOARD_NAME="ums9230_m5a"
export BSP_DTBO="ums9230-m5a-overlay"
export TARGET_BOARD_PLATFORM="ums9230"
export TARGET_BUILD_VARIANT="userdebug"
export MALI_PLATFORM_NAME="qogirl6"
export BSP_BOARD_CAMERA_MODULE_ISP_VERSION="isp2.6"
export BSP_BOARD_CAMERA_MODULE_ISP_ADAPT_VERSION="qogirl6"
export BSP_BOARD_CAMERA_MODULE_CPP_VERSION="lite_r6p0"
export BSP_BOARD_CAMERA_MODULE_CSI_VERSION="receiver_r3p1"
export BSP_BOARD_CAMERA_MODULE_DVFS="qogirl6"
export BSP_BOARD_CAMERA_MODULE_VSP_ADAPT_VERSION="qogirl6"
export BSP_KERNEL_BUILD_CONFIG="build.config.gki.aarch64.ums9230_"

if [ "$USE_CCACHE" = "1" ] && command -v ccache >/dev/null 2>&1; then
  CC_BIN="ccache clang"
  HOSTCC_BIN="ccache clang"
  HOSTCXX_BIN="ccache clang++"
else
  CC_BIN="clang"
  HOSTCC_BIN="clang"
  HOSTCXX_BIN="clang++"
fi

MAKE_FLAGS=(
  "O=$OUT_DIR"
  "ARCH=arm64"
  "LLVM=1"
  "LLVM_IAS=1"
  "CC=$CC_BIN"
  "LD=ld.lld"
  "AR=llvm-ar"
  "NM=llvm-nm"
  "OBJCOPY=llvm-objcopy"
  "OBJDUMP=llvm-objdump"
  "STRIP=llvm-strip"
  "HOSTCC=$HOSTCC_BIN"
  "HOSTCXX=$HOSTCXX_BIN"
  "KCFLAGS=-D__ANDROID_COMMON_KERNEL__"
  "DTC_FLAGS=-@"
)

mkdir -p "$OUT_DIR" "$DIST_DIR"/{boot,dtb,dtbo,vendor_dlkm,modules/all,modules/vendor_boot,modules/vendor_dlkm,logs}

# Wire built-in ReSukiSU (KernelSU) into drivers/kernelsu before config/build
if [ -d "$KERNEL_DIR/ReSukiSU/kernel" ]; then
  echo "=== [0/6] Wiring built-in ReSukiSU into drivers/kernelsu ==="
  ln -sfn ../ReSukiSU/kernel "$KERNEL_DIR/drivers/kernelsu"
  if ! grep -q 'kernelsu' "$KERNEL_DIR/drivers/Makefile"; then
    echo 'obj-$(CONFIG_KSU) += kernelsu/' >> "$KERNEL_DIR/drivers/Makefile"
  fi
  if ! grep -q 'drivers/kernelsu/Kconfig' "$KERNEL_DIR/drivers/Kconfig"; then
    sed -i '$i source "drivers/kernelsu/Kconfig"' "$KERNEL_DIR/drivers/Kconfig"
  fi
fi

echo "=== [1/6] Configuring kernel (gki_defconfig + sprd_gki_m5a.fragment, LTO=$LTO_MODE, CCACHE=$USE_CCACHE) ==="
cd "$KERNEL_DIR"
scripts/kconfig/merge_config.sh -O "$OUT_DIR" -m -r \
  arch/arm64/configs/gki_defconfig \
  arch/arm64/configs/sprd_gki_m5a.fragment

case "$LTO_MODE" in
  none)
    scripts/config --file "$OUT_DIR/.config" \
      -d LTO_CLANG_FULL -d LTO_CLANG_THIN -e LTO_NONE \
      -d CFI_CLANG -d SHADOW_CALL_STACK
    ;;
  thin)
    scripts/config --file "$OUT_DIR/.config" \
      -d LTO_CLANG_FULL -e LTO_CLANG_THIN -d LTO_NONE
    ;;
  full)
    scripts/config --file "$OUT_DIR/.config" \
      -e LTO_CLANG_FULL -d LTO_CLANG_THIN -d LTO_NONE
    ;;
esac

# Disable KMI symbol trimming & forced module signing so out-of-tree M5A modules load cleanly
scripts/config --file "$OUT_DIR/.config" \
  -d TRIM_UNUSED_KSYMS \
  -d MODULE_SIG_FORCE \
  -d MODULE_SIG_ALL \
  -e PSTORE \
  -e PSTORE_RAM \
  -e PSTORE_CONSOLE \
  -e PSTORE_PMSG

make "${MAKE_FLAGS[@]}" olddefconfig

echo "=== [2/6] Building DTBs first (fail-fast) then Image, Image.lz4, Image.gz, and in-tree modules ==="
make "${MAKE_FLAGS[@]}" -j"$JOBS" dtbs

if [ "$DTBO_ONLY" = "1" ]; then
  echo "=== [DTBO_ONLY=1] Fast packaging & verifying DTB + DTBO only ==="
  cp -v "$OUT_DIR/arch/arm64/boot/dts/sprd/ums9230-base.dtb" "$DIST_DIR/dtb/"
  cp -v "$OUT_DIR/arch/arm64/boot/dts/sprd/ums9230-m5a-overlay.dtbo" "$DIST_DIR/dtbo/"
  BASE_DTB="$DIST_DIR/dtb/ums9230-base.dtb"
  DTBO_FILE="$DIST_DIR/dtbo/ums9230-m5a-overlay.dtbo"
  if [ -f "$MKDTBOIMG" ]; then
    python3 "$MKDTBOIMG" create "$DIST_DIR/dtb/dtb-vendor_boot.img" --page_size=2048 "$BASE_DTB" --id=0x0 --rev=0x0
    python3 "$MKDTBOIMG" create "$DIST_DIR/dtbo/dtbo-single.img" --page_size=2048 "$DTBO_FILE" --id=0x00001100 --rev=0x0
    MULTI_ARGS=()
    for did in 0x1900 0x1100 0x4900 0x4100 0x6100 0x1100; do
      MULTI_ARGS+=("$DTBO_FILE" "--id=$did" "--rev=0x0")
    done
    python3 "$MKDTBOIMG" create "$DIST_DIR/dtbo/dtbo-m5a-multi.img" --page_size=2048 "${MULTI_ARGS[@]}"
  fi
  fdtoverlay -i "$BASE_DTB" -o "$OUT_DIR/merged_verify.dtb" "$DTBO_FILE"
  echo "fdtoverlay merge PASS!"
  (cd "$DIST_DIR" && sha256sum dtb/* dtbo/* > SHA256SUMS.txt)
  exit 0
fi

make "${MAKE_FLAGS[@]}" -j"$JOBS" Image Image.lz4 Image.gz modules

KREL="$(make -s "${MAKE_FLAGS[@]}" kernelrelease)"
echo "Built kernel release: $KREL"

cp -v "$OUT_DIR/arch/arm64/boot/Image" "$DIST_DIR/boot/"
cp -v "$OUT_DIR/arch/arm64/boot/Image.lz4" "$DIST_DIR/boot/"
cp -v "$OUT_DIR/arch/arm64/boot/Image.gz" "$DIST_DIR/boot/"
cp -v "$OUT_DIR/arch/arm64/boot/dts/sprd/ums9230-base.dtb" "$DIST_DIR/dtb/"
cp -v "$OUT_DIR/arch/arm64/boot/dts/sprd/ums9230-m5a-overlay.dtbo" "$DIST_DIR/dtbo/"

echo "=== [3/6] Installing in-tree modules ==="
STAGING_DIR="$OUT_DIR/modules_staging"
rm -rf "$STAGING_DIR"
make "${MAKE_FLAGS[@]}" INSTALL_MOD_PATH="$STAGING_DIR" INSTALL_MOD_STRIP=1 modules_install

echo "=== [4/6] Patching & building external Unisoc 5.15 modules for M5A ==="

# 4a-0) [M5A] bring-up kernel patches (both default ON; disable with M5A_PERMISSIVE=0 / M5A_IGNORE_VERMAGIC=0)
#   M5A_PERMISSIVE=1       SELinux stays permissive whatever init requests (enforcing_set() forced to false)
#   M5A_IGNORE_VERMAGIC=1  module loader ignores vermagic and symbol CRCs (needed for the prebuilt A35 modules)
# NOTE: skipping the CRC check removes the safety net. The prebuilt modules were built for A35's near-pure-GKI
# config; use LTO_MODE=thin (CFI on, same struct module layout as A35) when they are in use.
M5A_PERMISSIVE="${M5A_PERMISSIVE:-1}"
M5A_IGNORE_VERMAGIC="${M5A_IGNORE_VERMAGIC:-1}"
echo "--- [4a-0] bring-up patches: permissive=$M5A_PERMISSIVE ignore_vermagic=$M5A_IGNORE_VERMAGIC ---"
M5A_PERMISSIVE="$M5A_PERMISSIVE" M5A_IGNORE_VERMAGIC="$M5A_IGNORE_VERMAGIC" python3 - "$KERNEL_DIR" <<'PYEOF'
import os,sys
root=sys.argv[1]
def patch(path,old,new,tag):
    p=os.path.join(root,path); s=open(p).read()
    if "M5A bring-up" in s and tag in s: print("  already patched:",path,tag); return
    assert s.count(old)==1,(path,tag,s.count(old))
    open(p,"w").write(s.replace(old,new)); print("  patched:",path,tag)
if os.environ.get("M5A_PERMISSIVE")=="1":
    patch("security/selinux/include/security.h",
"""static inline void enforcing_set(struct selinux_state *state, bool value)
{
	WRITE_ONCE(state->enforcing, value);
}""",
"""static inline void enforcing_set(struct selinux_state *state, bool value)
{
	/* M5A bring-up: SELinux stays permissive no matter what init/userspace requests (permissive-forced) */
	WRITE_ONCE(state->enforcing, false);
}""","permissive-forced")
if os.environ.get("M5A_IGNORE_VERMAGIC")=="1":
    patch("kernel/module.c",
"""static inline int same_magic(const char *amagic, const char *bmagic,
			     bool has_crcs)
{
	if (has_crcs) {
		amagic += strcspn(amagic, " ");
		bmagic += strcspn(bmagic, " ");
	}
	return strcmp(amagic, bmagic) == 0;
}""",
"""static inline int same_magic(const char *amagic, const char *bmagic,
			     bool has_crcs)
{
	/* M5A bring-up: vermagic-ignored (vermagic is not enforced) */
	return 1;
}""","vermagic-ignored")
    patch("kernel/module.c",
"""static int check_version(const struct load_info *info,
			 const char *symname,
			 struct module *mod,
			 const s32 *crc)
{
	Elf_Shdr *sechdrs = info->sechdrs;""",
"""static int check_version(const struct load_info *info,
			 const char *symname,
			 struct module *mod,
			 const s32 *crc)
{
	/* M5A bring-up: symbol CRCs are not enforced (crc-ignored) */
	return 1;
}

static int __maybe_unused check_version_real(const struct load_info *info,
			 const char *symname,
			 struct module *mod,
			 const s32 *crc)
{
	Elf_Shdr *sechdrs = info->sechdrs;""","crc-ignored")
PYEOF

# 4a) Stub Realme-only Himax/OCP2131 ODM hooks in dispc so sprd-drm.ko is standalone on M5A
DISPC_DIR="$MODULES_DIR/kernel5.15/display/dispc"
if [ -d "$DISPC_DIR" ] && [ ! -f "$DISPC_DIR/m5a_odm_stubs.c" ]; then
  cat > "$DISPC_DIR/m5a_odm_stubs.c" <<'EOF'
// SPDX-License-Identifier: GPL-2.0-only
#include <linux/types.h>

int tp_gesture;
int touch_black_test;
int himax_mcu_vsn_recovery_flag;

int set_lcm_bias_voltage_parameter(u8 *val, int size) { return 0; }
int set_lcm_bias_voltage_for_sprd(void) { return 0; }
int set_lcm_bias_voltage_parameter_ocp2131(u8 *val, int size) { return 0; }
int set_lcm_bias_voltage_for_sprd_ocp2131(void) { return 0; }
int lcd_bias_get_register_val(u8 register_addr) { return 0; }
int himax_chip_common_resume_esd(void) { return 0; }
int himax_chip_common_suspend_esd(void) { return 0; }
EOF
  sed -i 's/^obj-\$(CONFIG_UNISOC_DISP) := sprd-drm.o/sprd-drm-y += m5a_odm_stubs.o\nobj-$(CONFIG_UNISOC_DISP) := sprd-drm.o/' "$DISPC_DIR/Kbuild"
fi

# 4b) [M5A] Touch (chipone icnl9916 TDDI) and fingerprint (chipone_fp) have no 5.15 source.
# They are imported as prebuilt 5.15 GKI modules at packaging time (see "prebuilt vendor modules").
echo "--- [4b] M5A touch/fingerprint: prebuilt 5.15 GKI modules (no source), handled in step 5 ---"

# 4c-2) Align camera stack ABI (isp2.6, sensor, cpp) to M5A stock Android 13 HAL
# Realme 5.15's cam_sys + sprd_camsys.h + sprd_isp_2v6.h + sprd_cpp.h + sprd_sensor.h
# broke every camera ioctl struct size and removed 32-bit CONFIG_COMPAT sensor ioctls.
# Stock M5A kernel_transsion_ums9230 camera/core/isp2.6 already has native Linux 5.15
# sprd_dmabuf + dma_heap porting built in (cam_kernel_adapt.h / cam_porting.c).
# M5A stock 5.4 camera sources (Kyros70/android_kernel_ums9230 kernel_modules/common/camera) were diffed against
# the M5A ones: interface headers and core/isp2.6 are identical, including the 5.15 porting layer.
TRANSSION_CAM_DIR="${M5A_CAM_DIR:-${TRANSSION_CAM_DIR:-$ROOT_DIR/m5a_src/kernel_modules/common/camera}}"
if [ -d "$TRANSSION_CAM_DIR/core/isp2.6" ]; then
  echo "--- Overlaying stock M5A isp2.6 / sensor / interface camera ABI ---"
  rm -rf "$MODULES_DIR/common/camera/common" "$MODULES_DIR/common/camera/sensor"
  cp -a "$TRANSSION_CAM_DIR/common" "$MODULES_DIR/common/camera/common"
  cp -a "$TRANSSION_CAM_DIR/sensor" "$MODULES_DIR/common/camera/sensor"
  cp -af "$TRANSSION_CAM_DIR/interface/"*.h "$MODULES_DIR/common/camera/interface/"
  rm -rf "$MODULES_DIR/common/camera/core/isp2.6"
  cp -a "$TRANSSION_CAM_DIR/core/isp2.6" "$MODULES_DIR/common/camera/core/isp2.6"
  cp -af "$TRANSSION_CAM_DIR/core/Kbuild" "$MODULES_DIR/common/camera/core/Kbuild"
  cp -af "$TRANSSION_CAM_DIR/core/Makefile" "$MODULES_DIR/common/camera/core/Makefile"

  # Keep isp2.6 selected on kernel5.15 instead of overriding to cam_sys
  sed -i '/ISP_DIR := cam_sys/d' "$MODULES_DIR/common/camera/core/Kbuild"

  # Include <linux/sprd_dmabuf.h> + <linux/fcntl.h> for 5.15 sprd_dmabuf prototypes and O_RDWR|O_CLOEXEC
  python3 - "$MODULES_DIR/common/camera/core/isp2.6/inc/cam_kernel_adapt.h" \
            "$MODULES_DIR/common/camera/core/isp2.6/src/cam_porting.c" \
            "$MODULES_DIR/common/camera/interface/cam_sys/sprd_cpp.h" <<'PYEOF'
import sys
p_adapt, p_port, p_cpp = sys.argv[1], sys.argv[2], sys.argv[3]

s = open(p_adapt, "r").read().replace("\r\n", "\n")
assert "#include <uapi/linux/sprd_dmabuf.h>" in s, "cam_kernel_adapt.h mismatch"
s = s.replace("#include <uapi/linux/sprd_dmabuf.h>", "#include <linux/fcntl.h>\n#include <linux/sprd_dmabuf.h>")
open(p_adapt, "w").write(s)

p = open(p_port, "r").read().replace("\r\n", "\n")
assert "return ion_alloc(len, heap_id_mask, flags);" in p, "cam_porting.c mismatch"
old_ion = """struct dma_buf * cam_ion_alloc(size_t len, unsigned int heap_id_mask,
\t\t\t\t\tunsigned int flags)
{
\treturn ion_alloc(len, heap_id_mask, flags);
}"""
new_ion = """struct dma_buf * cam_ion_alloc(size_t len, unsigned int heap_id_mask,
\t\t\t\t\tunsigned int flags)
{
#if (LINUX_VERSION_CODE >= KERNEL_VERSION(5, 15, 0))
\treturn NULL;
#else
\treturn ion_alloc(len, heap_id_mask, flags);
#endif
}"""
if old_ion in p:
    p = p.replace(old_ion, new_ion, 1)
else:
    p = p.replace("return ion_alloc(len, heap_id_mask, flags);",
                  "#if (LINUX_VERSION_CODE >= KERNEL_VERSION(5, 15, 0))\n\treturn NULL;\n#else\n\treturn ion_alloc(len, heap_id_mask, flags);\n#endif", 1)
# Avoid leaking dma_heap reference on every camera buffer allocation
old_alloc = "\tbuf_info->dmabuf_p[0] = dma_heap_buffer_alloc(dmaheap, size, O_RDWR | O_CLOEXEC, 0);\n\treturn ret;"
new_alloc = "\tbuf_info->dmabuf_p[0] = dma_heap_buffer_alloc(dmaheap, size, O_RDWR | O_CLOEXEC, 0);\n\tdma_heap_put(dmaheap);\n\treturn ret;"
if old_alloc in p:
    p = p.replace(old_alloc, new_alloc, 1)
open(p_port, "w").write(p)

# Align sprd_cpp_addr in interface/cam_sys/sprd_cpp.h too (5.4 uses unsigned int y/u/v)
c = open(p_cpp, "r").read().replace("\r\n", "\n")
old_addr = "struct sprd_cpp_addr {\n\tunsigned long long y;\n\tunsigned long long u;\n\tunsigned long long v;\n\tint mfd[3];\n};"
new_addr = "struct sprd_cpp_addr {\n\tunsigned int y;\n\tunsigned int u;\n\tunsigned int v;\n\tunsigned int mfd[3];\n};"
if old_addr in c:
    c = c.replace(old_addr, new_addr, 1)
    open(p_cpp, "w").write(c)
    print("Aligned struct sprd_cpp_addr to M5A 5.4 ABI in interface/cam_sys/sprd_cpp.h")
PYEOF
fi

CAM_SENSOR_DIR="$MODULES_DIR/common/camera/sensor"
if [ -d "$CAM_SENSOR_DIR" ]; then
  sed -i '/hardware_info\.h/d' "$CAM_SENSOR_DIR/sprd_sensor_core.c" || true
  sed -i '/get_hardware_info_data(/d' "$CAM_SENSOR_DIR/sprd_sensor_core.c" || true
  # Guard against Realme's shifted enum if stock sensor overlay wasn't present
  python3 - "$CAM_SENSOR_DIR/sprd_sensor_core.h" "$CAM_SENSOR_DIR/sprd_sensor_core.c" <<'PYEOF'
import sys
p_h, p_c = sys.argv[1], sys.argv[2]

sh = open(p_h, "r").read()
old_enum = "\tSPRD_SENSOR_VDD_3800MV = 0,\n\tSPRD_SENSOR_VDD_3300MV,"
new_enum = "\tSPRD_SENSOR_VDD_3300MV = 0,"
if old_enum in sh:
    sh = sh.replace(old_enum, new_enum, 1)
    open(p_h, "w").write(sh)
    print("Patched sprd_sensor_core.h: aligned enum sprd_sensor_vdd_e (3300MV=0, 1800MV=6, CLOSED=12)")

sc = open(p_c, "r").read()
old_case = "\tcase SPRD_SENSOR_VDD_3800MV:\n\t\tvolt_value = SPRD_SENSOR_VDD_3800MV_VAL;\n\t\tbreak;\n"
if old_case in sc:
    sc = sc.replace(old_case, "", 1)
    open(p_c, "w").write(sc)
    print("Patched sprd_sensor_core.c: removed shifted SPRD_SENSOR_VDD_3800MV case")
PYEOF
fi

# 4c-3) Fix flash_ic_ocp81375_drv.c: initialize default torch/flash current tables at probe
# (otherwise led1/led2_level_torch[] remain 0 until camera HAL calls init_param_bk) and
# optionally drive flash-torch-en-gpios (GPIO 137 on M5A) when opening/closing torch.
OCP_FLASH_C="$MODULES_DIR/common/camera/flash/ocp81375/flash_ic_ocp81375_drv.c"
if [ -f "$OCP_FLASH_C" ] && ! grep -q 'torch_en_gpio' "$OCP_FLASH_C"; then
  python3 - "$OCP_FLASH_C" <<'PYEOF'
import sys
p = sys.argv[1]
s = open(p, "r").read().replace("\r\n", "\n")

old1 = "\tstruct flash_ic_cfg flash_cfg;\n};"
assert old1 in s, "ocp81375 struct mismatch"
s = s.replace(old1, "\tstruct flash_ic_cfg flash_cfg;\n\tint torch_en_gpio;\n};", 1)

old2 = "\tif (drv_data->i2c_info) {\n\t\tif( LED1_BK == drv_data->flash_cfg.flash_idx || LED1_BK_LED2_FRONT == drv_data->flash_cfg.flash_idx){\n\t\t\t/*add by bingfeng.li for sprd platform support 360flash systemUI flash device node. add start*/"
assert old2 in s, "ocp81375 open_torch_bk mismatch"
s = s.replace(
    old2,
    "\tif (gpio_is_valid(drv_data->torch_en_gpio))\n\t\tgpio_direction_output(drv_data->torch_en_gpio, 1);\n\tif (ocp81375_reg_value[REG_TORCH_CURRENT_LED1] == 0)\n\t\tocp81375_reg_value[REG_TORCH_CURRENT_LED1] = led1_level_torch[7] ? led1_level_torch[7] : 0x16;\n\tif (ocp81375_reg_value[REG_TORCH_CURRENT_LED2] == 0)\n\t\tocp81375_reg_value[REG_TORCH_CURRENT_LED2] = led2_level_torch[7] ? led2_level_torch[7] : 0x16;\n" + old2,
    1
)

old3 = "\t\t\tpr_err(\"Error::sprd_flash_ocp81375_close_torch_bk  idx = %d!!!\\n\",drv_data->flash_cfg.flash_idx);\n\t\t}\n\t}\n\treturn 0;\n}"
assert old3 in s, "ocp81375 close_torch_bk mismatch"
s = s.replace(
    old3,
    "\t\t\tpr_err(\"Error::sprd_flash_ocp81375_close_torch_bk  idx = %d!!!\\n\",drv_data->flash_cfg.flash_idx);\n\t\t}\n\t}\n\tif (gpio_is_valid(drv_data->torch_en_gpio))\n\t\tgpio_direction_output(drv_data->torch_en_gpio, 0);\n\treturn 0;\n}",
    1
)

old4 = "\tdrv_data_tmp = pdata;\n\tpr_info(\"flash-ic-driver ocp81375 probe succeed\\n\");"
assert old4 in s, "ocp81375 probe mismatch"
s = s.replace(
    old4,
    "\tpdata->torch_en_gpio = of_get_named_gpio(dev->of_node, \"flash-torch-en-gpios\", 0);\n"
    "\tif (gpio_is_valid(pdata->torch_en_gpio)) {\n"
    "\t\tif (devm_gpio_request_one(dev, pdata->torch_en_gpio, GPIOF_OUT_INIT_LOW, \"flash-torch-en\"))\n"
    "\t\t\tpdata->torch_en_gpio = -EINVAL;\n"
    "\t}\n"
    "\tfor (j = 0; j < OCP81375_LEVEL_NUM; j++) {\n"
    "\t\tled1_level_torch[j] = ((18000 / OCP81375_LEVEL_NUM) * (j + 1)) / 390;\n"
    "\t\tif (led1_level_torch[j] < 1) led1_level_torch[j] = 1;\n"
    "\t\tled2_level_torch[j] = led1_level_torch[j];\n"
    "\t\tled1_level_flash[j] = ((100000 / OCP81375_LEVEL_NUM) * (j + 1)) / 1563;\n"
    "\t\tif (led1_level_flash[j] < 1) led1_level_flash[j] = 1;\n"
    "\t\tled2_level_flash[j] = led1_level_flash[j];\n"
    "\t}\n"
    "\tocp81375_reg_value[REG_TORCH_CURRENT_LED1] = led1_level_torch[7];\n"
    "\tocp81375_reg_value[REG_TORCH_CURRENT_LED2] = led2_level_torch[7];\n"
    "\tdrv_data_tmp = pdata;\n"
    "\tpr_info(\"flash-ic-driver ocp81375 probe succeed\\n\");",
    1
)

open(p, "w").write(s)
print("Patched flash_ic_ocp81375_drv.c: default torch tables + flash-torch-en-gpios support")
PYEOF
fi

# 4c-4) Fix video flashing dots/cache speckles in sprd-vpu/common_drv.c:
# Stock M5A Android 13 OMX codec leaves mapdata->need_cache_sync=0 (5.4 vsp_common.c
# always called dma_buf_attach + dma_buf_map_attachment unconditionally). Skipping it
# in 5.15 leaves dirty CPU cache lines that evict onto VPU-decoded YUV frames as dots.
VPU_COMMON_C="$MODULES_DIR/kernel5.15/video/sprd-vpu/common_drv.c"
if [ -f "$VPU_COMMON_C" ] && ! grep -q 'M5A: always sync VPU dmabuf' "$VPU_COMMON_C"; then
  python3 - "$VPU_COMMON_C" <<'PYEOF'
import sys
p = sys.argv[1]
s = open(p, "r").read().replace("\r\n", "\n")

old_get = "\tif (mapdata->need_cache_sync) {\n\t\tattachment = dma_buf_attach(dmabuf, data->dev);"
assert old_get in s, "common_drv.c get_iova mismatch"
s = s.replace(
    old_get,
    "\t/* M5A: always sync VPU dmabuf (stock 5.4 OMX leaves need_cache_sync=0) */\n"
    "\tmapdata->need_cache_sync = 1;\n" + old_get,
    1
)

old_free = "\tif (ummapdata->need_cache_sync) {\n\t\tdma_buf_unmap_attachment(entry->attachment, entry->table, DMA_BIDIRECTIONAL);"
assert old_free in s, "common_drv.c free_iova mismatch"
s = s.replace(
    old_free,
    "\tif (entry->need_cache_sync && entry->attachment && entry->table) {\n\t\tdma_buf_unmap_attachment(entry->attachment, entry->table, DMA_BIDIRECTIONAL);",
    1
)

open(p, "w").write(s)
print("Patched sprd-vpu/common_drv.c: unconditional dma_buf attach/map cache sync (fixes video dots)")
PYEOF
fi

# 4d) Fix missing sound/usb header path for usb_offload
USB_OFFLOAD_DIR="$MODULES_DIR/kernel5.15/audio/sprd_audio/usb_offload"
if [ -d "$USB_OFFLOAD_DIR" ] && ! grep -q 'sound/usb' "$USB_OFFLOAD_DIR/Kbuild"; then
  sed -i '1i ccflags-y += -I$(srctree)/sound/usb' "$USB_OFFLOAD_DIR/Kbuild"
fi

# 4e) Inject /dev/ion + /dev/sprd_ion -> dma_heap compatibility bridge into sprd-dmabuf.c
# Stock M5A 5.4 /vendor HALs (mali_gralloc allocator@4.0, libmemion, camera, VSP/OMX)
# open /dev/ion and /dev/sprd_ion (ION ABI v2 + ION_IOC_PHY). Bridging directly to 5.15
# dma_heap keeps /vendor 100% untouched.
DMABUF_C="$MODULES_DIR/kernel5.15/dmabufheap/sprd-dmabuf.c"
if [ -f "$DMABUF_C" ] && ! grep -q 'm5a_ion_compat_init' "$DMABUF_C"; then
  python3 - "$DMABUF_C" <<'PYEOF'
import sys
p = sys.argv[1]
s = open(p, "r").read()

if "#include <linux/fcntl.h>" not in s:
    s = "#include <linux/fcntl.h>\n" + s

ion_bridge = r'''
/* ============================================================================
 * M5A 5.4 Vendor Compatibility: /dev/ion & /dev/sprd_ion -> dma_heap bridge
 * ============================================================================
 */
#define M5A_ION_CURRENT_ABI_VERSION  2
#define M5A_ION_HEAP_TYPE_SYSTEM     0
#define M5A_ION_HEAP_TYPE_DMA        2
#define M5A_ION_FLAG_CACHED          1
#define M5A_ION_MAX_HEAP_NAME        32

struct m5a_ion_allocation_data {
	__u64 len;
	__u32 heap_id_mask;
	__u32 flags;
	__u32 fd;
	__u32 unused;
};

struct m5a_ion_heap_data {
	char name[M5A_ION_MAX_HEAP_NAME];
	__u32 type;
	__u32 heap_id;
	__u32 reserved0;
	__u32 reserved1;
	__u32 reserved2;
};

struct m5a_ion_heap_query {
	__u32 cnt;
	__u32 reserved0;
	__u64 heaps;
	__u32 reserved1;
	__u32 reserved2;
};

struct m5a_ion_phy_data {
	__u32 fd;
	__u64 len;
	__u64 addr;
};

#define M5A_ION_IOC_MAGIC        'I'
#define M5A_ION_IOC_ALLOC        _IOWR(M5A_ION_IOC_MAGIC, 0, struct m5a_ion_allocation_data)
#define M5A_ION_IOC_HEAP_QUERY   _IOWR(M5A_ION_IOC_MAGIC, 8, struct m5a_ion_heap_query)
#define M5A_ION_IOC_ABI_VERSION  _IOR(M5A_ION_IOC_MAGIC, 9, __u32)
#define M5A_ION_IOC_PHY          _IOWR(M5A_ION_IOC_MAGIC, 11, struct m5a_ion_phy_data)

struct m5a_ion_heap_map {
	const char *ion_name;
	__u32 ion_type;
	__u32 ion_id;
	const char *dma_heap_cached;
	const char *dma_heap_uncached;
	const char *dma_heap_fallback;
};

static const struct m5a_ion_heap_map m5a_ion_heaps[] = {
	{ "ion_system_heap",    M5A_ION_HEAP_TYPE_SYSTEM, 0, "system",                "system-uncached",       "system"     },
	{ "carveout_mm",        M5A_ION_HEAP_TYPE_DMA,    1, "uncached_carveout_mm",  "uncached_carveout_mm",  "dmabuf,cma" },
	{ "carveout_fd",        M5A_ION_HEAP_TYPE_DMA,    4, "carveout_fd",           "carveout_fd",           "dmabuf,cma" },
	{ "ion_protected_heap", M5A_ION_HEAP_TYPE_DMA,    5, "protected",             "protected",             NULL         },
	{ "carveout_oemcrypto", M5A_ION_HEAP_TYPE_DMA,    7, "uncached_carveout_oem", "uncached_carveout_oem", NULL         },
};

static struct dma_heap *m5a_find_heap_for_entry(const struct m5a_ion_heap_map *m, __u32 flags)
{
	struct dma_heap *heap = NULL;
	const char *primary = (flags & M5A_ION_FLAG_CACHED) ? m->dma_heap_cached : m->dma_heap_uncached;
	const char *secondary = (flags & M5A_ION_FLAG_CACHED) ? m->dma_heap_uncached : m->dma_heap_cached;

	if (primary) {
		heap = dma_heap_find(primary);
		if (!IS_ERR_OR_NULL(heap))
			return heap;
	}
	if (secondary && (!primary || strcmp(secondary, primary) != 0)) {
		heap = dma_heap_find(secondary);
		if (!IS_ERR_OR_NULL(heap))
			return heap;
	}
	if (m->dma_heap_fallback) {
		heap = dma_heap_find(m->dma_heap_fallback);
		if (!IS_ERR_OR_NULL(heap))
			return heap;
	}
	return NULL;
}

static int m5a_ion_query_heaps(struct m5a_ion_heap_query *query)
{
	struct m5a_ion_heap_data __user *ubuf =
		(struct m5a_ion_heap_data __user *)(uintptr_t)query->heaps;
	struct m5a_ion_heap_data hdata;
	struct dma_heap *heap;
	__u32 i, cnt = 0, max_cnt = query->cnt;

	if (query->reserved0 || query->reserved1 || query->reserved2)
		return -EINVAL;

	for (i = 0; i < ARRAY_SIZE(m5a_ion_heaps); i++) {
		heap = m5a_find_heap_for_entry(&m5a_ion_heaps[i], M5A_ION_FLAG_CACHED);
		if (!heap)
			continue;
		dma_heap_put(heap);

		if (ubuf) {
			if (cnt >= max_cnt)
				break;
			memset(&hdata, 0, sizeof(hdata));
			strscpy(hdata.name, m5a_ion_heaps[i].ion_name, sizeof(hdata.name));
			hdata.type = m5a_ion_heaps[i].ion_type;
			hdata.heap_id = m5a_ion_heaps[i].ion_id;
			if (copy_to_user(&ubuf[cnt], &hdata, sizeof(hdata)))
				return -EFAULT;
		}
		cnt++;
	}

	query->cnt = cnt;
	return 0;
}

static int m5a_ion_alloc_fd(__u64 len, __u32 heap_id_mask, __u32 flags)
{
	struct dma_heap *heap = NULL;
	__u32 i;
	int fd;

	if (!len)
		return -EINVAL;

	for (i = 0; i < ARRAY_SIZE(m5a_ion_heaps); i++) {
		if (!(heap_id_mask & (1U << m5a_ion_heaps[i].ion_id)))
			continue;
		heap = m5a_find_heap_for_entry(&m5a_ion_heaps[i], flags);
		if (heap)
			break;
	}

	/* Fallback for legacy overlay/fb/cma bitmasks not explicitly listed */
	if (!heap && heap_id_mask) {
		if (heap_id_mask & ~1U) {
			heap = dma_heap_find("dmabuf,cma");
			if (IS_ERR_OR_NULL(heap))
				heap = NULL;
		}
		if (!heap)
			heap = m5a_find_heap_for_entry(&m5a_ion_heaps[0], flags);
	}

	if (!heap) {
		pr_err_ratelimited("m5a_ion_compat: no dma_heap for mask=0x%x flags=0x%x\n",
				   heap_id_mask, flags);
		return -ENODEV;
	}

	fd = dma_heap_bufferfd_alloc(heap, (size_t)len, O_RDWR | O_CLOEXEC, 0);
	dma_heap_put(heap);
	return fd;
}

static int m5a_ion_get_phys(int fd, __u64 *addr_out, __u64 *len_out)
{
	struct dma_buf *dmabuf;
	int ret = -EPERM;

	if (fd < 0)
		return -EINVAL;

	dmabuf = dma_buf_get(fd);
	if (IS_ERR_OR_NULL(dmabuf))
		return -EBADF;

	if (dmabuf->ops == &carveout_heap_buf_ops) {
		struct carveout_heap_buffer *cbuf = dmabuf->priv;

		if (cbuf && cbuf->sg_table && cbuf->sg_table->sgl) {
			*addr_out = (u64)sg_phys(cbuf->sg_table->sgl);
			*len_out = (u64)cbuf->len;
			ret = 0;
		} else {
			ret = -EINVAL;
		}
	} else if (dmabuf->exp_name && strstr(dmabuf->exp_name, "cma")) {
		struct cma_heap_buffer *cmabuf = dmabuf->priv;

		if (cmabuf && cmabuf->sg_table.sgl) {
			*addr_out = (u64)sg_phys(cmabuf->sg_table.sgl);
			*len_out = (u64)cmabuf->len;
			ret = 0;
		} else {
			ret = -EINVAL;
		}
	} else if (dmabuf->exp_name &&
		   (!strcmp(dmabuf->exp_name, "system") ||
		    !strcmp(dmabuf->exp_name, "system-uncached"))) {
		if (dmabuf->size == PAGE_SIZE) {
			struct system_heap_buffer *sbuf = dmabuf->priv;

			if (sbuf && sbuf->sg_table.sgl) {
				*addr_out = (u64)sg_phys(sbuf->sg_table.sgl);
				*len_out = (u64)sbuf->len;
				ret = 0;
			} else {
				ret = -EINVAL;
			}
		}
	}

	dma_buf_put(dmabuf);
	return ret;
}

union m5a_ion_ioctl_arg {
	struct m5a_ion_allocation_data allocation;
	struct m5a_ion_heap_query query;
	struct m5a_ion_phy_data phy;
	__u32 abi_version;
};

static long m5a_ion_ioctl(struct file *filp, unsigned int cmd, unsigned long arg)
{
	union m5a_ion_ioctl_arg data;
	int ret = 0;

	if (_IOC_SIZE(cmd) > sizeof(data))
		return -EINVAL;

	if (_IOC_DIR(cmd) & _IOC_WRITE) {
		if (copy_from_user(&data, (void __user *)arg, _IOC_SIZE(cmd)))
			return -EFAULT;
	} else {
		memset(&data, 0, sizeof(data));
	}

	switch (cmd) {
	case M5A_ION_IOC_ALLOC: {
		int fd = m5a_ion_alloc_fd(data.allocation.len,
					    data.allocation.heap_id_mask,
					    data.allocation.flags);
		if (fd < 0)
			return fd;
		data.allocation.fd = fd;
		break;
	}
	case M5A_ION_IOC_HEAP_QUERY:
		ret = m5a_ion_query_heaps(&data.query);
		break;
	case M5A_ION_IOC_ABI_VERSION:
		data.abi_version = M5A_ION_CURRENT_ABI_VERSION;
		break;
	case M5A_ION_IOC_PHY:
		ret = m5a_ion_get_phys(data.phy.fd, &data.phy.addr, &data.phy.len);
		break;
	default:
		return -ENOTTY;
	}

	if (!ret && (_IOC_DIR(cmd) & _IOC_READ)) {
		if (copy_to_user((void __user *)arg, &data, _IOC_SIZE(cmd)))
			return -EFAULT;
	}
	return ret;
}

static const struct file_operations m5a_ion_fops = {
	.owner          = THIS_MODULE,
	.unlocked_ioctl = m5a_ion_ioctl,
	.compat_ioctl   = m5a_ion_ioctl,
};

static struct miscdevice m5a_ion_misc = {
	.minor = MISC_DYNAMIC_MINOR,
	.name  = "ion",
	.fops  = &m5a_ion_fops,
	.mode  = 0666,
};

static struct miscdevice m5a_sprd_ion_misc = {
	.minor = MISC_DYNAMIC_MINOR,
	.name  = "sprd_ion",
	.fops  = &m5a_ion_fops,
	.mode  = 0666,
};

static int m5a_ion_compat_init(void)
{
	int ret;

	ret = misc_register(&m5a_ion_misc);
	if (ret) {
		pr_err("m5a_ion_compat: failed to register /dev/ion: %d\n", ret);
		return ret;
	}
	ret = misc_register(&m5a_sprd_ion_misc);
	if (ret) {
		pr_err("m5a_ion_compat: failed to register /dev/sprd_ion: %d\n", ret);
		misc_deregister(&m5a_ion_misc);
		return ret;
	}
	pr_info("m5a_ion_compat: registered /dev/ion and /dev/sprd_ion (dma_heap bridge)\n");
	return 0;
}
'''

marker = "static int sprd_dmabuf_probe(struct platform_device *pdev)"
assert marker in s, "Failed to find sprd_dmabuf_probe in sprd-dmabuf.c"
s = s.replace(marker, ion_bridge + "\n" + marker, 1)

ret_marker = "\treturn sprd_dmabuf_device_create();\n}"
assert ret_marker in s, "Failed to find sprd_dmabuf_device_create return in sprd-dmabuf.c"
s = s.replace(
    ret_marker,
    "\tret = sprd_dmabuf_device_create();\n"
    "\tif (!ret)\n"
    "\t\tm5a_ion_compat_init();\n"
    "\treturn ret;\n}",
    1,
)
open(p, "w").write(s)
print("Patched sprd-dmabuf.c: added /dev/ion + /dev/sprd_ion dma_heap compatibility bridge")
PYEOF
fi

# 4f) Fix Realme hardcoded Wi-Fi INI fallbacks (_hulk.ini / _latte_CD.ini -> wifi_board_config.ini)
# M5A ships /odm/firmware/wifi_board_config.ini; without this sc2355 triggers
# WCN BASE error: fw assert:[CMD] CMD_DOWNLOAD_INI, [REASON] LOAD_INI_DATA_FAILED.
WLAN_SC2355_DIR="$MODULES_DIR/kernel5.15/wcn/wlan/wlan_combo/sc2355"
if [ -d "$WLAN_SC2355_DIR" ]; then
  python3 - "$WLAN_SC2355_DIR/hw_param.c" "$WLAN_SC2355_DIR/hw_sipc_param.c" <<'PYEOF'
import sys

p1, p2 = sys.argv[1], sys.argv[2]

s1 = open(p1, "r").read()
old1 = '\t}else{\n\t\tprintk("[kernel] SYSTEM_WIFI_CONFIG_FILE");\n\t\treturn hw_param_nvm_parse(priv, SYSTEM_WIFI_CONFIG_FILE_HULK, (void *)p);\n\t}'
new1 = '\t}else{\n\t\tprintk("[kernel] SYSTEM_WIFI_CONFIG_FILE (m5a)\\n");\n\t\treturn hw_param_nvm_parse(priv, SYSTEM_WIFI_CONFIG_FILE, (void *)p);\n\t}'
if old1 in s1:
    s1 = s1.replace(old1, new1, 1)
    open(p1, "w").write(s1)
    print("Patched sc2355/hw_param.c default fallback -> wifi_board_config.ini")
elif "SYSTEM_WIFI_CONFIG_FILE (m5a)" not in s1:
    raise SystemExit("ERROR: Failed to find default fallback in sc2355/hw_param.c")

s2 = open(p2, "r").read()
old2 = '\t}else {\n\t\tprintk("No project number was obtained, default parameters apply");\n\t\t\treturn wifi_nvm_parse(priv, SYSTEM_WIFI_CONFIG_FILE_LATTE_CD, (void *)p);\n\t}'
new2 = '\t}else {\n\t\tprintk("No project number was obtained, default parameters apply (m5a)\\n");\n\t\t\treturn wifi_nvm_parse(priv, SYSTEM_WIFI_CONFIG_FILE, (void *)p);\n\t}'
if old2 in s2:
    s2 = s2.replace(old2, new2, 1)
    open(p2, "w").write(s2)
    print("Patched sc2355/hw_sipc_param.c default fallback -> wifi_board_config.ini")
elif "default parameters apply (m5a)" not in s2:
    raise SystemExit("ERROR: Failed to find default fallback in sc2355/hw_sipc_param.c")
PYEOF
fi

# 4g) Restore 5.4 GSP DRM ioctl ABI (remove 5.15 char version[32] field/checks)
# Stock M5A 5.4 /vendor/lib64/hw/gsp.unisoc.so passes 5.4 struct drm_gsp_capability (16B)
# and struct drm_gsp_cfg_user (24B) without version[32]; 5.15 version checks fail capability
# query with ret=-1 and cause android.hardware.graphics.composer@2.4-service SIGSEGV.
GSP_DEV_C="$MODULES_DIR/kernel5.15/display/gsp/gsp_dev.c"
SPRD_IOC32_C="$MODULES_DIR/kernel5.15/display/dispc/sprd_ioc32.c"
if [ -f "$GSP_DEV_C" ] && [ -f "$SPRD_IOC32_C" ]; then
  python3 - "$GSP_DEV_C" "$SPRD_IOC32_C" <<'PYEOF'
import sys

p_gsp, p_ioc32 = sys.argv[1], sys.argv[2]

s = open(p_gsp, "r").read()
if "m5a: 5.4 GSP ioctl ABI" not in s:
    old_cap = (
        '\tchar version[32];\n'
        '\tint ret = -1;\n'
        '\tstruct platform_device *pdev = NULL;\n'
        '\tstruct gsp_dev *gsp = NULL;\n'
        '\tstruct drm_gsp_capability *drm_capa = data;\n'
        '\tstruct sprd_drm *priv = NULL;\n'
        '\tstruct device *dev = NULL;\n'
        '\tstruct gsp_capability *capa = NULL;\n'
        '\tsize_t size;\n'
        '\tsize_t gsp_id;\n\n'
        '\tgsp_id = drm_capa->gsp_id;\n'
        '\tpriv = drm_dev->dev_private;\n'
        '\tsize = drm_capa->size;\n'
        '\tstrcpy(version, drm_capa->version);\n\n'
        '\tif (IS_ERR_OR_NULL(priv)) {\n'
        '\t\tGSP_ERR("null priv\\n");\n'
        '\t\treturn -1;\n'
        '\t}\n\n'
        '\tif (gsp_id != 0 && gsp_id != 1) {\n'
        '\t\tGSP_DEV_ERR(dev, "get gsp_id exceed error\\n");\n'
        '\t\treturn -1;\n'
        '\t}\n\n'
        '\tif(size == GSP_CAPA && strcmp("init", version) == 0){\n'
        '\t\tGSP_DEV_DEBUG(dev, "frist get capality\\n");\n'
        '\t} else if(size == LITE_R2P0_CAPA && strcmp(GSP_LITE_R2P0_NAME, version) == 0) {\n'
        '\t\tGSP_DEV_DEBUG(dev, "board version is: %s\\n", version);\n'
        '\t} else if(size == LITE_R3P0_CAPA && strcmp(GSP_LITE_R3P0_NAME, version) == 0) {\n'
        '\t\tGSP_DEV_DEBUG(dev, "board version is: %s\\n", version);\n'
        '\t} else if(size == LITE_R4P0_CAPA && strcmp(GSP_LITE_R4P0_NAME, version) == 0) {\n'
        '\t\tGSP_DEV_DEBUG(dev, "board version is: %s\\n", version);\n'
        '\t} else if(size == R6P0_CAPA && strcmp(GSP_R6P0_NAME, version) == 0) {\n'
        '\t\tGSP_DEV_DEBUG(dev, "board version is: %s\\n", version);\n'
        '\t} else if(size == R8P0_CAPA && strcmp(GSP_R8P0_NAME, version) == 0) {\n'
        '\t\tGSP_DEV_DEBUG(dev, "board version is: %s\\n", version);\n'
        '\t} else if(size == R9P0_CAPA && strcmp(GSP_R9P0_NAME, version) == 0) {\n'
        '\t\tGSP_DEV_DEBUG(dev, "board version is: %s\\n", version);\n'
        '\t} else {\n'
        '\t\tGSP_DEV_ERR(dev, "get capability size or version exceed error\\n");\n'
        '\t\treturn -1;\n'
        '\t}'
    )
    new_cap = (
        '\t/* m5a: 5.4 GSP ioctl ABI (no version[32] field) */\n'
        '\tint ret = -1;\n'
        '\tstruct platform_device *pdev = NULL;\n'
        '\tstruct gsp_dev *gsp = NULL;\n'
        '\tstruct drm_gsp_capability *drm_capa = data;\n'
        '\tstruct sprd_drm *priv = NULL;\n'
        '\tstruct device *dev = NULL;\n'
        '\tstruct gsp_capability *capa = NULL;\n'
        '\tsize_t size;\n'
        '\tsize_t gsp_id;\n\n'
        '\tgsp_id = drm_capa->gsp_id;\n'
        '\tpriv = drm_dev->dev_private;\n'
        '\tsize = drm_capa->size;\n\n'
        '\tif (IS_ERR_OR_NULL(priv)) {\n'
        '\t\tGSP_ERR("null priv\\n");\n'
        '\t\treturn -1;\n'
        '\t}\n\n'
        '\tif (gsp_id != 0 && gsp_id != 1) {\n'
        '\t\tGSP_DEV_ERR(dev, "get gsp_id exceed error\\n");\n'
        '\t\treturn -1;\n'
        '\t}\n\n'
        '\tif (size < sizeof(*capa)) {\n'
        '\t\tGSP_DEV_ERR(dev, "size: %zu less than request: %zu.\\n",\n'
        '\t\t\tsize, sizeof(struct gsp_capability));\n'
        '\t\treturn -1;\n'
        '\t}'
    )
    assert old_cap in s, "Failed to find sprd_gsp_get_capability_ioctl block in gsp_dev.c"
    s = s.replace(old_cap, new_cap, 1)

    old_trig_decl = '\tchar version[32];\n\tint ret = -1;\n\tint cnt = 0;\n'
    new_trig_decl = '\tint ret = -1;\n\tint cnt = 0;\n'
    assert old_trig_decl in s, "Failed to find version decl in sprd_gsp_trigger_ioctl"
    s = s.replace(old_trig_decl, new_trig_decl, 1)

    old_trig_chk = (
        '\tstart = ktime_get();\n'
        '\tstrcpy(version, cmd->version);\n\n'
        '\tGSP_DEV_DEBUG(dev, "async: %d, split: %d, cnt: %d, version: %s\\n",\n'
        '\t\t\tasync, split, cnt, version);\n'
        '\tif (cnt > GSP_MAX_IO_CNT(gsp) || cnt < 1) {\n'
        '\t\tGSP_DEV_ERR(dev, "request error number kcfgs\\n");\n'
        '\t\tret = -EINVAL;\n'
        '\t\tgoto exit;\n'
        '\t}\n\n'
        '\tif(size == LITE_R2P0_CFG && strcmp(GSP_LITE_R2P0_NAME, version) == 0) {\n'
        '\t\tGSP_DEV_DEBUG(dev, "board version is: %s\\n", version);\n'
        '\t} else if(size == LITE_R3P0_CFG && strcmp(GSP_LITE_R3P0_NAME, version) == 0) {\n'
        '\t\tGSP_DEV_DEBUG(dev, "board version is: %s\\n", version);\n'
        '\t} else if(size == LITE_R4P0_CFG && strcmp(GSP_LITE_R4P0_NAME, version) == 0) {\n'
        '\t\tGSP_DEV_DEBUG(dev, "board version is: %s\\n", version);\n'
        '\t} else if(size == R6P0_CFG && strcmp(GSP_R6P0_NAME, version) == 0) {\n'
        '\t\tGSP_DEV_DEBUG(dev, "board version is: %s\\n", version);\n'
        '\t} else if(size == R8P0_CFG && strcmp(GSP_R8P0_NAME, version) == 0) {\n'
        '\t\tGSP_DEV_DEBUG(dev, "board version is: %s\\n", version);\n'
        '\t} else if(size == R9P0_CFG && strcmp(GSP_R9P0_NAME, version) == 0) {\n'
        '\t\tGSP_DEV_DEBUG(dev, "board version is: %s\\n", version);\n'
        '\t} else {\n'
        '\t\tGSP_DEV_ERR(dev, "error parameters size is: %zu, version is: %s\\n", size, version);\n'
        '\t\tret = -EINVAL;\n'
        '\t\tgoto exit;\n'
        '\t}'
    )
    new_trig_chk = (
        '\tstart = ktime_get();\n\n'
        '\tGSP_DEV_DEBUG(dev, "async: %d, split: %d, cnt: %d\\n",\n'
        '\t\t\tasync, split, cnt);\n'
        '\tif (cnt > GSP_MAX_IO_CNT(gsp) || cnt < 1) {\n'
        '\t\tGSP_DEV_ERR(dev, "request error number kcfgs\\n");\n'
        '\t\tret = -EINVAL;\n'
        '\t\tgoto exit;\n'
        '\t}\n\n'
        '\tif (size < sizeof(struct gsp_cfg)) {\n'
        '\t\tGSP_DEV_ERR(dev, "error base cfg size: %zu\\n", size);\n'
        '\t\tret = -EINVAL;\n'
        '\t\tgoto exit;\n'
        '\t}'
    )
    assert old_trig_chk in s, "Failed to find sprd_gsp_trigger_ioctl version check in gsp_dev.c"
    s = s.replace(old_trig_chk, new_trig_chk, 1)
    open(p_gsp, "w").write(s)
    print("Patched gsp_dev.c: restored 5.4 GSP ioctl ABI (no version[32])")

s32 = open(p_ioc32, "r").read()
if "char version[32];" in s32:
    s32 = s32.replace("\tchar version[32];\n", "")
    s32 = s32.replace("\tstrcpy(getparam.version, getparam32.version);\n", "")
    open(p_ioc32, "w").write(s32)
    print("Patched sprd_ioc32.c: restored 5.4 32-bit GSP ioctl ABI")
PYEOF
fi

REQUIRED_EXT_MODULES=(
  "kernel5.15/dmabufheap"
  "kernel5.15/display/gsp"
  "kernel5.15/display/dispc"
)

OPTIONAL_EXT_MODULES=(
  "kernel5.15/wcn/bsp/unisoc_wcn_bsp"
  "kernel5.15/wcn/bluetooth/driver"
  "kernel5.15/wcn/gnss/unisoc_gnss/gnss_common_ctl"
  "kernel5.15/wcn/gnss/unisoc_gnss/gnss_dbg"
  "kernel5.15/wcn/gnss/unisoc_gnss/gnss_pmnotify_ctl"
  "kernel5.15/wcn/fm/driver"
  "kernel5.15/wcn/wlan/wlan_combo"
  "common/camera/power"
  "kernel5.15/video/sprd-vsp-power"
  "kernel5.15/video/sprd-vpu"
  "kernel5.15/video/sprd-jpg"
  "kernel5.15/audio/sprd_audio/audiomem"
  "kernel5.15/audio/sprd_audio/agdsp_pd"
  "kernel5.15/audio/sprd_audio/audiosipc"
  "kernel5.15/audio/sprd_audio/audiodvfs"
  "kernel5.15/audio/sprd_audio/audio_pipe"
  "kernel5.15/audio/sprd_audio/audiodspdump"
  "kernel5.15/audio/sprd_audio/audiocpboot"
  "kernel5.15/audio/sprd_audio/mcdt/mcdt_r2p0"
  "kernel5.15/audio/sprd_audio/audiopipe"
  "kernel5.15/audio/sprd_audio/usb_offload"
  "kernel5.15/audio/sprd/codec/sprd/sipa_drv_3_1_10/driver"
  "kernel5.15/audio/sprd/codec/sprd/sipa_drv_3_1_10/tuning"
  "kernel5.15/audio/sprd/machine/sprd_card"
  "kernel5.15/audio/sprd/platform/platform_routing"
  "kernel5.15/audio/sprd/platform/deepbuffer"
  "kernel5.15/audio/sprd/platform/dmaengine_pcm"
  "kernel5.15/audio/sprd/platform/compr_2stage_dma"
  "kernel5.15/audio/sprd/dai/vbc/v4/vbc_dai"
  "kernel5.15/audio/sprd/dai/vbc/v4/fe_dai"
  "kernel5.15/audio/sprd/codec/dummy-codec"
  "kernel5.15/audio/sprd/codec/sprd/sc2730/power_dev"
  "kernel5.15/audio/sprd/codec/sprd/sc2730/power"
  "kernel5.15/audio/sprd/codec/sprd/sc2730/codec"
  "kernel5.15/audio/sprd/codec/sprd/pdm_r2p0"
  "kernel5.15/audio/sprd/codec/sprd/ucp1301"
  "common/camera/mmdvfs"
  "common/camera/cpp"
  "common/camera/flash/flash_drv"
  "common/camera/flash/aw36515"
  "common/camera/flash/ocp81375"
  "common/camera/sensor"
  "common/camera/core"
)

# Accumulate extra Module.symvers across dependent external modules
EXTRA_SYMVERS=""
BUILT_EXT=()
FAILED_OPT=()

build_ext_mod() {
  local rel="$1"
  local required="$2"
  local mod_path="$MODULES_DIR/$rel"
  local safe_name="${rel//\//_}"
  local log_file="$DIST_DIR/logs/ext_${safe_name}.log"

  if [ ! -d "$mod_path" ]; then
    echo "[SKIP] Missing directory: $mod_path"
    if [ "$required" = "1" ]; then return 1; fi
    FAILED_OPT+=("$rel (missing dir)")
    return 0
  fi

  echo "--- Building external module: $rel (required=$required) ---"
  rm -f "$mod_path"/*.mod.c "$mod_path"/*.mod.o "$mod_path"/*.mod
  local cmd=(
    make "${MAKE_FLAGS[@]}"
    -j"$JOBS"
    "M=$mod_path"
    "KBUILD_EXTRA_SYMBOLS=$EXTRA_SYMVERS"
    modules
  )
  if "${cmd[@]}" >"$log_file" 2>&1; then
    make "${MAKE_FLAGS[@]}" "M=$mod_path" "KBUILD_EXTRA_SYMBOLS=$EXTRA_SYMVERS" \
      INSTALL_MOD_PATH="$STAGING_DIR" INSTALL_MOD_STRIP=1 modules_install >>"$log_file" 2>&1 || true
    if [ -f "$mod_path/Module.symvers" ]; then
      EXTRA_SYMVERS="$EXTRA_SYMVERS $mod_path/Module.symvers"
    fi
    BUILT_EXT+=("$rel")
    echo "[OK] $rel"
  else
    echo "[FAIL] $rel (last 30 lines):"
    tail -n 30 "$log_file"
    if [ "$required" = "1" ]; then
      return 1
    fi
    FAILED_OPT+=("$rel")
  fi
}

for m in "${REQUIRED_EXT_MODULES[@]}"; do
  build_ext_mod "$m" 1
done

# Build Mali GPU (gpu/natt/mali) with its qogirl6 platform Kbuild variables (real HW backend)
echo "--- Building Mali GPU (kernel5.15/gpu/natt/mali) ---"
MALI_DIR="$MODULES_DIR/kernel5.15/gpu/natt/mali"
MALI_LOG="$DIST_DIR/logs/ext_gpu_natt_mali.log"
rm -f "$MALI_DIR"/*.mod.c "$MALI_DIR"/*.mod.o "$MALI_DIR"/*.mod \
  "$MALI_DIR/hw_access/backend/mali_kbase_hw_access_model_linux.o"
sed -i '/^    mali_power_gpu_work_period_trace.o \\$/d' "$MALI_DIR/Kbuild" || true
if make "${MAKE_FLAGS[@]}" -j"$JOBS" \
  "M=$MALI_DIR" \
  "CONFIG_MALI_MIDGARD=m" \
  "CONFIG_MALI_REAL_HW=y" \
  "CONFIG_MALI_NO_MALI=n" \
  "CONFIG_MALI_DEVFREQ=y" \
  "CONFIG_MALI_DUMP_KATOM=y" \
  "CONFIG_MALI_TRACE_POWER_GPU_WORK_PERIOD=y" \
  "CONFIG_MALI_PLATFORM_NAME=qogirl6" \
  "CONFIG_MALI_BOARD_PLATFORM=ums9230" \
  "CONFIG_TARGET_BOARD=ums9230_m5a" \
  "EXTRA_CFLAGS=-DCONFIG_MALI_REAL_HW=1 -DCONFIG_MALI_DEVFREQ=1 -DCONFIG_MALI_DUMP_KATOM=1 -DCONFIG_MALI_TRACE_POWER_GPU_WORK_PERIOD=1" \
  "KBUILD_EXTRA_SYMBOLS=$EXTRA_SYMVERS" \
  modules >"$MALI_LOG" 2>&1; then
  make "${MAKE_FLAGS[@]}" "M=$MALI_DIR" \
    INSTALL_MOD_PATH="$STAGING_DIR" INSTALL_MOD_STRIP=1 modules_install >>"$MALI_LOG" 2>&1 || true
  if [ -f "$MALI_DIR/Module.symvers" ]; then
    EXTRA_SYMVERS="$EXTRA_SYMVERS $MALI_DIR/Module.symvers"
  fi
  BUILT_EXT+=("kernel5.15/gpu/natt/mali")
  echo "[OK] kernel5.15/gpu/natt/mali"
else
  echo "[WARN] Mali build failed (last 30 lines):"
  tail -n 30 "$MALI_LOG"
  FAILED_OPT+=("kernel5.15/gpu/natt/mali")
fi

for m in "${OPTIONAL_EXT_MODULES[@]}"; do
  build_ext_mod "$m" 0
done

# Pass 2: retry any optional modules that failed due to cross-module KBUILD_EXTRA_SYMBOLS ordering
if [ "${#FAILED_OPT[@]}" -gt 0 ]; then
  echo "=== [4b/6] Pass-2 retry for ${#FAILED_OPT[@]} optional module(s) with full KBUILD_EXTRA_SYMBOLS ==="
  RETRY_LIST=("${FAILED_OPT[@]}")
  FAILED_OPT=()
  for m in "${RETRY_LIST[@]}"; do
    if [[ "$m" == *"(missing dir)"* ]] || [[ "$m" == "kernel5.15/gpu/natt/mali" ]]; then
      FAILED_OPT+=("$m")
      continue
    fi
    build_ext_mod "$m" 0
  done
fi

echo "=== [5/6] Packaging DTB/DTBO images (stock slot B header parity) & verified module partitions ==="
BASE_DTB="$DIST_DIR/dtb/ums9230-base.dtb"
DTBO_FILE="$DIST_DIR/dtbo/ums9230-m5a-overlay.dtbo"
if [ -f "$MKDTBOIMG" ]; then
  # Stock vendor_boot_b wraps base DTB in a 1-entry mkdtboimg table (magic=0xd7b7ab1e, id=0, rev=0, page_size=2048)
  python3 "$MKDTBOIMG" create "$DIST_DIR/dtb/dtb-vendor_boot.img" \
    --page_size=2048 \
    "$BASE_DTB" --id=0x0 --rev=0x0
  # Single-entry M5A DTBO with stock board_id=0x00001100
  python3 "$MKDTBOIMG" create "$DIST_DIR/dtbo/dtbo-single.img" \
    --page_size=2048 \
    "$DTBO_FILE" --id=0x00001100 --rev=0x0
  # Multi-entry DTBO with the stock M5A id table (6 entries; lk boots index 1, id=0x1100)
  MULTI_ARGS=()
  for did in 0x1900 0x1100 0x4900 0x4100 0x6100 0x1100; do
    MULTI_ARGS+=("$DTBO_FILE" "--id=$did" "--rev=0x0")
  done
  python3 "$MKDTBOIMG" create "$DIST_DIR/dtbo/dtbo-m5a-multi.img" \
    --page_size=2048 \
    "${MULTI_ARGS[@]}"
fi

# Collect all built .ko files flat into dist/modules/all and cleanly strip debug sections
rm -f "$DIST_DIR/modules/all"/*.ko "$DIST_DIR/modules/vendor_boot"/* "$DIST_DIR/modules/vendor_dlkm"/*
find "$STAGING_DIR/lib/modules/$KREL" -name '*.ko' -exec cp -f {} "$DIST_DIR/modules/all/" \;
find "$MODULES_DIR" -name '*.ko' -exec cp -f {} "$DIST_DIR/modules/all/" \;
# [M5A] prebuilt 5.15 GKI vendor modules (touch icnl9916-tddi + fingerprint chipone_fp): no source exists.
# They were built against INOI A35's almost-pure-GKI config, so their symbol CRCs cannot match this kernel
# (Unisoc built in, USER_NS, DYNAMIC_DEBUG... change core struct layouts). Bring-up approach: rewrite vermagic to
# exactly match this kernel, strip __versions (like modprobe --force-modversion) and rely on
# CONFIG_MODULE_FORCE_LOAD=y. CRC mismatches are logged; a crash in these modules is possible.
PREBUILT_SRC="${PREBUILT_MODULES_DIR:-$KERNEL_DIR/prebuilt/a35-5.15}"
if compgen -G "$PREBUILT_SRC/*.ko" >/dev/null; then
  echo "=== [5a] Importing prebuilt vendor modules from $PREBUILT_SRC ==="
  mkdir -p "$DIST_DIR/logs"
  python3 - "$PREBUILT_SRC" "$DIST_DIR/modules/all" "$OUT_DIR/Module.symvers" "$DIST_DIR/logs/prebuilt_modules_check.txt" <<'PYEOF'
import sys,os,re,glob,subprocess,struct,shutil,tempfile,collections
src,dst,symvers,logp=sys.argv[1:5]
pre={os.path.basename(k) for k in glob.glob(src+"/*.ko")}
def blob(ko):
    d=tempfile.mktemp(); subprocess.run(["llvm-objcopy","--dump-section",".modinfo="+d,ko,"/dev/null"],check=True)
    b=open(d,"rb").read(); os.unlink(d); return b
cnt=collections.Counter()
for k in glob.glob(dst+"/*.ko"):
    if os.path.basename(k) in pre: continue
    m=re.search(rb"vermagic=([^\0]+)\0",blob(k))
    if m: cnt[m.group(1)]+=1
assert cnt, "no in-tree module found to take vermagic from"
ref=cnt.most_common(1)[0][0]
crcs={}
for l in open(symvers):
    p=l.split()
    if len(p)>=2: crcs[p[1]]=int(p[0],16)
out=["target vermagic (from %d in-tree modules): %s"%(cnt[ref],ref.decode())]
for ko in sorted(glob.glob(src+"/*.ko")):
    name=os.path.basename(ko); tmp=tempfile.mktemp(suffix=".ko"); shutil.copy(ko,tmp)
    b=blob(tmp); m=re.search(rb"vermagic=([^\0]+)\0",b); old=m.group(1)
    new=b.replace(b"vermagic="+old+b"\0",b"vermagic="+ref+b"\0")
    # CRC report before stripping
    vf=tempfile.mktemp(); r=subprocess.run(["llvm-objcopy","--dump-section","__versions="+vf,tmp,"/dev/null"],capture_output=True)
    bad=[];tot=0
    if r.returncode==0:
        v=open(vf,"rb").read()
        for i in range(0,len(v),64):
            crc,=struct.unpack("<Q",v[i:i+8]); sym=v[i+8:i+64].split(b"\0")[0].decode()
            if sym=="module_layout": continue
            tot+=1
            if sym not in crcs: bad.append(sym+"(missing)")
            elif (crcs[sym]&0xffffffff)!=(crc&0xffffffff): bad.append(sym)
    nf=tempfile.mktemp(); open(nf,"wb").write(new)
    subprocess.run(["llvm-objcopy","--update-section",".modinfo="+nf,"--remove-section","__versions",tmp],check=True)
    shutil.move(tmp,os.path.join(dst,name))
    out.append("%s: vermagic rewritten, __versions stripped (CRC check bypassed); %d versioned symbols, %d would mismatch: %s"%(name,tot,len(bad),bad[:10]))
open(logp,"w").write("\n".join(out)+"\n"); print("\n".join(out))
PYEOF
else
  echo "WARNING: no prebuilt vendor modules in $PREBUILT_SRC - M5A touch and fingerprint will not work"
fi
for ko in "$DIST_DIR/modules/all"/*.ko; do
  [ -f "$ko" ] && llvm-strip --strip-debug "$ko" || true
done

# Drop duplicate in-tree WCN/GNSS modules when external unisoc_* counterparts exist
if [ -f "$DIST_DIR/modules/all/unisoc_wcn_bsp.ko" ]; then
  rm -f "$DIST_DIR/modules/all/wcn_bsp.ko" \
        "$DIST_DIR/modules/all/gnss_common_ctl_all.ko" \
        "$DIST_DIR/modules/all/gnss_dbg.ko" \
        "$DIST_DIR/modules/all/gnss_pmnotify_ctl.ko"
fi

# Drop aggressive Unisoc/Oplus hang-panic debug watchdogs (native_hang_monitor panics
# if any vendor_dlkm insmod takes >2000ms during concurrent apexd eMMC I/O)
rm -f "$DIST_DIR/modules/all/native_hang_monitor.ko" \
      "$DIST_DIR/modules/all/sprd_aphang.ko" \
      "$DIST_DIR/modules/all/shutdown_detect.ko"

# Partition modules into vendor_boot (with automatic transitive dependency closure) and vendor_dlkm,
# topologically sort all modules.load* files, generate depmod metadata with exact stock path prefixes,
# and run a strict self-verification gate before exiting.
export DIST_DIR OUT_DIR KREL
python3 - <<'PYEOF'
import os, shutil, struct, subprocess, collections, sys

dist = os.environ["DIST_DIR"]
out_dir = os.environ["OUT_DIR"]
krel = os.environ["KREL"]

all_dir = f"{dist}/modules/all"
vb_dir = f"{dist}/modules/vendor_boot"
vd_dir = f"{dist}/modules/vendor_dlkm"

all_mods = sorted(f for f in os.listdir(all_dir) if f.endswith(".ko"))
assert all_mods, "No .ko modules found in dist/modules/all!"

name_to_file = {f[:-3].replace("-", "_"): f for f in all_mods}
mod_deps = {}
vermagics = set()

for f in all_mods:
    out = subprocess.check_output(["modinfo", f"{all_dir}/{f}"], text=True, stderr=subprocess.DEVNULL)
    deps = []
    vm = None
    for line in out.splitlines():
        if line.startswith("vermagic:"):
            vm = line.split(":", 1)[1].strip()
        elif line.startswith("depends:"):
            raw = line.split(":", 1)[1].strip()
            if raw:
                deps = [d.strip() for d in raw.split(",") if d.strip()]
    mod_deps[f] = deps
    vermagics.add(vm)

# With CONFIG_MODVERSIONS the kernel ignores the release string and compares only the flags after it; modules
# without __versions (the prebuilt touch/fingerprint ones) are rewritten to the exact string, so this must be 1.
assert len(vermagics) == 1, f"Multiple vermagics found: {vermagics}"

# First-stage + recovery seed patterns (exact M5A stock + 5.15 renamed equivalents)
vb_seeds = [
    "sysdump", "unisoc-sched", "unisoc_mm_emem", "unisoc_mm_reclaim",
    "sprd_wdt_fiq", "sprd_sip_svc", "sprd_systimer", "sprd_time_sync", "sprd_time_sync_cp",
    "clk-sprd", "ums9230-clk",
    "spi-sprd-adi", "sprd-pmic-spi", "sprd-sc27xx-spi", "rtc-sc27xx",
    "sc2730-regulator", "sprd_soc_id", "rpmb", "sprd_hwspinlock",
    "nvmem-sc27xx-efuse", "nvmem_sprd_cache_efuse", "nvmem_sprd_efuse",
    "i2c-sprd", "i2c-sprd-hw", "i2c-sprd-hw-v2",
    "sprd-cpufreq-v2", "sprd-cpufreq-public", "sprd_7sreset", "sprd_uid",
    "trusty", "trusty-pm", "trusty-log", "trusty-irq", "trusty-ipc", "trusty-virtio", "sprd_shm",
    "gpio-eic-sprd", "gpio-sprd", "gpio-pmic-eic-sprd",
    "mmc_hsq", "mmc_swcq", "sdhci-sprd",
    "sprd_pmic_syscon", "sprd_pmic_wdt", "sprd_pdbg", "sprd_power_manager",
    "unisoc-mailbox", "sprd-sipc-virt-bus", "sipc-core", "spipe", "spool", "sipx", "seth",
    "sprd_modem_loader", "usb_f_vser", "sprd_iq", "slog_bridge", "sbuf_bridge", "sblock_bridge",
    "pinctrl-sprd", "pinctrl-sprd-qogirl6", "spi-sprd", "pwm-sprd",
    "sc27xx_adc", "sc27xx-poweroff", "sc27xx-vibra",
    "extcon-usb-gpio", "sprd_usbpinmux", "sprd-bc1p2", "phy-sprd-commonphy", "phy-sprd-qogirl6",
    "sprd_tcpm", "sc27xx_typec", "sc27xx_pd", "musb_hdrc", "musb_sprd",
    "sprd-dma", "unisoc-iommu", "ion_ipc_trusty", "sprd-dmabuf", "cma_heap", "system_heap",
    "apsys-dvfs", "sprd-gsp", "sprd-drm",
    "sprd_battery_info", "sc27xx_fuel_gauge", "bq2560x-charger", "eta6937-charger", "sprd-charger-manager",
    "zsmalloc", "zram",
]

# Resolve seed filenames
vb_set = set()
seed_order = []
for pat in vb_seeds:
    f = name_to_file.get(pat.replace("-", "_"))
    if f and f not in vb_set:
        vb_set.add(f)
        seed_order.append(f)

# Transitive closure for vendor_boot
changed = True
while changed:
    changed = False
    for f in list(vb_set):
        for dep in mod_deps[f]:
            df = name_to_file.get(dep.replace("-", "_"))
            assert df is not None, f"CRITICAL: {f} depends on missing module {dep}!"
            if df not in vb_set:
                vb_set.add(df)
                seed_order.append(df)
                changed = True

vd_set = set(all_mods) - vb_set

for f in sorted(vb_set):
    shutil.copy2(f"{all_dir}/{f}", f"{vb_dir}/{f}")
for f in sorted(vd_set):
    shutil.copy2(f"{all_dir}/{f}", f"{vd_dir}/{f}")

def topo_sort(mods, preloaded=set(), pref_order=None):
    mods = set(mods)
    pref_idx = {m: i for i, m in enumerate(pref_order or [])}
    indeg = {m: 0 for m in mods}
    adj = collections.defaultdict(list)
    for m in mods:
        for dep in mod_deps[m]:
            df = name_to_file.get(dep.replace("-", "_"))
            assert df is not None, f"Missing dep {dep} for {m}"
            if df in preloaded:
                continue
            assert df in mods, f"Cross-partition dep violation: {m} needs {df}"
            adj[df].append(m)
            indeg[m] += 1
    ready = sorted([m for m, d in indeg.items() if d == 0], key=lambda x: (pref_idx.get(x, 10**6), x))
    result = []
    while ready:
        cur = ready.pop(0)
        result.append(cur)
        for nxt in adj[cur]:
            indeg[nxt] -= 1
            if indeg[nxt] == 0:
                ready.append(nxt)
                ready.sort(key=lambda x: (pref_idx.get(x, 10**6), x))
    assert len(result) == len(mods), f"Dependency cycle detected among: {sorted(mods - set(result))}"
    return result

vb_load = topo_sort(vb_set, preloaded=set(), pref_order=seed_order)
vd_load = topo_sort(vd_set, preloaded=vb_set)

# Offline charger & cali load subsets for vendor_dlkm (strictly closed & topo-sorted)
def closed_subset(seeds, pool):
    s = {name_to_file[p.replace("-", "_")] for p in seeds if name_to_file.get(p.replace("-", "_")) in pool}
    ch = True
    while ch:
        ch = False
        for m in list(s):
            for dep in mod_deps[m]:
                df = name_to_file.get(dep.replace("-", "_"))
                if df in pool and df not in s:
                    s.add(df); ch = True
    return topo_sort(s, preloaded=vb_set)

charger_load = closed_subset([
    "leds-sc27xx-bltc", "ledtrig-pattern", "sc27xx_tsensor_thermal",
    "sprd_thermal", "sprd_thermal_ctl", "thermal-generic-adc",
    "sprd_cpu_cooling", "sprd_map", "trusty-tui"
], vd_set)

cali_load = closed_subset([
    "leds-sc27xx-bltc", "sc27xx_tsensor_thermal", "sprd_thermal",
    "unisoc_wcn_bsp", "sprd_wlan_combo", "sprdbt_tty", "sprd_fm",
    "unisoc_gnss_common_ctl_all", "sprd_audio_usb_offload"
], vd_set)

def write_list(path, items):
    with open(path, "w") as fp:
        for it in items:
            fp.write(it + "\n")

write_list(f"{vb_dir}/modules.load", vb_load)
write_list(f"{vb_dir}/modules.load.recovery", vb_load)
write_list(f"{vd_dir}/modules.load", vd_load)
write_list(f"{vd_dir}/modules.load.charger", charger_load)
write_list(f"{vd_dir}/modules.load.cali", cali_load)

# Stock init.insmod.cfg used by /vendor/bin/init.insmod.sh
with open(f"{vd_dir}/init.insmod.cfg", "w") as fp:
    fp.write("modprobe|*\nsetprop|vendor.all.modules.ready\n")

# Generate modules.dep directly from verified modinfo graph with exact stock prefixes:
#   vendor_boot -> /lib/modules/<name>.ko:
#   vendor_dlkm -> /vendor/lib/modules/<name>.ko:
# and run depmod for modules.alias / modules.softdep.
def write_depmod_meta(target_dir, prefix, pool, preloaded=set()):
    # Compute full transitive deps inside pool in reverse-topo order (standard depmod format)
    order = topo_sort(pool, preloaded=preloaded)
    pos_map = {m: i for i, m in enumerate(order)}
    with open(f"{target_dir}/modules.dep", "w") as fp:
        for m in sorted(pool):
            seen = set()
            stack = list(mod_deps[m])
            while stack:
                d = stack.pop()
                df = name_to_file.get(d.replace("-", "_"))
                if df and df in pool and df not in seen:
                    seen.add(df)
                    stack.extend(mod_deps[df])
            ordered_deps = sorted(seen, key=lambda x: -pos_map[x])
            if ordered_deps:
                rhs = " ".join(f"{prefix}/{d}" for d in ordered_deps)
                fp.write(f"{prefix}/{m}: {rhs}\n")
            else:
                fp.write(f"{prefix}/{m}:\n")

    tmp_root = f"{out_dir}/depmod_tmp"
    shutil.rmtree(tmp_root, ignore_errors=True)
    mod_root = f"{tmp_root}/lib/modules/{krel}"
    os.makedirs(mod_root, exist_ok=True)
    for f in pool:
        shutil.copy2(f"{target_dir}/{f}", f"{mod_root}/{f}")
    for meta in ("modules.order", "modules.builtin"):
        src = f"{out_dir}/{meta}"
        if os.path.exists(src):
            shutil.copy2(src, f"{mod_root}/{meta}")
    subprocess.run(["depmod", "-b", tmp_root, krel], check=False)
    for meta in ("modules.alias", "modules.softdep"):
        src = f"{mod_root}/{meta}"
        if os.path.exists(src):
            shutil.copy2(src, f"{target_dir}/{meta}")

write_depmod_meta(vb_dir, "/lib/modules", vb_set, preloaded=set())
write_depmod_meta(vd_dir, "/vendor/lib/modules", vd_set, preloaded=vb_set)

# ==========================================================
# STRICT CI SELF-VERIFICATION GATE (FAIL-FAST ON ANY BUG!)
# ==========================================================
print("=== Running CI Binary & Dependency Self-Verification Gate ===")

# 1. Kernel ARM64 magic
img_hdr = open(f"{dist}/boot/Image", "rb").read(64)
magic = struct.unpack("<I", img_hdr[56:60])[0]
assert magic == 0x644d5241, f"Bad Image magic 0x{magic:08x}"

# 2. DTB & DTBO table headers + 100% overlay __fixups__ check
def parse_fdt_node(data, node_name):
    m, _, off_s, off_str, _, _, _, _, _, sz_s = struct.unpack(">10I", data[:40])
    assert m == 0xd00dfeed
    pos, end, stack, props = off_s, off_s + sz_s, [], {}
    while pos < end:
        tok = struct.unpack(">I", data[pos:pos+4])[0]; pos += 4
        if tok == 1:
            z = data.index(b"\x00", pos); stack.append(data[pos:z].decode("ascii", "ignore")); pos = (z + 4) & ~3
        elif tok == 2:
            if stack: stack.pop()
        elif tok == 3:
            plen, noff = struct.unpack(">II", data[pos:pos+8]); pos += 8
            pval = data[pos:pos+plen]; pos = (pos + plen + 3) & ~3
            nz = data.index(b"\x00", off_str + noff)
            pname = data[off_str + noff:nz].decode("ascii", "ignore")
            if stack and stack[-1] == node_name: props[pname] = pval
        elif tok == 9: break
    return props

base_syms = parse_fdt_node(open(f"{dist}/dtb/ums9230-base.dtb", "rb").read(), "__symbols__")
ovl_fixups = parse_fdt_node(open(f"{dist}/dtbo/ums9230-m5a-overlay.dtbo", "rb").read(), "__fixups__")
missing_fx = sorted(set(ovl_fixups) - set(base_syms))
assert not missing_fx, f"Overlay __fixups__ missing in base DTB: {missing_fx}"

# Real libfdt fdtoverlay merge verification (proves LK libfdt can merge cleanly!)
if shutil.which("fdtoverlay"):
    merged_dtb = f"{out_dir}/merged_verify.dtb"
    subprocess.run(["fdtoverlay", "-i", f"{dist}/dtb/ums9230-base.dtb", "-o", merged_dtb, f"{dist}/dtbo/ums9230-m5a-overlay.dtbo"], check=True)
    mb = open(merged_dtb, "rb").read()
    assert b"androidboot.hardware=ums9230_1h10" in mb, "Merged DTB missing androidboot.hardware=ums9230_1h10!"
    assert b"widevine@df400000" in mb, "Merged DTB missing widevine@df400000!"
    print("  fdtoverlay merge test: PASS (androidboot.hardware=ums9230_1h10 & widevine@df400000 verified)")

# Check wrapped vendor_boot DTB & 6-entry DTBO table
for path, exp_cnt, exp_id in [
    (f"{dist}/dtb/dtb-vendor_boot.img", 1, 0x0),
    (f"{dist}/dtbo/dtbo-m5a-multi.img", 6, 0x00001100),
]:
    if os.path.exists(path):
        b = open(path, "rb").read()
        m, tsz, hsz, esz, ecnt, eoff, pgsz, ver = struct.unpack(">8I", b[:32])
        assert m == 0xd7b7ab1e and ecnt == exp_cnt and pgsz == 2048 and ver == 0, f"Bad DT table {path}"
        idx = 1 if ecnt > 1 else 0
        _, fo, eid, erev, c0, c1, c2, c3 = struct.unpack(">8I", b[eoff+idx*esz:eoff+idx*esz+32])
        assert eid == exp_id and erev == 0 and (c0, c1, c2, c3) == (0, 0, 0, 0), f"Bad entry[{idx}] in {path}"
        assert struct.unpack(">I", b[fo:fo+4])[0] == 0xd00dfeed, f"Bad FDT magic in {path}"

# 3. Verify 0 duplicate WCN/GNSS modules
assert not os.path.exists(f"{all_dir}/wcn_bsp.ko"), "Duplicate wcn_bsp.ko still present!"

# 4. Verify critical boot modules are in vendor_boot
for req in ("sprd-pmic-spi.ko", "sc2730-regulator.ko", "sdhci-sprd.ko", "sysdump.ko", "sprd_usbpinmux.ko", "extcon-usb-gpio.ko", "sprd_power_manager.ko", "sprd-drm.ko", "unisoc_mm_reclaim.ko", "musb_sprd.ko"):
    assert req in vb_set, f"CRITICAL: {req} missing from vendor_boot!"
print("  note: goodix_fp is not used on M5A; touch/fingerprint come from prebuilt modules:", sorted(m for m in (vb_set|vd_set) if m in ("icnl9916-tddi.ko","chipone_fp.ko")))

# 5. Verify topological order on all 5 load files
def verify_order(path, pool, preloaded):
    loaded = set(preloaded)
    for line in open(path):
        f = line.strip()
        if not f: continue
        assert f in pool, f"{f} in {path} not in target dir!"
        for dep in mod_deps[f]:
            df = name_to_file[dep.replace("-", "_")]
            assert df in loaded, f"ORDER BUG in {path}: {f} before {df}"
        loaded.add(f)

verify_order(f"{vb_dir}/modules.load", vb_set, set())
verify_order(f"{vb_dir}/modules.load.recovery", vb_set, set())
verify_order(f"{vd_dir}/modules.load", vd_set, vb_set)
verify_order(f"{vd_dir}/modules.load.charger", vd_set, vb_set)
verify_order(f"{vd_dir}/modules.load.cali", vd_set, vb_set)

# 6. Verify modules.dep prefixes and completeness
vb_dep_lines = [l for l in open(f"{vb_dir}/modules.dep") if l.strip()]
vd_dep_lines = [l for l in open(f"{vd_dir}/modules.dep") if l.strip()]
assert len(vb_dep_lines) == len(vb_set), f"vendor_boot modules.dep count mismatch: {len(vb_dep_lines)} != {len(vb_set)}"
assert len(vd_dep_lines) == len(vd_set), f"vendor_dlkm modules.dep count mismatch: {len(vd_dep_lines)} != {len(vd_set)}"
for l in vb_dep_lines:
    assert l.startswith("/lib/modules/"), f"Bad vendor_boot dep prefix: {l}"
for l in vd_dep_lines:
    assert l.startswith("/vendor/lib/modules/"), f"Bad vendor_dlkm dep prefix: {l}"

print(f"PASS! All verification checks succeeded: {len(all_mods)} modules (vendor_boot={len(vb_set)}, vendor_dlkm={len(vd_set)}), 0 dep/order bugs, {len(ovl_fixups)}/{len(ovl_fixups)} DT fixups OK!")
PYEOF

# Build ready-to-flash EROFS vendor_dlkm.img (matching stock /dev/block/dm-6 EROFS LZ4)
if command -v mkfs.erofs >/dev/null 2>&1; then
  VD_IMG_ROOT="$OUT_DIR/vendor_dlkm_root"
  rm -rf "$VD_IMG_ROOT"
  mkdir -p "$VD_IMG_ROOT/lib/modules"
  cp -a "$DIST_DIR/modules/vendor_dlkm/." "$VD_IMG_ROOT/lib/modules/"
  mkfs.erofs -zlz4hc -T 0 "$DIST_DIR/vendor_dlkm/vendor_dlkm.img" "$VD_IMG_ROOT" \
    || mkfs.erofs -zlz4 -T 0 "$DIST_DIR/vendor_dlkm/vendor_dlkm.img" "$VD_IMG_ROOT"
  VD_SZ=$(stat -c%s "$DIST_DIR/vendor_dlkm/vendor_dlkm.img")
  echo "Built EROFS vendor_dlkm.img: $VD_SZ bytes (stock vendor_dlkm_b partition = 9555968 bytes)"
  if [ "$VD_SZ" -gt 9555968 ]; then
    echo "WARNING: vendor_dlkm.img ($VD_SZ) exceeds stock vendor_dlkm_b size (9555968)!"
  fi
fi

echo "=== [6/6] Writing build summary ==="
TOTAL_KO="$(ls -1 "$DIST_DIR/modules/all"/*.ko 2>/dev/null | wc -l)"
VB_KO="$(ls -1 "$DIST_DIR/modules/vendor_boot"/*.ko 2>/dev/null | wc -l)"
VD_KO="$(ls -1 "$DIST_DIR/modules/vendor_dlkm"/*.ko 2>/dev/null | wc -l)"
SAMPLE_KO="$(ls -1 "$DIST_DIR/modules/all"/*.ko 2>/dev/null | head -n1 || true)"
VERMAGIC="$( [ -n "$SAMPLE_KO" ] && modinfo -F vermagic "$SAMPLE_KO" 2>/dev/null || echo unknown )"

{
  echo "# FreeYond M5A (UMS9230) 5.15 GKI Build Summary"
  echo ""
  echo "- **Kernel Release:** \`$KREL\`"
  echo "- **Vermagic:** \`$VERMAGIC\`"
  echo "- **LTO Mode:** \`$LTO_MODE\` (ccache=$USE_CCACHE)"
  echo "- **Total .ko modules:** $TOTAL_KO (vendor_boot: $VB_KO, vendor_dlkm: $VD_KO)"
  echo "- **Built external modules (${#BUILT_EXT[@]}):** ${BUILT_EXT[*]:-none}"
  echo "- **Failed/skipped optional external modules (${#FAILED_OPT[@]}):** ${FAILED_OPT[*]:-none}"
  echo ""
  echo "## Key Artifacts"
  ls -lh "$DIST_DIR/boot" "$DIST_DIR/dtb" "$DIST_DIR/dtbo" "$DIST_DIR/vendor_dlkm"
} | tee "$DIST_DIR/build-summary.txt"

(cd "$DIST_DIR" && sha256sum boot/* dtb/* dtbo/* vendor_dlkm/* 2>/dev/null > SHA256SUMS.txt || sha256sum boot/* dtb/* dtbo/* > SHA256SUMS.txt)
echo "=== DONE ==="

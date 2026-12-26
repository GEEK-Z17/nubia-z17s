#!/usr/bin/env bash
# =============================================================================
# Z17s (NX595J) MoKee MK90.0 + Droidspaces 内核：编译 -> 校验 -> 确认 -> 写 boot
#
# 运行环境：WSL2 Ubuntu 或任意 x86_64 Linux（不要在 /mnt/c 下编译）
#
# 用法：
#   ./build-and-flash.sh build    # 仅编译内核，产出 Image.gz-dtb
#   ./build-and-flash.sh verify   # 在设备上组装新 boot 镜像并回读校验（不写 boot）
#   ./build-and-flash.sh flash    # 输入 YES 后才把已校验镜像写入 boot 并重启
#   ./build-and-flash.sh check    # 重启后核对新内核选项与 Magisk 状态
#   ./build-and-flash.sh app      # 安装 Droidspaces APK（可选）
#
# 安全约束：
#   * flash 必须单独调用且交互输入 YES 才执行 dd；
#   * verify 阶段只读 boot，不改动任何分区；
#   * 任一阶段失败立即退出。
# =============================================================================
set -euo pipefail

WORKDIR="${WORKDIR:-$HOME/ds-kernel}"
SRC="$WORKDIR/kernel"
TC64="$WORKDIR/toolchains/aarch64-linux-android-4.9"
TC32="$WORKDIR/toolchains/arm-linux-androideabi-4.9"
PATCHDIR="$WORKDIR/patches"
EXPORT="$WORKDIR/export"

# 源码与工具链来源（已核实存在）
KERNEL_REPO="https://github.com/mxy218/android_kernel_nubia_msm8998.git"
KERNEL_BRANCH="lineage-16.0-clang"          # 4.4.246, Android 9 (Pie)，与 MK90.0 对齐
BASE_DEFCONFIG="mxy-nx595j-perf_defconfig"   # 仓库内 nx595j 专用 defconfig
DS_DEFCONFIG="mxy-nx595j-ds_defconfig"      # 本脚本生成的合并版
TC_BRANCH="lineage-19.1"
PATCH_BASE="https://raw.githubusercontent.com/ravindu644/Droidspaces-OSS/main/Documentation/resources/kernel-patches/non-GKI"

# 本机已有 adb（Windows 版 platform-tools）；如 Linux 原生 adb 在 PATH 中也可
ADB_WIN="/mnt/c/Users/hi/WorkBuddy/2026-12-26-10-04-45/tools/platform-tools/adb.exe"
APP_APK="/mnt/c/Users/hi/WorkBuddy/2026-12-26-10-04-45/tools/Droidspaces-universal-v7.6.0.apk"

OUT_IMG="$SRC/arch/arm64/boot/Image.gz-dtb"
IMG_EXPORT="$EXPORT/Image.gz-dtb"
NEW_BOOT_LOCAL="$EXPORT/new_boot.img"

# ------------------------------- 基础函数 -----------------------------------
say()  { printf '\n\033[1;36m[%s]\033[0m %s\n' "$1" "$2"; }
ok()   { printf '  \033[1;32m[OK]\033[0m %s\n' "$1"; }
warn() { printf '  \033[1;33m[WARN]\033[0m %s\n' "$1"; }
die()  { printf '\n\033[1;31m[FAIL]\033[0m %s\n' "$1" >&2; exit 1; }

need_linux() {
  [ "$(uname -s)" = "Linux" ] || die "必须在 Linux / WSL2 中运行（当前: $(uname -s)）"
}

pick_adb() {
  if [ -x "$ADB_WIN" ]; then ADB="$ADB_WIN"
  elif command -v adb >/dev/null 2>&1; then ADB="adb"
  else die "未找到 adb。请在 WSL 中执行: sudo apt-get install -y android-tools-adb 或设置 ADB_WIN"
  fi
  say ADB "使用 $ADB"
  "$ADB" get-state >/dev/null 2>&1 || die "adb 未连接设备。请确认手机已连接、已开启 USB 调试并授权本机"
  local serial; serial=$("$ADB" get-serialno)
  local model;  model=$("$ADB" shell getprop ro.product.model | tr -d '\r')
  ok "设备: $model ($serial)"
}

win_path() {
  if [[ "$ADB" == *.exe ]] && command -v wslpath >/dev/null 2>&1; then
    wslpath -w "$1"
  else
    printf '%s\n' "$1"
  fi
}
push_file() { "$ADB" push "$(win_path "$1")" "$2" >/dev/null; }
pull_file() { "$ADB" pull "$1" "$(win_path "$2")" >/dev/null; }

check_deps() {
  local missing=""
  for c in git make gcc bc bison flex patch python3 sha256sum; do
    command -v "$c" >/dev/null 2>&1 || missing="$missing $c"
  done
  if [ -n "$missing" ]; then
    die "缺少命令:$missing
  请先执行: sudo apt-get update && sudo apt-get install -y git make gcc bc bison flex libssl-dev python3 patch"
  fi
}

# ------------------------------- build --------------------------------------
apply_patch() {  # $1=patch 文件
  local p="$1"
  if patch -p1 -N --batch --dry-run -s < "$p" >/dev/null 2>&1; then
    patch -p1 -N --batch < "$p" >/dev/null
    ok "补丁已应用: $(basename "$p")"
  elif patch -p1 -R --batch --dry-run -s < "$p" >/dev/null 2>&1; then
    ok "补丁已存在，跳过: $(basename "$p")"
  else
    warn "补丁不适用（可能为 4.14+ 专用），已跳过: $(basename "$p")"
  fi
}

write_fragment() {
  mkdir -p "$WORKDIR"
  cat > "$WORKDIR/droidspaces.fragment" <<'EOF'
CONFIG_SYSCTL=y
CONFIG_SYSVIPC=y
CONFIG_POSIX_MQUEUE=y
CONFIG_NAMESPACES=y
CONFIG_UTS_NS=y
CONFIG_IPC_NS=y
CONFIG_PID_NS=y
CONFIG_NET_NS=y
CONFIG_SECCOMP=y
CONFIG_SECCOMP_FILTER=y
CONFIG_CGROUPS=y
CONFIG_CGROUP_SCHED=y
CONFIG_FAIR_GROUP_SCHED=y
CONFIG_CGROUP_FREEZER=y
CONFIG_CGROUP_DEVICE=y
CONFIG_DEVTMPFS=y
CONFIG_OVERLAY_FS=y
CONFIG_USER_NS=y
CONFIG_VETH=y
CONFIG_BRIDGE=y
CONFIG_NETFILTER=y
CONFIG_NF_CONNTRACK=y
CONFIG_NF_CONNTRACK_IPV4=y
CONFIG_NF_NAT=y
CONFIG_NF_NAT_IPV4=y
CONFIG_IP_NF_IPTABLES=y
CONFIG_IP_NF_FILTER=y
CONFIG_IP_NF_NAT=y
CONFIG_IP_NF_TARGET_MASQUERADE=y
CONFIG_NETFILTER_XT_TARGET_MASQUERADE=y
CONFIG_NETFILTER_XT_TARGET_TCPMSS=y
CONFIG_NETFILTER_XT_MATCH_ADDRTYPE=y
CONFIG_IP_ADVANCED_ROUTER=y
CONFIG_IP_MULTIPLE_TABLES=y
# CONFIG_ANDROID_PARANOID_NETWORK is not set
EOF
}

stage_build() {
  need_linux; check_deps; mkdir -p "$WORKDIR" "$EXPORT" "$PATCHDIR"

  if [ ! -d "$SRC/.git" ]; then
    say 1/5 "克隆内核源码 (4.4.246 / lineage-16.0-clang)"
    git clone --depth 1 -b "$KERNEL_BRANCH" "$KERNEL_REPO" "$SRC" || die "内核源码克隆失败"
  else
    ok "内核源码已存在: $SRC"
  fi

  if [ ! -x "$TC64/bin/aarch64-linux-android-gcc" ]; then
    say 2/5 "下载 aarch64 gcc 4.9 工具链"
    mkdir -p "$WORKDIR/toolchains"
    git clone --depth 1 -b "$TC_BRANCH" \
      "https://github.com/LineageOS/android_prebuilts_gcc_linux-x86_aarch64_aarch64-linux-android-4.9" "$TC64" \
      || die "aarch64 工具链克隆失败"
  fi
  if [ ! -x "$TC32/bin/arm-linux-androideabi-gcc" ]; then
    say 2/5 "下载 arm (32位) gcc 4.9 工具链"
    mkdir -p "$WORKDIR/toolchains"
    git clone --depth 1 -b "$TC_BRANCH" \
      "https://github.com/LineageOS/android_prebuilts_gcc_linux-x86_arm_arm-linux-androideabi-4.9" "$TC32" \
      || die "arm 工具链克隆失败"
  fi
  ok "工具链就绪"

  say 3/5 "获取并应用 Droidspaces non-GKI 补丁"
  curl -fsSL -o "$PATCHDIR/01_xt_qtaguid.patch" \
    "$PATCH_BASE/01.fix_kernel_panic_in_xt_qtaguid.patch" || warn "01 补丁下载失败"
  curl -fsSL -o "$PATCHDIR/02_cgroup_prefix.patch" \
    "$PATCH_BASE/02.fix_restore%20cgroup%20file%20prefix%20handling%20.patch" || warn "02 补丁下载失败"
  (
    cd "$SRC"
    [ -s "$PATCHDIR/01_xt_qtaguid.patch" ] && apply_patch "$PATCHDIR/01_xt_qtaguid.patch"
    if [ -s "$PATCHDIR/02_cgroup_prefix.patch" ]; then
      # 4.4 源码树路径是 kernel/cgroup.c，官方补丁写的是 kernel/cgroup/cgroup.c
      sed 's#kernel/cgroup/cgroup\.c#kernel/cgroup.c#g' \
        "$PATCHDIR/02_cgroup_prefix.patch" > "$PATCHDIR/02_cgroup_prefix_4.4.patch"
      apply_patch "$PATCHDIR/02_cgroup_prefix_4.4.patch"
    fi
  )

  say 4/5 "合并 defconfig 并检查必选项"
  write_fragment
  cat "$SRC/arch/arm64/configs/$BASE_DEFCONFIG" > "$SRC/arch/arm64/configs/$DS_DEFCONFIG"
  printf '\n' >> "$SRC/arch/arm64/configs/$DS_DEFCONFIG"
  cat "$WORKDIR/droidspaces.fragment" >> "$SRC/arch/arm64/configs/$DS_DEFCONFIG"

  local cc64="CROSS_COMPILE=$TC64/bin/aarch64-linux-android-"
  local cc32="CROSS_COMPILE_ARM32=$TC32/bin/arm-linux-androideabi-"
  (
    cd "$SRC"
    make ARCH=arm64 "$cc64" "$cc32" "$DS_DEFCONFIG" >/dev/null
  )
  local bad=0
  for o in CONFIG_NAMESPACES CONFIG_PID_NS CONFIG_UTS_NS CONFIG_IPC_NS CONFIG_NET_NS \
           CONFIG_SYSVIPC CONFIG_POSIX_MQUEUE CONFIG_SECCOMP CONFIG_SECCOMP_FILTER \
           CONFIG_CGROUPS CONFIG_CGROUP_DEVICE CONFIG_VETH CONFIG_BRIDGE \
           CONFIG_DEVTMPFS CONFIG_OVERLAY_FS; do
    if grep -q "^${o}=y" "$SRC/.config"; then ok "$o=y"; else warn "缺少 $o"; bad=1; fi
  done
  if grep -q '^CONFIG_ANDROID_PARANOID_NETWORK=y' "$SRC/.config"; then
    warn "CONFIG_ANDROID_PARANOID_NETWORK 仍为 y（NAT 容器将无网络）"; bad=1
  else
    ok "ANDROID_PARANOID_NETWORK 已关闭"
  fi
  [ "$bad" -eq 0 ] || die ".config 必选项不完整，已中止编译"
  cp "$SRC/.config" "$EXPORT/kernel.config"

  say 4.5/5 "修正同目录头文件的尖括号 include 写法"
  SRC="$SRC" python3 - <<'PY'
import os, re
root = os.environ["SRC"]
pat = re.compile(r'#include\s*<([^>/]+\.h)>')
changed = 0
for dirpath, _, files in os.walk(root):
    if "/.git" in dirpath.replace("\\", "/"):
        continue
    hs = {f for f in files if f.endswith(".h")}
    if not hs:
        continue
    for f in files:
        if not (f.endswith(".c") or f.endswith(".h")):
            continue
        p = os.path.join(dirpath, f)
        try:
            with open(p, "r", encoding="utf-8", errors="surrogateescape") as fh:
                t = fh.read()
        except OSError:
            continue
        def repl(m):
            h = m.group(1)
            return ('#include "%s"' % h) if h in hs else m.group(0)
        nt = pat.sub(repl, t)
        if nt != t:
            with open(p, "w", encoding="utf-8", errors="surrogateescape") as fh:
                fh.write(nt)
            changed += 1
            print("  fixed include:", os.path.relpath(p, root))
print("  fixed files:", changed)
PY
  ok "include 修正完成"

  say 4.6/5 "为 ftrace 头文件所在目录补充 -I\$(src)"
  for d in \
    drivers/android drivers/devfreq drivers/gpu/drm drivers/gpu/drm/amd/amdgpu \
    drivers/gpu/drm/i915 drivers/gpu/drm/msm drivers/gpu/drm/msm/sde drivers/gpu/drm/radeon \
    drivers/gpu/msm drivers/media/platform/coda drivers/media/platform/msm/sde/rotator \
    drivers/misc/cxl drivers/misc/mei drivers/net/ethernet/msm drivers/net/wireless/ath \
    drivers/net/wireless/ath/ath5k drivers/net/wireless/ath/ath6kl drivers/net/wireless/ath/wil6210 \
    drivers/net/wireless/brcm80211/brcmfmac drivers/net/wireless/brcm80211/brcmsmac \
    drivers/net/wireless/iwlwifi drivers/net/wireless/mediatek/mt7601u \
    drivers/platform/msm/ipa/ipa_v2 drivers/platform/msm/ipa/ipa_v3 drivers/platform/msm/mhi \
    drivers/staging/rdma/hfi1 drivers/usb/dwc3 drivers/usb/host drivers/video/adf \
    fs/gfs2 fs/nfs fs/nfsd fs/ocfs2 fs/xfs kernel/trace net/ieee802154 net/mac80211 \
    net/mac802154 net/rmnet_data net/wireless samples/trace_events sound/core sound/hda sound/pci/hda ; do
    mf="$SRC/$d/Makefile"
    [ -f "$mf" ] || continue
    grep -qF 'ccflags-y += -I$(src)' "$mf" || echo 'ccflags-y += -I$(src)' >> "$mf"
  done
  ok "Makefile 补充完成"

  say 4.7/5 "让源码树内构建同样带上每目录 -I\$(obj)（等价于 O= 构建）"
  SRC="$SRC" python3 - <<'PY'
import os, re
p = os.path.join(os.environ["SRC"], "scripts", "Makefile.lib")
t = open(p, "r", encoding="utf-8", errors="surrogateescape").read()
pat = re.compile(r"ifeq \(\$\(KBUILD_SRC\),\)\n(__c_flags\s*=\s*)\$\(_c_flags\)")
new = "ifeq (1,1)\n\\g<1>$(call addtree,-I$(obj)) $(call flags,_c_flags)"
nt, n = pat.subn(lambda m: "ifeq (1,1)\n" + m.group(1) + "$(call addtree,-I$(obj)) $(call flags,_c_flags)", t, count=1)
if n == 1:
    open(p, "w", encoding="utf-8", errors="surrogateescape").write(nt)
    print("  patched scripts/Makefile.lib: in-tree build now adds -I$(obj)")
else:
    print("  WARN: Makefile.lib pattern not found, skipped")
PY
  ok "kbuild 路径补充完成"

  say 5/5 "开始编译 Image.gz-dtb（首次约 5-15 分钟）"
  (
    cd "$SRC"
    export PATH="$TC64/bin:$TC32/bin:$PATH"
    make ARCH=arm64 "$cc64" "$cc32" JOBS="${JOBS:-$(nproc)}" \
      HOSTCFLAGS="-Wall -Wmissing-prototypes -Wstrict-prototypes -O2 -fomit-frame-pointer -std=gnu89 -fno-stack-protector -fcommon" \
      -j"${JOBS:-$(nproc)}" Image.gz-dtb
  ) || die "编译失败，请把上面的报错贴出来"

  [ -s "$OUT_IMG" ] || die "未找到产物: $OUT_IMG"
  cp "$OUT_IMG" "$IMG_EXPORT"
  rm -f "$EXPORT/verified.ok"
  say BUILD "编译通过"
  ls -lh "$IMG_EXPORT"
  sha256sum "$IMG_EXPORT" | tee "$EXPORT/Image.gz-dtb.sha256"
}

# ------------------------------- verify -------------------------------------
stage_verify() {
  [ -s "$IMG_EXPORT" ] || die "未找到 $IMG_EXPORT，请先执行: ./build-and-flash.sh build"
  pick_adb

  say 1/4 "本地校验 Image.gz-dtb（gzip 结构 + 内核版本串）"
  python3 - "$IMG_EXPORT" <<'PY'
import sys, zlib, re
p = sys.argv[1]
data = open(p, "rb").read()
assert data[:2] == b"\x1f\x8b", "文件不是 gzip"
z = zlib.decompressobj(16 + zlib.MAX_WBITS)
raw = z.decompress(data)
m = re.search(rb"Linux version ([0-9][^\x00 ]*)", raw)
assert m, "解压内容中未找到 Linux version 串"
print(f"  压缩包: {len(data)} bytes -> 解压后: {len(raw)} bytes")
print(f"  内核版本串: {m.group(1).decode()}")
assert m.group(1).startswith(b"4.4."), f"内核主版本异常: {m.group(1)!r}"
print("  LOCAL_IMAGE_OK")
PY
  ok "本地镜像合法"

  say 2/4 "把镜像与校验脚本推到设备（只读 boot）"
  push_file "$IMG_EXPORT" /data/local/tmp/Image.gz-dtb
  cat > "$EXPORT/ds_verify.sh" <<'EOS'
#!/system/bin/sh
set -e
WORK=/data/local/tmp/ds_boot
BOOT=/dev/block/bootdevice/by-name/boot
BB=/data/adb/magisk/busybox
MK=/data/adb/magisk/magiskboot
[ -x "$MK" ] || { echo "NO_MAGISKBOOT"; exit 2; }
rm -rf "$WORK"; mkdir -p "$WORK"; cd "$WORK"
dd if="$BOOT" of=orig.img 2>/dev/null
cp orig.img /data/local/tmp/boot_before_flash.img
"$MK" unpack orig.img > unpack_orig.log 2>&1 || { echo "UNPACK_ORIG_FAIL"; exit 2; }
cp /data/local/tmp/Image.gz-dtb kernel
"$MK" repack orig.img new.img > repack.log 2>&1 || { echo "REPACK_FAIL"; exit 2; }
mkdir vfy; cd vfy
"$MK" unpack ../new.img > unpack_new.log 2>&1 || { echo "UNPACK_NEW_FAIL"; exit 2; }
"$BB" cmp kernel /data/local/tmp/Image.gz-dtb || { echo "KERNEL_MISMATCH"; exit 3; }
"$BB" cmp ramdisk.cpio ../ramdisk.cpio || { echo "RAMDISK_CHANGED"; exit 3; }
cd ..
echo "KERNEL_MATCH_OK"
echo "RAMDISK_UNCHANGED_OK"
PART_SZ=$(cat /sys/block/sde18/size 2>/dev/null || echo 0)
PART_BYTES=$((PART_SZ * 512))
NEW_SZ=$("$BB" stat -c %s new.img)
ORIG_SZ=$("$BB" stat -c %s orig.img)
echo "ORIG_SIZE=$ORIG_SZ"
echo "NEW_SIZE=$NEW_SZ"
echo "PART_BYTES=$PART_BYTES"
[ "$PART_BYTES" -gt 0 ] || { echo "NO_PART_SIZE"; exit 4; }
[ "$NEW_SZ" -le "$PART_BYTES" ] || { echo "IMAGE_TOO_LARGE"; exit 4; }
"$MK" unpack new.img > unpack_check.log 2>&1 || { echo "UNPACK_CHECK_FAIL"; exit 4; }
grep -q "kernel" unpack_check.log || true
echo "VERIFY_OK"
EOS
  push_file "$EXPORT/ds_verify.sh" /data/local/tmp/ds_verify.sh

  say 3/4 "设备端组装新 boot 并回读比对（不写 boot）"
  "$ADB" shell sh /data/local/tmp/ds_verify.sh | tee "$EXPORT/verify.log"
  grep -q "VERIFY_OK" "$EXPORT/verify.log" || die "设备端校验失败，详见 $EXPORT/verify.log"

  say 4/4 "取回待刷镜像到本地"
  pull_file /data/local/tmp/ds_boot/new.img "$NEW_BOOT_LOCAL"
  "$ADB" shell "rm -rf /data/local/tmp/ds_boot/vfy" >/dev/null 2>&1 || true
  sha256sum "$NEW_BOOT_LOCAL" | tee "$EXPORT/new_boot.img.sha256"
  touch "$EXPORT/verified.ok"
  say VERIFY "校验通过。boot 分区未被修改。"
  echo "  待刷镜像: $NEW_BOOT_LOCAL ($(stat -c %s "$NEW_BOOT_LOCAL") bytes)"
  echo "  确认要写入时再执行: ./build-and-flash.sh flash"
}

# ------------------------------- flash --------------------------------------
stage_flash() {
  pick_adb
  [ -f "$EXPORT/verified.ok" ] || die "没有通过校验的镜像，请先执行: ./build-and-flash.sh verify"
  [ -s "$NEW_BOOT_LOCAL" ] || die "缺少 $NEW_BOOT_LOCAL，请重新 verify"

  printf '\n================ 写入前确认 ================\n'
  echo "目标分区 : /dev/block/bootdevice/by-name/boot -> /dev/block/sde18"
  echo "写入镜像 : $NEW_BOOT_LOCAL (sha256 见 $EXPORT/new_boot.img.sha256)"
  echo "回退方案 : 电脑 backups/boot_mk90_magisk20.4_backup.img"
  echo "           手机 /data/local/tmp/boot_before_flash.img"
  printf '===========================================\n'
  read -r -p "确认把上述镜像写入 boot 并重启？输入 YES 继续: " ans
  [ "$ans" = "YES" ] || { echo "已取消，未写入 boot。"; exit 0; }

  say FLASH "写入 boot 分区"
  push_file "$NEW_BOOT_LOCAL" /data/local/tmp/new_boot.img
  cat > "$EXPORT/ds_flash.sh" <<'EOS'
#!/system/bin/sh
set -e
SRC=/data/local/tmp/new_boot.img
BOOT=/dev/block/bootdevice/by-name/boot
BB=/data/adb/magisk/busybox
[ -f "$SRC" ] || { echo "NO_IMAGE"; exit 2; }
SZ=$("$BB" stat -c %s "$SRC")
PART_BYTES=$(( $(cat /sys/block/sde18/size) * 512 ))
[ "$SZ" -le "$PART_BYTES" ] || { echo "TOO_BIG"; exit 3; }
dd if="$SRC" of="$BOOT" || { echo "DD_FAIL"; exit 4; }
sync
echo "FLASH_OK size=$SZ"
EOS
  push_file "$EXPORT/ds_flash.sh" /data/local/tmp/ds_flash.sh
  "$ADB" shell sh /data/local/tmp/ds_flash.sh | tee "$EXPORT/flash.log"
  grep -q "FLASH_OK" "$EXPORT/flash.log" || die "写入失败，未重启；可用备份 dd 回去"
  "$ADB" reboot
  say FLASH "已写入并重启。开机后运行: ./build-and-flash.sh check"
}

# ------------------------------- check --------------------------------------
stage_check() {
  pick_adb
  say CHECK "等待开机完成"
  "$ADB" wait-for-device
  "$ADB" shell 'i=0; while [ "$(getprop sys.boot_completed)" != "1" ] && [ $i -lt 180 ]; do sleep 1; i=$((i+1)); done; echo "boot_completed=$(getprop sys.boot_completed)"'
  say CHECK "读取新内核与配置"
  "$ADB" shell 'uname -a; echo "SELinux: $(getenforce)"; echo "--- config ---"; zcat /proc/config.gz | grep -E "^CONFIG_(NAMESPACES|PID_NS|UTS_NS|IPC_NS|NET_NS|SYSVIPC|POSIX_MQUEUE|SECCOMP|SECCOMP_FILTER|CGROUPS|CGROUP_DEVICE|VETH|BRIDGE|DEVTMPFS|OVERLAY_FS|USER_NS)=" | sort; echo "--- paranoid ---"; zcat /proc/config.gz | grep ANDROID_PARANOID || echo "ANDROID_PARANOID_NETWORK: off"; echo "--- ns ---"; ls /proc/self/ns/; echo "--- magisk ---"; ls -l /sbin/su /data/adb/magisk/magiskboot; /sbin/magisk -V' | tee "$EXPORT/check.log"
  say CHECK "若上面 15 个 CONFIG 均为 =y 且 /proc/self/ns 含 pid/ipc/uts，即满足 Droidspaces 要求。下一步可执行: ./build-and-flash.sh app"
}

# ------------------------------- app ----------------------------------------
stage_app() {
  pick_adb
  [ -f "$APP_APK" ] || die "未找到 APK: $APP_APK"
  say APP "安装 Droidspaces APK"
  "$ADB" install -r "$(win_path "$APP_APK")"
  ok "已安装。请在手机上打开 Droidspaces -> 授予 Root -> 首页检查后端 -> 设置->要求->检查要求"
}

usage() {
  sed -n '4,18p' "$0"
}

case "${1:-}" in
  build)  stage_build ;;
  verify) stage_verify ;;
  flash)  stage_flash ;;
  check)  stage_check ;;
  app)    stage_app ;;
  *)      usage; exit 1 ;;
esac

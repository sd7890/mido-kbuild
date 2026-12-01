#!/usr/bin/env bash
# 交叉编译 mido (Redmi Note 4x, MSM8953) 3.18.140 内核
# 产物: out/arch/arm64/boot/Image.gz-dtb
#
# 环境变量:
#   MODE=baseline|patched      baseline = 原始配置构建; patched = 应用 Droidspaces 增量
#   KCOMMIT=<sha>              源码提交（固定，保证可复现）
#   TOOLCHAIN=gcc|clang        默认 gcc（3.18 + GCC 4.9 是该平台最成熟组合）
#   JOBS=<n>                   并行度，默认 nproc
set -euo pipefail

MODE="${MODE:-patched}"
KCOMMIT="${KCOMMIT:-cd837a5094e81435562799451ee5d42590de10b2}"
TOOLCHAIN="${TOOLCHAIN:-gcc}"
# modpost 的 section mismatch 检查:
#   strict   = 有 mismatch 就中止（默认，最保守）
#   diagnose = 打印每一处 mismatch 详情并继续编译（仅用于定位，产物需人工审查后才可使用）
MODPOST_MODE="${MODPOST_MODE:-strict}"
JOBS="${JOBS:-$(nproc)}"
REPO="${REPO:-https://github.com/zeelog/android_kernel_xiaomi_mido.git}"
BRANCH="${BRANCH:-lineage-17.1}"
DEFCONFIG="${DEFCONFIG:-mido_defconfig}"
WORK="${WORK:-$PWD}"
SRC="$WORK/kernel"
OUT="$WORK/out"
LOG="$WORK/build.log"

mkdir -p "$OUT"
exec > >(tee -a "$LOG") 2>&1
echo "===== build start $(date -u +%FT%TZ) ====="
echo "MODE=$MODE KCOMMIT=$KCOMMIT TOOLCHAIN=$TOOLCHAIN JOBS=$JOBS"

# ---------- 1. 源码 ----------
# 注意: 用完整 40 位 sha 才能 fetch 到指定提交；短 sha 会退化为分支头。
if [ ! -d "$SRC/.git" ]; then
  git init -q "$SRC"
  git -C "$SRC" remote add origin "$REPO"
fi
echo "--- fetching source ---"
if ! git -C "$SRC" fetch --depth 1 origin "$KCOMMIT"; then
  echo "!! 无法按 sha 获取，退回分支 $BRANCH"; git -C "$SRC" fetch --depth 1 origin "$BRANCH"
fi
git -C "$SRC" checkout -q --force FETCH_HEAD
SRC_SHA=$(git -C "$SRC" rev-parse HEAD)
echo "source commit = $SRC_SHA"
git -C "$SRC" log -1 --format='  %H%n  %ad%n  %s' --date=iso

# ---------- 1.5 内核补丁 ----------
# patches/common/      : 任何模式都打（修的是源码自身缺陷，与 Droidspaces 无关）
# patches/droidspaces/ : 仅 patched 模式打（Droidspaces 官方要求的 non-GKI 补丁）
# baseline 保留「原配置 + common 修正」，用来单独验证工具链能否产出可启动镜像。
apply_patches() {
  local dir="$1" p
  for p in "$dir"/*.patch; do
    [ -e "$p" ] || continue
    echo "  apply $(basename "$p")"
    patch -d "$SRC" -p1 -s < "$p" || { echo "!! 补丁失败: $p"; exit 1; }
  done
}
echo "--- 应用内核补丁 ---"
apply_patches "$WORK/patches/common"
if [ "$MODE" = "patched" ]; then
  apply_patches "$WORK/patches/droidspaces"
fi
echo "  校验: cgroup 改动=$(grep -c 'Droidspaces/LXC' "$SRC/kernel/cgroup.c" 2>/dev/null || echo 0)" \
     "dma_mmu_remap __initdata=$(grep -c 'dma_mmu_remap_num __initdata' "$SRC/arch/arm64/mm/mmu.c" 2>/dev/null || echo 0)"

# ---------- 2. 工具链 ----------
TCDIR="$WORK/tc"; mkdir -p "$TCDIR"
GCC_ARCHIVE="https://android.googlesource.com/platform/prebuilts/gcc/linux-x86/aarch64/aarch64-linux-android-4.9/+archive/refs/tags/android-10.0.0_r47.tar.gz"
# 内核开了 CONFIG_COMPAT，arch/arm64/Makefile 强制要求 32 位交叉编译器
ARM_ARCHIVE="https://android.googlesource.com/platform/prebuilts/gcc/linux-x86/arm/arm-linux-androideabi-4.9/+archive/refs/tags/android-10.0.0_r47.tar.gz"
CLANG_ARCHIVE="https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86/+archive/refs/tags/android-10.0.0_r47/clang-r353983c.tar.gz"

if [ ! -d "$TCDIR/gcc/bin" ]; then
  echo "--- downloading gcc 4.9 aarch64 (64 位交叉) ---"
  curl -fsSL --retry 3 -o "$TCDIR/gcc.tar.gz" "$GCC_ARCHIVE"
  mkdir -p "$TCDIR/gcc"; tar -xzf "$TCDIR/gcc.tar.gz" -C "$TCDIR/gcc"
fi
if [ ! -d "$TCDIR/arm/bin" ]; then
  echo "--- downloading gcc 4.9 arm (32 位兼容 vDSO 用) ---"
  curl -fsSL --retry 3 -o "$TCDIR/arm.tar.gz" "$ARM_ARCHIVE"
  mkdir -p "$TCDIR/arm"; tar -xzf "$TCDIR/arm.tar.gz" -C "$TCDIR/arm"
fi
export PATH="$TCDIR/gcc/bin:$TCDIR/arm/bin:$PATH"

if [ "$TOOLCHAIN" = "clang" ] && [ ! -d "$TCDIR/clang/bin" ]; then
  echo "--- downloading clang r353983c ---"
  curl -fsSL --retry 3 -o "$TCDIR/clang.tar.gz" "$CLANG_ARCHIVE"
  mkdir -p "$TCDIR/clang"; tar -xzf "$TCDIR/clang.tar.gz" -C "$TCDIR/clang"
fi

export ARCH=arm64
export CROSS_COMPILE=aarch64-linux-android-
export CROSS_COMPILE_ARM32=arm-linux-androideabi-
if [ "$TOOLCHAIN" = "clang" ]; then
  export PATH="$TCDIR/clang/bin:$PATH"
  export CC=clang
  export CLANG_TRIPLE=aarch64-linux-gnu-
else
  export CC="${CROSS_COMPILE}gcc"
fi
echo "--- toolchain ---"
"$CC" --version | head -2
${CROSS_COMPILE}ld --version | head -1

# ---------- 3. defconfig ----------
echo "--- make $DEFCONFIG ---"
make -C "$SRC" O="$OUT" ARCH=arm64 "$DEFCONFIG"
cp "$OUT/.config" "$WORK/config.baseline"

# ---------- 4. 基线配置比对 ----------
echo "--- 对比基线配置与设备实测运行配置 ---"
REF="$WORK/reference/running_config.txt"
if [ -f "$REF" ]; then
  python3 "$WORK/scripts/compare_config.py" "$WORK/config.baseline" "$REF" \
    | tee "$WORK/config_baseline_vs_device.txt"
fi

apply_delta() {
  local file="$1" action opt
  while read -r action opt _; do
    case "$action" in
      enable)  "$SRC/scripts/config" --file "$OUT/.config" --enable  "${opt#CONFIG_}" ;;
      disable) "$SRC/scripts/config" --file "$OUT/.config" --disable "${opt#CONFIG_}" ;;
      module)  "$SRC/scripts/config" --file "$OUT/.config" --module  "${opt#CONFIG_}" ;;
      ''|'#'*) : ;;
      *) echo "跳过未知指令: $action $opt" ;;
    esac
  done < "$file"
}

# ---------- 5. 应用增量 ----------
# 5a. 与设备原内核对齐（两种模式都做），让配置尽量逼近设备实测状态
if [ -f "$WORK/config/match_device.delta" ]; then
  echo "--- 应用「对齐设备原内核」增量 ---"
  apply_delta "$WORK/config/match_device.delta"
  make -C "$SRC" O="$OUT" ARCH=arm64 olddefconfig
fi

# 5b. Droidspaces 功能增量（仅 patched 模式）
if [ "$MODE" = "patched" ]; then
  echo "--- 应用 Droidspaces 配置增量 ---"
  apply_delta "$WORK/config/droidspaces.delta"
  make -C "$SRC" O="$OUT" ARCH=arm64 olddefconfig
fi
cp "$OUT/.config" "$WORK/config.final"

# ---------- 6. 编译 ----------
export KBUILD_BUILD_USER="droidspaces"
export KBUILD_BUILD_HOST="ci"
export KBUILD_BUILD_TIMESTAMP="$(date -u +'%Y-%m-%d %H:%M:%S UTC')"
echo "--- 编译 Image.gz-dtb (-j$JOBS) ---"
MODPOST_ARGS=()
if [ "$MODPOST_MODE" = "diagnose" ]; then
  echo "!! MODPOST_MODE=diagnose: section mismatch 只告警不中止，并打印逐条详情"
  MODPOST_ARGS=(CONFIG_DEBUG_SECTION_MISMATCH=y CONFIG_NO_ERROR_ON_MISMATCH=y KBUILD_MODPOST_WARN=1)
fi
make -C "$SRC" O="$OUT" ARCH=arm64 -j"$JOBS" Image.gz-dtb "${MODPOST_ARGS[@]}" 2>&1 | tee "$WORK/compile.log"
# 把 modpost 的 mismatch 明细单独汇总，方便逐条审查
grep -nE 'WARNING:.*[Ss]ection mismatch|Section mismatch in reference' "$WORK/compile.log" \
  > "$WORK/section_mismatch.txt" 2>/dev/null || true
echo "--- section mismatch 条目数: $(wc -l < "$WORK/section_mismatch.txt" 2>/dev/null || echo 0) ---"
cat "$WORK/section_mismatch.txt" 2>/dev/null || true

# ---------- 7. 产物 ----------
IMG="$OUT/arch/arm64/boot/Image.gz-dtb"
ls -l "$IMG"
mkdir -p "$WORK/artifacts"
cp "$IMG" "$WORK/artifacts/Image.gz-dtb"
cp "$WORK/config.baseline" "$WORK/artifacts/config.baseline"
cp "$WORK/config.final" "$WORK/artifacts/config.final"
cp "$WORK/section_mismatch.txt" "$WORK/artifacts/section_mismatch.txt" 2>/dev/null || true
# 补丁清单（含 sha256），便于交付时溯源
{
  echo "# mode=$MODE  applied patches:"
  for p in "$WORK"/patches/common/*.patch; do
    [ -e "$p" ] && sha256sum "$p"
  done
  if [ "$MODE" = "patched" ]; then
    for p in "$WORK"/patches/droidspaces/*.patch; do
      [ -e "$p" ] && sha256sum "$p"
    done
  fi
} > "$WORK/artifacts/PATCHES.txt"
{
  echo "mode=$MODE"
  echo "source_commit=$SRC_SHA"
  echo "source_repo=$REPO"
  echo "toolchain=$TOOLCHAIN"
  echo "cc=$("$CC" --version | head -1)"
  echo "ld=$(${CROSS_COMPILE}ld --version | head -1)"
  echo "build_time_utc=$(date -u +%FT%TZ)"
  echo "image_size=$(stat -c%s "$IMG")"
} > "$WORK/artifacts/BUILDINFO.txt"
( cd "$WORK/artifacts" && sha256sum Image.gz-dtb config.final config.baseline > SHA256SUMS.txt )
cat "$WORK/artifacts/BUILDINFO.txt" "$WORK/artifacts/SHA256SUMS.txt"
echo "--- 内核版本串（从镜像里提取）---"
strings -a "$OUT/arch/arm64/boot/Image" 2>/dev/null | grep -m1 'Linux version' || true
echo "===== build done $(date -u +%FT%TZ) ====="

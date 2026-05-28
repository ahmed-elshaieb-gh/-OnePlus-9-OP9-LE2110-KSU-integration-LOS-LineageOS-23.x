#!/bin/bash
set -e

KERNEL_DIR=/home/aelshaieb/kernel-build/src/kernel
OUT=$KERNEL_DIR/out
BUILD_DIR=/home/aelshaieb/kernel-build
# Use Clang 21 (r563880c) if available — required to match stock LOS 23.2 build
if [ -x "$BUILD_DIR/toolchain-clang21-full/bin/clang" ]; then
    TOOLCHAIN=$BUILD_DIR/toolchain-clang21-full
else
    echo "WARNING: Clang 21 not found, falling back to Clang 20 (may not boot)"
    TOOLCHAIN=$BUILD_DIR/toolchain
fi
MAGISKBOOT=$BUILD_DIR/tools/magiskboot
BOOT_IMG=$BUILD_DIR/los_latest/boot.img
IMAGE=$OUT/arch/arm64/boot/Image

export PATH="$TOOLCHAIN/bin:$PATH"
echo "Using toolchain: $($TOOLCHAIN/bin/clang --version | head -1)"

# ── Step 1: Generate .config from defconfig ──────────────────────────────────
echo "[1/3] Generating .config from lahaina-qgki_defconfig..."
cd "$KERNEL_DIR"
make O=out ARCH=arm64 LLVM=1 \
    CROSS_COMPILE=aarch64-linux-gnu- \
    CROSS_COMPILE_ARM32=arm-linux-gnueabi- \
    LOCALVERSION="" \
    vendor/lahaina-qgki_defconfig

# ── Step 2: Build kernel ──────────────────────────────────────────────────────
echo "[2/3] Building kernel ($(nproc) threads)..."
make O=out ARCH=arm64 LLVM=1 \
    CROSS_COMPILE=aarch64-linux-gnu- \
    CROSS_COMPILE_ARM32=arm-linux-gnueabi- \
    LOCALVERSION="" \
    -j$(nproc) 2>&1 | tee "$BUILD_DIR/build.log"

if [ ! -f "$IMAGE" ]; then
    echo "ERROR: $IMAGE not found — build failed. Check $BUILD_DIR/build.log"
    exit 1
fi
echo "Kernel image: $(ls -lh $IMAGE)"

# ── Step 3: Repack boot.img with magiskboot ───────────────────────────────────
echo "[3/3] Repacking boot.img..."
TMPDIR=$(mktemp -d)
trap "rm -rf $TMPDIR" EXIT

cp "$BOOT_IMG" "$TMPDIR/boot.img"
cd "$TMPDIR"
$MAGISKBOOT unpack boot.img

echo "Unpacked components:"
ls -lh "$TMPDIR/"

cp "$IMAGE" "$TMPDIR/kernel"
echo "Replaced kernel: $(ls -lh $TMPDIR/kernel)"

OUTPUT="$BUILD_DIR/new-boot.img"
$MAGISKBOOT repack boot.img "$OUTPUT"

echo ""
echo "========================================="
echo "SUCCESS: Boot image ready:"
echo "  $OUTPUT  ($(du -sh $OUTPUT | cut -f1))"
echo "========================================="
echo "Flash with:"
echo "  fastboot flash boot_a $OUTPUT"
echo "  fastboot flash vendor_boot_a $BUILD_DIR/los_latest/vendor_boot.img"
echo "  fastboot flash dtbo_a $BUILD_DIR/los_latest/dtbo.img"
echo "(no reboot — manual reboot after confirming flash)"

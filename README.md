# OnePlus 9 (OP9 / LE2110) — KernelSU-Next on LineageOS 23.x
### Linux 5.4 · SM8350 · Non-GKI QGKI · Manual Hooks · SELinux Enforcing

This guide documents how to build a KernelSU-Next integrated kernel for the OnePlus 9 (LE2110) running LineageOS 23.2 (Android 16). It took 39 builds to get right. This document records everything so you don't have to repeat that journey.

**Final result**: KernelSU-Next v3.2.0 (33132), hook mode Manual, SELinux Enforcing, fully working.

---

## Device Info

| Item | Value |
|------|-------|
| Device | OnePlus 9 (codename: lemonade) |
| Model | LE2110 |
| SoC | Qualcomm SM8350 (Snapdragon 888 / Lahaina) |
| Kernel | Linux 5.4.302, non-GKI QGKI |
| Target ROM | LineageOS 23.2 (Android 16) |
| Boot header | v3 (A/B slots) |
| Active slot | A |

---

## Prerequisites

### Ubuntu packages

```bash
sudo apt update
sudo apt install -y \
    git curl wget unzip \
    bc bison flex libssl-dev \
    libelf-dev python3 python3-pip \
    build-essential gcc-aarch64-linux-gnu \
    gcc-arm-linux-gnueabi \
    libncurses-dev gawk openssl \
    pahole zip
```

### Android platform tools (fastboot + adb)

```bash
mkdir -p ~/kernel-build/tools/platform-tools
cd ~/kernel-build/tools/platform-tools
wget https://dl.google.com/android/repository/platform-tools-latest-linux.zip
unzip platform-tools-latest-linux.zip
mv platform-tools/* .
rmdir platform-tools
chmod +x fastboot adb
```

### magiskboot (for repacking boot.img)

```bash
mkdir -p ~/kernel-build/tools
# Download from Magisk releases — get the Magisk APK, rename to .zip, extract
# Or grab the standalone binary from:
# https://github.com/topjohnwu/Magisk/releases (inside the APK as lib/x86_64/libmagiskboot.so)
# Rename to magiskboot and chmod +x
```

---

## Step 1 — Get the Kernel Source

```bash
mkdir -p ~/kernel-build/src
cd ~/kernel-build/src

git clone --depth=1 \
    -b lineage-23.2 \
    https://github.com/LineageOS/android_kernel_oneplus_sm8350 \
    kernel

cd kernel
```

> **Important**: We use commit `21b3312486b8` from the `lineage-23.2` branch. This matches the LOS 23.2 nightly that our vendor modules come from. If you're using a different nightly, make sure the kernel commit matches your ROM.

---

## Step 2 — Get Clang 21 Toolchain

**This is the most critical step.** Stock LOS 23.2 was compiled with **Clang 21.0.0 (r563880c)**. Using any other Clang version causes a kernel panic at early boot with no crash log — you'll just see a splash screen and a reboot. We confirmed this across 34 builds.

```bash
mkdir -p ~/kernel-build/toolchain-clang21
cd ~/kernel-build/toolchain-clang21

# Sparse checkout from AOSP prebuilts (only the clang-r563880c folder)
git init
git remote add origin https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86
git config core.sparseCheckout true
echo "clang-r563880c/" >> .git/info/sparse-checkout
git fetch --depth=1 origin main
git checkout FETCH_HEAD

# Move into place
cp -r clang-r563880c/* ../toolchain-clang21-full/
```

> If the AOSP sparse checkout is slow or fails, you can find r563880c on various Android kernel build mirrors. The key identifier is: `Android (14054515) clang version 21.0.0 (r563880c)`.

Verify:
```bash
~/kernel-build/toolchain-clang21-full/bin/clang --version
# Should output: Android (14054515) clang version 21.0.0 (r563880c)
```

---

## Step 3 — Get LOS 23.2 Boot Images

You need the stock boot.img, vendor_boot.img, and dtbo.img from the **same LOS 23.2 nightly** your device is running.

```bash
mkdir -p ~/kernel-build/los_latest
# Download from: https://download.lineageos.org/devices/lemonade/builds
# Get the latest nightly ZIP, extract:
# boot.img → ~/kernel-build/los_latest/boot.img
# vendor_boot.img → ~/kernel-build/los_latest/vendor_boot.img
# dtbo.img → ~/kernel-build/los_latest/dtbo.img
```

---

## Step 4 — Get KernelSU-Next (Legacy Branch)

```bash
cd ~/kernel-build/src/kernel/drivers

# Remove symlink if present (out-of-tree builds don't follow symlinks)
rm -rf kernelsu

git clone \
    -b legacy \
    https://github.com/rifsxd/KernelSU-Next \
    kernelsu
```

> **Why `legacy` branch?** The legacy branch supports non-GKI kernels (4.4–5.10). The main branch dropped non-GKI support.

---

## Step 5 — Apply Patches

All patches are in the `patches/` directory of this repo. Apply them to the kernel source:

```bash
cd ~/kernel-build/src/kernel

# Apply all patches in order
for p in /path/to/this/repo/patches/*.patch; do
    echo "Applying $p"
    git apply "$p"
done
```

### What each patch does

| Patch | What it changes |
|-------|----------------|
| `01-defconfig-ksu.patch` | Adds `CONFIG_KSU=y`, disables kprobes hook, ensures `CONFIG_OVERLAY_FS=y` |
| `02-drivers-kconfig-makefile.patch` | Adds KernelSU-Next to the driver build system |
| `03-fs-hooks.patch` | Adds KSU hooks to `exec.c`, `open.c`, `read_write.c`, `stat.c`, `namespace.c`, `internal.h` |
| `04-kernel-hooks.patch` | Adds KSU hooks to `kernel/reboot.c` and `kernel/sys.c` |
| `05-input-hook.patch` | Adds KSU hook to `drivers/input/input.c` |

### Fix the KernelSU-Next SELinux deadlock (CRITICAL)

Without this fix the phone will hard bootloop → enter EDL/RamDump mode.

**Root cause**: On pre-5.10 kernels, `apply_kernelsu_rules()` calls `preempt_enable()` while holding `write_lock(policy_rwlock)`. On SM8350 QGKI 5.4 with RT audio threads, this deadlocks the system. The watchdog fires, causing a panic → reboot loop.

```bash
# Edit drivers/kernelsu/selinux/rules.c
# Find lines ~77-84 (inside #ifndef SELINUX_POLICY_INSTEAD_SELINUX_SS):

# REPLACE THIS:
# // rwlock
# #if defined(KSU_COMPAT_USE_SELINUX_STATE)
# static inline rwlock_t *ksu_get_policy_rwlock(void) { return &selinux_state.ss->policy_rwlock; }
# #elif defined(KSU_COMPAT_HAS_EXPORTED_POLICY_RWLOCK)
# static inline rwlock_t *ksu_get_policy_rwlock(void) { extern rwlock_t policy_rwlock; return &policy_rwlock; }
# #else
# static inline rwlock_t *ksu_get_policy_rwlock(void) { return NULL; }
# #endif

# WITH THIS:
# // Force stop_machine path on pre-5.10 kernels: preempt_enable while holding
# // write_lock(policy_rwlock) deadlocks RT threads on SM8350 QGKI 5.4.
# static inline rwlock_t *ksu_get_policy_rwlock(void) { return NULL; }
```

Or apply directly with sed:
```bash
python3 - <<'EOF'
import re

path = "drivers/kernelsu/selinux/rules.c"
with open(path, "r") as f:
    content = f.read()

old = (
    "// rwlock\n"
    "#if defined(KSU_COMPAT_USE_SELINUX_STATE)\n"
    "static inline rwlock_t *ksu_get_policy_rwlock(void) { return &selinux_state.ss->policy_rwlock; }\n"
    "#elif defined(KSU_COMPAT_HAS_EXPORTED_POLICY_RWLOCK)\n"
    "static inline rwlock_t *ksu_get_policy_rwlock(void) { extern rwlock_t policy_rwlock; return &policy_rwlock; }\n"
    "#else\n"
    "static inline rwlock_t *ksu_get_policy_rwlock(void) { return NULL; }\n"
    "#endif"
)
new = (
    "// Force stop_machine path on pre-5.10 kernels: preempt_enable while holding\n"
    "// write_lock(policy_rwlock) deadlocks RT threads on SM8350 QGKI 5.4.\n"
    "static inline rwlock_t *ksu_get_policy_rwlock(void) { return NULL; }"
)

if old in content:
    content = content.replace(old, new)
    with open(path, "w") as f:
        f.write(content)
    print("Fix applied successfully")
else:
    print("Pattern not found — check rules.c manually")
EOF
```

### Fix the KSU version number

Without this, the manager app shows a warning ("version 1 too low, upgrade to 33110+"):

```bash
# Edit drivers/kernelsu/Kbuild
# Find and replace:
sed -i 's/KSU_VERSION_FALLBACK := 1/KSU_VERSION_FALLBACK := 33132/' drivers/kernelsu/Kbuild
sed -i 's/KSU_VERSION_TAG_FALLBACK := v0.0.1/KSU_VERSION_TAG_FALLBACK := v3.2.0/' drivers/kernelsu/Kbuild
```

---

## Step 6 — Build

```bash
cd ~/kernel-build

# Always clean before building (stale artifacts cause silent kernel deadlocks)
rm -rf src/kernel/out/

# Build (~15-20 min depending on CPU)
bash scripts/build_and_flash.sh > build.log 2>&1

# Check result
tail -15 build.log
# Should end with:
# SUCCESS: Boot image ready:
#   ~/kernel-build/new-boot.img  (193M)

# Verify KSU version
grep "KernelSU-Next version" build.log
# Should show: -- KernelSU-Next version fallback: 33132
```

---

## Step 7 — Flash

Boot the phone into fastboot (power off → hold Volume Down + Power).

```bash
FASTBOOT=~/kernel-build/tools/platform-tools/fastboot

$FASTBOOT flash boot_a ~/kernel-build/new-boot.img
$FASTBOOT flash vendor_boot_a ~/kernel-build/los_latest/vendor_boot.img
$FASTBOOT flash dtbo_a ~/kernel-build/los_latest/dtbo.img

# Do NOT run fastboot reboot — reboot manually from the phone
```

> **Always flash all three partitions.** Flashing only `boot_a` while leaving old `vendor_boot_a`/`dtbo_a` causes a splash hang.

Manually reboot the phone. Android should boot normally with KernelSU-Next active.

---

## Step 8 — Install KernelSU-Next Manager

Download the KernelSU-Next manager APK from:  
**github.com/rifsxd/KernelSU-Next** → Releases

Install via ADB:
```bash
adb install KernelSU-Next-*.apk
```

The manager should show:
- **Status**: Working — BUILT-IN (GKI1)
- **Version**: v3.2.0 (33132)
- **Hook mode**: Manual
- **SELinux**: Enforcing

---

## Step 9 — Deploy ksud (Meta Mount System)

The "Mount system: Meta | Not installed" status means the `ksud` userspace daemon hasn't been deployed yet. Do this once after the first boot:

```bash
ADB=~/kernel-build/tools/platform-tools/adb

# Pull KSU-Next APK from device and extract ksud
APK=$($ADB shell "pm path com.rifsxd.ksunext" | cut -d: -f2 | tr -d '\r')
$ADB pull "$APK" /tmp/ksunext.apk
unzip -o /tmp/ksunext.apk "lib/arm64-v8a/libksud.so" -d /tmp/ksunext/

# Deploy as root
$ADB root
$ADB push /tmp/ksunext/lib/arm64-v8a/libksud.so /data/adb/ksud
$ADB shell "chmod 755 /data/adb/ksud && chcon u:object_r:system_file:s0 /data/adb/ksud"

# Run install (must copy first — original binary is busy)
$ADB shell "cp /data/adb/ksud /data/local/tmp/ksud_i && chmod 755 /data/local/tmp/ksud_i && /data/local/tmp/ksud_i install"

# Reboot
$ADB reboot
```

After reboot, install a module via the KernelSU-Next manager, then reboot again. The mount system status will update to active.

---

## Restoring Stock Kernel

If anything goes wrong:

```bash
FASTBOOT=~/kernel-build/tools/platform-tools/fastboot

$FASTBOOT flash boot_a ~/kernel-build/los_latest/boot.img
$FASTBOOT flash vendor_boot_a ~/kernel-build/los_latest/vendor_boot.img
$FASTBOOT flash dtbo_a ~/kernel-build/los_latest/dtbo.img
```

Reboot manually.

---

## Critical Rules (Never Break These)

1. **Never use kprobes hook** (`CONFIG_KSU_KPROBES_HOOK=n` always) — kprobes causes bootloop on SM8350 QGKI 5.4 (confirmed issue #1041 on KernelSU-Next).
2. **Never install SuSFS modules** — SuSFS is broken on non-GKI QGKI devices, causes immediate kernel panic.
3. **Always clean `out/`** before builds with major config changes — stale artifacts cause silent kernel deadlocks.
4. **Always flash boot_a + vendor_boot_a + dtbo_a** — all three, every time.
5. **Never run `fastboot reboot`** after flashing — reboot manually from the phone.
6. **`fastboot boot <image>` does not work** on this device — always flash.
7. **Never disable `CONFIG_MODVERSIONS`** — causes vermagic mismatch, all vendor modules fail to load.
8. **Never disable `CONFIG_CFI_CLANG`** — `msm_drm.ko` (display) and `apr_dlkm.ko` (audio) require `__cfi_slowpath`.

---

## What We Got Wrong — Pitfalls & Root Causes

This section documents every major mistake made during the 39-build process, the symptom that appeared, the root cause, and the correct fix. Read this before you start.

---

### Pitfall 1: Wrong Clang Version (Builds 1–34)

**Symptom**: Kernel compiles cleanly. Phone boots to LOS splash screen, stays there forever (no reboot, no crash).

**What we tried**: Config changes, different kernel options, KPROBES on/off, CFI on/off, MODVERSIONS on/off — 33 builds worth of changes. None helped.

**Root cause**: Stock LOS 23.2 was compiled with **Clang 21.0.0 (r563880c)**. We were using Clang 20.0.0 (r547379). The generated code panics at early boot before the display driver or crash logger (pstore/ramoops) initializes. No panic message is ever visible.

**How we found it**: Switched to a completely clean build (no incremental stale objects). The clean build changed behavior from "silent hang" to "auto-reboot to slot B." That confirmed the kernel WAS panicking — it just wasn't visible before because stale artifacts from incremental builds caused the kernel to deadlock instead of panic. Once we got clean panics, we could diagnose further, and compared our toolchain against the version string embedded in the stock LOS 23.2 kernel binary.

**Fix**: Download and use Clang 21.0.0 (r563880c) from AOSP prebuilts. No other version has been tested to work with this kernel source.

---

### Pitfall 2: Stale Build Artifacts (Silent Deadlock)

**Symptom**: Kernel compiles. Phone hangs at splash screen, never reboots. Changing configs appears to have no effect.

**Root cause**: Doing incremental builds (`make` without cleaning `out/`) when fundamental configs change (LTO, CFI, MODVERSIONS, KPROBES) produces a corrupted binary that deadlocks silently, bypassing the watchdog and panic handler. The binary appears to build successfully but is broken.

**Fix**: Always `rm -rf src/kernel/out/` before building when you've changed major config options. A clean build converts a silent deadlock into a proper panic — which is diagnosable.

---

### Pitfall 3: KernelSU Kprobes Bootloop

**Symptom**: Kernel compiles with `CONFIG_KSU=y` and `CONFIG_KSU_KPROBES_HOOK=y`. Phone hard bootloops.

**Root cause**: Kprobes-based KSU hooks conflict with the SM8350 QGKI 5.4 kernel's kprobes implementation. This is a known issue documented in KernelSU-Next GitHub issue #1041. It affects all OnePlus 9/9 Pro devices and other Lahaina QGKI devices.

**Fix**: Always use `CONFIG_KSU_KPROBES_HOOK=n` and manually add hook calls to the kernel source files (see patches in this repo).

---

### Pitfall 4: KernelSU as a Symlink (KSU Not Compiled)

**Symptom**: Build succeeds. KSU manager shows "Not Working" or kernel doesn't recognize root. Build log shows no `drivers/kernelsu/*.o` compilation.

**Root cause**: We placed `drivers/kernelsu` as a symlink to the KernelSU-Next source directory. Out-of-tree builds using `make O=out` do not follow symlinks in the source tree — the directory appears empty to the build system.

**Fix**: Use a real directory. Clone KernelSU-Next directly into `drivers/kernelsu/` or copy it there:
```bash
# Wrong (symlink):
ln -s /path/to/KernelSU-Next/kernel drivers/kernelsu

# Correct (real directory):
git clone -b legacy https://github.com/rifsxd/KernelSU-Next drivers/kernelsu
```

---

### Pitfall 5: SELinux rwlock Deadlock → Hard Bootloop → EDL Mode

**Symptom**: Kernel compiles with KSU manual hooks, boots, but enters a hard bootloop within seconds of Android starting. After several failed boots, the phone enters **Qualcomm XBL RamDump / EDL mode** (a diagnostic screen, not a Linux crash). The message `"phoenix:pon too much times will not save xbl log"` appears.

**Root cause**: `apply_kernelsu_rules()` in `drivers/kernelsu/selinux/rules.c` has a hack for kernels older than 5.10: it calls `preempt_enable()` while still holding `write_lock(policy_rwlock)`. On SM8350 QGKI 5.4 with preemptive scheduling and RT audio threads (running at `SCHED_FIFO` priority), any RT thread needing a SELinux policy check will try to acquire `read_lock(policy_rwlock)` and block forever (preemption is re-enabled but the write lock is still held). The kernel watchdog fires, triggering a panic and reboot. After several such panics, the bootloader counts too many failed boots and enters EDL/RamDump mode.

This is NOT a Linux kernel panic screen. The EDL screen is the Qualcomm XBL bootloader's diagnostics mode, entered after the boot failure counter exceeds a threshold.

**Fix**: Force the safe `stop_machine()` path by making `ksu_get_policy_rwlock()` return NULL. The `stop_machine()` path halts all CPUs while modifying SELinux policy — no lock contention, no preemption issues.

Edit `drivers/kernelsu/selinux/rules.c`, inside the `#ifndef SELINUX_POLICY_INSTEAD_SELINUX_SS` block (lines ~77–84):

```c
// REMOVE all of this:
#if defined(KSU_COMPAT_USE_SELINUX_STATE)
static inline rwlock_t *ksu_get_policy_rwlock(void) { return &selinux_state.ss->policy_rwlock; }
#elif defined(KSU_COMPAT_HAS_EXPORTED_POLICY_RWLOCK)
static inline rwlock_t *ksu_get_policy_rwlock(void) { extern rwlock_t policy_rwlock; return &policy_rwlock; }
#else
static inline rwlock_t *ksu_get_policy_rwlock(void) { return NULL; }
#endif

// REPLACE WITH:
// Force stop_machine path on pre-5.10 kernels: preempt_enable while holding
// write_lock(policy_rwlock) deadlocks RT threads on SM8350 QGKI 5.4.
static inline rwlock_t *ksu_get_policy_rwlock(void) { return NULL; }
```

**Phone recovery after EDL mode**: Hold the power button for 15–20 seconds to force restart. Then enter fastboot (Volume Down + Power) and flash the stock boot.img to reset the failed boot counter.

---

### Pitfall 6: C89 Declaration-After-Statement Compile Error

**Symptom**: Build fails with `-Werror,-Wdeclaration-after-statement` in hook files.

**Root cause**: The KSU hook blocks use `extern` declarations and local variables. If any variable declaration appears after a non-declaration statement (including the `extern` line), Clang rejects it under `-Werror,-Wdeclaration-after-statement` which is enabled in this kernel's build flags.

**Example of wrong placement**:
```c
int existing_var = 0;
do_something();         // ← non-declaration statement
int new_var;            // ← ERROR: declaration after statement
extern int ksu_func();  // ← also triggers if after a statement
```

**Fix**: Ensure ALL variable declarations and `extern` declarations come BEFORE any non-declaration statements in the function scope. See the patches in this repo for the correct placement in each hook file.

---

### Pitfall 7: Flashing Only boot_a (Splash Hang)

**Symptom**: Boot image is flashed. Phone boots to LOS splash screen and hangs.

**Root cause**: For non-GKI builds on this device, the boot process requires consistent images across three partitions:
- `boot_a` — kernel Image + generic ramdisk
- `vendor_boot_a` — vendor ramdisk containing kernel modules (msm_drm.ko, apr_dlkm.ko, etc.)
- `dtbo_a` — Device Tree overlays

Flashing only `boot_a` while leaving old `vendor_boot_a` and `dtbo_a` can cause the display driver to fail to load, resulting in a permanent splash screen.

**Fix**: Always flash all three partitions together:
```bash
fastboot flash boot_a new-boot.img
fastboot flash vendor_boot_a los_latest/vendor_boot.img
fastboot flash dtbo_a los_latest/dtbo.img
```

---

### Pitfall 8: Installing SuSFS Module → Instant Kernel Panic

**Symptom**: Module installed via KSU manager. On next boot, immediate kernel panic.

**Root cause**: SuSFS requires kernel-level patches to the filesystem layer that are incompatible with non-GKI QGKI kernels. Installing the SuSFS Magisk/KSU module on a non-GKI kernel causes an immediate crash.

**Fix**: Never install SuSFS on this device. Use the Meta mount system (built into KernelSU-Next) for module support. If you accidentally install SuSFS and the phone won't boot: flash stock boot.img temporarily, ADB root → delete `/data/adb/modules/*`, reflash custom kernel.

---

## Troubleshooting

### Phone doesn't boot — just shows splash screen
- Wrong Clang version. Verify you're using Clang 21.0.0 (r563880c).
- Stale build artifacts. Run `rm -rf src/kernel/out/` and rebuild from clean.

### Phone hard bootloops → enters XBL RamDump / EDL screen
- The SELinux rwlock fix in `selinux/rules.c` was not applied. Apply it and rebuild.
- Or a SuSFS module was installed. Remove it via ADB root or recovery.

### KernelSU manager shows "version 1 too low"
- The Kbuild version fix was not applied. Check `KSU_VERSION_FALLBACK` in `drivers/kernelsu/Kbuild`.

### Modules cause kernel panic on boot
- Never install SuSFS — it's incompatible with non-GKI QGKI kernels.
- If you installed a bad module and can't boot: flash stock boot_a temporarily, ADB root → delete `/data/adb/modules/*` and `/data/adb/ksud`, then reflash custom kernel.

### Recovery can't mount /data
- LOS recovery can't decrypt the data partition directly. Boot the stock kernel temporarily, use ADB to fix `/data/adb/`, then reflash the custom kernel.

---

## File Structure of This Repo

```
├── README.md                  ← this file
├── HANDOVER_FINAL.md          ← full technical reference
├── patches/
│   ├── 01-defconfig-ksu.patch
│   ├── 02-drivers-kconfig-makefile.patch
│   ├── 03-fs-hooks.patch
│   ├── 04-kernel-hooks.patch
│   └── 05-input-hook.patch
└── scripts/
    └── build_and_flash.sh
```

---

## Credits

- **LineageOS** — kernel source (`lineage-23.2` branch)
- **rifsxd / KernelSU-Next** — KernelSU-Next legacy branch with non-GKI support
- **topjohnwu** — magiskboot for boot image repacking

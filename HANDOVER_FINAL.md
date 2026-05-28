# OnePlus 9 (OP9 / LE2110) — KernelSU-Next Integration on LineageOS 23.x
## Complete Build Reference & Handover

**Device**: OnePlus 9 LE2110 (lemonade)  
**ROM**: LineageOS 23.2 (Android 16), nightly commit `21b3312486b8`  
**SoC**: Qualcomm SM8350 (Snapdragon 888 / Lahaina)  
**Kernel**: Linux 5.4.302, non-GKI QGKI  
**KSU**: KernelSU-Next v3.2.0 (33132), legacy branch, manual hooks  
**Final build**: Build 39 — **WORKING** ✓  
**Status**: KSU Working, Built-in (GKI1), Hook mode: Manual, SELinux: Enforcing

---

## 1. What Was Accomplished

Starting from stock LineageOS 23.2 with no root, across 39 builds over multiple sessions:

1. **Identified correct toolchain**: Stock LOS 23.2 requires **Clang 21.0.0 (r563880c)**. Clang 20 panics. This was the root cause of 33 failed builds.
2. **Build 35**: First successful boot — clean Clang 21 kernel, no KSU.
3. **Build 36**: KSU-Next added but didn't compile — `drivers/kernelsu` was a symlink; out-of-tree builds don't follow symlinks. Fixed by converting to a real directory.
4. **Build 37**: KSU compiled and booted — but entered a hard bootloop → phone entered XBL RamDump / EDL mode. Root cause: `apply_kernelsu_rules()` in `selinux/rules.c` used a dangerous hack (`preempt_enable()` while holding `write_lock(policy_rwlock)`) that deadlocked RT audio threads on SM8350 QGKI 5.4.
5. **Build 38**: Fixed the SELinux deadlock. Phone booted with KSU working. Manager showed version `1` (too low — manager requires ≥ 33110).
6. **Build 39**: Hardcoded KSU version to 33132 in Kbuild. Full success — KSU Working, version 33132, no warnings.

---

## 2. Device & Build Environment

| Item | Value |
|------|-------|
| Kernel source path | `/home/aelshaieb/kernel-build/src/kernel` |
| Branch | `lineage-23.2`, commit `21b3312486b8` |
| KernelSU-Next path | `/home/aelshaieb/kernel-build/src/kernel/drivers/kernelsu/` |
| KSU branch | `legacy` (for non-GKI 5.4 kernels) |
| Toolchain | `/home/aelshaieb/kernel-build/toolchain-clang21-full/` (Clang 21.0.0 r563880c) |
| Build script | `/home/aelshaieb/kernel-build/build_and_flash.sh` |
| Output boot image | `/home/aelshaieb/kernel-build/new-boot.img` |
| Stock LOS images | `/home/aelshaieb/kernel-build/los_latest/` (boot.img, vendor_boot.img, dtbo.img) |
| fastboot binary | `/home/aelshaieb/kernel-build/tools/platform-tools/fastboot` |
| magiskboot binary | `/home/aelshaieb/kernel-build/tools/magiskboot` |
| Build log | `/home/aelshaieb/kernel-build/build.log` |

---

## 3. Toolchain — Critical

**Stock LOS 23.2 was compiled with Clang 21.0.0 (r563880c).** Using any other version causes a kernel panic at early boot (before display/pstore initializes, so no crash log is captured).

```
Android (14054515) clang version 21.0.0 (r563880c)
```

Location: `/home/aelshaieb/kernel-build/toolchain-clang21-full/`

The build script auto-selects it:
```bash
if [ -x "$BUILD_DIR/toolchain-clang21-full/bin/clang" ]; then
    TOOLCHAIN=$BUILD_DIR/toolchain-clang21-full
fi
```

---

## 4. Kernel Source Changes

### 4.1 defconfig — `arch/arm64/configs/vendor/lahaina-qgki_defconfig`

Key settings (all must be present):
```
CONFIG_MODVERSIONS=y          # vermagic must match vendor modules — NEVER disable
CONFIG_KPROBES=y              # stock setting; NOT used for KSU
CONFIG_LTO_CLANG=y
CONFIG_CFI_CLANG=y            # __cfi_slowpath needed by msm_drm.ko and apr_dlkm.ko
CONFIG_KFENCE=y
CONFIG_FUSE_BPF=y
CONFIG_PANIC_ON_OOPS=y
CONFIG_PANIC_TIMEOUT=-1
CONFIG_OVERLAY_FS=y           # required for KSU module system
CONFIG_KSU=y
# CONFIG_KSU_KPROBES_HOOK is not set   ← CRITICAL: kprobes bootloops on SM8350 QGKI 5.4
CONFIG_CMDLINE="cgroup_disable=pressure"
```

### 4.2 Manual Hook Files

Seven kernel files patched to add KSU hooks (all declarations must come BEFORE the `#ifdef CONFIG_KSU` blocks — C89 strict compliance required by `-Werror,-Wdeclaration-after-statement`):

| File | Hook | Location |
|------|------|----------|
| `kernel/reboot.c` | `ksu_handle_sys_reboot` | ~line 313, in `kernel_restart_prepare()` |
| `fs/exec.c` | `ksu_handle_execveat` | ~line 1748, in `__do_execve_file()` |
| `fs/open.c` | `ksu_handle_faccessat` | ~line 348, in `do_faccessat()` |
| `fs/read_write.c` | `ksu_handle_vfs_read` | ~line 453, in `vfs_read()` |
| `fs/stat.c` | `ksu_handle_stat` | ~line 361, in `SYSCALL_DEFINE4(newfstatat)` |
| `kernel/sys.c` | `ksu_handle_setresuid` | ~line 625, in `__sys_setresuid()` |
| `drivers/input/input.c` | `ksu_handle_input_handle_event` | ~line 378, in `input_handle_event()` |

Hook pattern (same for all — note variables declared first):
```c
// in the target function, BEFORE existing code:
#ifdef CONFIG_KSU
    int ksu_result;
    extern int ksu_handle_xxx(...);
    ksu_result = ksu_handle_xxx(...);
#endif
```

### 4.3 Additional Patches (auto-applied by KSU Kbuild)

- `fs/namespace.c`: `can_umount()` and `path_umount()` added
- `fs/internal.h`: `int path_umount(struct path *path, int flags);` declaration
- `include/linux/seccomp.h`: `atomic_t filter_count` added to `struct seccomp` (fills 4-byte padding between `mode` and `filter` — no ABI change)

### 4.4 KernelSU-Next Driver

- Location: `drivers/kernelsu/` (must be a REAL directory, not a symlink — out-of-tree `O=out` builds don't follow symlinks)
- `drivers/Kconfig`: `source "drivers/kernelsu/Kconfig"`
- `drivers/Makefile`: `obj-$(CONFIG_KSU) += kernelsu/`

---

## 5. Critical Bug Fixes Applied

### Fix 1: SELinux Deadlock (Build 37 Bootloop)

**File**: `drivers/kernelsu/selinux/rules.c`  
**Problem**: `ksu_get_policy_rwlock()` returned `&selinux_state.ss->policy_rwlock` (non-NULL) on 5.4 kernels, causing `apply_kernelsu_rules()` to take the HACK path: calling `preempt_enable()` while holding `write_lock(policy_rwlock)`. On SM8350 QGKI 5.4 with preemptive scheduling and RT audio threads (SCHED_FIFO), any RT thread needing a SELinux check would deadlock waiting for `read_lock`. Watchdog fires → kernel panic → reboot loop → XBL RamDump/EDL mode.

**Fix**: Force the safe `stop_machine()` path by returning NULL:
```c
// Before (lines 77-84, original):
#ifndef SELINUX_POLICY_INSTEAD_SELINUX_SS
// rwlock
#if defined(KSU_COMPAT_USE_SELINUX_STATE)
static inline rwlock_t *ksu_get_policy_rwlock(void) { return &selinux_state.ss->policy_rwlock; }
#elif defined(KSU_COMPAT_HAS_EXPORTED_POLICY_RWLOCK)
static inline rwlock_t *ksu_get_policy_rwlock(void) { extern rwlock_t policy_rwlock; return &policy_rwlock; }
#else
static inline rwlock_t *ksu_get_policy_rwlock(void) { return NULL; }
#endif

// After (fix):
#ifndef SELINUX_POLICY_INSTEAD_SELINUX_SS
// Force stop_machine path on pre-5.10 kernels: preempt_enable while holding
// write_lock(policy_rwlock) deadlocks RT threads on SM8350 QGKI 5.4.
static inline rwlock_t *ksu_get_policy_rwlock(void) { return NULL; }
```

`SELINUX_POLICY_INSTEAD_SELINUX_SS` is only defined for kernels >= 5.10 (uses policy_mutex, a proper sleeping mutex). For 5.4 the rwlock path was always used — now bypassed entirely.

### Fix 2: KSU Version Fallback (Manager Warning)

**File**: `drivers/kernelsu/Kbuild`  
**Problem**: Without a git repo, version falls back to `1`. Manager requires version ≥ 33110.

**Fix** (lines ~90-103):
```makefile
# Before:
KSU_VERSION_FALLBACK := 1
KSU_VERSION_TAG_FALLBACK := v0.0.1

# After:
KSU_VERSION_FALLBACK := 33132
KSU_VERSION_TAG_FALLBACK := v3.2.0
```

### Fix 3: C89 Declaration-After-Statement

All 7 hook files had local variable declarations after the `extern` / function call lines. Fixed by reordering: ALL variable declarations first, then `#ifdef CONFIG_KSU / extern / call / #endif`.

---

## 6. Build Process

```bash
# Always clean before a major build
rm -rf /home/aelshaieb/kernel-build/src/kernel/out/

# Build (takes ~15-20 min on this VM)
cd /home/aelshaieb/kernel-build
bash build_and_flash.sh > build.log 2>&1

# Verify success
tail -10 build.log
# Should end with: "SUCCESS: Boot image ready: .../new-boot.img"

# Verify KSU version in build log
grep "KernelSU-Next version" build.log
# Should show: -- KernelSU-Next version fallback: 33132
```

---

## 7. Flash Procedure

**NEVER append `fastboot reboot` — always reboot manually after confirming flash.**  
**ALWAYS flash all three partitions — never just boot_a.**

```bash
FASTBOOT=/home/aelshaieb/kernel-build/tools/platform-tools/fastboot

$FASTBOOT flash boot_a /home/aelshaieb/kernel-build/new-boot.img
$FASTBOOT flash vendor_boot_a /home/aelshaieb/kernel-build/los_latest/vendor_boot.img
$FASTBOOT flash dtbo_a /home/aelshaieb/kernel-build/los_latest/dtbo.img

# Then reboot manually
```

Restore stock LOS kernel (no KSU) if needed:
```bash
$FASTBOOT flash boot_a /home/aelshaieb/kernel-build/los_latest/boot.img
$FASTBOOT flash vendor_boot_a /home/aelshaieb/kernel-build/los_latest/vendor_boot.img
$FASTBOOT flash dtbo_a /home/aelshaieb/kernel-build/los_latest/dtbo.img
```

---

## 8. ksud Deployment (Meta Mount System)

After flashing Build 39, the KSU manager shows "Working" but "Mount system: Meta | Not installed" on first boot. This is normal — `ksud` (the userspace daemon) needs to be deployed once.

The `ksud` binary is embedded inside the KernelSU-Next manager APK:

```bash
ADB=/home/aelshaieb/kernel-build/tools/platform-tools/adb

# Pull APK from device
APK=$($ADB shell "pm path com.rifsxd.ksunext" | cut -d: -f2 | tr -d '\r')
$ADB pull "$APK" /tmp/ksunext.apk

# Extract ksud binary
unzip -o /tmp/ksunext.apk "lib/arm64-v8a/libksud.so" -d /tmp/ksunext/

# Deploy with root
$ADB root
$ADB push /tmp/ksunext/lib/arm64-v8a/libksud.so /data/adb/ksud
$ADB shell "chmod 755 /data/adb/ksud && chcon u:object_r:system_file:s0 /data/adb/ksud"

# Run install (copy first — original is busy/running)
$ADB shell "cp /data/adb/ksud /data/local/tmp/ksud && chmod 755 /data/local/tmp/ksud && /data/local/tmp/ksud install"

# Reboot — ksud initializes on next boot
$ADB reboot
```

After reboot, "Mount system: Meta | Not installed" will persist until at least one module is installed AND the phone is rebooted. That is expected — "Not installed" means no modules have been mounted yet, not that ksud isn't working.

**NEVER install SuSFS modules** — SuSFS is broken on non-GKI QGKI devices and causes immediate kernel panic. Stick to: ReZygisk, Zygisk modules, LSPosed, etc.

---

## 9. Known Issues & Gotchas

### CRITICAL
| Issue | Root Cause | Fix |
|-------|-----------|-----|
| Kprobes KSU hook causes bootloop | SM8350 QGKI 5.4 kprobes conflict | `CONFIG_KSU_KPROBES_HOOK=n`, always |
| SELinux rwlock deadlock on boot | `preempt_enable()` while `write_lock()` held in `apply_kernelsu_rules()` | `ksu_get_policy_rwlock()` returns NULL (already fixed in Build 38+) |
| SuSFS module → kernel panic | SuSFS broken on non-GKI QGKI | Never install SuSFS on this device |
| Stale build artifacts → silent kernel deadlock | Incremental builds with changed major configs | Always `rm -rf out/` before major config changes |

### Build-Time
- `drivers/kernelsu` MUST be a real directory, not a symlink. Out-of-tree builds (`O=out`) don't follow symlinks.
- All hook variable declarations must precede `#ifdef CONFIG_KSU` blocks (C89 strict: `-Werror,-Wdeclaration-after-statement`).
- `CONFIG_CFI_CLANG=y` is mandatory — `msm_drm.ko` (display) and `apr_dlkm.ko` (audio) use `__cfi_slowpath`.
- `CONFIG_MODVERSIONS=y` is mandatory — disabling causes vermagic mismatch and all stock vendor modules fail to load.

### Recovery
- `fastboot boot <image>` does NOT work on this device (bootloader rejects it).
- To recover from bootloop: hold power 15-20 seconds → enter fastboot (vol down + power) → flash stock boot_a.
- If phone enters XBL RamDump/EDL mode (after too many failed boots): hold power 15-20s → fastboot → flash stock images to reset boot counter.
- LOS recovery cannot mount `/data` directly (encrypted). To delete files from `/data`: boot stock kernel temporarily → ADB root → delete → reflash custom kernel.

### Phone-Specific
- Active slot is **A**. Slot B holds stock LOS as fallback. Never flash slot B.
- `fastboot getvar current-slot` to verify before flashing.
- After flashing, always reboot MANUALLY. Never append `fastboot reboot` to flash commands.

---

## 10. Required Vermagic

Modules will only load if kernel vermagic exactly matches:
```
5.4.302-qgki-g21b3312486b8 SMP preempt mod_unload modversions aarch64
```

This requires:
- `Makefile`: VERSION=5, PATCHLEVEL=4, SUBLEVEL=302
- `.scmversion`: `-g21b3312486b8` (file in kernel root)
- `CONFIG_LOCALVERSION="-qgki"`
- `CONFIG_MODVERSIONS=y`
- `CONFIG_PREEMPT=y`
- `CONFIG_MODULE_UNLOAD=y`
- `LOCALVERSION=""` in build flags

---

## 11. Build History Summary

| Build | Change | Result |
|-------|--------|--------|
| 1–13 | lineage-23.0, various Clang 20 configs | Various failures |
| 6 | lineage-23.0, KSU tiann v0.9.5, no SUSFS | **BOOTED** (but wrong base) |
| 14–33 | lineage-23.2, Clang 20 incremental | Splash hang (stale artifacts + wrong Clang) |
| 34 | lineage-23.2, Clang 20, CLEAN build | Auto-boot to stock (panic = progress) |
| **35** | Clang 21, clean, no KSU | **BOOTED INTO LOS ✓** |
| 36 | Clang 21 + KSU-Next | KSU didn't compile (symlink issue) |
| 37 | Fixed symlink, manual hooks | HARD BOOTLOOP → EDL mode (SELinux rwlock deadlock) |
| **38** | Fixed `ksu_get_policy_rwlock()` → NULL | **BOOTED + KSU Working ✓** |
| **39** | Fixed KSU version to 33132 | **BOOTED + KSU Working, no manager warning ✓** |

---

## 12. Reference Repositories

| Repo | Purpose |
|------|---------|
| `github.com/LineageOS/android_kernel_oneplus_sm8350` branch `lineage-23.2` | Kernel source (commit `21b3312486b8`) |
| `github.com/rifsxd/KernelSU-Next` branch `legacy` | KernelSU-Next for non-GKI 5.4 |
| `github.com/voltageos-oneplus9/kernel_oneplus_sm8350` branch `16` | KSU integration reference (different source) |
| AOSP prebuilts clang `android.googlesource.com/platform/prebuilts/clang/host/linux-x86` | Toolchain (need r563880c) |

---

## 13. Final Verified State (Build 39)

```
KernelSU-Next: Working
Status:        BUILT-IN (GKI1)
Version:       v3.2.0 (33132)
Hook mode:     Manual
Mount system:  Meta
Kernel:        5.4.302-qgki-g21b3312486b8 (aarch64)
Android:       16 (36)
SELinux:       Enforcing
```

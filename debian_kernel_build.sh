#!/usr/bin/env bash
# shellcheck shell=bash
# ==============================================================================
#  ALSYUNDAWY Linux Kernel DEB Builder
#  Purpose  : Download, verify, configure, build, and optionally install upstream
#             Linux kernel Debian packages using the in-tree bindeb-pkg target.
#  Version  : 2026.06.14-r5
#  Author   : HARRY DS ALSYUNDAWY
#  Email    : ALSYUNDAWY@GMAIL.COM
#  Website  : ALSYUNDAWY.COM
#  WhatsApp : +62 856-8515-1212
# ==============================================================================
#
# DOCNOTE
# -------
# 1. This script builds an upstream vanilla Linux kernel from kernel.org into
#    Debian packages by using the in-tree Kbuild target: make bindeb-pkg.
# 2. The kernel tarball is verified with its detached OpenPGP signature
#    (*.tar.sign) before extraction. Disable this only for emergency testing:
#       VERIFY_TARBALL=0 ./build-linux-kernel-deb.sh 6.12.93
# 3. The build directory is isolated per kernel version and timestamp under
#    KERNEL_WORKDIR. Cleanup removes only the source tree, tarball, and signature;
#    generated *.deb packages are preserved.
# 4. The default configuration flow keeps the original interactive behavior by
#    opening menuconfig. The .config file is seeded from /boot/config-$(uname -r)
#    when available.
# 5. Debug information is disabled by default to reduce build time and package
#    size. Set DISABLE_DEBUG_INFO=0 if debug symbols, BTF, crash analysis, kgdb,
#    or SystemTap-style workflows are required.
# 6. Debian-specific certificate paths are sanitized by default because upstream
#    vanilla kernel sources do not include Debian local certificate files.
# 7. VM guest optimization is enabled by default in auto mode. When this script
#    detects a KVM/QEMU/Proxmox guest, it enables VirtIO/KVM guest-related kernel
#    options. When it detects VMware, it enables VMXNET3, PVSCSI, VMware balloon,
#    VMCI, and VMware vsock-related options.
# 8. VM guest tools are installed by default only when the matching hypervisor is
#    detected: qemu-guest-agent for KVM/QEMU/Proxmox and open-vm-tools for VMware.
# 9. The script does not run kexec automatically. Use a controlled reboot and
#    verify the bootloader entry before switching production workloads.
# 10. All runtime messages and comments are written in English by design.
#
# CHANGELOG
# ---------
# 2026.06.14-r5
# - Full end-to-end code audit covering logic, security, and ShellCheck compliance.
# - Fixed ShellCheck SC2155: split local declaration and command substitution in
#   seed_kernel_config to avoid masking return values.
# - Hardened GPG invocation with --no-auto-import to prevent silent key injection
#   from untrusted sources during OpenPGP signature verification.
# - Added wget --timeout=60 and --tries=3 to prevent indefinite hangs on slow or
#   unreachable network endpoints during kernel tarball/signature downloads.
# - Fixed on_error trap exit code: when ERR trap fires with exit_code=0 (edge case
#   in complex pipelines), the trap now defaults to exit 1 to prevent silent success.
# - Restored ERR trap alongside errexit in run_localmodconfig by using set -Ee
#   instead of set -e to keep the error trap active after re-enabling strict mode.
# - Added INT and TERM signal traps for graceful cleanup of temporary GPG home
#   directory when the script is interrupted by Ctrl-C or system signals.
# - Added LC_ALL=C export early in initialization for reproducible text parsing
#   across different locale environments during build operations.
# - Canonicalized KERNEL_WORKDIR using readlink -f (when available) to resolve
#   symbolic links and prevent path traversal issues in build directory setup.
# - Removed wget -c (continue) flag from signature download to prevent partial
#   or corrupt file reuse during OpenPGP verification.
# - Added wget --no-hsts flag to avoid unnecessary HSTS database writes during
#   kernel downloads.
#
# 2026.06.14-r4
# - Audited the full script from start to finish after adding VM optimization.
# - Fixed localmodconfig handling so it remains safe under errexit and pipefail.
# - Added kmod and python3 to the required dependency set for modern kernel
#   package builds.
# - Changed core VirtIO symbols to built-in enablement while keeping concrete
#   device drivers controlled by VM_DRIVER_MODE=module|builtin.
# - Added VIRTIO_MENU and SCSI_LOWLEVEL enablement to improve dependency
#   resolution for VirtIO and VMware SCSI drivers.
# - Added optional REFRESH_BOOTLOADER=1 to refresh GRUB when update-grub exists
#   after successful package installation.
# - Added DRY_RUN=1 support for syntax/path/argument validation without making
#   system changes.
# - Kept security sane: no mitigations=off, no unsafe kernel command-line tweaks,
#   and no global scheduler/sysctl tuning.
#
# 2026.06.14-r3
# - Added automatic VM guest detection for KVM/QEMU/Proxmox and VMware.
# - Added safe VM-focused kernel configuration patching for responsiveness and
#   lower virtual I/O overhead.
# - Added VirtIO stack optimization for Proxmox/QEMU guests: virtio-pci,
#   virtio-blk, virtio-scsi, virtio-net, virtio-balloon, virtio-console,
#   virtio-rng, virtio-vsock, virtio-fs, 9p over virtio, and net failover.
# - Added VMware stack optimization: vmxnet3, vmw_pvscsi, vmw_balloon,
#   vmw_vmci, VMware VMCI vsock transport, vmwgfx, and vmmouse.
# - Added optional VM driver mode control through VM_DRIVER_MODE=module|builtin.
# - Added optional runtime guest tools installation through INSTALL_VM_GUEST_TOOLS.
#
# 2026.06.14-r2
# - Kept the working structure from the previous corrected version.
# - Converted all comments, usage text, log messages, warnings, and errors to
#   English as requested.
# - Added release-candidate URL handling: versions containing -rcN use the
#   kernel.org /testing directory automatically.
# - Added stronger KERNEL_WORKDIR validation to avoid accidental root-level
#   or empty-directory operations.
# - Added dirmngr to dependencies to improve GnuPG WKD/key discovery reliability.
# - Moved config sanitization after the selected config frontend so the final
#   build config is always safe unless explicitly disabled by environment.
# - Added a safe localmodconfig pipeline wrapper compatible with pipefail.
# - Preserved generated *.deb packages while making cleanup path-scoped and safe.
#
# 2026.06.14-r1
# - Added strict mode: set -Eeuo pipefail and an ERR trap.
# - Added kernel version validation to prevent path or command injection.
# - Added a broader Debian build dependency set: flex, bison, dwarves/pahole,
#   dpkg-dev, ca-certificates, gnupg, wget, zstd, and lz4 fallback support.
# - Added OpenPGP verification for kernel.org tarballs before extraction.
# - Replaced global /opt/linux cleanup with an isolated build directory.
# - Replaced fragile dpkg filename globs with package discovery from actual
#   build artifacts.
# - Added environment-variable controls without removing the original workflow.
# - Quoted all variable expansions and used array-safe apt/dpkg invocation.
#
# USAGE
# -----
#   sudo ./build-linux-kernel-deb.sh <kernel-version>
#
# EXAMPLES
# --------
#   sudo ./build-linux-kernel-deb.sh 6.12.93
#   sudo CONFIG_MODE=olddefconfig INSTALL_AFTER_BUILD=0 ./build-linux-kernel-deb.sh 6.12.93
#   sudo VM_GUEST_OPTIMIZE=vmware VM_DRIVER_MODE=module ./build-linux-kernel-deb.sh 6.12.93
#   sudo VM_GUEST_OPTIMIZE=kvm VM_DRIVER_MODE=builtin LOCALVERSION=-pvefast ./build-linux-kernel-deb.sh 6.12.93
#   sudo DRY_RUN=1 ./build-linux-kernel-deb.sh 6.12.93
#
# ENVIRONMENT OPTIONS
# -------------------
#   KERNEL_WORKDIR=/opt/linux          Base build directory.
#   VERIFY_TARBALL=1                   Verify OpenPGP tarball signature: 1 yes, 0 no.
#   GPG_AUTO_LOCATE_KEYS=1             Auto-import kernel.org keys through WKD.
#   CONFIG_SEED=running                running|defconfig|localmodconfig|none.
#   CONFIG_MODE=menuconfig             menuconfig|nconfig|oldconfig|olddefconfig|none.
#   DISABLE_DEBUG_INFO=1               Disable CONFIG_DEBUG_INFO and BTF debug data.
#   SANITIZE_DEBIAN_CERTS=1            Empty Debian local certificate config paths.
#   VM_GUEST_OPTIMIZE=auto             auto|kvm|qemu|proxmox|vmware|generic|none.
#   VM_DRIVER_MODE=module              module|builtin for paravirtual guest drivers.
#   INSTALL_VM_GUEST_TOOLS=1           Install qemu-guest-agent/open-vm-tools when detected.
#   REFRESH_BOOTLOADER=1               Run update-grub when available after install.
#   DRY_RUN=0                          Validate inputs and environment without changes.
#   JOBS=$(nproc)                      Parallel make jobs.
#   LOCALVERSION=                      Extra kernel local version, for example -alsyundawy.
#   KDEB_PKGVERSION=                   Override Debian package version.
#   INSTALL_AFTER_BUILD=1              Install image and headers after build.
#   INSTALL_LIBC_DEV=0                 Also install linux-libc-dev from this build.
#   CLEANUP_SOURCE=1                   Remove source/tarball/signature after success.
# ==============================================================================

set -Eeuo pipefail
IFS=$'\n\t'
umask 022
export LC_ALL=C

readonly SCRIPT_NAME="${0##*/}"
readonly SCRIPT_VERSION="2026.06.14-r5"

LINUX_VER="${1:-}"
KERNEL_WORKDIR="${KERNEL_WORKDIR:-/opt/linux}"
KERNEL_BASE_URL="${KERNEL_BASE_URL:-https://cdn.kernel.org/pub/linux/kernel}"
VERIFY_TARBALL="${VERIFY_TARBALL:-1}"
GPG_AUTO_LOCATE_KEYS="${GPG_AUTO_LOCATE_KEYS:-1}"
CONFIG_SEED="${CONFIG_SEED:-running}"
CONFIG_MODE="${CONFIG_MODE:-menuconfig}"
DISABLE_DEBUG_INFO="${DISABLE_DEBUG_INFO:-1}"
SANITIZE_DEBIAN_CERTS="${SANITIZE_DEBIAN_CERTS:-1}"
VM_GUEST_OPTIMIZE="${VM_GUEST_OPTIMIZE:-auto}"
VM_DRIVER_MODE="${VM_DRIVER_MODE:-module}"
INSTALL_VM_GUEST_TOOLS="${INSTALL_VM_GUEST_TOOLS:-1}"
REFRESH_BOOTLOADER="${REFRESH_BOOTLOADER:-1}"
DRY_RUN="${DRY_RUN:-0}"
JOBS="${JOBS:-$(nproc)}"
LOCALVERSION="${LOCALVERSION:-}"
KDEB_PKGVERSION="${KDEB_PKGVERSION:-}"
INSTALL_AFTER_BUILD="${INSTALL_AFTER_BUILD:-1}"
INSTALL_LIBC_DEV="${INSTALL_LIBC_DEV:-0}"
CLEANUP_SOURCE="${CLEANUP_SOURCE:-1}"

TMP_GNUPGHOME=""
BUILD_ROOT=""
SRC_DIR=""
TARBALL=""
SIGNATURE=""
KERNEL_URL_SUBDIR=""
DETECTED_VM_KIND="unknown"
declare -a INSTALL_DEBS=()

usage() {
    cat <<USAGE
${SCRIPT_NAME} v${SCRIPT_VERSION}

Usage:
  sudo ./${SCRIPT_NAME} <kernel-version>

Examples:
  sudo ./${SCRIPT_NAME} 6.12.93
  sudo CONFIG_MODE=olddefconfig INSTALL_AFTER_BUILD=0 ./${SCRIPT_NAME} 6.12.93
  sudo VM_GUEST_OPTIMIZE=vmware VM_DRIVER_MODE=module ./${SCRIPT_NAME} 6.12.93
  sudo VM_GUEST_OPTIMIZE=kvm VM_DRIVER_MODE=builtin LOCALVERSION=-pvefast ./${SCRIPT_NAME} 6.12.93
  sudo DRY_RUN=1 ./${SCRIPT_NAME} 6.12.93

Environment:
  KERNEL_WORKDIR=${KERNEL_WORKDIR}
  VERIFY_TARBALL=${VERIFY_TARBALL}
  GPG_AUTO_LOCATE_KEYS=${GPG_AUTO_LOCATE_KEYS}
  CONFIG_SEED=${CONFIG_SEED}
  CONFIG_MODE=${CONFIG_MODE}
  DISABLE_DEBUG_INFO=${DISABLE_DEBUG_INFO}
  SANITIZE_DEBIAN_CERTS=${SANITIZE_DEBIAN_CERTS}
  VM_GUEST_OPTIMIZE=${VM_GUEST_OPTIMIZE}
  VM_DRIVER_MODE=${VM_DRIVER_MODE}
  INSTALL_VM_GUEST_TOOLS=${INSTALL_VM_GUEST_TOOLS}
  REFRESH_BOOTLOADER=${REFRESH_BOOTLOADER}
  DRY_RUN=${DRY_RUN}
  JOBS=${JOBS}
  INSTALL_AFTER_BUILD=${INSTALL_AFTER_BUILD}
  INSTALL_LIBC_DEV=${INSTALL_LIBC_DEV}
  CLEANUP_SOURCE=${CLEANUP_SOURCE}
USAGE
}

log() {
    printf '[INFO] %s\n' "$*"
}

ok() {
    printf '[OK] %s\n' "$*"
}

warn() {
    printf '[WARN] %s\n' "$*" >&2
}

err() {
    printf '[ERROR] %s\n' "$*" >&2
}

die() {
    err "$*"
    exit 1
}

on_error() {
    local exit_code=$?
    local line_no="${BASH_LINENO[0]:-unknown}"

    err "Failed at line ${line_no} with exit code ${exit_code}."
    # Prevent silent success when ERR trap fires with exit_code=0 (edge case).
    [[ "${exit_code}" -ne 0 ]] && exit "${exit_code}" || exit 1
}

cleanup_tmp() {
    if [[ -n "${TMP_GNUPGHOME}" && -d "${TMP_GNUPGHOME}" ]]; then
        rm -rf -- "${TMP_GNUPGHOME}"
    fi
}

trap on_error ERR
trap cleanup_tmp EXIT INT TERM

require_root() {
    if [[ "${EUID}" -ne 0 ]]; then
        die "Run this script as root: sudo ./${SCRIPT_NAME} <kernel-version>"
    fi
}

require_command() {
    local cmd="$1"

    command -v "${cmd}" >/dev/null 2>&1 || die "Required command is missing: ${cmd}"
}

enter_dir() {
    local dir="$1"

    pushd "${dir}" >/dev/null || die "Cannot enter directory: ${dir}"
}

leave_dir() {
    popd >/dev/null || die "Cannot leave the current directory stack."
}

validate_bool() {
    local name="$1"
    local value="$2"

    case "${value}" in
        0|1) ;;
        *) die "${name} must be 0 or 1. Current value: ${value}" ;;
    esac
}

validate_inputs() {
    case "${LINUX_VER}" in
        -h|--help|'')
            usage
            exit 0
            ;;
    esac

    if [[ ! "${LINUX_VER}" =~ ^[0-9]+([.][0-9]+){1,2}(-rc[0-9]+)?$ ]]; then
        die "Invalid kernel version: '${LINUX_VER}'. Valid examples: 6.12.93, 7.0.12, 7.1-rc7"
    fi

    if [[ -z "${KERNEL_WORKDIR}" || "${KERNEL_WORKDIR}" == "/" ]]; then
        die "KERNEL_WORKDIR must not be empty or '/'. Current value: ${KERNEL_WORKDIR}"
    fi

    # Canonicalize KERNEL_WORKDIR to resolve symlinks and prevent path traversal.
    if command -v readlink >/dev/null 2>&1; then
        KERNEL_WORKDIR="$(readlink -f "${KERNEL_WORKDIR}" 2>/dev/null || printf '%s' "${KERNEL_WORKDIR}")"
    fi

    if [[ ! "${JOBS}" =~ ^[1-9][0-9]*$ ]]; then
        die "JOBS must be a positive integer. Current value: ${JOBS}"
    fi

    case "${CONFIG_SEED}" in
        running|defconfig|localmodconfig|none) ;;
        *) die "Invalid CONFIG_SEED: ${CONFIG_SEED}. Use: running|defconfig|localmodconfig|none" ;;
    esac

    case "${CONFIG_MODE}" in
        menuconfig|nconfig|oldconfig|olddefconfig|none) ;;
        *) die "Invalid CONFIG_MODE: ${CONFIG_MODE}. Use: menuconfig|nconfig|oldconfig|olddefconfig|none" ;;
    esac

    case "${VM_GUEST_OPTIMIZE}" in
        auto|kvm|qemu|proxmox|vmware|generic|none|off|disabled) ;;
        *) die "Invalid VM_GUEST_OPTIMIZE: ${VM_GUEST_OPTIMIZE}. Use: auto|kvm|qemu|proxmox|vmware|generic|none" ;;
    esac

    case "${VM_DRIVER_MODE}" in
        module|builtin) ;;
        *) die "Invalid VM_DRIVER_MODE: ${VM_DRIVER_MODE}. Use: module|builtin" ;;
    esac

    validate_bool "VERIFY_TARBALL" "${VERIFY_TARBALL}"
    validate_bool "GPG_AUTO_LOCATE_KEYS" "${GPG_AUTO_LOCATE_KEYS}"
    validate_bool "DISABLE_DEBUG_INFO" "${DISABLE_DEBUG_INFO}"
    validate_bool "SANITIZE_DEBIAN_CERTS" "${SANITIZE_DEBIAN_CERTS}"
    validate_bool "INSTALL_VM_GUEST_TOOLS" "${INSTALL_VM_GUEST_TOOLS}"
    validate_bool "REFRESH_BOOTLOADER" "${REFRESH_BOOTLOADER}"
    validate_bool "DRY_RUN" "${DRY_RUN}"
    validate_bool "INSTALL_AFTER_BUILD" "${INSTALL_AFTER_BUILD}"
    validate_bool "INSTALL_LIBC_DEV" "${INSTALL_LIBC_DEV}"
    validate_bool "CLEANUP_SOURCE" "${CLEANUP_SOURCE}"
}

install_dependencies() {
    local packages=(
        bc
        binutils
        bison
        build-essential
        ca-certificates
        cpio
        dirmngr
        dpkg-dev
        fakeroot
        flex
        git
        gnupg
        kmod
        libelf-dev
        libncurses-dev
        libssl-dev
        openssl
        paxctl
        perl
        python3
        wget
        xz-utils
        zstd
    )

    local optional_packages=(
        dwarves
        lz4
        liblz4-tool
    )

    if [[ "${DRY_RUN}" == "1" ]]; then
        log "DRY_RUN=1. Dependency installation is skipped."
        return 0
    fi

    export DEBIAN_FRONTEND=noninteractive

    log "Updating APT package indexes."
    apt-get update

    log "Installing required kernel build dependencies."
    apt-get install -y --no-install-recommends "${packages[@]}"

    log "Installing optional dependencies when available: ${optional_packages[*]}"
    for pkg in "${optional_packages[@]}"; do
        if apt-cache show "${pkg}" >/dev/null 2>&1; then
            apt-get install -y --no-install-recommends "${pkg}"
        else
            warn "Optional package is not available in the active repositories: ${pkg}"
        fi
    done

    require_command wget
    require_command tar
    require_command xz
    require_command make
    require_command dpkg
    require_command gpg
}

read_sysfs_value() {
    local path="$1"

    if [[ -r "${path}" ]]; then
        tr -d '\0' < "${path}" 2>/dev/null || true
    fi
}

detect_virtualization() {
    local detected=""
    local sys_vendor=""
    local product_name=""
    local board_vendor=""
    local dmi_text=""

    case "${VM_GUEST_OPTIMIZE}" in
        none|off|disabled)
            DETECTED_VM_KIND="none"
            log "VM guest optimization is disabled by VM_GUEST_OPTIMIZE=${VM_GUEST_OPTIMIZE}."
            return 0
            ;;
        kvm|qemu|proxmox)
            DETECTED_VM_KIND="kvm"
            log "VM guest optimization is forced for KVM/QEMU/Proxmox."
            return 0
            ;;
        vmware)
            DETECTED_VM_KIND="vmware"
            log "VM guest optimization is forced for VMware."
            return 0
            ;;
        generic)
            DETECTED_VM_KIND="generic"
            log "Generic VM guest optimization is forced."
            return 0
            ;;
        auto)
            ;;
    esac

    if command -v systemd-detect-virt >/dev/null 2>&1; then
        detected="$(systemd-detect-virt --vm 2>/dev/null || true)"
    fi

    sys_vendor="$(read_sysfs_value /sys/class/dmi/id/sys_vendor)"
    product_name="$(read_sysfs_value /sys/class/dmi/id/product_name)"
    board_vendor="$(read_sysfs_value /sys/class/dmi/id/board_vendor)"
    dmi_text="${detected} ${sys_vendor} ${product_name} ${board_vendor}"
    dmi_text="${dmi_text,,}"

    case "${dmi_text}" in
        *vmware*)
            DETECTED_VM_KIND="vmware"
            ;;
        *kvm*|*qemu*|*bochs*|*proxmox*)
            DETECTED_VM_KIND="kvm"
            ;;
        *oracle*|*virtualbox*|*microsoft*|*xen*)
            DETECTED_VM_KIND="generic"
            ;;
        *)
            DETECTED_VM_KIND="none"
            ;;
    esac

    log "Detected virtualization profile: ${DETECTED_VM_KIND}"
}

install_package_if_available() {
    local pkg="$1"

    if [[ "${DRY_RUN}" == "1" ]]; then
        log "DRY_RUN=1. Package installation is skipped: ${pkg}"
        return 0
    fi

    if apt-cache show "${pkg}" >/dev/null 2>&1; then
        apt-get install -y --no-install-recommends "${pkg}"
        return 0
    fi

    warn "Package is not available in the active repositories: ${pkg}"
    return 1
}

enable_service_if_available() {
    local service_name="$1"

    if [[ "${DRY_RUN}" == "1" ]]; then
        log "DRY_RUN=1. Service enable/start is skipped: ${service_name}.service"
        return 0
    fi

    if command -v systemctl >/dev/null 2>&1; then
        systemctl enable --now "${service_name}.service" >/dev/null 2>&1 || \
            warn "Could not enable or start service: ${service_name}.service"
    fi
}

install_vm_guest_tools() {
    [[ "${INSTALL_VM_GUEST_TOOLS}" == "1" ]] || {
        warn "INSTALL_VM_GUEST_TOOLS=0. Runtime VM guest tools are not installed."
        return 0
    }

    case "${DETECTED_VM_KIND}" in
        kvm)
            log "Installing qemu-guest-agent for KVM/QEMU/Proxmox guest integration."
            install_package_if_available qemu-guest-agent || true
            enable_service_if_available qemu-guest-agent
            ;;
        vmware)
            log "Installing open-vm-tools for VMware guest integration."
            install_package_if_available open-vm-tools || true
            enable_service_if_available open-vm-tools
            ;;
        generic)
            warn "Generic VM detected. No hypervisor-specific guest tools are installed automatically."
            ;;
        none)
            log "No supported VM hypervisor detected. Runtime guest tools are not required."
            ;;
    esac
}

prepare_paths() {
    local major="${LINUX_VER%%.*}"
    local timestamp

    timestamp="$(date +%Y%m%d-%H%M%S)"
    BUILD_ROOT="${KERNEL_WORKDIR%/}/linux-build-${LINUX_VER}-${timestamp}"
    SRC_DIR="${BUILD_ROOT}/linux-${LINUX_VER}"
    TARBALL="linux-${LINUX_VER}.tar.xz"
    SIGNATURE="linux-${LINUX_VER}.tar.sign"
    KERNEL_URL_SUBDIR="v${major}.x"

    if [[ "${LINUX_VER}" == *-rc* ]]; then
        KERNEL_URL_SUBDIR="${KERNEL_URL_SUBDIR}/testing"
    fi

    log "Kernel version  : ${LINUX_VER}"
    log "Kernel URL path : ${KERNEL_URL_SUBDIR}"
    log "Build root      : ${BUILD_ROOT}"

    if [[ "${DRY_RUN}" == "1" ]]; then
        log "DRY_RUN=1. Build directory creation is skipped."
        return 0
    fi

    mkdir -p -- "${BUILD_ROOT}"
}

download_kernel() {
    local base_url="${KERNEL_BASE_URL}/${KERNEL_URL_SUBDIR}"
    local tarball_url="${base_url}/${TARBALL}"
    local signature_url="${base_url}/${SIGNATURE}"

    [[ "${DRY_RUN}" == "0" ]] || {
        log "DRY_RUN=1. Kernel download is skipped."
        return 0
    }

    enter_dir "${BUILD_ROOT}"

    log "Downloading Linux source tarball: ${TARBALL}"
    wget -c --https-only --no-hsts --timeout=60 --tries=3 \
         --progress=dot:giga -O "${TARBALL}" "${tarball_url}"

    if [[ "${VERIFY_TARBALL}" == "1" ]]; then
        log "Downloading Linux source signature: ${SIGNATURE}"
        # Signature files are small and must be complete; skip -c to avoid
        # reusing a truncated or corrupt partial download.
        wget --https-only --no-hsts --timeout=60 --tries=3 \
             --progress=dot:giga -O "${SIGNATURE}" "${signature_url}"
    else
        warn "VERIFY_TARBALL=0 is active. OpenPGP verification is intentionally skipped."
    fi

    leave_dir
}

locate_kernel_keys() {
    local key
    local keys=(
        torvalds@kernel.org
        gregkh@kernel.org
        sashal@kernel.org
    )

    [[ "${GPG_AUTO_LOCATE_KEYS}" == "1" ]] || return 0

    log "Importing kernel.org public keys through WKD when available."
    for key in "${keys[@]}"; do
        if gpg --homedir "${TMP_GNUPGHOME}" --batch --no-auto-key-import \
               --auto-key-locate clear,wkd --locate-keys "${key}" >/dev/null 2>&1; then
            ok "Public key is available: ${key}"
        else
            warn "Could not auto-locate public key: ${key}. Verification will continue with available keys."
        fi
    done
}

verify_kernel_tarball() {
    [[ "${VERIFY_TARBALL}" == "1" ]] || return 0
    [[ "${DRY_RUN}" == "0" ]] || {
        log "DRY_RUN=1. OpenPGP verification is skipped."
        return 0
    }

    TMP_GNUPGHOME="$(mktemp -d)"
    chmod 700 "${TMP_GNUPGHOME}"

    enter_dir "${BUILD_ROOT}"

    locate_kernel_keys

    log "Verifying Linux tarball OpenPGP signature."
    if xz -cd "${TARBALL}" | gpg --homedir "${TMP_GNUPGHOME}" --batch --no-auto-key-retrieve --verify "${SIGNATURE}" -; then
        ok "Signature verification passed: ${TARBALL}"
    else
        die "OpenPGP verification failed. Refusing to build from an unverified source archive."
    fi

    leave_dir
}

extract_kernel() {
    [[ "${DRY_RUN}" == "0" ]] || {
        log "DRY_RUN=1. Source extraction is skipped."
        return 0
    }

    enter_dir "${BUILD_ROOT}"

    log "Extracting Linux source tree."
    tar -xf "${TARBALL}"
    [[ -d "${SRC_DIR}" ]] || die "Source directory was not found after extraction: ${SRC_DIR}"

    leave_dir
}

run_localmodconfig() {
    local rc=0

    set +Ee
    set +o pipefail
    yes '' | make localmodconfig
    rc=$?
    set -o pipefail
    set -Ee

    return "${rc}"
}

seed_kernel_config() {
    local running_config
    running_config="/boot/config-$(uname -r)"

    [[ "${DRY_RUN}" == "0" ]] || {
        log "DRY_RUN=1. Kernel config seed is skipped."
        return 0
    }

    enter_dir "${SRC_DIR}"

    case "${CONFIG_SEED}" in
        running)
            if [[ -r "${running_config}" ]]; then
                log "Seeding .config from the running kernel config: ${running_config}"
                cp -f -- "${running_config}" .config
            else
                warn "Running kernel config was not found: ${running_config}. Falling back to make defconfig."
                make defconfig
            fi
            ;;
        defconfig)
            log "Seeding .config with make defconfig."
            make defconfig
            ;;
        localmodconfig)
            log "Seeding .config with make localmodconfig based on currently loaded modules."
            run_localmodconfig
            ;;
        none)
            warn "CONFIG_SEED=none. No automatic .config seed is applied."
            ;;
    esac

    leave_dir
}

run_config_frontend() {
    [[ "${DRY_RUN}" == "0" ]] || {
        log "DRY_RUN=1. Kernel config frontend is skipped."
        return 0
    }

    enter_dir "${SRC_DIR}"

    case "${CONFIG_MODE}" in
        menuconfig)
            log "Opening menuconfig. Save the configuration before exiting."
            make menuconfig
            ;;
        nconfig)
            log "Opening nconfig. Save the configuration before exiting."
            make nconfig
            ;;
        oldconfig)
            log "Updating configuration interactively with make oldconfig."
            make oldconfig
            ;;
        olddefconfig)
            log "Updating configuration non-interactively with make olddefconfig."
            make olddefconfig
            ;;
        none)
            warn "CONFIG_MODE=none. Skipping the configuration frontend."
            ;;
    esac

    [[ -f .config ]] || die ".config is missing. Kernel build cannot continue."

    leave_dir
}

config_enable() {
    local symbol="$1"

    if ! scripts/config --enable "${symbol}"; then
        warn "Could not enable kernel config symbol: CONFIG_${symbol}"
    fi
}

config_module_or_builtin() {
    local symbol="$1"

    case "${VM_DRIVER_MODE}" in
        builtin)
            if ! scripts/config --enable "${symbol}"; then
                warn "Could not set kernel config symbol as built-in: CONFIG_${symbol}"
            fi
            ;;
        module)
            if ! scripts/config --module "${symbol}"; then
                warn "Could not set kernel config symbol as module: CONFIG_${symbol}"
            fi
            ;;
    esac
}

apply_generic_vm_guest_config() {
    log "Applying generic VM guest kernel options."
    config_enable HYPERVISOR_GUEST
    config_enable PARAVIRT
    config_enable PARAVIRT_CLOCK
    config_enable PARAVIRT_SPINLOCKS
    config_enable HIGH_RES_TIMERS
    config_enable PCI_MSI
    config_enable VSOCKETS
}

apply_kvm_guest_config() {
    log "Applying KVM/QEMU/Proxmox guest kernel options."
    apply_generic_vm_guest_config

    config_enable KVM_GUEST
    config_enable PARAVIRT_TIME_ACCOUNTING
    config_enable VIRTIO_MENU
    config_enable VIRTIO
    config_enable VIRTIO_PCI
    config_enable VIRTIO_PCI_LEGACY
    config_module_or_builtin VIRTIO_MMIO
    config_module_or_builtin VIRTIO_BLK
    config_enable SCSI_LOWLEVEL
    config_module_or_builtin SCSI_VIRTIO
    config_module_or_builtin VIRTIO_SCSI
    config_module_or_builtin VIRTIO_NET
    config_module_or_builtin VIRTIO_BALLOON
    config_enable BALLOON_COMPACTION
    config_enable PAGE_REPORTING
    config_module_or_builtin VIRTIO_CONSOLE
    config_module_or_builtin VIRTIO_INPUT
    config_module_or_builtin HW_RANDOM_VIRTIO
    config_module_or_builtin CRYPTO_DEV_VIRTIO
    config_module_or_builtin VIRTIO_VSOCKETS
    config_module_or_builtin VIRTIO_VSOCKETS_COMMON
    config_module_or_builtin FUSE_FS
    config_module_or_builtin VIRTIO_FS
    config_module_or_builtin NET_9P
    config_module_or_builtin NET_9P_VIRTIO
    config_module_or_builtin 9P_FS
    config_module_or_builtin FAILOVER
    config_module_or_builtin NET_FAILOVER
}

apply_vmware_guest_config() {
    log "Applying VMware guest kernel options."
    apply_generic_vm_guest_config

    config_enable SCSI_LOWLEVEL
    config_module_or_builtin VMXNET3
    config_module_or_builtin VMWARE_PVSCSI
    config_module_or_builtin VMWARE_BALLOON
    config_module_or_builtin VMWARE_VMCI
    config_module_or_builtin VMWARE_VMCI_VSOCKETS
    config_module_or_builtin DRM_VMWGFX
    config_module_or_builtin MOUSE_PS2_VMMOUSE
}

apply_vm_guest_config() {
    case "${DETECTED_VM_KIND}" in
        kvm)
            apply_kvm_guest_config
            ;;
        vmware)
            apply_vmware_guest_config
            ;;
        generic)
            apply_generic_vm_guest_config
            ;;
        none)
            log "VM guest kernel optimization is not applied because no supported VM was detected."
            ;;
        *)
            warn "Unknown VM profile: ${DETECTED_VM_KIND}. VM guest kernel optimization is skipped."
            ;;
    esac
}

sanitize_kernel_config() {
    [[ "${DRY_RUN}" == "0" ]] || {
        log "DRY_RUN=1. Kernel config sanitization is skipped."
        return 0
    }

    enter_dir "${SRC_DIR}"

    if [[ ! -f .config ]]; then
        warn ".config does not exist. Skipping configuration sanitization."
        leave_dir
        return 0
    fi

    if [[ ! -x scripts/config ]]; then
        warn "scripts/config is not executable. Skipping configuration sanitization."
        leave_dir
        return 0
    fi

    if [[ "${SANITIZE_DEBIAN_CERTS}" == "1" ]]; then
        log "Sanitizing Debian-specific certificate paths for vanilla upstream sources."
        scripts/config --set-str SYSTEM_TRUSTED_KEYS ""
        scripts/config --set-str SYSTEM_REVOCATION_KEYS ""
        scripts/config --set-str MODULE_SIG_KEY "certs/signing_key.pem"
    fi

    if [[ "${DISABLE_DEBUG_INFO}" == "1" ]]; then
        log "Disabling debug information to reduce build time and package size."
        scripts/config --disable DEBUG_INFO
        scripts/config --disable DEBUG_INFO_DWARF_TOOLCHAIN_DEFAULT
        scripts/config --disable DEBUG_INFO_BTF
        scripts/config --disable DEBUG_INFO_REDUCED
        scripts/config --disable DEBUG_INFO_SPLIT
    fi

    apply_vm_guest_config

    log "Synchronizing .config with the current kernel option set using make olddefconfig."
    make olddefconfig

    leave_dir
}

build_kernel_debs() {
    local make_args=(-j"${JOBS}")

    [[ "${DRY_RUN}" == "0" ]] || {
        log "DRY_RUN=1. Kernel build is skipped."
        return 0
    }

    if [[ -n "${LOCALVERSION}" ]]; then
        make_args+=("LOCALVERSION=${LOCALVERSION}")
    fi

    if [[ -n "${KDEB_PKGVERSION}" ]]; then
        make_args+=("KDEB_PKGVERSION=${KDEB_PKGVERSION}")
    fi

    make_args+=(bindeb-pkg)

    enter_dir "${SRC_DIR}"

    log "Cleaning old build artifacts inside the source tree."
    make clean

    log "Starting Debian package build: make ${make_args[*]}"
    make "${make_args[@]}"

    leave_dir
}

collect_install_debs() {
    local deb
    local base

    INSTALL_DEBS=()

    while IFS= read -r -d '' deb; do
        base="${deb##*/}"
        case "${base}" in
            linux-image-*-dbg_*.deb)
                ;;
            linux-image-*.deb|linux-headers-*.deb)
                INSTALL_DEBS+=("${deb}")
                ;;
            linux-libc-dev_*.deb)
                if [[ "${INSTALL_LIBC_DEV}" == "1" ]]; then
                    INSTALL_DEBS+=("${deb}")
                fi
                ;;
        esac
    done < <(find "${BUILD_ROOT}" -maxdepth 1 -type f -name '*.deb' -print0 | sort -zV)
}

refresh_bootloader() {
    [[ "${REFRESH_BOOTLOADER}" == "1" ]] || return 0

    if command -v update-grub >/dev/null 2>&1; then
        log "Refreshing GRUB bootloader entries."
        update-grub
    else
        warn "update-grub is not available. Bootloader refresh is skipped."
    fi
}

install_kernel_debs() {
    if [[ "${INSTALL_AFTER_BUILD}" != "1" ]]; then
        warn "INSTALL_AFTER_BUILD=0. Packages are not installed automatically."
        return 0
    fi

    [[ "${DRY_RUN}" == "0" ]] || {
        log "DRY_RUN=1. Kernel package installation is skipped."
        return 0
    }

    collect_install_debs

    if [[ "${#INSTALL_DEBS[@]}" -eq 0 ]]; then
        die "No linux-image or linux-headers packages were found in ${BUILD_ROOT}"
    fi

    log "Packages selected for installation:"
    printf '  %s\n' "${INSTALL_DEBS[@]}"

    if dpkg -i "${INSTALL_DEBS[@]}"; then
        ok "Kernel packages were installed successfully."
    else
        warn "dpkg reported dependency issues. Running apt-get -f install."
        apt-get -f install -y
        dpkg -i "${INSTALL_DEBS[@]}"
        ok "Kernel packages were installed successfully after dependency repair."
    fi

    refresh_bootloader
}

cleanup_source_tree() {
    if [[ "${CLEANUP_SOURCE}" != "1" ]]; then
        warn "CLEANUP_SOURCE=0. Source tree and downloaded archives are preserved."
        return 0
    fi

    [[ "${DRY_RUN}" == "0" ]] || {
        log "DRY_RUN=1. Cleanup is skipped."
        return 0
    }

    log "Running safe cleanup. Generated *.deb packages are preserved."
    rm -rf -- "${SRC_DIR}"
    rm -f -- "${BUILD_ROOT}/${TARBALL}" "${BUILD_ROOT}/${SIGNATURE}"
}

print_summary() {
    local debs=()

    if [[ "${DRY_RUN}" == "0" && -d "${BUILD_ROOT}" ]]; then
        mapfile -d '' -t debs < <(find "${BUILD_ROOT}" -maxdepth 1 -type f -name '*.deb' -print0 | sort -zV)
    fi

    ok "Done. Build artifacts are stored in: ${BUILD_ROOT}"
    ok "VM optimization profile used: ${DETECTED_VM_KIND}"
    ok "VM driver mode used: ${VM_DRIVER_MODE}"

    if [[ "${#debs[@]}" -gt 0 ]]; then
        printf '\nGenerated DEB packages:\n'
        printf '  %s\n' "${debs[@]}"
    fi

    cat <<'NOTE'

Boot note:
  - The new kernel normally becomes active after a controlled reboot.
  - Verify the GRUB or bootloader entry before rebooting production systems.
  - For Proxmox/QEMU, use VirtIO SCSI or VirtIO Block and VirtIO NIC on the VM side.
  - For VMware, use VMXNET3 for networking and PVSCSI for high-I/O virtual disks.
  - This script intentionally does not run kexec automatically.
NOTE
}

main() {
    validate_inputs
    if [[ "${DRY_RUN}" == "1" ]]; then
        log "DRY_RUN=1. Root privilege check is skipped."
    else
        require_root
    fi
    install_dependencies
    detect_virtualization
    install_vm_guest_tools
    prepare_paths
    download_kernel
    verify_kernel_tarball
    extract_kernel
    seed_kernel_config
    run_config_frontend
    sanitize_kernel_config
    build_kernel_debs
    install_kernel_debs
    cleanup_source_tree
    print_summary
}

main "$@"
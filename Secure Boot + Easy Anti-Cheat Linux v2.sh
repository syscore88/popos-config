#!/usr/bin/env bash

set -euo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"

detect_system_lang() {
    local sys_lang="${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}"
    sys_lang="${sys_lang//\"/}"
    sys_lang="${sys_lang//\'/}"
    if [[ "$sys_lang" == pl* ]]; then
        echo "pl"
    else
        echo "en"
    fi
}
SCRIPT_LANG="$(detect_system_lang)"

RED=$'\e[31m'; GRN=$'\e[32m'; YLW=$'\e[33m'; BLU=$'\e[34m'; RST=$'\e[0m'
_pick_msg() { [[ "$SCRIPT_LANG" == "pl" ]] && echo "$1" || echo "$2"; }
info() { local m; m="$(_pick_msg "$1" "$2")"; echo "${GRN}[+]${RST} $m"; }
warn() { local m; m="$(_pick_msg "$1" "$2")"; echo "${YLW}[!]${RST} $m"; }
die()  { local m; m="$(_pick_msg "$1" "$2")"; echo "${RED}[x]${RST} $m" >&2; exit 1; }

SUDO_KEEPALIVE_PID=""
DO_REBOOT=0
REBOOT_TO_FIRMWARE=0

cleanup_on_exit() {
    local exit_code=$?
    if [[ -n "${SUDO_KEEPALIVE_PID:-}" ]]; then
        kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
        wait "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
    fi
    if [[ "$exit_code" -eq 0 && "${DO_REBOOT:-0}" == "1" ]]; then
        if [[ "${REBOOT_TO_FIRMWARE:-0}" == "1" ]]; then
            sudo systemctl reboot --firmware-setup || sudo systemctl reboot
        else
            sudo systemctl reboot
        fi
    else
        sudo -k 2>/dev/null || true
    fi
}
trap cleanup_on_exit EXIT

WITH_EAC=""
REMOVE_EAC=0
SIGN_DKMS="auto"
WITH_FWUPD=1
USE_MICROSOFT=1
FIRMWARE_BUILTIN="auto"
SKIP_UPDATE=0
NO_FIRMWARE_SETUP=0
SIGNED_COUNT=0

POSTINST_HOOK="/etc/kernel/postinst.d/zzz-popos-sbctl"
APT_HOOK="/etc/apt/apt.conf.d/99-popos-sbctl"
DKMS_CONF_DIR="/etc/dkms/framework.conf.d"
DKMS_SBCTL_CONF="$DKMS_CONF_DIR/99-popos-sbctl.conf"
SBCTL_DB_KEY="/var/lib/sbctl/keys/db/db.key"
SBCTL_DB_PEM="/var/lib/sbctl/keys/db/db.pem"
SBCTL_DB_DER="/var/lib/sbctl/keys/db/db.der"

EAC_OPTS=(
    "lockdown=integrity"
    "iommu.passthrough=0"
    "module.sig_enforce=1"
    "sysctl.kernel.kexec_load_disabled=1"
)

usage() {
    if [[ "$SCRIPT_LANG" == "pl" ]]; then
        cat <<EOF
Użycie: $0 [opcje]
  --no-eac                   konfiguruj tylko Secure Boot przez sbctl + hook kernelstub (bez pytania)
  --eac                      audyt i konfiguracja parametrów EAC Linux v2 przez kernelstub (bez pytania)
  --remove-eac               usuń parametry jądra EAC z kernelstub
  --sign-dkms                podpisz moduły DKMS (NVIDIA / System76) kluczem db z sbctl (bez pytania)
  --no-dkms                  pomiń konfigurację podpisywania DKMS
  --no-fwupd                 pomiń podpisywanie i konfigurację fwupd
  --no-microsoft             nie dodawaj kluczy Microsoft przy rejestracji sbctl
  --no-firmware-builtin      nie używaj --firmware-builtin przy rejestracji sbctl
  --firmware-builtin         wymuś --firmware-builtin przy rejestracji sbctl
  --skip-update              pomiń apt-get update
  --no-firmware-setup        zamiast restartu do UEFI wykonaj zwykły restart
  -h, --help                 pomoc
EOF
    else
        cat <<EOF
Usage: $0 [options]
  --no-eac                   configure Secure Boot only via sbctl + kernelstub hook (skip prompt)
  --eac                      audit and configure EAC Linux v2 kernel parameters via kernelstub (skip prompt)
  --remove-eac               remove EAC kernel parameters from kernelstub
  --sign-dkms                sign DKMS modules (NVIDIA / System76) with sbctl db key (skip prompt)
  --no-dkms                  skip DKMS signing setup
  --no-fwupd                 skip fwupd signing and configuration
  --no-microsoft             do not enroll Microsoft keys with sbctl
  --no-firmware-builtin      do not use --firmware-builtin with sbctl
  --firmware-builtin         force --firmware-builtin with sbctl
  --skip-update              skip apt-get update
  --no-firmware-setup        perform a regular reboot instead of rebooting into UEFI
  -h, --help                 help
EOF
    fi
}

for arg in "$@"; do
    case "$arg" in
        --eac) WITH_EAC=1 ;;
        --no-eac) WITH_EAC=0 ;;
        --remove-eac) REMOVE_EAC=1 ;;
        --sign-dkms) SIGN_DKMS="yes" ;;
        --no-dkms) SIGN_DKMS="no" ;;
        --no-fwupd) WITH_FWUPD=0 ;;
        --no-microsoft) USE_MICROSOFT=0 ;;
        --no-firmware-builtin) FIRMWARE_BUILTIN="no" ;;
        --firmware-builtin) FIRMWARE_BUILTIN="yes" ;;
        --skip-update) SKIP_UPDATE=1 ;;
        --no-firmware-setup) NO_FIRMWARE_SETUP=1 ;;
        -h|--help) usage; exit 0 ;;
        *) usage; die "Nieznana opcja: $arg" "Unknown option: $arg" ;;
    esac
done

[[ $EUID -ne 0 ]] || die "Nie uruchamiaj skryptu jako root. Uruchom jako zwykły użytkownik z sudo." \
                         "Do not run this script as root. Run it as a regular user with sudo."
command -v sudo >/dev/null 2>&1 || die "Brak polecenia sudo." "sudo command not found."
[[ -d /sys/firmware/efi ]] || die "System nie jest uruchomiony w trybie UEFI." "The system is not booted in UEFI mode."
command -v apt-get >/dev/null 2>&1 || die "To nie jest Pop!_OS (brak apt-get)." "This is not Pop!_OS (apt-get not found)."

if [[ "$(uname -m)" != "x86_64" ]]; then
    die "Ten skrypt obsługuje wyłącznie architekturę x86_64 (amd64)." \
        "This script supports x86_64 (amd64) architecture only."
fi

if [[ -r /etc/os-release ]] && ! grep -qiE '^ID=pop' /etc/os-release; then
    warn "Nie wykryto Pop!_OS w /etc/os-release - kontynuuję na własną odpowiedzialność." \
         "Pop!_OS was not detected in /etc/os-release - continuing at your own risk."
fi

detect_board_vendor() {
    local v=""
    if [[ -r /sys/devices/virtual/dmi/id/board_vendor ]]; then
        v="$(cat /sys/devices/virtual/dmi/id/board_vendor 2>/dev/null || true)"
    fi
    if [[ -z "$v" && -r /sys/devices/virtual/dmi/id/sys_vendor ]]; then
        v="$(cat /sys/devices/virtual/dmi/id/sys_vendor 2>/dev/null || true)"
    fi
    echo "$v"
}

is_steam_deck() {
    local p=""
    if [[ -r /sys/devices/virtual/dmi/id/product_name ]]; then
        p="$(cat /sys/devices/virtual/dmi/id/product_name 2>/dev/null || true)"
    fi
    grep -qiE '^(Jupiter|Galileo|Steam Deck)$' <<< "$p"
}

if is_steam_deck; then
    die "Steam Deck nie ma standardowego przełącznika Secure Boot w UEFI - przerywam ze względów bezpieczeństwa." \
        "Steam Deck has no standard Secure Boot toggle in UEFI - aborting for safety."
fi

BOARD_VENDOR="$(detect_board_vendor)"
IS_ASUS=0
IS_GIGABYTE=0
IS_MSI=0
if grep -qiE 'asus|asustek' <<< "$BOARD_VENDOR"; then
    IS_ASUS=1
elif grep -qi 'gigabyte' <<< "$BOARD_VENDOR"; then
    IS_GIGABYTE=1
elif grep -qiE 'msi|micro-star' <<< "$BOARD_VENDOR"; then
    IS_MSI=1
fi

ask_yes_no() {
    local prompt_pl="$1" prompt_en="$2" choice=""
    echo -en "${BLU}==> $(_pick_msg "$prompt_pl" "$prompt_en")${RST}"
    if [[ -r /dev/tty ]]; then
        read -r choice < /dev/tty || return 1
    else
        read -r choice || return 1
    fi
    case "$choice" in
        [YyTt]*) return 0 ;;
        *) return 1 ;;
    esac
}

ask_eac_mode() {
    local choice=""
    while true; do
        if [[ "$SCRIPT_LANG" == "pl" ]]; then
            echo "${BLU}==> Wybierz tryb konfiguracji dla Pop!_OS:${RST}"
            echo "  1) Tylko Secure Boot (sbctl + systemd-boot + hook kernelstub + DKMS)"
            echo "  2) Secure Boot + Easy Anti-Cheat Linux v2 (eksperymentalne - wymaga podpisanego jądra Ubuntu + shim)"
            echo -en "${BLU}==> Wybór [1/2]: ${RST}"
        else
            echo "${BLU}==> Choose Pop!_OS setup mode:${RST}"
            echo "  1) Secure Boot only (sbctl + systemd-boot + kernelstub hook + DKMS)"
            echo "  2) Secure Boot + Easy Anti-Cheat Linux v2 (experimental - requires signed Ubuntu kernel + shim)"
            echo -en "${BLU}==> Choice [1/2]: ${RST}"
        fi
        if [[ -r /dev/tty ]]; then
            read -r choice < /dev/tty || die "Przerwano wybór trybu." "Mode selection aborted."
        else
            read -r choice || die "Przerwano wybór trybu." "Mode selection aborted."
        fi
        case "$choice" in
            1)
                WITH_EAC=0
                info "Wybrano: tylko Secure Boot (sbctl + kernelstub)." "Selected: Secure Boot only (sbctl + kernelstub)."
                return 0
                ;;
            2)
                WITH_EAC=1
                info "Wybrano: Easy Anti-Cheat Linux v2 (tryb audytu i parametrów kernelstub)." \
                     "Selected: Easy Anti-Cheat Linux v2 (audit and kernelstub parameters mode)."
                return 0
                ;;
            *)
                warn "Wpisz 1 lub 2." "Enter 1 or 2."
                ;;
        esac
    done
}

print_uefi_setup_mode_hints() {
    if [[ $IS_ASUS -eq 1 ]]; then
        warn "ASUS: Boot -> Secure Boot -> Secure Boot Mode: Custom -> Key Management -> Delete all Secure Boot Variables." \
             "ASUS: Boot -> Secure Boot -> Secure Boot Mode: Custom -> Key Management -> Delete all Secure Boot Variables."
    elif [[ $IS_MSI -eq 1 ]]; then
        warn "MSI: Secure Boot Mode: Custom, kompatybilność: Maximum Security, następnie usuń klucze w Key Management." \
             "MSI: Secure Boot Mode: Custom, compatibility: Maximum Security, then delete keys in Key Management."
    elif [[ $IS_GIGABYTE -eq 1 ]]; then
        warn "Gigabyte: wybierz Reset to Setup Mode, odrzuć 'Reset without saving', zapisz (Save & Exit) i wybierz bootloader w Boot Override." \
             "Gigabyte: select Reset to Setup Mode, reject 'Reset without saving', Save & Exit and pick your bootloader in Boot Override."
    else
        warn "W UEFI przełącz Secure Boot w tryb Setup Mode (Reset to Setup Mode / wyczyść klucze) i pozostaw Secure Boot wyłączony." \
             "In UEFI switch Secure Boot to Setup Mode (Reset to Setup Mode / clear keys) and keep Secure Boot disabled."
    fi
}

print_uefi_enable_hints_custom() {
    if [[ $IS_ASUS -eq 1 ]]; then
        warn "ASUS: aby włączyć Secure Boot ustaw Boot -> Secure Boot -> OS Type: Windows UEFI Mode oraz Secure Boot Mode: Custom." \
             "ASUS: to enable Secure Boot set Boot -> Secure Boot -> OS Type: Windows UEFI Mode and Secure Boot Mode: Custom."
    elif [[ $IS_MSI -eq 1 ]]; then
        warn "MSI: ustaw Secure Boot Mode: Custom, Maximum Security i włącz Secure Boot." \
             "MSI: set Secure Boot Mode: Custom, Maximum Security and enable Secure Boot."
    fi
}

if [[ $REMOVE_EAC -eq 0 && -z "$WITH_EAC" ]]; then
    ask_eac_mode
fi

sudo -v

(
    set +e
    trap - ERR
    while kill -0 "$$" 2>/dev/null; do
        sleep 50
        kill -0 "$$" 2>/dev/null || exit 0
        sudo -n -v 2>/dev/null || exit 0
    done
) </dev/null >/dev/null 2>&1 &
SUDO_KEEPALIVE_PID=$!

find_files() {
    { sudo find "$1" -mindepth "$3" -maxdepth "$3" -type f -iname "$2" 2>/dev/null || true; } | sort
}

detect_esp() {
    local p
    if command -v bootctl >/dev/null 2>&1; then
        p=$(sudo bootctl --print-esp-path 2>/dev/null || true)
        if [[ -n "$p" && -d "$p" ]]; then
            sudo ls "$p" >/dev/null 2>&1 || true
            if findmnt -M "$p" -t vfat,msdos -no FSTYPE 2>/dev/null | grep -qxE 'vfat|msdos'; then
                echo "$p"
                return 0
            fi
        fi
    fi
    for p in /boot/efi /efi /boot; do
        [[ -d "$p" ]] || continue
        sudo ls "$p" >/dev/null 2>&1 || true
        if findmnt -M "$p" -t vfat,msdos -no FSTYPE 2>/dev/null | grep -qxE 'vfat|msdos'; then
            echo "$p"
            return 0
        fi
    done
    return 1
}

ESP=$(detect_esp) || die "Nie można wykryć partycji ESP." "Unable to detect the ESP partition."
info "ESP: $ESP" "ESP: $ESP"
if [[ -n "$BOARD_VENDOR" ]]; then
    info "Producent płyty głównej: $BOARD_VENDOR" "Motherboard vendor: $BOARD_VENDOR"
fi

remove_eac_config() {
    local opt lsm_cur=""
    command -v kernelstub >/dev/null 2>&1 || die "Brak polecenia kernelstub." "kernelstub command not found."
    info "Usuwanie parametrów jądra EAC z kernelstub..." "Removing EAC kernel parameters from kernelstub..."
    for opt in lockdown=integrity iommu.passthrough=0 module.sig_enforce=1 sysctl.kernel.kexec_load_disabled=1 intel_iommu=on; do
        sudo kernelstub -d "$opt" 2>/dev/null || true
    done
    if [[ -r /etc/kernelstub/configuration ]]; then
        lsm_cur=$(grep -oE 'lsm=[^" ]+' /etc/kernelstub/configuration | head -n1 || true)
        if [[ -n "$lsm_cur" ]]; then
            sudo kernelstub -d "$lsm_cur" 2>/dev/null || true
        fi
    fi
    info "Usunięto parametry EAC z konfiguracji kernelstub." "Removed EAC parameters from kernelstub configuration."
    if ask_yes_no "Czy chcesz teraz zrestartować system? [T/N]: " "Do you want to restart the system now? [Y/N]: "; then
        DO_REBOOT=1
    fi
    exit 0
}

if [[ $REMOVE_EAC -eq 1 ]]; then
    remove_eac_config
fi

pkg_available() {
    apt-cache show "$1" >/dev/null 2>&1
}

pkg_installed() {
    dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q 'install ok installed'
}

if [[ $SKIP_UPDATE -eq 0 ]]; then
    info "Odświeżanie listy pakietów apt..." "Updating apt package lists..."
    sudo apt-get update
fi

sign_if_exists() {
    [[ -n "${1:-}" ]] || return 0
    if sudo test -f "$1"; then
        sudo env ESP_PATH="$ESP" sbctl sign -s "$1"
        SIGNED_COUNT=$((SIGNED_COUNT + 1))
    fi
    return 0
}

sign_bootx64_if_ours() {
    local boot_efi
    local -a boot_files
    mapfile -t boot_files < <(find_files "$ESP/EFI/BOOT" 'bootx64.efi' 1)
    for boot_efi in "${boot_files[@]}"; do
        [[ -n "$boot_efi" ]] || continue
        if sudo grep -aqiE 'systemd-boot|GRUB' "$boot_efi" 2>/dev/null; then
            sign_if_exists "$boot_efi"
        fi
    done
}

install_kernelstub_sbctl_hooks() {
    info "Instalacja automatycznego hooka podpisywania dla kernelstub ($POSTINST_HOOK oraz $APT_HOOK)..." \
         "Installing automatic signing hooks for kernelstub ($POSTINST_HOOK and $APT_HOOK)..."

    sudo install -d -m 755 /etc/kernel/postinst.d /etc/apt/apt.conf.d
    sudo tee "$POSTINST_HOOK" >/dev/null <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
command -v sbctl >/dev/null 2>&1 || exit 0
ESP=$(bootctl --print-esp-path 2>/dev/null || echo /boot/efi)
[[ -d "$ESP/EFI" ]] || exit 0
while IFS= read -r f; do
    [[ -f "$f" ]] || continue
    ESP_PATH="$ESP" sbctl sign -s "$f" >/dev/null 2>&1 || true
done < <(find "$ESP/EFI" -mindepth 2 -maxdepth 2 -type f \( -iname 'vmlinuz*.efi' -o -iname 'systemd-bootx64.efi' \) 2>/dev/null | sort -u)
if [[ -f "$ESP/EFI/BOOT/BOOTX64.EFI" ]] && grep -aqi 'systemd-boot' "$ESP/EFI/BOOT/BOOTX64.EFI" 2>/dev/null; then
    ESP_PATH="$ESP" sbctl sign -s "$ESP/EFI/BOOT/BOOTX64.EFI" >/dev/null 2>&1 || true
fi
EOF
    sudo chmod 755 "$POSTINST_HOOK"

    printf 'DPkg::Post-Invoke { "if [ -x %s ]; then %s || true; fi"; };\n' "$POSTINST_HOOK" "$POSTINST_HOOK" \
        | sudo tee "$APT_HOOK" >/dev/null
    sudo chmod 644 "$APT_HOOK"
}

kernel_has_unsigned_dkms() {
    local kver="$1"
    local dir ko signer
    local -a kos=()

    for dir in "/lib/modules/$kver/updates/dkms" "/usr/lib/modules/$kver/updates/dkms"; do
        [[ -d "$dir" ]] || continue
        mapfile -t kos < <(sudo find "$dir" -type f \( -name '*.ko' -o -name '*.ko.xz' -o -name '*.ko.zst' -o -name '*.ko.gz' \) 2>/dev/null || true)
        for ko in "${kos[@]}"; do
            [[ -n "$ko" ]] || continue
            signer=$(modinfo -F signer "$ko" 2>/dev/null || true)
            if [[ -z "$signer" ]]; then
                return 0
            fi
        done
    done
    return 1
}

configure_dkms_with_sbctl_key() {
    local dkms_out line mod ver kver force_rebuild=0
    local -A kernels_to_update=()
    local -a entries=()

    [[ "$SIGN_DKMS" != "no" ]] || return 0
    command -v dkms >/dev/null 2>&1 || return 0
    dkms_out="$(dkms status 2>/dev/null || true)"
    [[ -n "$dkms_out" ]] || return 0

    if [[ "$SIGN_DKMS" == "auto" ]]; then
        warn "Wykryto moduły DKMS (np. NVIDIA / System76) - jądro Pop!_OS po włączeniu Secure Boot wymusza podpisy modułów (lockdown)." \
             "DKMS modules detected (e.g. NVIDIA / System76) - Pop!_OS kernel enforces module signatures (lockdown) when Secure Boot is active."
        if ! ask_yes_no "Skonfigurować DKMS do podpisywania modułów kluczem db z sbctl i przebudować moduły? [T/N]: " \
                        "Configure DKMS to sign modules with sbctl's db key and rebuild them? [Y/N]: "; then
            return 0
        fi
    fi

    if ! sudo test -f "$SBCTL_DB_KEY" || ! sudo test -f "$SBCTL_DB_PEM"; then
        warn "Brak plików $SBCTL_DB_KEY lub $SBCTL_DB_PEM - pomijam konfigurację DKMS." \
             "Missing $SBCTL_DB_KEY or $SBCTL_DB_PEM - skipping DKMS configuration."
        return 0
    fi

    if ! sudo test -f "$SBCTL_DB_DER"; then
        info "Konwersja certyfikatu sbctl db do formatu DER ($SBCTL_DB_DER) dla DKMS..." \
             "Converting sbctl db certificate to DER ($SBCTL_DB_DER) for DKMS..."
        sudo openssl x509 -in "$SBCTL_DB_PEM" -outform DER -out "$SBCTL_DB_DER"
        sudo chmod 644 "$SBCTL_DB_DER"
        force_rebuild=1
    fi

    if ! sudo test -f "$DKMS_SBCTL_CONF"; then
        sudo install -d -m 755 "$DKMS_CONF_DIR"
        printf 'mok_signing_key="%s"\nmok_certificate="%s"\n' "$SBCTL_DB_KEY" "$SBCTL_DB_DER" \
            | sudo tee "$DKMS_SBCTL_CONF" >/dev/null
        sudo chmod 644 "$DKMS_SBCTL_CONF"
        force_rebuild=1
        info "Zapisano konfigurację podpisywania DKMS w $DKMS_SBCTL_CONF." \
             "Saved DKMS signing configuration to $DKMS_SBCTL_CONF."
    fi

    mapfile -t entries < <(awk '
        /: installed/ {
            gsub(/, +/, ",")
            split($0, fields, ",")
            m = split(fields[1], a, "/")
            if (m == 2) {
                mod = a[1]; ver = a[2]; kver = fields[2]
            } else {
                mod = fields[1]; ver = fields[2]; kver = fields[3]
            }
            if (mod != "" && ver != "" && kver != "") print mod "\t" ver "\t" kver
        }
    ' <<< "$dkms_out")

    for line in "${entries[@]}"; do
        IFS=$'\t' read -r mod ver kver <<< "$line"
        if [[ "$force_rebuild" -eq 1 ]] || kernel_has_unsigned_dkms "$kver"; then
            info "Przebudowywanie i podpisywanie modułu DKMS: $mod/$ver dla jądra $kver..." \
                 "Rebuilding and signing DKMS module: $mod/$ver for kernel $kver..."
            if sudo dkms build --force -m "$mod" -v "$ver" -k "$kver" \
                && sudo dkms install --force -m "$mod" -v "$ver" -k "$kver"; then
                kernels_to_update["$kver"]=1
            else
                warn "Nie udało się przebudować modułu DKMS $mod/$ver dla $kver." \
                     "Failed to rebuild DKMS module $mod/$ver for $kver."
            fi
        fi
    done

    if command -v update-initramfs >/dev/null 2>&1; then
        for kver in "${!kernels_to_update[@]}"; do
            info "Aktualizacja initramfs dla jądra $kver..." "Updating initramfs for kernel $kver..."
            sudo update-initramfs -u -k "$kver"
        done
    fi
}

configure_fwupd_sbctl() {
    local fwupd_efi="/usr/libexec/fwupd/efi/fwupdx64.efi"
    local fwupd_signed="/usr/libexec/fwupd/efi/fwupdx64.efi.signed"
    local fwupd_conf="/etc/fwupd/fwupd.conf"

    [[ $WITH_FWUPD -eq 1 ]] || return 0
    if ! sudo test -f "$fwupd_efi" && sudo test -f /usr/lib/fwupd/efi/fwupdx64.efi; then
        fwupd_efi="/usr/lib/fwupd/efi/fwupdx64.efi"
        fwupd_signed="/usr/lib/fwupd/efi/fwupdx64.efi.signed"
    fi
    sudo test -f "$fwupd_efi" || return 0

    info "Podpisywanie i konfiguracja fwupd dla Secure Boot..." \
         "Signing and configuring fwupd for Secure Boot..."
    sudo env ESP_PATH="$ESP" sbctl sign -s -o "$fwupd_signed" "$fwupd_efi"
    SIGNED_COUNT=$((SIGNED_COUNT + 1))

    if sudo test -f "$fwupd_conf"; then
        if sudo grep -qE '^[[:space:]]*\[uefi_capsule\]' "$fwupd_conf"; then
            if sudo grep -qE '^[[:space:]]*#?[[:space:]]*DisableShimForSecureBoot=' "$fwupd_conf"; then
                sudo sed -i -E 's|^[[:space:]]*#?[[:space:]]*DisableShimForSecureBoot=.*|DisableShimForSecureBoot=true|' "$fwupd_conf"
            else
                sudo awk '
                    /^[[:space:]]*\[uefi_capsule\]/ { print; print "DisableShimForSecureBoot=true"; next }
                    { print }
                ' "$fwupd_conf" | sudo tee "${fwupd_conf}.tmp" >/dev/null
                sudo mv "${fwupd_conf}.tmp" "$fwupd_conf"
            fi
        else
            printf '\n[uefi_capsule]\nDisableShimForSecureBoot=true\n' | sudo tee -a "$fwupd_conf" >/dev/null
        fi
    else
        sudo mkdir -p /etc/fwupd
        printf '[uefi_capsule]\nDisableShimForSecureBoot=true\n' | sudo tee "$fwupd_conf" >/dev/null
    fi
}

run_secureboot_only_flow() {
    local -a pkgs=(efibootmgr openssl)
    local -a sd_files=() pop_kernels=() enroll_args=() fallback_args=()
    local f a use_builtin=0

    if ! command -v sbctl >/dev/null 2>&1; then
        if pkg_available sbctl; then
            pkgs+=(sbctl)
        else
            die "Pakiet sbctl nie jest dostępny w repozytoriach apt tego wydania Pop!_OS. Zainstaluj sbctl (https://github.com/Foxboron/sbctl/releases) i uruchom skrypt ponownie." \
                "Package sbctl is not available in this Pop!_OS release's apt repositories. Install sbctl (https://github.com/Foxboron/sbctl/releases) and run this script again."
        fi
    fi

    info "Instalacja wymaganych pakietów (${pkgs[*]})..." "Installing required packages (${pkgs[*]})..."
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y "${pkgs[@]}"

    read_sbctl_status() {
        SB_STATUS="$(sudo env LC_ALL=C ESP_PATH="$ESP" sbctl status 2>/dev/null || true)"
        IS_INSTALLED=0
        IS_SETUP=0
        IS_SECURE_BOOT=0
        if grep -i 'Installed:' <<< "$SB_STATUS" | grep -qi 'sbctl is installed'; then
            IS_INSTALLED=1
        fi
        if grep -i 'Setup Mode:' <<< "$SB_STATUS" | grep -qi 'enabled'; then
            IS_SETUP=1
        fi
        if grep -i 'Secure Boot:' <<< "$SB_STATUS" | grep -qi 'enabled'; then
            IS_SECURE_BOOT=1
        fi
    }

    info "Stan początkowy sbctl:" "Initial sbctl status:"
    sudo env ESP_PATH="$ESP" sbctl status || true
    read_sbctl_status

    if grep -i 'Vendor Keys:' <<< "$SB_STATUS" | grep -qE 'builtin-db.*builtin-db'; then
        warn "Wykryto zduplikowane wpisy builtin-db w Vendor Keys! Na płytach ASUS/Gigabyte powoduje to Secure Boot Violation." \
             "Duplicate builtin-db entries detected in Vendor Keys! On ASUS/Gigabyte boards this causes a Secure Boot Violation."
    fi

    if sudo test -f "$SBCTL_DB_KEY" || sudo test -f /usr/share/secureboot/keys/db/db.key; then
        info "Klucze sbctl już istnieją." "sbctl keys already exist."
    else
        info "Tworzenie kluczy Secure Boot..." "Creating Secure Boot keys..."
        sudo env ESP_PATH="$ESP" sbctl create-keys
    fi

    if command -v bootctl >/dev/null 2>&1 && ! sudo bootctl is-installed >/dev/null 2>&1; then
        info "Instalacja systemd-boot..." "Installing systemd-boot..."
        sudo bootctl install
    fi

    info "Podpisywanie systemd-boot oraz obrazów jądra Pop!_OS (kernelstub)..." \
         "Signing systemd-boot and Pop!_OS kernel images (kernelstub)..."

    mapfile -t sd_files < <(find_files "$ESP/EFI/systemd" 'systemd-bootx64.efi' 1)
    for f in "${sd_files[@]}"; do
        sign_if_exists "$f"
    done
    sign_bootx64_if_ours

    if sudo test -f /usr/lib/systemd/boot/efi/systemd-bootx64.efi; then
        sudo env ESP_PATH="$ESP" sbctl sign -s \
            -o /usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed \
            /usr/lib/systemd/boot/efi/systemd-bootx64.efi
        SIGNED_COUNT=$((SIGNED_COUNT + 1))
    fi

    mapfile -t pop_kernels < <({
        sudo find "$ESP/EFI" -mindepth 2 -maxdepth 2 -type f -iname 'vmlinuz*.efi' 2>/dev/null || true
        find_files "$ESP/EFI/Linux" '*.efi' 1
    } | sort -u)
    for f in "${pop_kernels[@]}"; do
        sign_if_exists "$f"
    done

    configure_fwupd_sbctl
    install_kernelstub_sbctl_hooks
    configure_dkms_with_sbctl_key

    sudo systemctl enable --now systemd-boot-update.service 2>/dev/null || true

    (( SIGNED_COUNT > 0 )) || die "Nie znaleziono żadnych plików EFI ani jąder Pop!_OS do podpisania - przerywam przed rejestracją kluczy." \
                                  "No EFI binaries or Pop!_OS kernels found to sign - aborting before enrolling keys."

    if [[ $USE_MICROSOFT -eq 1 ]]; then
        enroll_args+=(--microsoft)
    fi

    case "$FIRMWARE_BUILTIN" in
        yes) use_builtin=1 ;;
        no)  use_builtin=0 ;;
        auto)
            if [[ $IS_ASUS -eq 1 || $IS_GIGABYTE -eq 1 ]]; then
                use_builtin=0
                warn "Wykryto płytę główną ASUS/Gigabyte - pomijam --firmware-builtin, aby uniknąć błędu Secure Boot Violation." \
                     "ASUS/Gigabyte motherboard detected - omitting --firmware-builtin to avoid Secure Boot Violation."
            else
                use_builtin=1
            fi
            ;;
    esac

    if [[ $use_builtin -eq 1 ]]; then
        enroll_args+=(--firmware-builtin)
    fi

    if [[ $IS_SETUP -eq 1 ]]; then
        info "Setup Mode aktywny - rejestracja kluczy (${enroll_args[*]:-bez dodatkowych flag})..." \
             "Setup Mode is active - enrolling keys (${enroll_args[*]:-no extra flags})..."
        if ! sudo env ESP_PATH="$ESP" sbctl enroll-keys "${enroll_args[@]}"; then
            if [[ $use_builtin -eq 1 ]]; then
                warn "Firmware nie obsługuje --firmware-builtin - ponawiam rejestrację bez tej flagi..." \
                     "Firmware does not support --firmware-builtin - retrying without it..."
                for a in "${enroll_args[@]}"; do
                    [[ "$a" == "--firmware-builtin" ]] || fallback_args+=("$a")
                done
                sudo env ESP_PATH="$ESP" sbctl enroll-keys "${fallback_args[@]}"
            else
                die "Nie udało się zarejestrować kluczy Secure Boot." "Failed to enroll Secure Boot keys."
            fi
        fi
    elif [[ $IS_SECURE_BOOT -eq 1 ]]; then
        info "Secure Boot jest już włączony - pomijam rejestrację kluczy." \
             "Secure Boot is already enabled - skipping key enrollment."
    elif [[ $IS_INSTALLED -eq 1 ]]; then
        info "Klucze sbctl są już zarejestrowane - pomijam ponowną rejestrację." \
             "sbctl keys are already enrolled - skipping re-enrollment."
    else
        warn "Firmware nie jest w Setup Mode - klucze nie zostały zarejestrowane." \
             "Firmware is not in Setup Mode - keys have not been enrolled."
        print_uefi_setup_mode_hints
        if (( ${#enroll_args[@]} > 0 )); then
            warn "Po włączeniu Setup Mode uruchom ponownie ten skrypt lub wykonaj: sudo sbctl enroll-keys ${enroll_args[*]}" \
                 "After enabling Setup Mode run this script again or execute: sudo sbctl enroll-keys ${enroll_args[*]}"
        else
            warn "Po włączeniu Setup Mode uruchom ponownie ten skrypt lub wykonaj: sudo sbctl enroll-keys" \
                 "After enabling Setup Mode run this script again or execute: sudo sbctl enroll-keys"
        fi
    fi

    echo
    info "Weryfikacja podpisów:" "Verifying signatures:"
    sudo env ESP_PATH="$ESP" sbctl --esp "$ESP" verify || true
    echo
    sudo env ESP_PATH="$ESP" sbctl status || true
    read_sbctl_status
    echo

    if [[ $IS_SECURE_BOOT -eq 0 ]]; then
        if [[ $IS_INSTALLED -eq 1 ]]; then
            info "Gotowe. Zrestartuj komputer do UEFI i włącz Secure Boot." \
                 "Done. Reboot into UEFI and enable Secure Boot."
            print_uefi_enable_hints_custom
        else
            info "Klucze nie zostały jeszcze zarejestrowane. Zrestartuj komputer do UEFI, włącz Setup Mode i uruchom skrypt ponownie." \
                 "Keys have not been enrolled yet. Reboot into UEFI, enable Setup Mode and run this script again."
        fi
    else
        info "Gotowe. Secure Boot jest włączony." "Done. Secure Boot is enabled."
    fi

    if [[ "$SCRIPT_LANG" == "pl" ]]; then
        echo "  Sprawdzenie po starcie: sudo sbctl status && bootctl"
        echo "  Hooki automatycznego podpisywania: $POSTINST_HOOK"
        echo "  Odzyskiwanie: wyłącz Secure Boot w UEFI."
    else
        echo "  Check after boot: sudo sbctl status && bootctl"
        echo "  Auto-signing hook: $POSTINST_HOOK"
        echo "  Recovery: disable Secure Boot in UEFI."
    fi
    echo

    if [[ $IS_SECURE_BOOT -eq 0 && $NO_FIRMWARE_SETUP -eq 0 ]]; then
        REBOOT_TO_FIRMWARE=1
        if ask_yes_no "Czy chcesz teraz zrestartować system do ustawień UEFI? [T/N]: " \
                      "Do you want to reboot into UEFI firmware settings now? [Y/N]: "; then
            DO_REBOOT=1
        fi
    else
        REBOOT_TO_FIRMWARE=0
        if ask_yes_no "Czy chcesz teraz zrestartować system? [T/N]: " \
                      "Do you want to restart the system now? [Y/N]: "; then
            DO_REBOOT=1
        fi
    fi
    exit 0
}

build_eac_lsm_arg() {
    local cur="" list=""
    if [[ -r /sys/kernel/security/lsm ]]; then
        cur="$(tr -d '[:space:]' < /sys/kernel/security/lsm)"
    fi
    if [[ -n "$cur" ]] && grep -qE '(^|,)lockdown(,|$)' <<< "$cur" && grep -qE '(^|,)bpf(,|$)' <<< "$cur"; then
        return 0
    fi
    if [[ -n "$cur" ]]; then
        list="$cur"
        if ! grep -qE '(^|,)lockdown(,|$)' <<< "$list"; then
            list="lockdown,$list"
        fi
        if ! grep -qE '(^|,)bpf(,|$)' <<< "$list"; then
            list="$list,bpf"
        fi
    else
        list="landlock,lockdown,yama,integrity,apparmor,bpf"
    fi
    echo "lsm=$list"
}

run_eac_flow() {
    local tpm_ver="" krel="" kcfg="" lsm_arg="" opt
    local -a pkgs=(mokutil efibootmgr)
    local is_s76_kernel=0

    krel="$(uname -r)"

    warn "UWAGA: Pop!_OS nie wspiera oficjalnie Easy Anti-Cheat Linux v2." \
         "WARNING: Pop!_OS does not officially support Easy Anti-Cheat Linux v2."
    warn "Domyślne jądro System76 (linux-image-*-76*-generic) nie jest podpisane kluczem zaufanym przez Epic, a własne klucze sbctl/MOK są przez EAC odrzucane." \
         "The default System76 kernel (linux-image-*-76*-generic) is not signed by an Epic-trusted key, and custom sbctl/MOK keys are rejected by EAC."
    warn "Ten tryb wykona audyt sprzętu (TPM 2.0, IOMMU, jądro, MOK) i doda parametry EAC do kernelstub - do pełnego działania EAC potrzebujesz oficjalnie podpisanego jądra i bootloadera z listy zaufanych dystrybucji (np. Ubuntu z shim-signed / Fedora / CachyOS)." \
         "This mode audits hardware (TPM 2.0, IOMMU, kernel, MOK) and adds EAC parameters to kernelstub - for EAC to actually pass attestation you need an officially signed kernel and bootloader from a trusted distro (e.g. Ubuntu with shim-signed / Fedora / CachyOS)."
    echo

    if ! ask_yes_no "Czy mimo to chcesz kontynuować audyt i konfigurację parametrów EAC w kernelstub? [T/N]: " \
                    "Do you still want to continue with the audit and kernelstub EAC parameter setup? [Y/N]: "; then
        info "Przerwano. Możesz uruchomić ponownie skrypt z --no-eac dla samego Secure Boot." \
             "Aborted. You can re-run this script with --no-eac for Secure Boot only."
        exit 0
    fi

    if [[ -r /sys/class/tpm/tpm0/tpm_version_major ]]; then
        tpm_ver=$(cat /sys/class/tpm/tpm0/tpm_version_major 2>/dev/null || true)
    fi
    if [[ "$tpm_ver" != "2" && ! -e /dev/tpmrm0 ]]; then
        die "Brak TPM 2.0 - Easy Anti-Cheat Linux v2 wymaga włączonego TPM 2.0 (AMD fTPM / Intel PTT) w UEFI." \
            "TPM 2.0 not found - Easy Anti-Cheat Linux v2 requires TPM 2.0 (AMD fTPM / Intel PTT) enabled in UEFI."
    fi

    if [[ ! -e /sys/firmware/acpi/tables/DMAR && ! -e /sys/firmware/acpi/tables/IVRS ]] \
        && ! compgen -G "/sys/kernel/iommu_groups/*" >/dev/null 2>&1; then
        die "Brak aktywnego IOMMU - Easy Anti-Cheat Linux v2 wymaga włączonego IOMMU (AMD-Vi / Intel VT-d) w UEFI." \
            "Active IOMMU not found - Easy Anti-Cheat Linux v2 requires IOMMU (AMD-Vi / Intel VT-d) enabled in UEFI."
    fi

    pkg_available tpm2-tools && pkgs+=(tpm2-tools)
    pkg_available sbsigntool && pkgs+=(sbsigntool)
    info "Instalacja narzędzi diagnostycznych (${pkgs[*]})..." "Installing diagnostic tools (${pkgs[*]})..."
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y "${pkgs[@]}"

    if [[ "$krel" == *"-76"* ]]; then
        is_s76_kernel=1
        warn "Wykryto niepodpisane jądro System76: $krel - Epic EAC Linux v2 odrzuci to jądro!" \
             "Unsigned System76 kernel detected: $krel - Epic EAC Linux v2 will reject this kernel!"
    fi

    kcfg="/boot/config-$krel"
    if [[ -r "$kcfg" ]]; then
        if ! grep -qx 'CONFIG_BPF_LSM=y' "$kcfg"; then
            warn "Jądro $krel nie ma CONFIG_BPF_LSM=y." "Kernel $krel lacks CONFIG_BPF_LSM=y."
        fi
        if ! grep -qx 'CONFIG_SECURITY_LOCKDOWN_LSM=y' "$kcfg"; then
            warn "Jądro $krel nie ma CONFIG_SECURITY_LOCKDOWN_LSM=y." "Kernel $krel lacks CONFIG_SECURITY_LOCKDOWN_LSM=y."
        fi
    fi

    if command -v sbverify >/dev/null 2>&1; then
        local esp_kern
        esp_kern=$(sudo find "$ESP/EFI" -mindepth 2 -maxdepth 2 -type f -iname 'vmlinuz.efi' ! -ipath '*Recovery*' 2>/dev/null | head -n1 || true)
        if [[ -n "$esp_kern" ]]; then
            if ! sudo sbverify --list "$esp_kern" 2>/dev/null | grep -q '^signature'; then
                warn "Obraz jądra na ESP ($esp_kern) nie posiada żadnego podpisu UEFI." \
                     "Kernel image on ESP ($esp_kern) has no UEFI signature."
            else
                info "Podpisy wykryte na $esp_kern:" "Signatures found on $esp_kern:"
                sudo sbverify --list "$esp_kern" 2>/dev/null | grep -E 'signature|subject|issuer' || true
            fi
        fi
    fi

    if command -v dkms >/dev/null 2>&1 && [[ -n "$(dkms status 2>/dev/null || true)" ]]; then
        warn "Wykryto moduły DKMS (np. NVIDIA / System76) - dodanie module.sig_enforce=1 zablokuje niepodpisane moduły DKMS (ryzyko braku obrazu po restarcie)." \
             "DKMS modules detected (e.g. NVIDIA / System76) - adding module.sig_enforce=1 will block unsigned DKMS modules (risk of black screen after reboot)."
    fi

    command -v kernelstub >/dev/null 2>&1 || die "Brak polecenia kernelstub." "kernelstub command not found."

    if [[ $is_s76_kernel -eq 1 ]]; then
        if ! ask_yes_no "Wykryto jądro System76 ($krel) - czy na pewno dodać parametry EAC (w tym module.sig_enforce=1) do kernelstub? [T/N]: " \
                        "System76 kernel ($krel) detected - are you sure you want to add EAC parameters (including module.sig_enforce=1) to kernelstub? [Y/N]: "; then
            info "Pominięto modyfikację kernelstub." "Skipped kernelstub modification."
            exit 0
        fi
    fi

    if grep -q 'GenuineIntel' /proc/cpuinfo 2>/dev/null; then
        EAC_OPTS+=("intel_iommu=on")
    fi
    lsm_arg="$(build_eac_lsm_arg)"
    if [[ -n "$lsm_arg" ]]; then
        EAC_OPTS+=("$lsm_arg")
    fi

    info "Dodawanie parametrów EAC do kernelstub (${EAC_OPTS[*]})..." \
         "Adding EAC parameters to kernelstub (${EAC_OPTS[*]})..."
    for opt in "${EAC_OPTS[@]}"; do
        sudo kernelstub -a "$opt"
    done

    echo
    info "Aktualna konfiguracja kernelstub:" "Current kernelstub configuration:"
    sudo kernelstub -p || true
    echo
    info "Stan Secure Boot:" "Secure Boot status:"
    mokutil --sb-state 2>/dev/null || true
    echo

    if [[ "$SCRIPT_LANG" == "pl" ]]; then
        echo "  Cofnięcie parametrów EAC: $0 --remove-eac"
        echo "  Sprawdzenie po starcie: cat /sys/kernel/security/lockdown /sys/kernel/security/lsm"
    else
        echo "  Revert EAC parameters: $0 --remove-eac"
        echo "  Check after boot: cat /sys/kernel/security/lockdown /sys/kernel/security/lsm"
    fi
    echo

    if ask_yes_no "Czy chcesz teraz zrestartować system? [T/N]: " \
                  "Do you want to restart the system now? [Y/N]: "; then
        DO_REBOOT=1
    fi
    exit 0
}

if [[ $WITH_EAC -eq 1 ]]; then
    run_eac_flow
else
    run_secureboot_only_flow
fi
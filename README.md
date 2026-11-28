# 🚀 Pop!_OS Post-Install Setup Script

A comprehensive, automated Bash post-installation script for **Pop!_OS** (supporting both GNOME and COSMIC desktop editions). It goes well beyond desktop theming: it tunes APT and its deb822/list repositories, detects your GPU and installs the matching drivers (with priority for `system76-driver-nvidia`), safely removes unwanted default desktop apps while protecting core Pop!_OS and COSMIC packages, installs a large set of system/multimedia/gaming packages plus user-scoped Flatpak apps, adds external repositories (Google Chrome, Brave, Telegram, Faugus Launcher) and directly-downloaded packages (Discord, OpenCode Desktop, `lsfg-vk`), configures the firewall, KVM/QEMU/libvirt virtualization, Cloudflare DNS, `kernelstub`/`systemd-boot` (with GRUB fallback), and sets up a Zsh environment with Oh My Zsh and Powerlevel10k.

The script auto-detects the system language (Polish/English) from the `LANG`/`LC_ALL`/`LC_MESSAGES` locale and prints all status messages accordingly.

---

## 🚀 Script Features

- **Temporary Passwordless Sudo & Package Lock Handling**: Requests the admin password once at the start, configures a temporary `NOPASSWD` rule (via `/etc/sudoers.d/` with keepalive, or a `polkit`/`run0` rule on systems without `visudo`), masks `packagekit`, and waits for any active `apt`/`dpkg`/`pop-upgrade` locks. All temporary rules and masks are automatically restored at the end — including on failure, via an `EXIT` trap.
- **GPU Detection & Driver Setup**: Detects NVIDIA/AMD/Intel GPUs (and hybrid setups) via `lspci`. On NVIDIA systems, preserves any preinstalled Pop!_OS NVIDIA driver branch (or installs `system76-driver-nvidia`, with a fallback to `nvidia-driver-*-open`) and installs matching 32-bit/64-bit Vulkan, VAAPI, and compute libraries (`libnvidia-gl-<branch>:i386`, `libnvidia-compute-<branch>`, `nvidia-vaapi-driver`). On AMD/Intel, installs full 64-bit and 32-bit Mesa/Vulkan/VAAPI/OpenCL stacks. Adds the appropriate kernel modules (`nvidia`, `nvidia_modeset`, `nvidia_uvm`, `nvidia_drm`, `amdgpu`, `i915`) to `/etc/initramfs-tools/modules` and rebuilds the initramfs.
- **Safe Bloatware Removal**: Uninstalls a predefined list of unwanted default GNOME/KDE/COSMIC apps (e.g. `geary`, `evolution`, `epiphany-browser`, `gnome-maps`, `gnome-weather`, `gnome-calendar`, `gnome-clocks`, `gnome-contacts`, `gnome-music`, `totem`, `rhythmbox`, `cosmic-player`, `transmission-gtk`/`qt`, KDE PIM/Akonadi/KMail/Konqueror, and more), while marking metapackage (`pop-desktop`, `pop-cosmic`, `cosmic-desktop`) dependencies as manual and explicitly guarding core Pop!_OS/COSMIC packages (`pop-session`, `pop-default-settings`, `cosmic-*`, `system76-power`, `kernelstub`). Cleans up leftover config/cache/data directories in `~/.config`, `~/.cache`, and `~/.local/share`, and disables KWallet if Plasma is detected.
- **APT & Repository Tuning**: Enables the `i386` architecture, disables the `cdrom` entry in `sources.list`, ensures `universe` and `multiverse` are enabled without duplicating Pop!_OS deb822 `.sources` entries, and runs a full system upgrade (`apt-get full-upgrade`).
- **External Repositories**: Adds the official repositories and GPG keys for Google Chrome and Brave with safe cleanup on retrieval errors.
- **Package Installation**: Installs a comprehensive `SYSTEM_PKGS` set covering browsers, dev tools (`build-essential`, `git`, `gcc`, `g++`, `clang`, `llvm`, `cmake`, `meson`, `ninja-build`...), office/multimedia apps (LibreOffice, GIMP, Krita, Kdenlive, Audacity, Mixxx, HandBrake, qBittorrent, VLC, QMMP...), gaming tools (`gamemode`, `mangohud`, `vulkan-tools`, `vkd3d-compiler`, `winetricks`, `wine`/`wine64`), 32-bit audio/gaming libraries (with automatic `libpipewire-0.3-0t64:i386` / `libpipewire-0.3-0:i386` detection), GStreamer/FFmpeg codecs, system utilities (`btrfs-progs`, `exfatprogs`, `ntfs-3g`, `os-prober`, `timeshift`, `flatpak`, `7zip`, `rsync`, `inxi`, `fastfetch`...), Qt6/QML6 modules, and Zsh with `zsh-syntax-highlighting`/`zsh-autosuggestions`. Installs `zram-tools` only if Pop!_OS's built-in ZRAM is not already present.
- **Extra PPAs, `.deb` Packages & `lsfg-vk`**: Adds PPAs for Telegram (`atareao/telegram`) and Faugus Launcher (`faugus/faugus-launcher`) with automatic Launchpad codename fallback; downloads and installs `.deb` packages for Discord and OpenCode Desktop (from GitHub Releases); and fetches/installs the latest `lsfg-vk` build from `builds.lsfg-vk.dev` into `~/.local` with symlinks in `/usr/local/bin`.
- **CDEmu**: Installs `cdemu-client`, `cdemu-daemon`, and `vhba-dkms`, updates kernel module dependencies (`depmod -a`), then disables/masks `cdemu-daemon` and hides its autostart entries.
- **Flatpak (User Scope)**: Adds Flathub in `--user` mode (matching Pop!_OS's default Pop!_Shop / COSMIC Store configuration) and installs Flatseal and Gear Lever.
- **DNS Configuration**: Sets Cloudflare Security DNS (`1.1.1.2`/`1.0.0.2` + IPv6) as the global NetworkManager DNS and applies it to the currently active network connection.
- **Virtualization (KVM/QEMU/libvirt)**: Installs `virt-manager`, `qemu-system`, `qemu-utils`, `libvirt-daemon-system`, and `libvirt-clients`, imports default `virt-manager` GUI preferences via `dconf load`, enables `libvirtd`/`virtqemud`, defines/starts/autostarts the default NAT network (automatically switching to `192.168.150.0/24` if `192.168.122.0/24` is already in use), and adds the current user to `libvirt`, `libvirt-qemu`, and `kvm`.
- **Firewall & Bluetooth**: Configures UFW (`DEFAULT_FORWARD_POLICY="ACCEPT"`, denies incoming traffic by default, allows outgoing, allows `virbr0`/libvirt subnet traffic and the detected SSH port if active/installed), enables `bluetooth`, and disables Bluetooth USB autosuspend (`/etc/modprobe.d/btusb.conf`).
- **Bootloader & System Tuning**: Adds `mitigations=off`, `split_lock_detect=off` (and `nvidia_drm.modeset=1` on NVIDIA) and sets boot timeout to `0` via **`kernelstub`** and `/boot/efi/loader/loader.conf` (`systemd-boot` on UEFI Pop!_OS), with an automatic fallback to **GRUB** (`/etc/default/grub` + `update-grub`) for Legacy BIOS setups. Enables `fstrim.timer`, sets `DefaultTimeoutStopSec=3s`, disables `NetworkManager-wait-online.service`, and vacuums the systemd journal to 2 days.
- **Shell Setup**: If `zsh` is available, sets it as the default shell, installs Oh My Zsh (unattended) and the Powerlevel10k theme, and updates `~/.zshrc` (theme, `git sudo systemd debian` plugins, locale exports, and syntax-highlighting/autosuggestions sourcing).
- **Dotfiles & Maintenance Script Copy**: Copies an optional `.update.sh` maintenance script plus `.local`/`.config` directories from the script folder into the user's home directory.
- **Progress Bar & Logging**: Displays a live progress bar across 4 phases / 12 steps, sized to fit the terminal width. On error, warning, or failed package installation, a detailed log is saved to `~/install_error_<timestamp>.log`.
- **Optional Reboot Prompt**: Asks **"Do you want to restart the system now? [Y/N]"** at the end instead of forcing a silent reboot.

---

## 🔍 Module Details

### 1. Permissions & Preparation
Verifies the script is **not** run as root, requests the password once, configures a temporary `NOPASSWD` rule (sudoers or polkit/`run0`), masks `packagekit`, waits for APT/`pop-upgrade` locks, copies optional dotfiles (`.update.sh`, `.local/`, `.config/`), and initializes error logging and the progress bar.

### 2. Repositories, System Update & GPU Detection
Enables `i386` and ensures `universe`/`multiverse` are active without duplicating deb822 sources, disables `cdrom`, runs `apt-get update && apt-get full-upgrade`, detects the GPU vendor(s) via `lspci`, adds Google Chrome and Brave repositories/keys, and configures Cloudflare DNS in NetworkManager.

### 3. Bloatware Removal & Package Installation
Protects core Pop!_OS/COSMIC packages and metapackage dependencies, purges unwanted default desktop apps and cleans up their home-directory leftovers, installs GPU drivers (`system76-driver-nvidia` / Mesa / Vulkan / VAAPI) and all system, multimedia, codec, gaming, and 32-bit packages, configures `--user` Flathub apps, installs PPAs (Telegram, Faugus Launcher), `.deb` packages (Discord, OpenCode Desktop), and `lsfg-vk`, and disables CDEmu autostart.

### 4. Bootloader, Initramfs & System Optimization
Restores `packagekit`, applies kernel boot parameters and `timeout 0` via `kernelstub`/`systemd-boot` (or GRUB on BIOS systems), adds GPU kernel modules to `/etc/initramfs-tools/modules` and updates initramfs, enables `fstrim.timer` and Bluetooth (disabling USB autosuspend), tunes systemd timeouts, and vacuums journal logs.

### 5. Virtualization, Firewall & Shell
Sets up the KVM/QEMU/libvirt stack and default NAT network (with subnet conflict detection), imports `virt-manager` preferences via `dconf`, configures and enables UFW, adds the user to virtualization groups, configures Zsh + Oh My Zsh + Powerlevel10k, cleans up temporary privileges, and prompts to reboot.

---

## 🚀 How to Run

1. Clone the repository to your disk
   ```bash
   git clone https://github.com/syscore88/popos-config.git
   ```

2. Navigate to the folder
   ```bash
   cd popos-config
   ```

3. Make the script executable
   ```bash
   chmod +x install.sh
   ```

4. Run the script
   > ⚠️ **IMPORTANT:** Run the script as a **regular user** (NOT as root/sudo). The script will ask for the administrator password at the start to configure temporary elevated privileges.
   ```bash
   ./install.sh
   ```

---

### ☕ Support the Project

If you find this tool helpful and it saved you some time, consider buying me a coffee to support further development! 

[![Buy Me A Coffee](https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png)](https://buymeacoffee.com/bartekszczecinski)

---

If you find this project useful, leave a star! ⭐

---

## ⚠️ Requirements & Notes

- A base **Pop!_OS** installation (GNOME or COSMIC edition) with an internet connection — packages are installed from Pop!_OS/Ubuntu repositories, PPAs, Flathub, and directly from GitHub/vendor sites (Discord, OpenCode Desktop, `lsfg-vk`).
- `sudo` access for the current user.
- Optional files `.update.sh`, `.local/`, and `.config/`, placed alongside `install.sh`, are automatically detected and copied.
- The script **installs a large number of packages** (development tools, multimedia, gaming, and a full KVM/QEMU virtualization stack) — review `TO_REMOVE`, `SYSTEM_PKGS`, and the PPA/`.deb` sections before running if you want a lighter setup.
- Failed individual packages are recorded and reported at the end without aborting the entire setup — on any warning or failure, check the generated `~/install_error_<timestamp>.log` file for details.
- Bootloader tuning automatically detects UEFI Pop!_OS (`kernelstub` + `/boot/efi/loader/loader.conf`) and falls back to GRUB (`/etc/default/grub`) on Legacy BIOS installations.
#!/usr/bin/env bash
# =============================================================================
#  debian-setup.sh — one-shot setup for a fresh Debian 13 (Trixie) install
#
#  Usage:   chmod +x debian-setup.sh && ./debian-setup.sh
#  Run as your normal user (NOT root). The script uses sudo where needed.
#  Safe to re-run: steps that are already done are skipped.
#  Log:     ~/debian-setup.log
# =============================================================================

set -Eeo pipefail

# ----------------------------------------------------------------------------
# Config — edit these lists to add/remove software
# ----------------------------------------------------------------------------
APT_PACKAGES=(
  flatpak thunderbird curl wget git htop tree unzip zip ripgrep fd-find
  ca-certificates gnupg dirmngr python3 python3-pip python3-venv
  inkscape gimp micro vlc
)

FLATPAKS=(
  com.bitwarden.desktop
)
# Sublime Text + Sublime Merge are installed from Sublime HQ's official apt repo (step 1b):
# the Flathub package (com.sublimetext.three) is end-of-life.

# Fonts — every .zip in the "fonts" folder next to this script is installed to
# /usr/local/share/fonts/<zip name>/ (e.g. fonts/JetBrainsMono.zip ->
# /usr/local/share/fonts/JetBrainsMono/). Files already there are skipped.
FONT_DIR="/usr/local/share/fonts"

GIT_DEFAULT_NAME="Milton"
BRAVE_KEY_FPR="D16166072CACDF2C9429CBF11BF41E37D039F691"
LOG_FILE="$HOME/debian-setup.log"

# ----------------------------------------------------------------------------
# Helpers
# ----------------------------------------------------------------------------
c_blue=$'\e[1;34m'; c_green=$'\e[1;32m'; c_yellow=$'\e[1;33m'; c_red=$'\e[1;31m'; c_off=$'\e[0m'
step() { printf '\n%s==> %s%s\n' "$c_blue" "$*" "$c_off"; }
ok()   { printf '%s  ✓ %s%s\n' "$c_green" "$*" "$c_off"; }
skip() { printf '%s  • %s (already done, skipping)%s\n' "$c_yellow" "$*" "$c_off"; }
die()  { printf '%s  ✗ %s%s\n' "$c_red" "$*" "$c_off" >&2; exit 1; }
ask()  { local reply; read -rp "$1" reply </dev/tty; printf '%s' "$reply"; }

trap 'die "Failed at line $LINENO: $BASH_COMMAND  (see $LOG_FILE)"' ERR

# ----------------------------------------------------------------------------
# Pre-flight checks
# ----------------------------------------------------------------------------
[[ $EUID -eq 0 ]] && die "Run this as your normal user, not root (it will use sudo when needed)."
command -v sudo >/dev/null || die "sudo is not installed. As root run: apt install sudo && usermod -aG sudo $USER  — then log out and back in."

# Log everything (stdout + stderr) to file as well as the screen
exec > >(tee -a "$LOG_FILE") 2>&1
echo "===== debian-setup started $(date) ====="

. /etc/os-release
if [[ "${VERSION_CODENAME:-}" != "trixie" ]]; then
  printf '%sWarning: this script targets Debian 13 (trixie); detected "%s".%s\n' "$c_yellow" "${VERSION_CODENAME:-unknown}" "$c_off"
  [[ "$(ask 'Continue anyway? [y/N] ')" =~ ^[Yy]$ ]] || exit 1
fi

# Ask for sudo once up front and keep it alive while the script runs
sudo -v
while true; do sudo -n true; sleep 50; kill -0 "$$" 2>/dev/null || exit; done 2>/dev/null &

# ----------------------------------------------------------------------------
# Collect input up front so the rest runs unattended
# ----------------------------------------------------------------------------
step "Git identity"
cur_name="$(git config --global user.name 2>/dev/null || true)"
cur_email="$(git config --global user.email 2>/dev/null || true)"
GIT_NAME="$(ask "  Name  [${cur_name:-$GIT_DEFAULT_NAME}]: ")"
GIT_NAME="${GIT_NAME:-${cur_name:-$GIT_DEFAULT_NAME}}"
GIT_EMAIL=""
while [[ -z "$GIT_EMAIL" ]]; do
  GIT_EMAIL="$(ask "  Email [${cur_email:-required}]: ")"
  GIT_EMAIL="${GIT_EMAIL:-$cur_email}"
  [[ -z "$GIT_EMAIL" ]] && echo "  An email is required for git commits."
done
echo "  Thanks — the rest runs without prompts. Go grab a coffee ☕"

# ----------------------------------------------------------------------------
# 1. System upgrade + apt packages
# ----------------------------------------------------------------------------
export DEBIAN_FRONTEND=noninteractive

step "Updating and upgrading the system"
sudo -E apt-get update
sudo -E apt-get -y full-upgrade
ok "System up to date"

step "Installing apt packages"
sudo -E apt-get install -y "${APT_PACKAGES[@]}"
ok "apt packages installed"

step "Installing Sublime Text + Sublime Merge (official apt repo)"
SUBLIME_PKGS=(sublime-text sublime-merge)
missing=()
for p in "${SUBLIME_PKGS[@]}"; do
  if dpkg -s "$p" &>/dev/null; then skip "$p"; else missing+=("$p"); fi
done
if (( ${#missing[@]} > 0 )); then
  if [[ ! -f /etc/apt/sources.list.d/sublime-text.sources ]]; then
    sudo install -d -m 0755 /etc/apt/keyrings
    curl -fsSL https://download.sublimetext.com/sublimehq-pub.gpg | sudo tee /etc/apt/keyrings/sublimehq-pub.asc >/dev/null
    printf 'Types: deb\nURIs: https://download.sublimetext.com/\nSuites: apt/stable/\nSigned-By: /etc/apt/keyrings/sublimehq-pub.asc\n' \
      | sudo tee /etc/apt/sources.list.d/sublime-text.sources >/dev/null
    ok "Sublime HQ apt repo added"
  fi
  sudo -E apt-get update
  sudo -E apt-get install -y "${missing[@]}"
  ok "Installed: ${missing[*]}"
fi

# ----------------------------------------------------------------------------
# 2. Flatpak + Flathub
# ----------------------------------------------------------------------------
step "Setting up Flathub and installing Flatpaks"
sudo flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
for app in "${FLATPAKS[@]}"; do
  if flatpak info "$app" &>/dev/null; then
    skip "$app"
  else
    sudo flatpak install -y --noninteractive flathub "$app"
    ok "$app"
  fi
done

# ----------------------------------------------------------------------------
# 3. Git config
# ----------------------------------------------------------------------------
step "Configuring git"
git config --global user.name  "$GIT_NAME"
git config --global user.email "$GIT_EMAIL"
git config --global init.defaultBranch master
git config --global pull.rebase true
git config --global core.editor "micro"
git config --global alias.st status
git config --global alias.co checkout
git config --global alias.cm commit
ok "git configured for $GIT_NAME <$GIT_EMAIL>"

# ----------------------------------------------------------------------------
# 4. nvm + Node.js LTS
# ----------------------------------------------------------------------------
step "Installing nvm and Node.js LTS"
export NVM_DIR="$HOME/.nvm"
if [[ -s "$NVM_DIR/nvm.sh" ]]; then
  skip "nvm"
else
  curl -fsSL https://raw.githubusercontent.com/nvm-sh/nvm/master/install.sh | bash
  ok "nvm"
fi
# shellcheck disable=SC1091
. "$NVM_DIR/nvm.sh"
nvm install --lts
nvm alias default 'lts/*'
ok "Node $(node --version) set as default"

# ----------------------------------------------------------------------------
# 5. pnpm
# ----------------------------------------------------------------------------
step "Installing pnpm"
if [[ -x "$HOME/.local/share/pnpm/bin/pnpm" || -x "$HOME/.local/share/pnpm/pnpm" ]] || command -v pnpm &>/dev/null; then
  skip "pnpm"
else
  curl -fsSL https://get.pnpm.io/install.sh | SHELL=/bin/bash sh -
  ok "pnpm"
fi

# ----------------------------------------------------------------------------
# 6. Brave (verify signature, then install)
# ----------------------------------------------------------------------------
step "Installing Brave"
if command -v brave-origin &>/dev/null; then   # FLAVOR=origin installs "brave-origin"
  skip "Brave"
else
  tmp="$(mktemp -d)"
  export GNUPGHOME="$tmp/gnupg"; mkdir -m 700 "$GNUPGHOME"   # throwaway keyring
  curl -fsSL -o "$tmp/install.sh"     https://dl.brave.com/install.sh
  curl -fsSL -o "$tmp/install.sh.asc" https://dl.brave.com/install.sh.asc
  gpg --keyserver hkps://keys.openpgp.org --recv-keys "$BRAVE_KEY_FPR"
  if gpg --verify "$tmp/install.sh.asc" "$tmp/install.sh"; then
    ok "Brave installer signature verified"
    FLAVOR=origin sh "$tmp/install.sh"
    ok "Brave"
  else
    die "Brave installer signature did NOT verify — aborting Brave install."
  fi
  unset GNUPGHOME
  rm -rf "$tmp"
fi

# ----------------------------------------------------------------------------
# 7. Nerd Fonts
# ----------------------------------------------------------------------------
step "Installing Nerd Fonts"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_FONTS="$SCRIPT_DIR/fonts"
fonts_changed=0
shopt -s nullglob nocaseglob
font_zips=("$SRC_FONTS"/*.zip)
shopt -u nullglob nocaseglob
if (( ${#font_zips[@]} == 0 )); then
  printf '%s  • No .zip files found in %s — skipping fonts%s\n' "$c_yellow" "$SRC_FONTS" "$c_off"
fi
for zip in "${font_zips[@]}"; do
  font="$(basename "${zip%.*}")"          # JetBrainsMono.zip -> JetBrainsMono
  dest_dir="$FONT_DIR/$font"

  ftmp="$(mktemp -d)"
  unzip -q -o "$zip" -d "$ftmp/$font"

  # Copy only font files that aren't already there
  sudo install -d -m 0755 "$dest_dir"
  added=0; existing=0
  while IFS= read -r -d '' f; do
    target="$dest_dir/$(basename "$f")"
    if [[ -e "$target" ]]; then
      existing=$((existing + 1))
    else
      sudo install -m 0644 "$f" "$target"
      added=$((added + 1))
    fi
  done < <(find "$ftmp/$font" -type f \( -iname '*.ttf' -o -iname '*.otf' \) -print0)
  rm -rf "$ftmp"

  if (( added > 0 )); then
    fonts_changed=1
    ok "$font: $added file(s) added, $existing already present"
  else
    skip "$font ($existing file(s) already present)"
  fi
done
if (( fonts_changed )); then
  sudo fc-cache -f "$FONT_DIR" >/dev/null
  ok "Font cache refreshed"
fi

# ----------------------------------------------------------------------------
# 8. Starship prompt
# ----------------------------------------------------------------------------
step "Installing Starship"
if command -v starship &>/dev/null; then
  skip "Starship"
else
  curl -sS https://starship.rs/install.sh | sh -s -- -y   # -y = no confirmation prompt
  ok "Starship $(starship --version | head -n1)"
fi

STAR_MARK="# >>> debian-setup: starship >>>"
if grep -qE 'starship init bash' "$HOME/.bashrc" 2>/dev/null; then   # catches manual additions too
  skip "Starship init in ~/.bashrc"
else
  {
    echo ""
    echo "$STAR_MARK"
    echo 'command -v starship >/dev/null && eval "$(starship init bash)"'
    echo "# <<< debian-setup: starship <<<"
  } >> "$HOME/.bashrc"
  ok "Starship enabled in ~/.bashrc"
fi

# ----------------------------------------------------------------------------
# 9. Extras
# ----------------------------------------------------------------------------
step "Extras"
# 'fd' command (Debian ships it as 'fdfind')
mkdir -p "$HOME/.local/bin"
if [[ -e "$HOME/.local/bin/fd" ]]; then
  skip "fd symlink"
else
  ln -s "$(command -v fdfind)" "$HOME/.local/bin/fd"
  ok "fd → fdfind"
fi

# micro as default editor everywhere
MARK="# >>> debian-setup: editor >>>"
if grep -qF "$MARK" "$HOME/.bashrc" 2>/dev/null; then
  skip "EDITOR=micro"
else
  {
    echo ""
    echo "$MARK"
    echo 'export EDITOR=micro'
    echo 'export VISUAL=micro'
    echo '[[ ":$PATH:" == *":$HOME/.local/bin:"* ]] || export PATH="$HOME/.local/bin:$PATH"'
    echo "# <<< debian-setup: editor <<<"
  } >> "$HOME/.bashrc"
  ok "EDITOR=micro (and ~/.local/bin on PATH) added to ~/.bashrc"
fi

# ----------------------------------------------------------------------------
# Done
# ----------------------------------------------------------------------------
sudo -E apt-get -y autoremove
echo "===== debian-setup finished $(date) ====="
printf '\n%s🎉 All done!%s Log saved to %s\n' "$c_green" "$c_off" "$LOG_FILE"
echo "Open a new terminal (or run: source ~/.bashrc) to pick up nvm, pnpm and PATH changes."

if [[ "$(ask 'Reboot now? [y/N] ')" =~ ^[Yy]$ ]]; then
  sudo reboot
fi

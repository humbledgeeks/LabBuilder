#!/usr/bin/env bash
# Sets up a new RHEL / Rocky / Alma 9 VM as a complete LabBuilder host:
#
#   1. LabBuilder      this repo: Python 3.12 venv, Ansible, collections, OS packages (make install),
#                      then your vCenter, ESXi and NetApp details in vars/main.yml (make configure)
#   2. Guacamole       browser remote desktop for the labs, rootless Podman, port 8085
#   3. vLab Portal     self-service web portal for the labs, rootless Podman, port 8090. It offers to
#                      take its settings and logins from vars/main.yml, so you enter them once.
#
# Run it from the LabBuilder folder, as the account that will own all three (not root):
#   ./setup.sh
#
# It uses sudo to install packages, to let your services keep running after you log out, and to
# open the two ports in firewalld. Safe to re-run: it keeps settings and skips what is already done.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VENV="$HOME/venvs/ansible"
PORTAL_DIR="$HOME/vlab-portal"
PORTAL_REPO="https://github.com/humbledgeeks/vlab-portal.git"
PORTAL_BRANCH="${PORTAL_BRANCH:-main}"
GUAC_PORT=8085
PORTAL_PORT=8090

step() { printf '\n==> %s\n' "$1"; }
info() { printf '    %s\n' "$1"; }
die()  { printf 'ERROR: %s\n' "$1" >&2; exit 1; }

# ------------------------------------------------------------------------------- checks
step 'Checking this VM'
[[ $EUID -ne 0 ]] || die 'Run this as a normal user with sudo rights, not root (the portal and Guacamole run as rootless containers).'
command -v dnf >/dev/null 2>&1 || die 'This script is for RHEL, Rocky or Alma 9. On other systems follow the README: make install, then the vLab Portal README.'
[[ "$ROOT" != *[[:space:]]* ]] || die "Put LabBuilder in a path without spaces (now: $ROOT)."
info "LabBuilder folder : $ROOT"
info "Runs as           : $USER"

# ------------------------------------------------------------------------- sudo: packages
step 'Installing OS packages (asks for your sudo password)'
sudo dnf install -y git make nano podman python3.12 python3.12-pip
if [[ "$(loginctl show-user "$USER" -p Linger --value 2>/dev/null)" != yes ]]; then
  sudo loginctl enable-linger "$USER"
  info 'Your services now keep running after you log out, and start at boot.'
fi
if systemctl is-active -q firewalld; then
  sudo firewall-cmd -q --permanent --add-port="$GUAC_PORT/tcp" --add-port="$PORTAL_PORT/tcp"
  sudo firewall-cmd -q --reload
  info "Ports $GUAC_PORT (Guacamole) and $PORTAL_PORT (portal) are open in firewalld."
fi

# --------------------------------------------------------------------------- LabBuilder
step 'Setting up LabBuilder (Ansible in a Python venv)'
[[ -x "$VENV/bin/python" ]] || python3.12 -m venv "$VENV"
# shellcheck disable=SC1091
source "$VENV/bin/activate"
pip install -q --upgrade pip
pip install -q ansible-core
if ! grep -qF "$VENV/bin/activate" "$HOME/.bashrc" 2>/dev/null; then
  # shellcheck disable=SC2016
  printf '\n# Ansible control venv (LabBuilder)\n[ -z "$VIRTUAL_ENV" ] && source "%s/bin/activate"\n' "$VENV" >> "$HOME/.bashrc"
  info "New shells activate the venv by themselves (added to ~/.bashrc)."
fi
info 'Running "make install". At "BECOME password" type your sudo password again.'
# make install leaves out the password prompt while sudo still remembers the one typed above, and
# Ansible's own sudo calls can't use that memory. Forget it, so the prompt always comes.
sudo -k
make -C "$ROOT" install

# ------------------------------------------------------------------- LabBuilder settings
step "LabBuilder's settings (vars/main.yml)"
VARS="$ROOT/vars/main.yml"
if [[ -f "$VARS" ]]; then
  info 'Already there; the portal installer will offer to use it.'
else
  info 'LabBuilder keeps your vCenter, ESXi and NetApp details in vars/main.yml.'
  info 'Fill it in now and the portal takes its settings from it, so you enter them once.'
  read -r -p '    Open it in the editor now? (y/n) [y]: ' a
  if [[ "${a:-y}" == [Yy]* ]]; then
    ( umask 077; cp "$ROOT/vars/main.yml.example" "$VARS" )
    make -C "$ROOT" configure
  fi
fi

# ---------------------------------------------------------------------------- Guacamole
[[ -d "$PORTAL_DIR/.git" ]] || git clone -q -b "$PORTAL_BRANCH" "$PORTAL_REPO" "$PORTAL_DIR"
[[ -x "$PORTAL_DIR/install.sh" ]] || die "$PORTAL_DIR has no install.sh. The Linux installer may not be on branch '$PORTAL_BRANCH' yet: remove that folder and run  PORTAL_BRANCH=linux-container ./setup.sh"

step 'Installing Guacamole (remote desktop)'
if systemctl --user is-active -q guacamole-web.service; then
  info 'Already running; left as it is.'
else
  "$PORTAL_DIR/guacamole/install-guacamole.sh" "$GUAC_PORT"
fi

# ------------------------------------------------------------------------------- portal
step 'Installing vLab Portal'
LB_ARGS=()
if [[ -f "$VARS" ]] && grep -q -- '--labbuilder-vars' "$PORTAL_DIR/install.sh"; then LB_ARGS=(--labbuilder-vars "$VARS"); fi
"$PORTAL_DIR/install.sh" --port "$PORTAL_PORT" "${LB_ARGS[@]}"

if [[ ! -f "$VARS" ]]; then
  ( umask 077; cp "$ROOT/vars/main.yml.example" "$VARS" )
  NEW_VARS=1
fi

IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
cat <<EOF2

============================================================
 LabBuilder host is set up.

   vLab Portal : http://${IP:-<this-host>}:$PORTAL_PORT
   Guacamole   : http://${IP:-<this-host>}:$GUAC_PORT/guacamole   (used by the portal's Connect button)
   LabBuilder  : $ROOT

 The firewall ports are already open; ignore any "open the port" note above.
EOF2
if [[ "${NEW_VARS:-}" == 1 ]]; then
  cat <<EOF2

 One step is left before you build a lab: LabBuilder's own settings.
 vars/main.yml is a copy of the example. Fill in your vCenter, ESXi and NetApp values:

   cd $ROOT && make configure
EOF2
fi
cat <<EOF2

 Then open a new shell (or: source $VENV/bin/activate) and build a lab:

   make prep lab_test && make build lab_test
============================================================
EOF2

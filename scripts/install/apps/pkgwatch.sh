#!/bin/bash
. "$HOME/Dotfiles/scripts/lib/common.sh"
. "$FUNCTIONS_DIR/pkgwatch/pkgwatch.sh"   # pw_enable

# Menu guard: systemctl

configure_pkgwatch_steps=(
  "Tools (checkupdates, pactree, notify-send, gdbus)|_pkgwatch_tools"
  "Check after login and every 6 h (pkgwatch.timer)|_pkgwatch_timer|systemctl"
  "Check again after package syncs, installs and upgrades (pkgwatch.path)|_pkgwatch_path|systemctl"
  "Ask to watch packages installed by hand|_pkgwatch_ask|systemctl|optional"
)

# About: Update checks for the packages in scripts/functions/pkgwatch/watch.txt and their dependencies, with a notification.
configure_pkgwatch() {
  print_styled_message "Configuring pkgwatch"
  run_substeps "${configure_pkgwatch_steps[@]}"
}

# About: pacman-contrib (checkupdates, pactree) on Arch, notify-send and gdbus on both.
_pkgwatch_tools() {
  local -a pkgs=()
  if is_arch; then
    command -v checkupdates &>/dev/null || pkgs+=(pacman-contrib)
    command -v notify-send &>/dev/null || pkgs+=(libnotify)
    command -v gdbus &>/dev/null || pkgs+=(glib2)
  else
    command -v notify-send &>/dev/null || pkgs+=(libnotify-bin)
    command -v gdbus &>/dev/null || pkgs+=(libglib2.0-bin)
  fi
  [ ${#pkgs[@]} -eq 0 ] && { print_success_message "pkgwatch tools are there"; return 0; }
  execute_command "Install ${pkgs[*]}" "pkg_install ${pkgs[*]}"
}

# About: Links the units into ~/.config/systemd/user and enables the timer.
_pkgwatch_timer() {
  execute_command "Enable pkgwatch.timer" ". $FUNCTIONS_DIR/pkgwatch/pkgwatch.sh && pw_enable timer"
}

# About: A check whenever the package database changes (pacman/yay -Sy, apt update, installs, upgrades), with no root hook.
_pkgwatch_path() {
  execute_command "Enable pkgwatch.path" ". $FUNCTIONS_DIR/pkgwatch/pkgwatch.sh && pw_enable path"
}

# About: A notification after installing a package by hand, offering to add it to watch.txt.
_pkgwatch_ask() {
  execute_command "Turn on asking about new packages" ". $FUNCTIONS_DIR/pkgwatch/pkgwatch.sh && pw_enable ask"
}

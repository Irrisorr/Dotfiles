#!/bin/bash
. "$HOME/Dotfiles/scripts/lib/common.sh"
. "$FUNCTIONS_DIR/pkg.sh"

# Same commands on both distros — pkg_sync / pkg_upgrade pick yay, pacman or apt
# (and flatpak) from lib/distro.sh.
update_system() {
  pkg_sync
}

upgrade_system() {
  pkg_upgrade -i
}

# Submenu opened from the asd menu. A menu entry whose function calls menu()
# again becomes a nested menu with its own back button — see lib/helpers.sh.
package_commands() {
  local -a entries=("Update — sync package lists|update_system" "Upgrade — install all updates|upgrade_system")
  local e
  for e in "${PKG_COMMANDS[@]}"; do
    entries+=("$(printf '%-10s %s' "${e%%|*}" "${e##*|}")|pkg_ask ${e%%|*}")
  done
  menu "⬅️ Back" "${entries[@]}"
}

# Dispatcher: run the named function when executed directly (fish wrappers pass
# the function name, e.g. `bash system_packages.sh update_system`).
[ "${BASH_SOURCE[0]}" = "$0" ] && "$@"

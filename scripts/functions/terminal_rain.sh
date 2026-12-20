#!/bin/bash
. "$HOME/Dotfiles/scripts/lib/common.sh"

# Rain animation
terminal_rain() {
  terminal-rain "$@"
}

# asd submenu
rain_commands() {
  menu "⬅️ Back" \
    "In this terminal|terminal_rain" \
    "In a small floating window|terminal_rain_float"
}

[ "${BASH_SOURCE[0]}" = "$0" ] && terminal_rain "$@"

#!/bin/bash
#
# The `asd` menu: every shell helper in one universal menu (lib/helpers.sh).
#
# Add an alias: write scripts/functions/<name>.sh defining its function, then
# source it below and add a "Label|func[|guard]" line to the menu call.

. "$HOME/Dotfiles/scripts/lib/common.sh"

# Define every helper function. Recurse so a script that needs its own folder
# (e.g. functions/sync/) just works — only *.sh is sourced, anything else (JSON,
# assets) is ignored. Skip this file itself, since it lives here too.
while IFS= read -r f; do
  [ "$(basename "$f")" = "alias_menu.sh" ] && continue
  . "$f"
done < <(find "$FUNCTIONS_DIR" -type f -name '*.sh')

menu "🚪 Exit" \
  "Environment variables (env, JAVA_HOME)|env_commands" \
  "Rain animation|rain_commands|terminal-rain" \
  "Nvim launch|nvim_launch|nvim" \
  "Sync to Dotfiles|sync_main" \
  "Symlink (lnk)|lnk" \
  "Desktop entries (desk)|desk" \
  "Copy listed files somewhere (copyto)|copyto|rsync" \
  "Package manager|package_commands" \
  "Package updates (pkgwatch)|pkgwatch" \
  "Image tools (gowall)|gowall_commands|gowall" \
  "Default apps|default_apps|fzf" \
  "Fonts|fonts|fzf" \
  "Spotify (spicetify)|spice|spicetify" \
  "Wi-Fi (802.11ax fix, connection test)|wifi"

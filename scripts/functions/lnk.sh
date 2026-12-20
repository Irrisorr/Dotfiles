#!/bin/bash
#
# lnk — symlinks. Arguments go in ln -s order:
#   lnk [-y] <original> <link>   original (parent): the real file / folder
#                                link (child): the new path that points at it
#   lnk dot <file> [dest]        move a file into Dotfiles, leave a link behind
#   lnk rm <link>                remove a link, offer to bring its .bak back
#   lnk ls [dir]                 links in a folder, ✗ = target missing
#   lnk broken [dir]             pick broken links (recursive) and delete them
#   lnk                          ask for both paths
#
# Whatever sits at the link path is moved to <link>.bak first; at the end you
# are asked whether to delete that backup (-y: delete without asking). A link
# path ending in / means "inside this folder", named after the original.

. "$HOME/Dotfiles/scripts/lib/common.sh"

_lnk_show() { local p=$1; [[ $p == "$HOME"* ]] && p="~${p#"$HOME"}"; printf '%s' "$p"; }

# Absolute, without resolving symlinks on the way (a link to a link stays one).
_lnk_abs() { realpath -s -m -- "$1"; }

_lnk_trash() {
  if command -v gio &>/dev/null && gio trash -- "$1" 2>/dev/null; then echo ":: Moved to trash: $(_lnk_show "$1")"
  else rm -rf -- "$1" && echo ":: Deleted: $(_lnk_show "$1")"; fi
}

_lnk_confirm() {
  if $HAS_GUM; then gum confirm --default=false "$1" </dev/tty
  else local a; read -rp "$1 (y/N): " a; [[ $a == [yY]* ]]; fi
}

# _lnk_make <original> <link> [yes] — yes deletes a backup without asking.
_lnk_make() {
  local orig link yes=$3 backup=""
  orig=$(_lnk_abs "$1")
  link=$2
  [[ $link == */ ]] && link="$link$(basename "$orig")"
  link=$(_lnk_abs "$link")

  printf '  \e[90moriginal (parent):\e[0m %s\n  \e[90mlink     (child): \e[0m %s\n' "$(_lnk_show "$orig")" "$(_lnk_show "$link")"

  [ -e "$orig" ] || [ -L "$orig" ] || { print_error_message "The original does not exist: $(_lnk_show "$orig")"; return 1; }
  [ "$orig" = "$link" ] && { print_error_message "The original and the link are the same path"; return 1; }
  if [ -L "$link" ] && [ "$(readlink -- "$link")" = "$orig" ]; then
    echo ":: Already linked"
    return 0
  fi
  # Moving the link path aside would take the original with it. The link
  # itself is not resolved: an old link there is just replaced.
  local link_real
  link_real="$(realpath -m -- "$(dirname -- "$link")")/$(basename -- "$link")"
  if [ ! -L "$link" ] && [[ $(realpath -m -- "$orig")/ == "$link_real"/* ]]; then
    print_error_message "The original is inside the link path — that would move it away"
    return 1
  fi

  if [ -L "$link" ]; then
    echo ":: Replacing the old link (→ $(_lnk_show "$(readlink -- "$link")"))"
    rm -- "$link" || return 2
  elif [ -e "$link" ]; then
    backup="$link.bak"
    [ -e "$backup" ] || [ -L "$backup" ] && backup="$link.bak.$(date +%Y%m%d-%H%M%S)"
    mv -- "$link" "$backup" || return 2
    echo ":: $(_lnk_show "$link") existed → moved to $(_lnk_show "$backup")"
  fi

  mkdir -p -- "$(dirname -- "$link")" && ln -s -- "$orig" "$link" || return 2
  print_success_message "$(_lnk_show "$link") → $(_lnk_show "$orig")"

  [ -n "$backup" ] || return 0
  if [ "$yes" = yes ] || _lnk_confirm "Delete the backup $(_lnk_show "$backup")?"; then
    _lnk_trash "$backup"
  else
    echo ":: Backup kept: $(_lnk_show "$backup")"
  fi
}

# Where `lnk dot` suggests putting a file: ~/.config/x → Dotfiles/x, else by name.
_lnk_dot_default() {
  local f=$1
  case $f in
    "$CONFIG_DIR"/*) printf '%s/%s' "$DOTFILES_DIR" "${f#"$CONFIG_DIR"/}" ;;
    *) printf '%s/%s' "$DOTFILES_DIR" "$(basename "$f")" ;;
  esac
}

lnk_dot() {
  [ -n "$1" ] || { print_error_message "lnk dot <file> [dest]"; return 1; }
  local src dest
  src=$(_lnk_abs "$1")
  [ -L "$src" ] && { print_error_message "$(_lnk_show "$src") is already a link (→ $(_lnk_show "$(readlink -- "$src")"))"; return 1; }
  [ -e "$src" ] || { print_error_message "No such file: $(_lnk_show "$src")"; return 1; }
  [[ $src/ == "$DOTFILES_DIR"/* ]] && { print_error_message "Already inside Dotfiles"; return 1; }

  dest=${2:-$(_lnk_dot_default "$src")}
  if [ -z "$2" ] && $HAS_GUM; then
    dest=$(gum input --header "Where in Dotfiles" --value "$dest" --width 80 </dev/tty) || return 1
  fi
  dest=$(_lnk_abs "${dest/#\~/$HOME}")
  [ -e "$dest" ] || [ -L "$dest" ] && { print_error_message "$(_lnk_show "$dest") already exists"; return 1; }

  mkdir -p -- "$(dirname -- "$dest")" && mv -- "$src" "$dest" || return 2
  echo ":: Moved $(_lnk_show "$src") → $(_lnk_show "$dest")"
  _lnk_make "$dest" "$src" || return
  echo ":: Not added to git or to the installer — do that yourself if it should stay"
}

lnk_rm() {
  local link
  [ -n "$1" ] || { print_error_message "lnk rm <link>"; return 1; }
  link=$(_lnk_abs "$1")
  [ -L "$link" ] || { print_error_message "$(_lnk_show "$link") is not a link — left alone"; return 1; }
  rm -- "$link" && echo ":: Removed link $(_lnk_show "$link")"
  if [ -e "$link.bak" ] && _lnk_confirm "Bring back $(_lnk_show "$link.bak")?"; then
    mv -- "$link.bak" "$link" && echo ":: Restored $(_lnk_show "$link")"
  fi
}

lnk_ls() {
  local dir=${1:-.} l t
  while IFS= read -r -d '' l; do
    t=$(readlink -- "$l")
    if [ -e "$l" ]; then printf '  %-28s → %s\n' "$(basename "$l")" "$(_lnk_show "$t")"
    else printf '\e[31m✗\e[0m %-28s → %s \e[90m(missing)\e[0m\n' "$(basename "$l")" "$(_lnk_show "$t")"; fi
  done < <(find "$dir" -mindepth 1 -maxdepth 1 -type l -print0 | sort -z)
}

lnk_broken() {
  local dir=${1:-.} l
  local -a found=() picked=()
  while IFS= read -r -d '' l; do found+=("$l"); done < <(find "$dir" -xtype l -print0 2>/dev/null | sort -z)
  [ ${#found[@]} -gt 0 ] || { echo ":: No broken links in $(_lnk_show "$(_lnk_abs "$dir")")"; return 0; }
  if fzf_ready; then
    mapfile -t picked < <(for l in "${found[@]}"; do
      printf '%s\t%s \e[90m→ %s\e[0m\n' "$l" "$(_lnk_show "$(_lnk_abs "$l")")" "$(_lnk_show "$(readlink -- "$l")")"
    done | fzf --ansi --multi --layout=reverse --height=100% --style=full --delimiter='\t' --with-nth=2 \
      --list-label=" Broken links — Tab ticks, Enter deletes the ticked (or current) " | cut -f1)
  else
    mapfile -t picked < <(gum choose --no-limit --header "Broken links to delete" "${found[@]}" </dev/tty)
  fi
  [ ${#picked[@]} -gt 0 ] || return 0
  for l in "${picked[@]}"; do rm -- "$l" && echo ":: Removed $(_lnk_show "$(_lnk_abs "$l")")"; done
}

lnk_ask() {
  local orig link
  require_gum "lnk" || return 1
  echo "1. Original (parent) — the real file or folder the link points at"
  orig=$(gum file --all --directory --file --header "Original (parent): Enter picks, → opens a folder" "$PWD" </dev/tty) || return 1
  echo "   $(_lnk_show "$orig")"
  link=$(gum input --header "2. Link (child) — the new path (ending in / = inside that folder)" \
    --placeholder "~/.local/bin/$(basename "$orig")" --width 80 </dev/tty) || return 1
  [ -n "$link" ] || return 1
  _lnk_make "$orig" "${link/#\~/$HOME}"
}

lnk_help() {
  cat <<'EOF'
lnk [-y] <original> <link>   original (parent) = the real file / folder
                             link (child)      = the new path pointing at it
                             existing link path → <link>.bak, asks to delete it (-y: just delete)
                             link ending in /  → inside that folder, named after the original
lnk dot <file> [dest]        move into Dotfiles (~/.config/x → ~/Dotfiles/x), link left behind
lnk rm <link>                remove a link, offer to bring <link>.bak back
lnk ls [dir]                 links in a folder (✗ = target missing)
lnk broken [dir]             broken links under a folder: pick, delete
lnk                          ask for both paths
EOF
}

lnk() {
  case $1 in
    "") lnk_ask ;;
    help | -h | --help) lnk_help ;;
    dot | rm | ls | broken) local c=$1; shift; "lnk_$c" "$@" ;;
    -y) [ $# -eq 3 ] || { lnk_help; return 1; }; _lnk_make "$2" "$3" yes ;;
    *) [ $# -eq 2 ] || { lnk_help; return 1; }; _lnk_make "$1" "$2" ;;
  esac
}

[ "${BASH_SOURCE[0]}" = "$0" ] && lnk "$@"

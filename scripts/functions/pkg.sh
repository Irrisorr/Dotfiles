#!/bin/bash
#
# pkg <command> [args] — everyday package-manager commands, the same names on
# Arch (pacman / yay) and Debian/Ubuntu (apt / dpkg). `pkg` alone opens a menu,
# `pkg help` lists the commands. update / upgrade stay in system_packages.sh.
#
# Commands that change the system run the package manager's own prompt (or a
# gum confirm when it has none), so nothing is removed without a yes.

. "$HOME/Dotfiles/scripts/lib/common.sh"

# name|args|description — the menu, `pkg help` and fish/completions/pkg.fish.
PKG_COMMANDS=(
  "q|<word>|search installed packages"
  "s|<word>|search the repos (and the AUR)"
  "i|[name...]|install; without a name pick from every package"
  "r|[name...]|remove with the dependencies nothing else needs; without a name pick"
  "info|<name>|version, size, repo, description"
  "files|<name>|files of a package"
  "owner|<file|command>|which installed package owns a file"
  "provides|<file>|which package (installed or not) has a file"
  "why|<name>|what depends on it, why it is installed"
  "deps|<name>|dependency tree"
  "orphans||dependencies nothing needs anymore; remove them"
  "clean||package cache: keep 2 versions, drop removed packages"
  "explicit||packages installed by hand (and from the AUR)"
  "recent|[N]|last N installs / upgrades / removals (30)"
  "history|<name>|when a package was installed, upgraded, removed"
  "big|[N]|largest installed packages (20)"
  "pacnew||config files the upgrade left beside yours (.pacnew / .dpkg-dist)"
  "check|[name]|missing or changed files of packages"
  "unlock||after a crashed update: stale lock / half-configured packages"
  "mirrors||rank the mirrors"
  "downgrade|<name>|install an older version"
  "fp|list|unused|search <word>|flatpak apps"
)


_pkg_need() {
  [ -n "$2" ] && return 0
  print_error_message "pkg $1: $3 needed"
  return 1
}

_pkg_installed() {
  if is_arch; then pacman -Qq "$1" &>/dev/null
  else dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q 'ok installed'; fi
}

_pkg_aur() { is_arch && _arch_uses_yay; }

# _pkg_pick <label> <preview cmd with {1}> [--multi] — lines from stdin,
# "name<TAB>display"; prints the picked names.
_pkg_pick() {
  local label=$1 preview=$2 multi=$3
  if fzf_ready; then
    fzf --ansi ${multi:+--multi} --layout=reverse --height=100% --style=full \
      --delimiter='\t' --with-nth=2 --list-label=" $label " \
      --prompt='/ ' --pointer='▶' --gutter=' ' \
      --footer="$(fzf_keys Tab tick Enter "${multi:+ticked or }current" Esc quit "Ctrl-/" preview)" \
      --bind='ctrl-/:toggle-preview' --preview="$preview" | cut -f1
  else
    cut -f1 | gum filter ${multi:+--no-limit} --placeholder "$label"
  fi
}


pkg_q() {
  _pkg_need q "$1" "a word" || return 1
  if is_arch; then pacman -Q | grep -i --color=auto -- "$1"
  else dpkg-query -W -f='${Package} ${Version}\n' | grep -i --color=auto -- "$1"; fi
}

pkg_s() {
  _pkg_need s "$1" "a word" || return 1
  if _pkg_aur; then yay -Ss -- "$@"
  elif is_arch; then pacman -Ss -- "$@"
  else apt search -- "$@" 2>/dev/null; fi
}

pkg_i() {
  local -a names=("$@")
  if [ ${#names[@]} -eq 0 ]; then
    if is_arch; then
      mapfile -t names < <( { _pkg_aur && LC_ALL=C yay -Sl || LC_ALL=C pacman -Sl; } 2>/dev/null |
        awk '{
          rest = $0; sub(/^[^ ]+ [^ ]+ /, "", rest); sub(/unknown-version ?/, "", rest)
          sub(/\[installed[^]]*\]/, "\033[32m&\033[0m", rest)
          printf "%s\t%s/\033[1m%s\033[0m %s\n", $2, $1, $2, rest
        }' |
        _pkg_pick "Install" "$(_pkg_aur && echo yay || echo pacman) -Si {1}" --multi)
    else
      mapfile -t names < <(apt-cache pkgnames | sort | awk '{ print $1 "\t" $1 }' |
        _pkg_pick "Install" "apt-cache show {1} | sed -n '1,/^$/p'" --multi)
    fi
    [ ${#names[@]} -gt 0 ] || return 0
  fi
  if _pkg_aur; then yay -S "${names[@]}"
  elif is_arch; then sudo pacman -S "${names[@]}"
  else sudo apt install "${names[@]}"; fi
}

pkg_r() {
  local -a names=("$@")
  if [ ${#names[@]} -eq 0 ]; then
    if is_arch; then
      mapfile -t names < <(pacman -Qe | awk '{ print $1 "\t" $1 " \033[90m" $2 "\033[0m" }' |
        _pkg_pick "Remove (installed by hand)" "pacman -Qi {1}" --multi)
    else
      mapfile -t names < <(apt-mark showmanual | awk '{ print $1 "\t" $1 }' |
        _pkg_pick "Remove (installed by hand)" "apt show {1} 2>/dev/null" --multi)
    fi
    [ ${#names[@]} -gt 0 ] || return 0
  fi
  if is_arch; then sudo pacman -Rns "${names[@]}"
  else sudo apt purge "${names[@]}" && sudo apt autoremove --purge; fi
}

pkg_info() {
  _pkg_need info "$1" "a package name" || return 1
  if is_arch; then
    pacman -Qi "$1" 2>/dev/null || { _pkg_aur && yay -Si "$1" || pacman -Si "$1"; }
  else apt show "$1" 2>/dev/null; fi
}

pkg_files() {
  _pkg_need files "$1" "a package name" || return 1
  if is_arch; then
    _pkg_installed "$1" && { pacman -Ql "$1"; return; }
    _pkg_files_db && pacman -Fl "$1"
  else
    _pkg_installed "$1" && { dpkg -L "$1"; return; }
    _pkg_apt_file && apt-file list "$1"
  fi
}

pkg_owner() {
  _pkg_need owner "$1" "a file or command" || return 1
  local f=$1
  # A bare name is a command first: "fish" here is also the repo's fish/ dir.
  [[ $f != */* ]] && command -v "$f" &>/dev/null && [ -e "$(command -v "$f")" ] && f=$(command -v "$f")
  if is_arch; then pacman -Qo "$f"
  else dpkg -S "$(readlink -f "$f")"; fi
}

# The files db pacman -F reads is not synced by -Sy; offers to sync it once.
_pkg_files_db() {
  compgen -G "/var/lib/pacman/sync/*.files" >/dev/null && return 0
  confirm_action "download the package file lists (sudo pacman -Fy)" && sudo pacman -Fy
}

_pkg_apt_file() {
  command -v apt-file &>/dev/null && return 0
  confirm_action "install apt-file (searches files of packages not installed)" &&
    sudo apt install -y apt-file && sudo apt-file update
}

pkg_provides() {
  _pkg_need provides "$1" "a file name or path" || return 1
  if is_arch; then _pkg_files_db && pacman -F -- "$1"
  else _pkg_apt_file && apt-file search -- "$1"; fi
}

pkg_why() {
  _pkg_need why "$1" "a package name" || return 1
  _pkg_installed "$1" || { print_error_message "$1 is not installed"; return 1; }
  if is_arch; then
    LC_ALL=C pacman -Qi "$1" | grep -E '^(Install Reason|Required By|Optional For)'
    echo
    pactree -r "$1"
  else
    if apt-mark showmanual | grep -qxF "$1"; then echo "Installed by hand"
    else echo "Installed as a dependency"; fi
    echo
    apt-cache rdepends --installed "$1"
  fi
}

pkg_deps() {
  _pkg_need deps "$1" "a package name" || return 1
  if is_arch; then
    if _pkg_installed "$1"; then pactree "$1"; else pactree -s "$1"; fi
  else apt-cache depends "$1"; fi
}

pkg_orphans() {
  if is_arch; then
    local -a orphans=()
    mapfile -t orphans < <(pacman -Qdtq)
    [ ${#orphans[@]} -gt 0 ] || { echo ":: No orphans"; return 0; }
    sudo pacman -Rns "${orphans[@]}"
  else
    sudo apt autoremove --purge
  fi
}

pkg_clean() {
  if is_arch; then
    echo ":: Old versions (2 newest kept):"
    paccache -dk2
    echo ":: Packages no longer installed:"
    paccache -duk0
    confirm_action "delete them from the pacman cache" && sudo paccache -rk2 && sudo paccache -ruk0
    if _pkg_aur && [ -d "${XDG_CACHE_HOME:-$HOME/.cache}/yay" ]; then
      echo ":: yay's AUR build cache: $(du -sh "${XDG_CACHE_HOME:-$HOME/.cache}/yay" | cut -f1)"
      confirm_action "clean the AUR build cache (yay -Sca)" && yay -Sca
    fi
  else
    sudo apt autoclean
    du -sh /var/cache/apt/archives 2>/dev/null
    confirm_action "empty the apt cache (apt clean)" && sudo apt clean
  fi
}

pkg_explicit() {
  if is_arch; then
    printf '\e[1mInstalled by hand: %s\e[0m\n' "$(pacman -Qeq | wc -l)"
    pacman -Qe
    local aur
    aur=$(pacman -Qm)
    [ -n "$aur" ] && { printf '\n\e[1mNot from the repos (AUR, local): %s\e[0m\n' "$(wc -l <<<"$aur")"; echo "$aur"; }
  else
    printf '\e[1mInstalled by hand: %s\e[0m\n' "$(apt-mark showmanual | wc -l)"
    apt-mark showmanual
  fi
}

pkg_recent() {
  local n=${1:-30}
  if is_arch; then
    grep -E '\[ALPM\] (installed|upgraded|downgraded|removed) ' /var/log/pacman.log | tail -n "$n" |
      sed -E 's/^\[([0-9-]+)T([0-9:]+)[^]]*\] \[ALPM\] /\1 \2  /'
  else
    zcat -f /var/log/dpkg.log* 2>/dev/null | grep -E ' (install|upgrade|remove|purge) ' | sort | tail -n "$n"
  fi
}

pkg_history() {
  _pkg_need history "$1" "a package name" || return 1
  if is_arch; then
    grep -E "\[ALPM\] (installed|upgraded|downgraded|removed|reinstalled) $1 \(" /var/log/pacman.log |
      sed -E 's/^\[([0-9-]+)T([0-9:]+)[^]]*\] \[ALPM\] /\1 \2  /'
  else
    zcat -f /var/log/dpkg.log* 2>/dev/null | grep -E " (install|upgrade|remove|purge) $1(:[a-z0-9]+)? " | sort
  fi
}

pkg_big() {
  local n=${1:-20}
  if is_arch; then
    LC_ALL=C pacman -Qi | awk '
      /^Name/ { name = $3 }
      /^Installed Size/ {
        m = $5 == "KiB" ? 1024 : $5 == "MiB" ? 1048576 : $5 == "GiB" ? 1073741824 : 1
        printf "%d\t%s %s\t%s\n", $4 * m, $4, $5, name
      }' | sort -rn | head -n "$n" | cut -f2- | column -t -s $'\t'
  else
    dpkg-query -W -f='${Installed-Size}\t${Package}\n' | sort -rn | head -n "$n" |
      awk -F'\t' '{ printf "%8.1f MiB  %s\n", $1 / 1024, $2 }'
  fi
}

pkg_pacnew() {
  if is_arch; then
    local list
    list=$(pacdiff -o 2>/dev/null)
    [ -n "$list" ] || { echo ":: No .pacnew / .pacsave files"; return 0; }
    echo "$list"
    command -v nvim &>/dev/null && export DIFFPROG="nvim -d"
    confirm_action "go through them with pacdiff (merge, keep or remove each)" && sudo -E pacdiff
  else
    local list
    list=$(sudo find /etc \( -name '*.dpkg-dist' -o -name '*.dpkg-old' -o -name '*.dpkg-new' -o -name '*.ucf-dist' \) 2>/dev/null)
    [ -n "$list" ] || { echo ":: No .dpkg-dist / .dpkg-old files"; return 0; }
    echo "$list"
    echo ":: Compare each with the file without the suffix (nvim -d), then delete the one you don't keep"
  fi
}

pkg_check() {
  if is_arch; then
    # -Qkk also lists every package with "0 altered files"; only the rest matter.
    LC_ALL=C pacman -Qkk ${1:+"$1"} 2>&1 | grep -vE ', 0 altered files$' || echo ":: No missing or changed files"
  else
    sudo dpkg --audit
    if command -v debsums &>/dev/null; then debsums -s ${1:+"$1"}
    else echo ":: Changed files need debsums: sudo apt install debsums"; fi
  fi
}

pkg_unlock() {
  if is_arch; then
    local lock=/var/lib/pacman/db.lck
    [ -e "$lock" ] || { echo ":: Not locked"; return 0; }
    if pgrep -x 'pacman|yay|paru|pamac' >/dev/null; then
      print_error_message "A package manager is running: $(pgrep -xa 'pacman|yay|paru|pamac' | head -1)"
      return 1
    fi
    confirm_action "remove the stale lock $lock" && sudo rm "$lock"
  else
    if pgrep -x 'apt|apt-get|dpkg|aptitude|unattended-upgr' >/dev/null; then
      print_error_message "A package manager is running: $(pgrep -xa 'apt|apt-get|dpkg|aptitude|unattended-upgr' | head -1)"
      return 1
    fi
    sudo dpkg --configure -a && sudo apt-get install -f
  fi
}

pkg_mirrors() {
  if command -v cachyos-rate-mirrors &>/dev/null; then sudo cachyos-rate-mirrors
  elif command -v reflector &>/dev/null; then
    sudo reflector --latest 20 --protocol https --sort rate --save /etc/pacman.d/mirrorlist
  elif is_arch; then print_error_message "No mirror ranker: $(pkg_install_hint reflector)"
  else echo ":: apt has no mirror ranking; change the mirror in Software & Updates"; fi
}

pkg_downgrade() {
  _pkg_need downgrade "$1" "a package name" || return 1
  local pick
  if is_arch; then
    local re="^$(printf '%s' "$1" | sed 's/[][\.*^$+?(){}|]/\\&/g')-[^-]+-[^-]+-[^-]+\.pkg\.tar\.(zst|xz)$"
    pick=$(find /var/cache/pacman/pkg "${XDG_CACHE_HOME:-$HOME/.cache}/yay/$1" -maxdepth 1 -type f 2>/dev/null |
      while IFS= read -r f; do [[ $(basename "$f") =~ $re ]] && printf '%s\t%s\n' "$f" "$(basename "$f")"; done |
      sort -t$'\t' -k2 -rV | _pkg_pick "Version of $1 (installed: $(pacman -Q "$1" 2>/dev/null | cut -d' ' -f2))" "echo {1}")
    [ -n "$pick" ] || { echo ":: Nothing picked (only versions still in the cache are offered)"; return 0; }
    sudo pacman -U "$pick" &&
      echo ":: The next upgrade brings it back up; to hold it add $1 to IgnorePkg in /etc/pacman.conf"
  else
    pick=$(apt-cache madison "$1" | awk -F'|' '{ gsub(/ /, "", $2); print $2 "\t" $2 "  " $3 }' |
      _pkg_pick "Version of $1" "echo {1}")
    [ -n "$pick" ] || return 0
    sudo apt install --allow-downgrades "$1=$pick" &&
      echo ":: To hold it: sudo apt-mark hold $1"
  fi
}

pkg_fp() {
  command -v flatpak &>/dev/null || { print_error_message "flatpak is not installed"; return 1; }
  case $1 in
    "" | list) flatpak list --app --columns=application,version,origin,size ;;
    unused) flatpak uninstall --unused ;;
    search) _pkg_need "fp search" "$2" "a word" && flatpak search "$2" ;;
    *) print_error_message "pkg fp: list | unused | search <word>"; return 1 ;;
  esac
}


pkg_help() {
  local e name args desc
  echo "pkg <command> [args]    (pkg alone: menu)"
  for e in "${PKG_COMMANDS[@]}"; do
    name=${e%%|*} desc=${e##*|} args=${e#*|} args=${args%|*}
    printf '  \e[1m%-10s\e[0m %-24s \e[90m%s\e[0m\n' "$name" "$args" "$desc"
  done
}

# Menu: pick a command, type its argument if it takes one.
pkg_menu() {
  local -a labels=()
  local e name args desc pick arg
  for e in "${PKG_COMMANDS[@]}"; do
    name=${e%%|*} desc=${e##*|} args=${e#*|} args=${args%|*}
    labels+=("$(printf '%-10s %s' "$name" "$desc")")
  done
  pick=$(gum choose --header "pkg — package commands" "${labels[@]}" "🚪 Exit" </dev/tty) || return 0
  name=${pick%% *}
  for e in "${PKG_COMMANDS[@]}"; do [ "${e%%|*}" = "$name" ] && args=${e#*|} args=${args%|*}; done
  [ "$name" = "🚪" ] || [ -z "$name" ] && return 0
  if [[ $args == "<"* || $args == "["* || $name == fp ]]; then
    arg=$(gum input --header "pkg $name $args" --placeholder "${args//[<>\[\]]/}" </dev/tty) || return 0
    # shellcheck disable=SC2086 # several names may be typed
    pkg_main "$name" $arg
  else
    pkg_main "$name"
  fi
}

pkg_main() {
  is_arch || is_debian || { _unsupported_distro; return 1; }
  local cmd=$1
  shift 2>/dev/null
  case $cmd in
    "") pkg_menu ;;
    help | -h | --help) pkg_help ;;
    *)
      if declare -F "pkg_$cmd" >/dev/null && [[ " $(printf '%s ' "${PKG_COMMANDS[@]%%|*}") " == *" $cmd "* ]]; then
        "pkg_$cmd" "$@"
      else
        print_error_message "pkg: unknown command '$cmd'"
        pkg_help
        return 1
      fi
      ;;
  esac
}

[ "${BASH_SOURCE[0]}" = "$0" ] && pkg_main "$@"

#!/bin/bash
#
# copyto — copies the paths in copy.txt (next to this file, kept out of git)
# to a destination you give each time: a USB stick, any folder, user@host:dir.
#
#   copyto [dest]            copy (no dest: pick a drive, a recent one or type it)
#   copyto restore <from>    the other way: from <from> back to the original paths
#   copyto edit              open copy.txt
#
# copy.txt, one path per line (see copy.example.txt):
#   ~/Projects/app   -node_modules -.git -*.log   => app
#   path, then -<pattern> excludes (rsync patterns, relative to that folder;
#   /x = only at its top), then optionally => the name at the destination.
#   Without => a path keeps its place under ~ (~/a/b → <dest>/a/b; /etc/x →
#   <dest>/etc/x). A path with spaces goes in "quotes".
#   exclude: <pattern>...   excludes for every line
#
# rsync copies only what changed. FAT/exFAT/NTFS get no permissions or
# symlinks (a link is copied as the file it points to).

. "$HOME/Dotfiles/scripts/lib/common.sh"

CT_DIR="$FUNCTIONS_DIR/copyto"
CT_LIST="$CT_DIR/copy.txt"
CT_STATE="${XDG_STATE_HOME:-$HOME/.local/state}/copyto"
CT_RECENT="$CT_STATE/recent"


ct_list_init() {
  [ -e "$CT_LIST" ] || cp "$CT_DIR/copy.example.txt" "$CT_LIST"
}

# Fills CT_SRC / CT_REL / CT_EXCL (newline-separated patterns) / CT_ALL_EXCL.
ct_parse() {
  local line path rest name tok
  local -a toks
  CT_SRC=() CT_REL=() CT_EXCL=() CT_ALL_EXCL=()
  ct_list_init || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    line=$(sed -E 's/(^|[[:space:]])#.*//; s/^[[:space:]]+//; s/[[:space:]]+$//' <<<"$line")
    [ -n "$line" ] || continue
    if [[ $line == exclude:* ]]; then
      read -ra toks <<<"${line#exclude:}"
      CT_ALL_EXCL+=("${toks[@]}")
      continue
    fi
    if [[ $line == \"* ]]; then
      path=${line#\"}; path=${path%%\"*}; rest=${line#\"*\"}
    else
      path=${line%%[[:space:]]*}; rest=${line#"$path"}
    fi
    name=""
    if [[ $rest == *"=>"* ]]; then
      name=$(sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' <<<"${rest#*=>}")
      rest=${rest%%=>*}
    fi
    path=${path/#\~/$HOME}
    path=${path%/}
    local excl=""
    read -ra toks <<<"$rest"
    for tok in "${toks[@]}"; do
      [[ $tok == -?* ]] || { print_error_message "copy.txt: '$tok' (after $path) is not an -exclude"; return 1; }
      excl+="${tok#-}"$'\n'
    done
    CT_SRC+=("$path")
    if [ -n "$name" ]; then CT_REL+=("$name")
    elif [[ $path == "$HOME"/* ]]; then CT_REL+=("${path#"$HOME"/}")
    else CT_REL+=("${path#/}"); fi
    CT_EXCL+=("$excl")
  done <"$CT_LIST"
  [ ${#CT_SRC[@]} -gt 0 ] || { print_error_message "copy.txt has no paths: copyto edit"; return 1; }
}

_ct_show() { local p=$1; [[ $p == "$HOME"* ]] && p="~${p#"$HOME"}"; printf '%s' "$p"; }

_ct_remote() { [[ $1 == *:* && $1 != /* && $1 != .* && $1 != "$HOME"* ]]; }

# The filesystem a (maybe not yet existing) local path would land on.
_ct_fstype() {
  local p=$1
  while [ ! -e "$p" ] && [ "$p" != / ]; do p=$(dirname "$p"); done
  findmnt -n -o FSTYPE -T "$p"
}

# rsync options for a destination: full metadata, or the subset FAT & co keep.
_ct_opts() {
  CT_OPTS=(--mkpath --human-readable)
  if ! _ct_remote "$1" && [[ $(_ct_fstype "$1") =~ ^(vfat|exfat|msdos|fat|ntfs|ntfs3|fuseblk)$ ]]; then
    CT_OPTS+=(-rtL --no-perms --no-owner --no-group --modify-window=2)
    CT_FAT=1
  else
    CT_OPTS+=(-a)
    CT_FAT=0
  fi
}

# _ct_rsync <i> <from-root> <to-root> <extra opts...> — line i, copy or restore.
_ct_rsync() {
  local i=$1 from=$2 to=$3 src dst p
  shift 3
  local -a ex=()
  while IFS= read -r p; do [ -n "$p" ] && ex+=(--exclude="$p"); done <<<"${CT_EXCL[$i]}"
  for p in "${CT_ALL_EXCL[@]}"; do ex+=(--exclude="$p"); done
  if [ "$from" = / ]; then src=${CT_SRC[$i]}; dst="$to/${CT_REL[$i]}"
  else src="$from/${CT_REL[$i]}"; dst=${CT_SRC[$i]}; fi
  # A folder copies its contents into the target folder; a file is the target.
  if [ -d "$src" ] || { [ "$from" != / ] && [ -d "${CT_SRC[$i]}" ]; }; then src="$src/" dst="$dst/"; fi
  LC_ALL=C rsync "${CT_OPTS[@]}" "${ex[@]}" "$@" -- "$src" "$dst"
}

# Lines to copy this time; all ticked at the start. Prints indexes.
_ct_pick() {
  local i
  if fzf_ready; then
    for i in "${!CT_SRC[@]}"; do
      printf '%s\t%s \e[90m→ %s%s\e[0m\n' "$i" "$(_ct_show "${CT_SRC[$i]}")" "${CT_REL[$i]}" \
        "$( [ -n "${CT_EXCL[$i]}" ] && printf '  (without %s)' "$(paste -sd' ' <<<"${CT_EXCL[$i]%$'\n'}")")"
    done | fzf --ansi --multi --layout=reverse --height=100% --style=full --delimiter='\t' --with-nth=2 \
      --list-label=" $1 — all ticked; Tab unticks, Enter goes on " --bind='load:select-all' \
      --footer="$(fzf_keys Tab "tick / untick" Ctrl-A "all" Enter go Esc quit)" --bind='ctrl-a:toggle-all' | cut -f1
  else
    local -a labels=()
    for i in "${!CT_SRC[@]}"; do labels+=("$i. $(_ct_show "${CT_SRC[$i]}") → ${CT_REL[$i]}"); done
    gum choose --no-limit --selected='*' --header "$1" "${labels[@]}" </dev/tty | cut -d. -f1
  fi
}

# Mounted and mountable removable drives as "path<TAB>label".
_ct_drives() {
  command -v jq &>/dev/null || return 0
  lsblk -J -o PATH,TYPE,RM,HOTPLUG,FSTYPE,MOUNTPOINT,LABEL,SIZE,FSAVAIL 2>/dev/null | jq -r '
    .blockdevices[] | recurse(.children[]?) |
    select((.rm or .hotplug) and .fstype != null and .fstype != "swap") |
    if .mountpoint then "\(.mountpoint)\t\(.label // .path)  \(.fstype), \(.fsavail // "?") free of \(.size)"
    else "mount:\(.path)\tMount \(.label // .path)  \(.fstype), \(.size)" end'
}

_ct_choose_dest() {
  local -a rows=() labels=()
  local r pick i
  mapfile -t rows < <(_ct_drives; [ -f "$CT_RECENT" ] && awk '{ print $0 "\t" $0 "  (recent)" }' "$CT_RECENT")
  for r in "${rows[@]}"; do labels+=("${r#*$'\t'}"); done
  pick=$(gum choose --header "Copy to" "${labels[@]}" "Type a path…" </dev/tty) || return 1
  if [ "$pick" = "Type a path…" ]; then
    gum input --header "Destination: a folder, a mount point or user@host:dir" --width 80 </dev/tty
    return
  fi
  for i in "${!labels[@]}"; do [ "${labels[$i]}" = "$pick" ] && r=${rows[$i]%%$'\t'*}; done
  if [[ $r == mount:* ]]; then
    udisksctl mount -b "${r#mount:}" >&2 || return 1
    r=$(lsblk -no MOUNTPOINT "${r#mount:}" | head -1)
  fi
  printf '%s' "$r"
}

_ct_remember() {
  mkdir -p "$CT_STATE"
  { echo "$1"; [ -f "$CT_RECENT" ] && grep -vxF -- "$1" "$CT_RECENT"; } | head -5 >"$CT_RECENT.tmp" && mv "$CT_RECENT.tmp" "$CT_RECENT"
}

# Dry run of the picked lines: what would be copied, per line and in total.
_ct_summary() {
  local from=$1 to=$2 i out files size
  shift 2
  for i in "${CT_PICKED[@]}"; do
    out=$(_ct_rsync "$i" "$from" "$to" -n --stats "$@" 2>&1)
    files=$(awk -F': ' '/^Number of regular files transferred/ { print $2 }' <<<"$out")
    size=$(awk '/^Total transferred file size/ { print $5 }' <<<"$out")
    if [ -z "$files" ]; then
      printf '  \e[31m✗\e[0m %s: %s\n' "${CT_REL[$i]}" "$(tail -1 <<<"$out")"
    else
      printf '  %-40s %6s files  %8s\n' "${CT_REL[$i]}" "$files" "$size"
    fi
  done
}

ct_copy() {
  local dest=$1 i
  ct_parse || return 1
  [ -n "$dest" ] || { require_gum copyto || return 1; dest=$(_ct_choose_dest) || return 1; }
  [ -n "$dest" ] || return 1
  dest=${dest/#\~/$HOME}
  dest=${dest%/}
  _ct_remote "$dest" || dest=$(realpath -m -- "$dest")

  mapfile -t CT_PICKED < <(_ct_pick "Copy to $(_ct_show "$dest")")
  [ ${#CT_PICKED[@]} -gt 0 ] || return 0
  local -a found=()
  for i in "${CT_PICKED[@]}"; do
    if [ -e "${CT_SRC[$i]}" ]; then found+=("$i")
    else print_error_message "Missing, skipped: $(_ct_show "${CT_SRC[$i]}")"; fi
  done
  CT_PICKED=("${found[@]}")
  [ ${#CT_PICKED[@]} -gt 0 ] || return 1

  _ct_opts "$dest"
  local -a extra=()
  confirm_action "mirror: also delete files at the destination that are gone here (default: keep them)" &&
    extra+=(--delete)
  print_styled_message "To $(_ct_show "$dest")$( [ "$CT_FAT" = 1 ] && echo " (FAT/exFAT/NTFS: no permissions, links copied as files)")"
  _ct_summary / "$dest" "${extra[@]}"
  _ct_remote "$dest" || echo "  free there: $(df -h --output=avail "$(dirname "$dest")" 2>/dev/null | tail -1 | tr -d ' ')"
  confirm_action "copy it" || return 0

  local failed=0
  for i in "${CT_PICKED[@]}"; do
    echo ":: ${CT_REL[$i]}"
    _ct_rsync "$i" / "$dest" --info=progress2 "${extra[@]}" || failed=1
  done
  _ct_remember "$dest"
  if [ $failed -eq 0 ]; then print_success_message "Copied to $(_ct_show "$dest")"
  else print_error_message "Some lines failed (see above)"; fi
  _ct_remote "$dest" || _ct_eject "$dest"
  return $failed
}

# Offers to unmount and power off the stick a destination is on.
_ct_eject() {
  local src disk
  src=$(findmnt -n -o SOURCE -T "$1") || return 0
  disk=$(lsblk -no PKNAME "$src" 2>/dev/null | head -1)
  [ -n "$disk" ] || return 0
  [ "$(lsblk -dno HOTPLUG "/dev/$disk" | tr -d ' ')" = 1 ] || [ "$(lsblk -dno RM "/dev/$disk" | tr -d ' ')" = 1 ] || return 0
  confirm_action "unmount and power off $(lsblk -no LABEL "$src" | head -1) ($src) so it can be pulled out" || return 0
  sync
  udisksctl unmount -b "$src" && udisksctl power-off -b "/dev/$disk"
}

ct_restore() {
  local from=$1 i
  [ -n "$from" ] || { print_error_message "copyto restore <where the copy is>"; return 1; }
  ct_parse || return 1
  from=${from/#\~/$HOME}
  from=${from%/}
  _ct_remote "$from" || from=$(realpath -m -- "$from")
  mapfile -t CT_PICKED < <(_ct_pick "Restore from $(_ct_show "$from")")
  [ ${#CT_PICKED[@]} -gt 0 ] || return 0
  if ! _ct_remote "$from"; then
    local -a found=()
    for i in "${CT_PICKED[@]}"; do
      if [ -e "$from/${CT_REL[$i]}" ]; then found+=("$i")
      else echo ":: Not in the copy, skipped: ${CT_REL[$i]}"; fi
    done
    CT_PICKED=("${found[@]}")
    [ ${#CT_PICKED[@]} -gt 0 ] || return 1
  fi
  CT_OPTS=(--mkpath --human-readable -a)
  print_styled_message "From $(_ct_show "$from") back to the original paths (files there get overwritten, nothing is deleted)"
  _ct_summary "$from" /
  confirm_action "restore it" || return 0
  for i in "${CT_PICKED[@]}"; do
    echo ":: ${CT_REL[$i]} → $(_ct_show "${CT_SRC[$i]}")"
    _ct_rsync "$i" "$from" / --info=progress2
  done
}

copyto() {
  case $1 in
    restore) shift; ct_restore "$@" ;;
    edit) ct_list_init && "${EDITOR:-nvim}" "$CT_LIST" ;;
    help | -h | --help) sed -n '3,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' ;;
    *) ct_copy "$1" ;;
  esac
}

[ "${BASH_SOURCE[0]}" = "$0" ] && copyto "$@"

#!/bin/bash
#
# desk — .desktop entries (app launchers) in ~/.local/share/applications.
#   desk new      write one (gum form): name, command, icon, terminal, hidden
#   desk hide     pick apps to take out of the launcher
#   desk unhide   pick hidden ones to bring back
#   desk edit     open one in $EDITOR (a system one is copied to yours first)
#   desk rm       delete one of yours (to the trash)
#
# Why something is hidden (freedesktop desktop-entry spec):
#   NoDisplay=true  not in the launcher / app grid, but still works for
#                   "Open with" and links (URL handlers, helper entries)
#   Hidden=true     treated as deleted
# A file in ~/.local/share/applications overrides the system one with the same
# name (/usr/share/applications), so a system app is hidden by putting a copy
# with NoDisplay=true there. desk marks what it did with X-Dotfiles-Hidden:
#   copy  the whole file is desk's copy → unhide deletes it, the system one is back
#   flag  your own file, only NoDisplay was set → unhide removes the line

. "$HOME/Dotfiles/scripts/lib/common.sh"
. "$FUNCTIONS_DIR/default_apps.sh"   # da_data_dirs

DESK_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/applications"


# Effective entries, first dir wins: id, path, name, nodisplay, hidden, mark, mine.
_desk_entries() {
  local dir
  while IFS= read -r dir; do
    [ -d "$dir/applications" ] || continue
    find -L "$dir/applications" -name '*.desktop' -printf '%P\t%p\n' 2>/dev/null
  done < <(da_data_dirs) |
    awk -F'\t' '{ gsub("/", "-", $1) } !seen[$1]++ { print $1 "\t" $2 }' |
    awk -F'\t' -v mine="$DESK_DIR/" '{
      p = $2; name = ""; nd = 0; hid = 0; mark = ""; type = ""; insec = 0
      while ((getline l < p) > 0) {
        if (l ~ /^\[/) { insec = (l == "[Desktop Entry]"); continue }
        if (!insec) continue
        if (l ~ /^Name=/ && name == "") name = substr(l, 6)
        else if (l ~ /^NoDisplay=true/) nd = 1
        else if (l ~ /^Hidden=true/) hid = 1
        else if (l ~ /^X-Dotfiles-Hidden=/) mark = substr(l, 19)
        else if (l ~ /^Type=/) type = substr(l, 6)
      }
      close(p)
      if (type != "" && type != "Application") next
      # "-" for no mark: read with IFS=tab would merge an empty field.
      print $1 "\t" p "\t" (name == "" ? $1 : name) "\t" nd "\t" hid "\t" (mark == "" ? "-" : mark) "\t" (index(p, mine) == 1)
    }' | sort -t$'\t' -k3,3f
}

# The same id in a later (system) dir, the one a user copy hides.
_desk_system_copy() {
  local dir id=$1
  while IFS= read -r dir; do
    [ "$dir/applications" = "$DESK_DIR" ] && continue
    [ -f "$dir/applications/$id" ] && { echo "$dir/applications/$id"; return; }
  done < <(da_data_dirs)
}

# _desk_set <file> <key> [value] — sets or (no value) removes a key in [Desktop Entry].
_desk_set() {
  local f=$1 key=$2 val=$3 tmp
  tmp=$(mktemp)
  awk -v key="$key" -v val="$val" '
    /^\[/ { insec = ($0 == "[Desktop Entry]"); print; if (insec && val != "") print key "=" val; next }
    insec && index($0, key "=") == 1 { next }
    { print }' "$f" >"$tmp" && cat "$tmp" >"$f"
  rm -f "$tmp"
}

_desk_refresh() { update-desktop-database "$DESK_DIR" 2>/dev/null; return 0; }

_desk_show() { local p=$1; [[ $p == "$HOME"* ]] && p="~${p#"$HOME"}"; printf '%s' "$p"; }

# _desk_pick <label> [--multi] — rows of _desk_entries on stdin; prints picked rows.
_desk_pick() {
  local label=$1 multi=$2 rows
  rows=$(mktemp)
  cat >"$rows"
  [ -s "$rows" ] || { echo ":: Nothing to pick" >&2; rm -f "$rows"; return 1; }
  if fzf_ready; then
    awk -F'\t' '{
        tag = $6 == "copy" ? "  \033[33m[desk copy]\033[0m" : ($7 ? "  \033[36m[yours]\033[0m" : "")
        printf "%s\t%s \033[90m%s\033[0m%s\n", NR, $3, $1, tag
      }' "$rows" |
      fzf --ansi ${multi:+--multi} --layout=reverse --height=100% --style=full \
        --delimiter='\t' --with-nth=2 --list-label=" $label " --prompt='/ ' --pointer='▶' --gutter=' ' \
        --footer="$(fzf_keys Tab tick Enter "${multi:+ticked or }current" Esc quit)" \
        --preview="f=\$(sed -n '{1}p' $(printf %q "$rows") | cut -f2); echo \"\$f\"; echo; sed -n '1,/^\[Desktop Action/p' \"\$f\"" |
      cut -f1 | while read -r n; do sed -n "${n}p" "$rows"; done
  else
    local -a labels=()
    mapfile -t labels < <(awk -F'\t' '{ print NR ". " $3 " (" $1 ")" }' "$rows")
    gum choose ${multi:+--no-limit} --header "$label" "${labels[@]}" </dev/tty |
      while read -r l; do sed -n "${l%%.*}p" "$rows"; done
  fi
  rm -f "$rows"
}


desk_new() {
  require_gum "desk new" || return 1
  local name exec icon comment term=false hidden=false cats id file
  name=$(gum input --header "Name (shown in the launcher)" --width 60 </dev/tty) || return 1
  [ -n "$name" ] || return 1
  exec=$(gum input --header "Command (a program, a script path or an AppImage; %U passes files / links)" --width 80 </dev/tty) || return 1
  [ -n "$exec" ] || return 1
  exec=${exec/#\~/$HOME}
  # An AppImage or script given by path has to be executable to start.
  local bin=${exec%% *}
  [ -f "$bin" ] && [ ! -x "$bin" ] && chmod +x "$bin" && echo ":: Made $(_desk_show "$bin") executable"
  icon=$(gum input --header "Icon: a theme name (firefox) or a file path; empty = none" --width 80 </dev/tty) || return 1
  icon=${icon/#\~/$HOME}
  comment=$(gum input --header "Comment (tooltip, optional)" --width 80 </dev/tty) || return 1
  gum confirm --default=false "Runs in a terminal?" </dev/tty && term=true
  cats=$(gum choose --no-limit --header "Categories (Space ticks, Enter; none is fine)" \
    AudioVideo Development Education Game Graphics Network Office Science Settings System Utility </dev/tty | paste -sd';')
  gum confirm --default=false "Hidden (NoDisplay: not in the launcher, still in Open with)?" </dev/tty && hidden=true

  id=$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]' | tr -cs 'a-z0-9' '-' | sed 's/^-*//; s/-*$//')
  file="$DESK_DIR/${id:-app}.desktop"
  if [ -e "$file" ]; then
    gum confirm --default=false "$(_desk_show "$file") exists — overwrite?" </dev/tty || return 1
  fi
  mkdir -p "$DESK_DIR"
  {
    echo "[Desktop Entry]"
    echo "Type=Application"
    echo "Name=$name"
    [ -n "$comment" ] && echo "Comment=$comment"
    echo "Exec=$exec"
    [ -n "$icon" ] && echo "Icon=$icon"
    echo "Terminal=$term"
    [ -n "$cats" ] && echo "Categories=$cats;"
    $hidden && echo "NoDisplay=true"
    $hidden && echo "X-Dotfiles-Hidden=flag"
  } >"$file"
  command -v desktop-file-validate &>/dev/null && desktop-file-validate "$file"
  _desk_refresh
  print_success_message "Wrote $(_desk_show "$file")"
}

_desk_hide_one() {
  local id=$1 path=$2 mine=$3
  if [ "$mine" = 1 ]; then
    _desk_set "$path" NoDisplay true
    _desk_set "$path" X-Dotfiles-Hidden flag
  else
    mkdir -p "$DESK_DIR"
    cp "$path" "$DESK_DIR/$id" && chmod u+w "$DESK_DIR/$id"
    _desk_set "$DESK_DIR/$id" Hidden
    _desk_set "$DESK_DIR/$id" NoDisplay true
    _desk_set "$DESK_DIR/$id" X-Dotfiles-Hidden copy
  fi
  echo ":: Hidden: $id"
}

desk_hide() {
  local id path name nd hid mark mine
  while IFS=$'\t' read -r id path name nd hid mark mine; do
    [ -n "$id" ] && _desk_hide_one "$id" "$path" "$mine"
  done < <(_desk_entries | awk -F'\t' '$4 == 0 && $5 == 0' | _desk_pick "Hide from the launcher — Tab ticks several" --multi)
  _desk_refresh
}

_desk_unhide_one() {
  local id=$1 path=$2 hid=$4 mark=$5 mine=$6 sys
  sys=$(_desk_system_copy "$id")
  if [ "$mine" = 1 ] && { [ "$mark" = copy ] || { [ "$hid" = 1 ] && [ -n "$sys" ]; }; }; then
    # desk's copy, or a Hidden=true stub masking the system entry: drop it.
    gio trash -- "$path" 2>/dev/null || rm -f -- "$path"
    echo ":: Shown: $id (your copy removed, $(_desk_show "$sys") is used again)"
  elif [ "$mine" = 1 ]; then
    _desk_set "$path" NoDisplay
    _desk_set "$path" Hidden
    _desk_set "$path" X-Dotfiles-Hidden
    echo ":: Shown: $id"
  else
    # Hidden by its package: a copy of yours without the flag overrides it.
    mkdir -p "$DESK_DIR"
    cp "$path" "$DESK_DIR/$id" && chmod u+w "$DESK_DIR/$id"
    _desk_set "$DESK_DIR/$id" NoDisplay false
    _desk_set "$DESK_DIR/$id" Hidden
    echo ":: Shown: $id (copy in $(_desk_show "$DESK_DIR"); the package hid it, often a helper or URL handler)"
  fi
}

desk_unhide() {
  local id path name nd hid mark mine
  while IFS=$'\t' read -r id path name nd hid mark mine; do
    [ -n "$id" ] && _desk_unhide_one "$id" "$path" "$nd" "$hid" "$mark" "$mine"
  done < <(_desk_entries | awk -F'\t' '$4 == 1 || $5 == 1' | _desk_pick "Bring back to the launcher — Tab ticks several" --multi)
  _desk_refresh
}

desk_edit() {
  local id path name nd hid mark mine
  IFS=$'\t' read -r id path name nd hid mark mine < <(_desk_entries | _desk_pick "Edit")
  [ -n "$id" ] || return 0
  if [ "$mine" != 1 ]; then
    confirm_action "copy $(_desk_show "$path") to $(_desk_show "$DESK_DIR") and edit the copy (yours wins; package updates no longer reach it)" || return 1
    mkdir -p "$DESK_DIR"
    cp "$path" "$DESK_DIR/$id" && chmod u+w "$DESK_DIR/$id"
    path="$DESK_DIR/$id"
  fi
  "${EDITOR:-nvim}" "$path"
  command -v desktop-file-validate &>/dev/null && desktop-file-validate "$path"
  _desk_refresh
}

desk_rm() {
  local id path name nd hid mark mine sys
  while IFS=$'\t' read -r id path name nd hid mark mine; do
    [ -n "$id" ] || continue
    gio trash -- "$path" 2>/dev/null || rm -f -- "$path"
    sys=$(_desk_system_copy "$id")
    echo ":: Removed $(_desk_show "$path")${sys:+ — the system one is used again: $(_desk_show "$sys")}"
  done < <(_desk_entries | awk -F'\t' '$7 == 1' | _desk_pick "Delete (yours only, to the trash) — Tab ticks several" --multi)
  _desk_refresh
}

desk_help() {
  cat <<'EOF'
desk new      write a launcher entry (asks: name, command, icon, terminal, hidden)
desk hide     take apps out of the launcher (a system app gets a hidden copy in yours)
desk unhide   bring hidden ones back
desk edit     edit one (a system one is copied to ~/.local/share/applications first)
desk rm       delete one of yours (to the trash)
desk          menu
Hidden: NoDisplay=true = not in the launcher, still in "Open with"; Hidden=true = deleted.
EOF
}

desk() {
  case $1 in
    "")
      require_gum "desk" || return 1
      local pick
      pick=$(gum choose --header "desk — .desktop entries" "new" "hide" "unhide" "edit" "rm" "🚪 Exit" </dev/tty) || return 0
      [ "$pick" = "🚪 Exit" ] || desk "$pick"
      ;;
    new | hide | unhide | edit | rm) "desk_$1" ;;
    help | -h | --help) desk_help ;;
    *) desk_help; return 1 ;;
  esac
}

[ "${BASH_SOURCE[0]}" = "$0" ] && desk "$@"

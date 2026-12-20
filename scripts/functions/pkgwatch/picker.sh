#!/bin/bash
#
# fzf callbacks of the pkgwatch pickers (pw_pick in pkgwatch.sh runs fzf), the
# same look and keys as the installer's package picker (install/fzf_picker.sh):
# [ ] boxes, ticking a package unfolds its dependencies under it, all ticked.
#
# fzf runs this script on every key press, so it reads only the files in
# $PWP_DIR and never sources common.sh:
#   data.tsv  kind key parent name pkg old new backend source ndeps note
#     kind: P listed package, D dependency with an update,
#           N dependency the upgrade installs (shown, always pulled in)
#     key:  P:<name>, D:<parent>:<pkg>, N:<parent>:<pkg>
#   checked   one key per ticked row
#
# alias_menu.sh sources every *.sh under functions/, so nothing here runs then.

_pwp_render() {
  awk -F'\t' '
    BEGIN {
      while ((getline line < (ENVIRON["PWP_DIR"] "/checked")) > 0) chk[line] = 1
      G = "\033[32m"; Y = "\033[33m"; D = "\033[90m"; R = "\033[0m"
    }
    FNR == NR { if ($1 == "P" && length($4) > w) w = length($4); next }
    function ver() { return $7 == "" ? D $6 R : D $6 R " → " G $7 R }
    function box(k) { return (k in chk) ? G "[x]" R : "[ ]" }
    $1 == "P" {
      deps = $10 > 0 ? "  " D "[+" $10 "]" R : ""
      printf "%s\t  %s %-*s  %s%s\n", $2, box($2), w, $4, ver(), deps
      next
    }
    !(("P:" $3) in chk) { next }
    $1 == "D" { printf "%s\t      %s└%s %s %s  %s\n", $2, D, R, box($2), $4, ver() }
    $1 == "N" { printf "%s\t      %s└%s %s+%s %s  %snew%s\n", $2, D, R, Y, R, $4, Y, R }
  ' "$PWP_DIR/data.tsv" "$PWP_DIR/data.tsv"
}


_pwp_header() {
  local p d
  p=$(grep -c '^P:' "$PWP_DIR/checked")
  d=$(grep -c '^D:' "$PWP_DIR/checked")
  echo "Selected: $p package(s) + $d dependencies"
}


_pwp_tick() {
  grep -qxF "$1" "$PWP_DIR/checked" && return
  echo "$1" >>"$PWP_DIR/checked"
  [[ $1 == P:* ]] && awk -F'\t' -v p="${1#P:}" '$1 == "D" && $3 == p { print $2 }' \
    "$PWP_DIR/data.tsv" >>"$PWP_DIR/checked"
}


_pwp_untick() {
  local tmp="$PWP_DIR/checked.tmp"
  grep -vxF "$1" "$PWP_DIR/checked" >"$tmp"
  [[ $1 == P:* ]] && { grep -v "^D:${1#P:}:" "$tmp" >"$tmp.2"; mv "$tmp.2" "$tmp"; }
  mv "$tmp" "$PWP_DIR/checked"
}


_pwp_redraw() {
  printf 'reload-sync(%s --render)+pos(%d)+change-header:%s' "$PWP_CMD" \
    "$(_pwp_render | fzf_visible_keys | fzf_pos_of "$1")" "$(_pwp_header)"
}


_pwp_toggle() {
  case "$1" in
    P:* | D:*)
      if grep -qxF "$1" "$PWP_DIR/checked"; then _pwp_untick "$1"; else _pwp_tick "$1"; fi ;;
  esac
  _pwp_redraw "$1"
}


# Ctrl-A: every package the search shows; all ticked → untick them.
_pwp_toggle_all() {
  local k all=1
  local -a keys=()
  mapfile -t keys < <(_pwp_render | fzf_visible_keys | grep '^P:')
  for k in "${keys[@]}"; do grep -qxF "$k" "$PWP_DIR/checked" || { all=0; break; }; done
  for k in "${keys[@]}"; do
    if [ $all -eq 1 ]; then _pwp_untick "$k"; else _pwp_tick "$k"; fi
  done
  _pwp_redraw "$1"
}


_pwp_preview() {
  awk -F'\t' -v key="$1" '
    BEGIN {
      while ((getline line < (ENVIRON["PWP_DIR"] "/checked")) > 0) chk[line] = 1
      T = "\033[1;36m"; L = "\033[90m"; G = "\033[32m"; Y = "\033[33m"; R = "\033[0m"
      RULE = L "────────────────────────────────" R
    }
    function field(name, value) { printf "%s%-11s%s %s\n", L, name, R, value }
    function ver(o, n) { return n == "" ? o : o " → " G n R }
    { row[NR] = $0 }
    $2 == key { hit = NR }
    END {
      if (!hit) exit
      split(row[hit], f, "\t")
      print T f[4] R
      print RULE
      if (f[1] != "P") field("Needed by", f[3])
      if (f[1] == "N") field("Version", Y "new" R " " f[7] "  (the upgrade installs it)")
      else field("Version", ver(f[6], f[7]))
      if (f[9] != "") field("Source", f[9])
      if (f[5] != "" && f[5] != f[4]) field("Package", f[5])
      if (f[11] != "") field("Note", f[11])
      if (f[1] != "P" || f[10] == 0) exit

      ticked = ("P:" f[4]) in chk
      print ""
      print T "Upgrades with it" R L (ticked ? "  (untick what you do not want)" : "  (tick the package to choose)") R
      print RULE
      for (i = 1; i <= NR; i++) {
        split(row[i], d, "\t")
        if (d[1] !~ /^[DN]$/ || d[3] != f[4]) continue
        if (d[1] == "N") box = Y "+" R "   "
        else box = ticked ? ((d[2] in chk) ? G "[x]" R " " : "[ ] ") : L "• " R
        printf "  %s%s  %s\n", box, d[4], d[1] == "N" ? Y "new" R : ver(d[6], d[7])
      }
    }
  ' "$PWP_DIR/data.tsv"
}


if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  . "$HOME/Dotfiles/scripts/lib/fzf.sh"
  PWP_CMD="bash $(printf %q "$(readlink -f "${BASH_SOURCE[0]}")")"
  case "$1" in
    --render)  _pwp_render ;;
    --header)  _pwp_header ;;
    --toggle)  _pwp_toggle "$2" ;;
    --all)     _pwp_toggle_all "$2" ;;
    --preview) _pwp_preview "$2" ;;
  esac
fi

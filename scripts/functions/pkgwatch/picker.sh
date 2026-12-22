#!/bin/bash
#
# fzf callbacks of the pkgwatch pickers (pw_pick in pkgwatch.sh runs fzf), the
# same look and keys as the installer's package picker (install/fzf_picker.sh):
# [ ] boxes; ticking a package shows what its upgrade can't do without.
#
# fzf runs this script on every key press, so it reads only the files in
# $PWP_DIR and never sources common.sh:
#   data.tsv  kind key parent name pkg old new backend source nextra note
#     kind: P listed package,
#           N package its upgrade pulls in (required, can't be unticked)
#     key:  P:<name>, N:<parent>:<pkg>
#   checked   one key per ticked row
#   repo      Arch: every package with an update in the repos
#   breaks    pkg partner dep — what the ticked packages would break
#   hints     the same with every package ticked: shown before ticking
#
# alias_menu.sh sources every *.sh under functions/, so nothing here runs then.

# ─── Conflicts (Arch) ─────────────────────────────────────────────────────────

# _pwp_breaks <pkg>... — a dry run of upgrading exactly these: prints
# "pkg partner dep" for each installed package whose declared dependency it
# would break (partner "-": it can't be installed at all). Nothing is
# downloaded and no root is needed; the dbs are checkupdates' copy.
_pwp_breaks() {
  local db="${CHECKUPDATES_DB:-${TMPDIR:-/tmp}/checkup-db-$UID}"
  [ $# -gt 0 ] && command -v pacman >/dev/null || return 0
  [ -d "$db/sync" ] || db=/var/lib/pacman
  LC_ALL=C pacman -Sp --dbpath "$db" --print-format '' --noconfirm --needed "$@" 2>&1 | awk -v OFS='\t' -v Q="'" '
    function dep() { split($0, q, Q); return q[2] }
    / breaks dependency .* required by / { print $3, $NF, dep(); next }
    /unable to satisfy dependency .* required by / { print $NF, "-", "needs " dep(); next }
    / are in conflict/ { sub(/^:: /, ""); print $1, $3, "conflict"; next }
    /target not found: / { print $NF, "-", "not in the repositories" }' | sort -u
}

# _pwp_brings <pkg>... — "pkg version" for what upgrading them pulls in.
_pwp_brings() {
  local db="${CHECKUPDATES_DB:-${TMPDIR:-/tmp}/checkup-db-$UID}"
  [ -d "$db/sync" ] || db=/var/lib/pacman
  LC_ALL=C pacman -Sp --dbpath "$db" --print-format '%n %v' --noconfirm --needed "$@" 2>/dev/null |
    awk -v set=" $* " 'NF == 2 && !index(set, " " $1 " ")'
}

# Packages to dry-run: "ticked" or "all". The AUR isn't in the dbs; a row
# without a new version (the new-packages list) has nothing to upgrade.
_pwp_pkgs() {
  awk -F'\t' -v all="$1" '
    BEGIN { all = all == "all"; while ((getline l < (ENVIRON["PWP_DIR"] "/checked")) > 0) c[l] = 1 }
    $1 == "P" && $8 == "native" && $7 != "" && $9 != "AUR" && (all || ($2 in c)) { print $5 }' "$PWP_DIR/data.tsv"
}

# _pwp_dry_run <ticked|all> <breaks|hints>
_pwp_dry_run() {
  local -a set=()
  mapfile -t set < <(_pwp_pkgs "$1")
  _pwp_breaks "${set[@]}" >"$PWP_DIR/$2"
}


# ─── Rows ─────────────────────────────────────────────────────────────────────

# awk: loads checked, repo, breaks and hints; why(pkg, ticked) → the conflict in
# a few words, or "".
_PWP_AWK='
  function load(file, arr,   l) { while ((getline l < (ENVIRON["PWP_DIR"] "/" file)) > 0) arr[l] = 1 }
  function load_breaks(file, arr,   l, f, t) {
    while ((getline l < (ENVIRON["PWP_DIR"] "/" file)) > 0) {
      split(l, f, "\t")
      if (f[2] == "-") t = f[3]
      else if (f[3] == "conflict") t = "conflicts with " f[2]
      else if (f[2] in repo) t = "only together with " f[2]
      else t = f[2] " holds it back (needs " f[3] ")"
      # What cannot be solved here goes first.
      if (!(f[1] in arr)) arr[f[1]] = t
      else if (t ~ /^only/) arr[f[1]] = arr[f[1]] ", " (arr[f[1]] ~ /only/ ? f[2] : t)
      else arr[f[1]] = t ", " arr[f[1]]
    }
  }
  function why(pkg, ticked) { return ticked ? brk[pkg] : hint[pkg] }
  BEGIN {
    load("checked", chk); load("repo", repo)
    load_breaks("breaks", brk); load_breaks("hints", hint)
  }'

_pwp_render() {
  awk -F'\t' "$_PWP_AWK"'
    BEGIN {
      G = "\033[32m"; Y = "\033[33m"; D = "\033[90m"; E = "\033[31m"; R = "\033[0m"
    }
    FNR == NR { if ($1 == "P" && length($4) > w) w = length($4); next }
    function ver() { return $7 == "" ? D $6 R : D $6 R " → " G $7 R }
    function box(k) { return (k in chk) ? G "[x]" R : "[ ]" }
    function warn(   w) { w = $7 == "" ? "" : why($5, $2 in chk); return w == "" ? "" : "  " (($2 in chk) ? E : Y) "⚠ " w R }
    $1 == "P" {
      deps = $10 > 0 ? "  " D "[+" $10 "]" R : ""
      printf "%s\t  %s %-*s  %s%s%s\n", $2, box($2), w, $4, ver(), deps, warn()
      next
    }
    $1 == "N" && ("P:" $3) in chk { printf "%s\t      %s└%s %s+%s %s  %s\n", $2, D, R, Y, R, $4, $6 == "" ? Y "new" R : ver() }
  ' "$PWP_DIR/data.tsv" "$PWP_DIR/data.tsv"
}


_pwp_header() {
  local p b
  p=$(grep -c '^P:' "$PWP_DIR/checked")
  b=$(cut -f1 "$PWP_DIR/breaks" 2>/dev/null | sort -u | paste -sd, | sed 's/,/, /g')
  echo "Selected: $p package(s)${b:+   ⚠ In conflict: $b — untick, or Enter to choose what to do}"
}


_pwp_tick() {
  grep -qxF "$1" "$PWP_DIR/checked" || echo "$1" >>"$PWP_DIR/checked"
}

_pwp_untick() {
  local tmp="$PWP_DIR/checked.tmp"
  grep -vxF "$1" "$PWP_DIR/checked" >"$tmp"
  mv "$tmp" "$PWP_DIR/checked"
}


_pwp_redraw() {
  printf 'reload-sync(%s --render)+pos(%d)+change-header:%s' "$PWP_CMD" \
    "$(_pwp_render | fzf_visible_keys | fzf_pos_of "$1")" "$(_pwp_header)"
}


_pwp_toggle() {
  case "$1" in
    P:*)
      if grep -qxF "$1" "$PWP_DIR/checked"; then _pwp_untick "$1"; else _pwp_tick "$1"; fi
      _pwp_dry_run ticked breaks ;;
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
  _pwp_dry_run ticked breaks
  _pwp_redraw "$1"
}


_pwp_preview() {
  awk -F'\t' -v key="$1" "$_PWP_AWK"'
    BEGIN {
      T = "\033[1;36m"; L = "\033[90m"; G = "\033[32m"; Y = "\033[33m"; E = "\033[31m"; R = "\033[0m"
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
      if (f[1] == "N") field("Needed by", f[3])
      field("Version", f[1] == "N" && f[6] == "" ? Y "new" R " " f[7] : ver(f[6], f[7]))
      if (f[9] != "") field("Source", f[9])
      if (f[5] != "" && f[5] != f[4]) field("Package", f[5])
      if (f[11] != "") field("Note", f[11])
      w = f[7] == "" ? "" : why(f[5], f[2] in chk)
      if (w != "") field("Conflict", ((f[2] in chk) ? E : Y) "⚠ " w R)
      if (f[1] != "P" || f[10] == 0) exit

      print ""
      print T "Comes with it" R L "  (required by the new version)" R
      print RULE
      for (i = 1; i <= NR; i++) {
        split(row[i], d, "\t")
        if (d[1] == "N" && d[3] == f[4]) printf "  %s+%s %s  %s\n", Y, R, d[4], d[6] == "" ? Y "new" R : ver(d[6], d[7])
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

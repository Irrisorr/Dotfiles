#!/bin/bash
#
# pkgwatch: updates for the packages in watch.txt (next to this file), not for
# their dependencies. Nothing is upgraded without you.
#
# Runs on its own through systemd/user (pw_units_link):
#   pkgwatch.timer  after login and every 6 h       → pkgwatch@timer.service
#   pkgwatch.path   the package db changed (any     → pkgwatch@changed.service
#                   tool: -Sy, apt update, installs, upgrades)
# Both run pw_service; a notification (pkgwatch-popup@updates) has an "Open"
# button for the picker in kitty. With "ask" on, a package installed by hand
# brings a second one (pkgwatch-popup@new) offering to add it to watch.txt.

. "$HOME/Dotfiles/scripts/lib/common.sh"

PW_DIR="$FUNCTIONS_DIR/pkgwatch"
. "$PW_DIR/picker.sh"
# Personal, so out of git; made from watch.example.txt when missing.
PW_LIST="$PW_DIR/watch.txt"
PW_STATE="${XDG_STATE_HOME:-$HOME/.local/state}/pkgwatch"
PW_REPORT="$PW_STATE/report"
# The last check in picker.sh's format (see there): one P row per listed
# package with an update, N rows for what that update can't do without.
PW_DATA="$PW_STATE/updates.tsv"
PW_REPO="$PW_STATE/repo"
# Names installed by hand since the last look, waiting for an answer.
PW_NEW="$PW_STATE/new"
PW_UNITS=(pkgwatch@.service pkgwatch-popup@.service pkgwatch.timer pkgwatch.path)

pw_list_init() {
  [ -e "$PW_LIST" ] || cp "$PW_DIR/watch.example.txt" "$PW_LIST"
}

# Canonical names, one per line. A line may carry the packages.txt tail
# (ubuntu:apt=..., ubuntu:skip, ubuntu:flatpak=...); without one, packages.txt's
# tail for that name applies, so a package listed there needs only its name here.
pw_load() {
  local line
  _PW_NAMES=()
  load_package_index || return 1
  pw_list_init || { print_error_message "No $PW_LIST"; return 1; }
  while IFS= read -r line; do
    line="${line%%#*}"
    _split_package_line "$line"
    [ -n "$_PKG_NAME" ] || continue
    [ -n "$_PKG_TAIL" ] && _PKG_SPEC["$_PKG_NAME"]="$_PKG_TAIL"
    _PW_NAMES+=("$_PKG_NAME")
  done <"$PW_LIST"
}

# "name old -> new" lines into _PW_OLD / _PW_NEW.
_pw_read_updates() {
  local n old _ new tail
  # yay adds a tail after the version ("[11d6h]": its age on the AUR).
  while read -r n old _ new tail; do
    [ -n "$new" ] && [[ $tail != *ignored* ]] && { _PW_OLD["$n"]=$old; _PW_NEW["$n"]=$new; }
  done
}

# Arch: checkupdates syncs a copy of the sync dbs in /tmp (no root, no lock on
# pacman's); it exits 2 when there's nothing and 1 when it couldn't sync.
# "local" (a run after a package db change) doesn't download: the copy gets
# pacman's own dbs where they're newer (after a -Sy), then -n reads it. pacman
# -Qu alone would go by pacman's dbs, often older than the copy.
_pw_updates_arch() {
  local out rc repo n _ db="${CHECKUPDATES_DB:-${TMPDIR:-/tmp}/checkup-db-$UID}"
  if [ "$1" = local ] && [ -d "$db/sync" ]; then
    cp -u -p /var/lib/pacman/sync/*.db "$db/sync/" 2>/dev/null
    out=$(checkupdates -n 2>/dev/null); rc=$?
  else
    out=$(checkupdates 2>/dev/null); rc=$?
  fi
  [ $rc -eq 1 ] && { echo ":: checkupdates couldn't sync (offline?)" >&2; return 1; }
  _pw_read_updates <<<"$out"
  command -v yay &>/dev/null && _pw_read_updates < <(yay -Qua 2>/dev/null)
  # The first repo that has it wins, as in pacman.conf's order.
  while read -r repo n _; do [ -n "${_PW_SRC[$n]}" ] || _PW_SRC["$n"]="pacman ($repo)"; done < <(pacman -Sl 2>/dev/null)
  return 0
}

# Ubuntu: the lists apt-daily.timer refreshes (refreshing them needs root).
_pw_updates_debian() {
  local n suite rest
  while IFS=/ read -r n rest; do
    suite=${rest%% *}; rest=${rest#* }
    _PW_NEW["$n"]=${rest%% *}
    _PW_OLD["$n"]=$(sed -n 's/.*upgradable from: \([^]]*\)].*/\1/p' <<<"$rest")
    _PW_SRC["$n"]="apt ($suite)"
  done < <(apt list --upgradable 2>/dev/null | tail -n +2)
}

_pw_updates_flatpak() {
  command -v flatpak &>/dev/null || return 0
  local id ver
  while IFS=$'\t' read -r id ver; do _PW_FP["$id"]=${ver:-update}; done \
    < <(flatpak remote-ls --updates --columns=application,version 2>/dev/null)
}

_pw_source() {
  if [ -n "${_PW_SRC[$1]}" ]; then echo "${_PW_SRC[$1]}"
  elif is_arch; then echo "AUR"
  else echo "apt"; fi
}

# "pkg version" for each package an upgrade of $1 brings along: new ones, and
# installed ones its new version needs newer.
_pw_brings() {
  if is_arch; then
    [ "$(_pw_source "$1")" = AUR ] || _pwp_brings "$1"
  else
    apt-get -s install --only-upgrade "$1" 2>/dev/null |
      awk -v p="$1" '/^Inst / && $2 != p { v = $3 ~ /^\[/ ? $4 : $3; print $2, substr(v, 2) }'
  fi
}

# The package really installed for a listed name, or nothing. Updates come
# under it (dux-shell is provided by dms-shell-bin): -Qq resolves provides.
_pw_real() {
  if is_arch; then pacman -Qq "$1" 2>/dev/null | head -1
  else pkg_installed "$1" && echo "$1"; fi
}

_pw_row() { local IFS=$'\t'; printf '%s\n' "$*"; }

# pw_check [local] — writes the report and PW_DATA; exit 0 when there's
# something to upgrade, 1 when not, 2 on an error.
pw_check() {
  local name backend value repo bin real dep dver rows n total=0 others=0
  local -A mine=()
  declare -gA _PW_OLD=() _PW_NEW=() _PW_SRC=() _PW_FP=()
  pw_load || return 2
  mkdir -p "$PW_STATE"
  if is_arch; then
    _pw_updates_arch "$1" || return 2
  elif is_debian; then
    _pw_updates_debian
  else
    _unsupported_distro; return 2
  fi
  _pw_updates_flatpak
  for name in "${!_PW_NEW[@]}"; do [[ ${_PW_SRC[$name]} == pacman* ]] && echo "$name"; done >"$PW_REPO"

  : >"$PW_REPORT.tmp"; : >"$PW_DATA.tmp"
  for name in "${_PW_NAMES[@]}"; do
    IFS=$'\x1f' read -r backend value repo bin < <(resolve_package "$name")
    case $backend in
      native)
        real=$(_pw_real "$value")
        [ -n "$real" ] || { echo "$name: not installed" >>"$PW_REPORT.tmp"; continue; }
        mine[$real]=1
        [ -n "${_PW_NEW[$real]}" ] || continue
        rows="" n=0
        while read -r dep dver; do
          [ -n "$dep" ] || continue
          rows+=$(_pw_row N "N:$name:$dep" "$name" "$dep" "$dep" "${_PW_OLD[$dep]}" "$dver" native "$(_pw_source "$dep")" 0 "")$'\n'
          n=$((n + 1))
        done < <(_pw_brings "$real")
        _pw_row P "P:$name" "" "$name" "$real" "${_PW_OLD[$real]}" "${_PW_NEW[$real]}" native "$(_pw_source "$real")" "$n" "" >>"$PW_DATA.tmp"
        echo "$name ${_PW_OLD[$real]} → ${_PW_NEW[$real]}" >>"$PW_REPORT.tmp"
        printf '%s' "$rows" >>"$PW_DATA.tmp"
        total=$((total + 1))
        ;;
      flatpak)
        mine[$value]=1
        flatpak info "$value" &>/dev/null || { echo "$name: not installed (flatpak $value)" >>"$PW_REPORT.tmp"; continue; }
        [ -n "${_PW_FP[$value]}" ] || continue
        _pw_row P "P:$name" "" "$name" "$value" "$(flatpak info "$value" 2>/dev/null | awk -F': ' '/^ *Version:/ { print $2 }')" \
          "${_PW_FP[$value]}" flatpak "Flathub ($value)" 0 "" >>"$PW_DATA.tmp"
        echo "$name (flatpak $value): update" >>"$PW_REPORT.tmp"
        total=$((total + 1))
        ;;
      skip) ;;
      *) echo "$name: $backend install, not checked" >>"$PW_REPORT.tmp" ;;
    esac
  done
  # The rest of the system: how much a full upgrade would bring.
  for name in "${!_PW_NEW[@]}" "${!_PW_FP[@]}"; do [ -n "${mine[$name]}" ] || others=$((others + 1)); done
  {
    if [ ${#_PW_NAMES[@]} -eq 0 ]; then echo "The list is empty: Edit the list (watch.txt)"
    else echo "Watched: ${#_PW_NAMES[@]} · waiting for an update: $total"; fi
    echo "Other packages waiting for an update: $others$([ $others -gt 0 ] && echo " (the upgrade command)")"
    cat "$PW_REPORT.tmp"
  } >"$PW_REPORT"
  rm -f "$PW_REPORT.tmp"
  mv "$PW_DATA.tmp" "$PW_DATA"
  [ $total -gt 0 ]
}

pw_show() {
  [ -s "$PW_REPORT" ] || { echo "— not checked yet: Check now"; return; }
  echo "— last check $(date -r "$PW_REPORT" '+%d.%m %H:%M')"
  cat "$PW_REPORT"
}


# ─── Running on its own ───────────────────────────────────────────────────────

# The db changes as soon as a transaction starts: wait until the package
# manager is done (yay runs pacman several times, so idle twice in a row). A
# lock left by a crash would hold this forever, so give up after 2 h.
_pw_wait_idle() {
  local idle=0 i
  for ((i = 0; i < 1440 && idle < 2; i++)); do
    if [ -e /var/lib/pacman/db.lck ] || pgrep -x 'pacman|apt|apt-get|dpkg|aptitude' >/dev/null; then
      idle=0
    else
      idle=$((idle + 1))
    fi
    sleep 5
  done
}

# pw_service <timer|changed> — the units' entry point. "timer" notifies
# whenever there are updates (a reminder); "changed" only when an update or a
# version appeared that the last notification didn't have, so installing
# something else doesn't bring back the same notification. No updates left
# (after an upgrade) closes it.
pw_service() {
  local mode=$1 rc cur
  mkdir -p "$PW_STATE"
  exec 9>"$PW_STATE/lock"
  flock 9
  if [ "$mode" = changed ]; then
    _pw_wait_idle
    pw_check local >/dev/null; rc=$?
    pw_ask_check
  else
    pw_check >/dev/null; rc=$?
  fi
  [ $rc -eq 2 ] && return 0   # offline: the next run tries again
  if [ $rc -eq 1 ]; then
    _pw_popup_close updates
    rm -f "$PW_STATE/notified"
    return 0
  fi
  cur=$(awk -F'\t' '$1 == "P" { print $2, $7 }' "$PW_DATA" | sort)
  if [ "$mode" = changed ] && [ -z "$(comm -23 <(echo "$cur") "$PW_STATE/notified" 2>/dev/null)" ]; then
    return 0
  fi
  echo "$cur" >"$PW_STATE/notified"
  systemctl --user restart pkgwatch-popup@updates.service
}

# kitty in its own unit: a restart of the popup unit must not take down an
# upgrade running in it.
_pw_term() {
  systemd-run --user --collect --quiet -- kitty --class pkgwatch -e bash "$PW_DIR/pkgwatch.sh" pkgwatch "$@"
}

# pw_popup <updates|new> — the popup units' entry point. The notification's id
# is kept while it's shown: a restart with new content replaces it in place
# (-r), _pw_popup_close closes it. -t 0: it stays until clicked; DMS's 5 s
# default hides it while the desktop is still starting.
pw_popup() {
  local kind=$1 idf="$PW_STATE/popup-$1.id" old title body n act
  local -a actions=()
  case $kind in
    updates)
      [ -s "$PW_DATA" ] || return 0
      n=$(grep -c '^P' "$PW_DATA")
      title="Updates: $n of $(pw_watched | grep -c .) watched packages"
      body=$(awk -F'\t' '$1 == "P" { print $4 }' "$PW_DATA" | paste -sd, | sed 's/,/, /g')
      actions=(-A open=Open)
      ;;
    new)
      [ -s "$PW_NEW" ] || return 0
      n=$(grep -c . "$PW_NEW")
      title="Installed: $n new package$([ "$n" -gt 1 ] && echo s) — watch for updates?"
      body=$(head -10 "$PW_NEW" | paste -sd, | sed 's/,/, /g')$([ "$n" -gt 10 ] && echo ", …")
      # Too many at once (an installer run) to add blindly.
      [ "$n" -le 10 ] && actions=(-A add="Watch")
      actions+=(-A choose="Choose…")
      ;;
    *) return 1 ;;
  esac
  old=$(cat "$idf" 2>/dev/null)
  # stdbuf: the id comes on the first line right away, the action when clicked.
  act=$(stdbuf -oL notify-send -a pkgwatch -i system-software-update -p -t 0 ${old:+-r "$old"} \
    "${actions[@]}" "$title" "$body" | { read -r id; echo "$id" >"$idf"; read -r a; echo "$a"; })
  rm -f "$idf"
  case $kind:$act in
    updates:open) _pw_term pick ;;
    new:add) pw_watch_add $(cat "$PW_NEW"); rm -f "$PW_NEW" ;;
    new:choose) _pw_term new ;;
    new:*) rm -f "$PW_NEW" ;;   # dismissed: don't ask about these again
  esac
}

_pw_popup_close() {
  local idf="$PW_STATE/popup-$1.id" id
  id=$(cat "$idf" 2>/dev/null)
  systemctl --user stop "pkgwatch-popup@$1.service" 2>/dev/null
  [ -n "$id" ] && gdbus call --session --dest org.freedesktop.Notifications \
    --object-path /org/freedesktop/Notifications \
    --method org.freedesktop.Notifications.CloseNotification "$id" &>/dev/null
  rm -f "$idf"
}


# ─── New packages ─────────────────────────────────────────────────────────────

# Installed on purpose, not as a dependency.
_pw_explicit() {
  if is_arch; then pacman -Qqe; else apt-mark showmanual; fi 2>/dev/null | sort -u
}

pw_ask_on() { [ -e "$PW_STATE/ask" ]; }

# After a db change: names installed by hand since the last snapshot that
# watch.txt doesn't cover yet, added to PW_NEW for the "new" notification.
pw_ask_check() {
  pw_ask_on || return 0
  # The installer is running (pw_pause): it asks about watching itself.
  local pid
  pid=$(cat "$PW_STATE/paused" 2>/dev/null)
  [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && return 0
  local known="$PW_STATE/known" cur name backend value _ real
  local -a fresh=()
  local -A watched=()
  cur=$(_pw_explicit)
  [ -s "$known" ] || { echo "$cur" >"$known"; return 0; }
  mapfile -t fresh < <(comm -13 "$known" <(echo "$cur"))
  echo "$cur" >"$known"
  [ ${#fresh[@]} -gt 0 ] || return 0
  pw_load || return 0
  for name in "${_PW_NAMES[@]}"; do
    IFS=$'\x1f' read -r backend value _ _ < <(resolve_package "$name")
    watched[$name]=1 watched[$value]=1
    real=$(_pw_real "$value"); [ -n "$real" ] && watched[$real]=1
  done
  for name in "${fresh[@]}"; do [ -n "${watched[$name]}" ] || echo "$name"; done >>"$PW_NEW"
  [ -s "$PW_NEW" ] || { rm -f "$PW_NEW"; return 0; }
  sort -u -o "$PW_NEW" "$PW_NEW"
  systemctl --user restart pkgwatch-popup@new.service
}

# pw_watch_add <installed name>... — appends to watch.txt under the canonical
# name: on Ubuntu the packages.txt name whose ubuntu:apt= is this package.
pw_watch_add() {
  local n k tok canon
  load_package_index && pw_list_init || return 1
  for n in "$@"; do
    canon=$n
    if is_debian; then
      for k in "${!_PKG_SPEC[@]}"; do
        for tok in ${_PKG_SPEC[$k]}; do
          [[ $tok == "$DISTRO:apt=$n" || $tok == "$DISTRO_FAMILY:apt=$n" ]] && canon=$k
        done
      done
    fi
    awk -v n="$canon" '{ sub(/#.*/, "") } $1 == n { f = 1 } END { exit !f }' "$PW_LIST" && continue
    # A last line typed without a newline would get the name glued to it.
    [ -s "$PW_LIST" ] && [ -n "$(tail -c1 "$PW_LIST")" ] && echo >>"$PW_LIST"
    echo "$canon" >>"$PW_LIST"
    echo ":: Watching $canon"
  done
}


# pw_watch_remove <canonical name>... — drops its line from watch.txt.
pw_watch_remove() {
  local n tmp
  pw_list_init || return 1
  tmp=$(mktemp)
  for n in "$@"; do
    awk -v n="$n" '{ l = $0; sub(/#.*/, "", l); split(l, f, " ") } f[1] != n' "$PW_LIST" >"$tmp" &&
      ! cmp -s "$tmp" "$PW_LIST" && cat "$tmp" >"$PW_LIST" && echo ":: Not watching $n anymore"
  done
  rm -f "$tmp"
}

# pw_pause <pid> / pw_resume — around the installer's installs: no "new
# packages" question while <pid> runs, and what it installed is not asked about
# later (the snapshot is taken again).
pw_pause() {
  pw_ask_on || return 0
  echo "$1" >"$PW_STATE/paused"
}

pw_resume() {
  [ -e "$PW_STATE/paused" ] || return 0
  pw_ask_on && _pw_explicit >"$PW_STATE/known"
  rm -f "$PW_STATE/paused"
}

# Canonical names in watch.txt, one per line (the installer's picker).
pw_watched() {
  [ -r "$PW_LIST" ] || return 0
  awk '{ sub(/#.*/, "") } NF { print $1 }' "$PW_LIST"
}


# ─── Pickers ──────────────────────────────────────────────────────────────────

# _pw_fzf <dir> <label> <Enter does> — picker.sh over <dir>/data.tsv; fills
# <dir>/checked (kept from before: the caller empties it), with the row under
# the cursor when nothing is ticked. Exit 1 on Esc. Without fzf >= 0.59, gum with one line per package.
_pw_fzf() {
  local dir=$1 label=$2 verb=$3 picked key cmd
  local -a pick=(bash "$PW_DIR/picker.sh") names=()
  export PWP_DIR=$dir
  if ! fzf_ready; then
    mapfile -t names < <(awk -F'\t' '$1 == "P" { print $4 }' "$dir/data.tsv")
    mapfile -t names < <(gum choose --no-limit --header "$label (Space: tick, Enter: $verb)" "${names[@]}" </dev/tty)
    [ ${#names[@]} -gt 0 ] || return 1
    for key in "${names[@]}"; do "${pick[@]}" --toggle "P:$key" >/dev/null; done
    return 0
  fi
  cmd=$(printf '%q ' "${pick[@]}")
  fzf_base_opts "$label" "$(fzf_keys "j/k ↑↓" move Space tick Ctrl-A "tick all" "/ Ctrl-F" search)
$(fzf_keys Enter "$verb" Esc back Ctrl-/ "hide preview")
"$'\e[32m'"[x]"$'\e[0m'" ticked   [+N] comes with it, required   "$'\e[33m'"⚠"$'\e[0m'" would break something"
  picked=$("${pick[@]}" --render | SHELL=/bin/bash fzf "${FZF_OPTS[@]}" \
    --header="$("${pick[@]}" --header)" \
    --preview="$cmd --preview {1}" \
    --preview-window='right,45%,wrap' \
    --bind="space:transform:$cmd --toggle {1}" \
    --bind="tab:transform:$cmd --toggle {1}" \
    --bind="ctrl-a:transform:$cmd --all {1}") || return 1
  if ! grep -q . "$dir/checked"; then
    key=$(cut -f1 <<<"$picked")
    [[ $key == P:* ]] || key="P:$(cut -d: -f2 <<<"$key")"
    "${pick[@]}" --toggle "$key" >/dev/null
  fi
}

# The last check's updates; Enter upgrades the ticked ones.
pw_pick_upgrade() {
  local dir="$PW_STATE/pick"
  [ -s "$PW_DATA" ] || return 0
  mkdir -p "$dir" && cp "$PW_DATA" "$dir/data.tsv"
  cp "$PW_REPO" "$dir/repo" 2>/dev/null || : >"$dir/repo"
  : >"$dir/checked"; : >"$dir/breaks"
  PWP_DIR=$dir _pwp_dry_run all hints
  while _pw_fzf "$dir" "Updates: $(grep -c '^P' "$PW_DATA") of $(pw_watched | grep -c .) watched — $(date -r "$PW_DATA" '+%d.%m %H:%M')" upgrade; do
    pw_upgrade "$dir"
    [ $? -eq 3 ] || return 0
  done
}

# _pw_together <pkg>... — the set plus every package that has to move with it,
# one per line. Exit 1 when something without an update in the repos holds one
# back (an AUR package, one dropped from the repos, IgnorePkg).
_pw_together() {
  local i pkg partner dep new
  local -A set=()
  for pkg in "$@"; do set[$pkg]=1; done
  for ((i = 0; i < 25; i++)); do
    new=0
    while IFS=$'\t' read -r pkg partner dep; do
      [ -n "${set[$partner]}" ] && return 1
      [ "$dep" != conflict ] && grep -qxF -- "$partner" "$PWP_DIR/repo" || return 1
      set[$partner]=1 new=1
    done < <(_pwp_breaks "${!set[@]}" | sort -u -t$'\t' -k2,2)
    [ $new -eq 1 ] || { printf '%s\n' "${!set[@]}" | sort; return 0; }
  done
  return 1
}

# _pw_without <pkg>... — the set less what is in conflict, one per line. A
# conflict of something a package pulls in takes out that package.
_pw_without() {
  local pkg out
  local -A set=() bad=()
  for pkg in "$@"; do set[$pkg]=1; done
  while [ ${#set[@]} -gt 0 ]; do
    out=$(_pwp_breaks "${!set[@]}" | cut -f1 | sort -u)
    [ -n "$out" ] || break
    bad=()
    for pkg in $out; do [ -n "${set[$pkg]}" ] && bad[$pkg]=1; done
    if [ ${#bad[@]} -eq 0 ]; then
      for pkg in "${!set[@]}"; do [ -n "$(_pwp_breaks "$pkg")" ] && bad[$pkg]=1; done
    fi
    [ ${#bad[@]} -gt 0 ] || return 1
    for pkg in "${!bad[@]}"; do unset "set[$pkg]"; done
  done
  printf '%s\n' "${!set[@]}" | grep . | sort
}

# _pw_resolve — conflicts in PW_SET (repo packages to upgrade): shows them and
# changes the set as asked. Exit 1: back to the list.
_pw_resolve() {
  local breaks more less added act
  local -a items=()
  breaks=$(_pwp_breaks "${PW_SET[@]}")
  [ -n "$breaks" ] || return 0
  if more=$(_pw_together "${PW_SET[@]}"); then
    mapfile -t more <<<"$more"
    added=$(comm -13 <(printf '%s\n' "${PW_SET[@]}" | sort) <(printf '%s\n' "${more[@]}") | paste -sd' ')
    items+=("Add what has to go with them: $added")
  fi
  if less=$(_pw_without "${PW_SET[@]}"); then
    mapfile -t less < <(grep . <<<"$less")
    items+=("Leave out what conflicts: upgrade ${#less[@]} of ${#PW_SET[@]}")
  fi
  items+=("Back to the list")
  act=$(gum choose --header "These can't be upgraded as ticked:
$(awk -F'\t' '{ print "  ⚠ " $1 ($2 == "-" ? ": " $3 : $3 == "conflict" ? ": conflicts with " $2 : ": " $2 " needs " $3) }' <<<"$breaks")" "${items[@]}" </dev/tty) || return 1
  case $act in
    Add*)
      PW_SET=("${more[@]}") ;;
    Leave*)
      echo ":: Left out: $(comm -23 <(printf '%s\n' "${PW_SET[@]}" | sort) <(printf '%s\n' "${less[@]}") | paste -sd' ')"
      PW_SET=("${less[@]}") ;;
    *) return 1 ;;
  esac
}

# pw_upgrade <picker dir> — the ticked packages and nothing else; the package
# manager adds only what their new versions require. Exit 3: back to the list.
# On Arch the repo packages go through pacman, not yay, which would mark what
# _pw_resolve adds as installed by hand.
pw_upgrade() {
  local dir=$1 extra
  local -a native=() fp=() aurs=()
  local -a PW_SET=()
  mapfile -t native < <(awk -F'\t' -v f="$dir/checked" 'BEGIN { while ((getline l < f) > 0) c[l] = 1 }
    $8 == "native" && ($2 in c) && $5 != "" && !s[$5]++ { print $5 }' "$dir/data.tsv")
  mapfile -t fp < <(awk -F'\t' -v f="$dir/checked" 'BEGIN { while ((getline l < f) > 0) c[l] = 1 }
    $8 == "flatpak" && ($2 in c) { print $5 }' "$dir/data.tsv")
  [ $((${#native[@]} + ${#fp[@]})) -gt 0 ] || { echo ":: Nothing ticked has an update of its own"; return 0; }

  if is_arch; then
    mapfile -t PW_SET < <(_pwp_pkgs ticked)
    mapfile -t aurs < <(printf '%s\n' "${native[@]}" | grep -vxF -f <(printf '%s\n' "${PW_SET[@]}" | grep .) | grep .)
    _pw_resolve || return 3
    [ $((${#PW_SET[@]} + ${#aurs[@]} + ${#fp[@]})) -gt 0 ] || { echo ":: Nothing left to upgrade"; return 0; }
    extra=$([ ${#PW_SET[@]} -eq 0 ] || _pwp_brings "${PW_SET[@]}" | cut -d' ' -f1 | paste -sd' ')
    gum confirm "Upgrade only: $(echo "${PW_SET[@]}" "${aurs[@]}" "${fp[@]}")${extra:+
Required with them: $extra}

No declared conflicts, but the rest of the system stays old. If something doesn't start afterwards (a missing library), a full upgrade fixes it." </dev/tty || return 3
    [ ${#PW_SET[@]} -eq 0 ] || sudo pacman -Sy --needed "${PW_SET[@]}" || return 2
    [ ${#aurs[@]} -eq 0 ] || yay -S --needed "${aurs[@]}" || return 2
  elif is_debian; then
    [ ${#native[@]} -gt 0 ] && { sudo apt-get update && sudo apt-get install --only-upgrade "${native[@]}" || return 2; }
  fi
  [ ${#fp[@]} -eq 0 ] || flatpak update "${fp[@]}" || return 2
  gum spin --title "Checking again..." -- bash "$PW_DIR/pkgwatch.sh" pw_check local
}

# The names waiting in PW_NEW; Enter adds the ticked ones to watch.txt. The
# rest are dropped either way (Esc too), so they aren't asked about again.
pw_pick_new() {
  local dir="$PW_STATE/pick-new" n ver
  [ -s "$PW_NEW" ] || { echo ":: No new packages to look at"; return 0; }
  mkdir -p "$dir"
  while read -r n; do
    if is_arch; then ver=$(pacman -Q "$n" 2>/dev/null | cut -d' ' -f2)
    else ver=$(dpkg-query -W -f='${Version}' "$n" 2>/dev/null); fi
    _pw_row P "P:$n" "" "$n" "$n" "$ver" "" native "" 0 ""
  done <"$PW_NEW" >"$dir/data.tsv"
  : >"$dir/checked"
  if _pw_fzf "$dir" "New packages — watch for updates" watch; then
    pw_watch_add $(sed -n 's/^P://p' "$dir/checked")
  fi
  rm -f "$PW_NEW"
}


# ─── Units and the menu ───────────────────────────────────────────────────────

# Links the units into ~/.config/systemd/user (the installer step and the menu).
pw_units_link() {
  local u units="$HOME/.config/systemd/user"
  mkdir -p "$units"
  for u in "${PW_UNITS[@]}"; do
    create_symlink "$DOTFILES_DIR/systemd/user/$u" "$units/$u" >/dev/null || return 2
  done
  # The plain pkgwatch.service of earlier versions, now a dangling link.
  [ -L "$units/pkgwatch.service" ] && [ ! -e "$units/pkgwatch.service" ] && rm -f "$units/pkgwatch.service"
  systemctl --user daemon-reload
}

pw_on() {
  case $1 in
    timer | path) systemctl --user is-enabled "pkgwatch.$1" &>/dev/null ;;
    ask) pw_ask_on ;;
  esac
}

# pw_enable <timer|path|ask>. ask lives on path's runs, so it turns path on;
# it starts from what's installed now, so nothing old is asked about.
pw_enable() {
  case $1 in
    timer | path) pw_units_link && systemctl --user enable --now "pkgwatch.$1" ;;
    ask)
      pw_on path || pw_enable path || return
      mkdir -p "$PW_STATE" && _pw_explicit >"$PW_STATE/known" && touch "$PW_STATE/ask"
      ;;
  esac
}

pw_disable() {
  case $1 in
    timer | path) systemctl --user disable --now "pkgwatch.$1" ;;
    ask) rm -f "$PW_STATE/ask" "$PW_STATE/known" "$PW_NEW" ;;
  esac
}

# pkgwatch [pick|new] — "pick" (the updates notification) starts in the
# picker, "new" (the new-packages one) in the list of new packages. The report
# is the menu's header: gum redraws it and clears it on leaving, so it isn't
# printed again after every entry.
pkgwatch() {
  require_gum pkgwatch || return 1
  local act what
  local -a items=()
  case $1 in
    pick) pw_pick_upgrade ;;
    new) pw_pick_new ;;
  esac
  while true; do
    items=("Check now — then pick what to upgrade")
    [ -s "$PW_NEW" ] && items+=("New packages: $(grep -c . "$PW_NEW") — pick which to watch")
    items+=("Edit the list — watch.txt")
    for what in "timer:Check after login and every 6 h" "path:Check again after package syncs, installs, upgrades" \
      "ask:Ask to watch packages installed by hand"; do
      if pw_on "${what%%:*}"; then items+=("${what#*:}: on — turn off"); else items+=("${what#*:}: off — turn on"); fi
    done
    act=$(gum choose --header "pkgwatch $(pw_show)" "${items[@]}" "🚪 Exit" </dev/tty) || return 0
    case $act in
      Check*)
        gum spin --title "Checking..." -- bash "$PW_DIR/pkgwatch.sh" pw_check && pw_pick_upgrade
        ;;
      New*) pw_pick_new ;;
      Edit*) pw_list_init && "${EDITOR:-nvim}" "$PW_LIST" ;;
      "Check after login"*": on —"*) pw_disable timer ;;
      "Check after login"*) pw_enable timer ;;
      "Check again"*": on —"*) pw_disable path ;;
      "Check again"*) pw_enable path ;;
      "Ask"*": on —"*) pw_disable ask ;;
      "Ask"*) pw_enable ask ;;
      *) return 0 ;;
    esac
  done
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then "$@"; fi

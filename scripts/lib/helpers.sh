#!/bin/bash
#
# Generic reusable helpers: the universal menu, execute_*, create_symlink, the
# package selection engine, and system_update. Sourced via common.sh, which
# loads lib/gum.sh first — do not source gum.sh here.
# App/system-specific config logic lives in scripts/install/{system,apps}/, not here.

declare -A SELECTED_PACKAGES
declare -A SELECTED_DEPS          # parent canonical name → its picked dependency lines
declare -A ACTION_STATUS
STEP_FAILED=0                     # set by any failed action inside a config step
declare -A _PKG_SPEC
declare -A _PKG_INSTALLED _PKG_UPGRADABLE _PKG_REAL


# ─── Universal menu ───────────────────────────────────────────────────────────
#
# menu <back_label> <entry>...
#
#   entry = "Label|function"          — run `function` when picked
#           "Label|function|guard"    — same, but hidden unless the guard passes
#           "Label|function arg"      — the function with fixed arguments
#
#   guard = tok[+tok...]   all tokens must pass
#     distro:<id>   matches $DISTRO or $DISTRO_FAMILY  (distro:arch, distro:debian)
#     test:<func>   runs the shell function, uses its exit status
#     <anything>    `command -v` — a bare name or an absolute path
#
# Each entry maps a display label (decoupled from the function name) to a
# function. A function may itself call `menu` again to open a submenu — the
# submenu's own back button returns to this one. The <back_label> entry (e.g.
# "⬅ Back", "Continue") is always appended last; picking it returns 0.
# Per-function ✓/✗ status is tracked and shown.
guard_passes() {
  local tok
  for tok in ${1//+/ }; do
    case "$tok" in
      distro:*)
        local want="${tok#distro:}"
        [ "$want" = "$DISTRO" ] || [ "$want" = "$DISTRO_FAMILY" ] || return 1
        ;;
      test:*)
        "${tok#test:}" || return 1
        ;;
      *)
        command -v "$tok" &>/dev/null || return 1
        ;;
    esac
  done
}


menu() {
  local back_label="$1"; shift
  local entries=("$@")

  require_gum "menu" || return 1

  while true; do
    local options=() funcs=()

    for e in "${entries[@]}"; do
      local label="${e%%|*}"
      local rest="${e#*|}"
      local func="${rest%%|*}"
      local guard=""
      [ "$rest" != "$func" ] && guard="${rest#*|}"

      if [ -n "$guard" ] && ! guard_passes "$guard"; then
        continue
      fi

      local mark="  "
      [ "${ACTION_STATUS[$func]}" = "✓" ] && mark="✓ "
      [ "${ACTION_STATUS[$func]}" = "✗" ] && mark="✗ "

      options+=("$mark$label")
      funcs+=("$func")
    done

    options+=("$back_label")

    local choice
    choice=$(gum_choose_wrapper --height 30 "${options[@]}")

    local rc=$?
    [ $rc -eq 130 ] && exit 130   # Ctrl+C → quit the whole menu immediately
    [ $rc -ne 0 ] && exit 130     # Esc / cancel → quit the whole menu
    [ "$choice" = "$back_label" ] && return 0

    local i
    for i in "${!funcs[@]}"; do
      if [ "${options[$i]}" = "$choice" ]; then
        STEP_FAILED=0
        # The function field may carry words after the name ("pkg_ask info").
        local -a call
        read -ra call <<< "${funcs[$i]}"
        "${call[@]}"
        local rc=$?
        # A step returns its last command's status; an earlier failed action
        # inside it would otherwise still show ✓.
        [ $rc -eq 0 ] && [ "$STEP_FAILED" -eq 1 ] && rc=2
        if [ $rc -eq 0 ]; then
          ACTION_STATUS[${funcs[$i]}]="✓"
        elif [ $rc -eq 1 ]; then
          ACTION_STATUS[${funcs[$i]}]=""
        else
          ACTION_STATUS[${funcs[$i]}]="✗"
        fi
        break
      fi
    done
  done
}


# fish_apply <fish command> — run a command in the calling fish shell.
# A bash child can't change its parent's env (and `exec fish` from here only
# nests a new fish inside the old one), so the fish wrapper passes a file in
# DOTFILES_FISH_OUT and sources it after this script exits. Without a wrapper
# (e.g. the asd menu) the change still lands in config.fish for new terminals.
fish_apply() {
  if [ -n "$DOTFILES_FISH_OUT" ]; then
    printf '%s\n' "$1" >> "$DOTFILES_FISH_OUT"
  else
    echo ":: Open a new terminal to apply the change"
  fi
}


# Quote a value for fish: inside '...' only \ and ' need escaping.
fish_quote() {
  local s="${1//\\/\\\\}"
  printf "'%s'" "${s//\'/\\\'}"
}


# ─── packages.txt parsing ─────────────────────────────────────────────────────
#
# One line per package — add it once and it works on both distros:
#
#   <canonical> [<distro>:<backend>[=<value>]]... [(description)]
#
# <canonical> is the Arch name and the key everything else uses. An override
# tail is only needed when a distro actually differs:
#
#   neovim                                    same name everywhere
#   sqlite                 ubuntu:apt=sqlite3
#   zen-browser-bin        ubuntu:flatpak=app.zen_browser.zen
#   clipse                 ubuntu:source=clipse
#   anyrun                 ubuntu:skip        no equivalent, don't try
#
# backend ∈ apt | aur | pacman | flatpak | snap | url | ppa | source | skip
#   apt/aur/pacman  → "native", the distro's own package manager
#   url             → download a .deb/.pkg.tar.zst and install it natively
#   ppa             → a modifier, not a method: adds the repo, then installs
#                     normally. Pair it with apt= when the name also differs:
#                       dux-greeter-bin  ubuntu:ppa=duxlabs/dux-repo ubuntu:apt=dux-greeter
#                     Repeat it when the package's dependencies live in a
#                     second PPA (dux-shell).
#   source          → escape hatch for the rare package that needs real logic;
#                     runs install_source_<value> from install/sources.sh
#
# No override for the running distro → native, canonical name.
# The picker never shows the override tail, so both machines see the same list.
#
# A line starting with "-" is a dependency of the package line above it:
#
#   swayimg                ubuntu:source=swayimg (view images)
#   - imagemagick (saving rotation of other formats)
#
# The picker lists only the parents; picking one opens its dependencies, all
# pre-checked. Unpicking the parent drops them. Same tail syntax as any line.

# Split a line into its canonical name (_PKG_NAME) and override tail (_PKG_TAIL).
# Package names never contain "(", descriptions always start with one.
_split_package_line() {
  local head="${1%%(*}"
  head="${head#-}"                 # dependency marker, see the format above
  read -r _PKG_NAME _PKG_TAIL <<< "$head"
}


load_package_index() {
  [ -n "$_PKG_INDEX_LOADED" ] && return 0

  # Without it every package would silently resolve to the native default.
  [ -r "$INSTALL_DIR/packages.txt" ] || {
    echo ":: Cannot read $INSTALL_DIR/packages.txt" >&2
    return 1
  }

  local line
  while IFS= read -r line; do
    case "$line" in '' | '#'*) continue ;; esac
    _split_package_line "$line"
    [ -n "$_PKG_NAME" ] && _PKG_SPEC["$_PKG_NAME"]="$_PKG_TAIL"
  done < "$INSTALL_DIR/packages.txt"

  _PKG_INDEX_LOADED=1
}


# resolve_package <canonical> → "<backend>␟<value>␟<repo>␟<bin>"  (␟ = \x1f)
#   backend ∈ native | flatpak | snap | url | source | skip
#   repo is empty unless ppa= tokens asked for some (joined with commas, in
#   order); bin is empty unless a bin=
#   token named the command a flatpak should be callable as (default: the
#   canonical name minus "-bin", see install_packages).
#   Fields are split on \x1f, not tab: tab is IFS whitespace, so `read` would
#   collapse empty fields and shift every column after them.
resolve_package() {
  load_package_index || return 1

  local name="$1" tok backend value
  local repo="" bin="" out_backend="" out_value=""

  for tok in ${_PKG_SPEC["$name"]}; do
    case "$tok" in
      "$DISTRO":* | "$DISTRO_FAMILY":*) ;;
      *) continue ;;
    esac

    tok="${tok#*:}"
    backend="${tok%%=*}"
    value="${tok#*=}"
    [ "$backend" = "$value" ] && value="$name"   # bare "ubuntu:skip", no =value

    case "$backend" in
      ppa | repo) repo+="${repo:+,}$value"; continue ;;
      bin) bin="$value"; continue ;;
      apt | aur | pacman) backend="native" ;;
    esac

    out_backend="$backend"
    out_value="$value"
  done

  printf '%s\x1f%s\x1f%s\x1f%s\n' "${out_backend:-native}" "${out_value:-$name}" "$repo" "$bin"
}


# Strip the override tail for display, keeping "<name> (description)".
# Lines without a tail are passed through untouched so their alignment survives.
_package_display_line() {
  local line="$1" head desc
  head="${line%%(*}"
  desc="${line:${#head}}"

  _split_package_line "$line"

  if [ -z "$_PKG_TAIL" ]; then
    printf '%s\n' "$line"
  elif [ -n "$desc" ]; then
    printf '%s %s\n' "$_PKG_NAME" "$desc"
  else
    printf '%s\n' "$_PKG_NAME"
  fi
}


# ─── Installed / upgradable status for the picker ─────────────────────────────
#
# Collected once per picker session, in a few bulk queries instead of one per
# package. Keys are the names this distro installs (resolve_package's value):
# package names for native, app ids for flatpak.

load_package_status() {
  _PKG_INSTALLED=() _PKG_UPGRADABLE=() _PKG_REAL=()
  local name backend value repo bin
  local -a native=()

  # package_mark asks installed_source_<name> for custom installers. The
  # installer has sources.sh loaded already; the fzf picker runs on its own.
  declare -F installed_source_clipse >/dev/null || . "$SYSTEM_DIR/sources.sh"

  load_package_index || return 1
  for name in "${!_PKG_SPEC[@]}"; do
    IFS=$'\x1f' read -r backend value repo bin < <(resolve_package "$name")
    [ "$backend" = native ] && native+=("$value")
  done

  echo ":: Checking installed packages and available updates..."

  if is_arch; then
    # pacman -T prints the deps NOT satisfied by what is installed — and it
    # resolves provides, so dux-shell counts as installed via dms-shell-bin.
    local -A missing=()
    while IFS= read -r value; do missing["$value"]=1; done < <(pacman -T "${native[@]}" 2>/dev/null)
    local -a present=() real=()
    for value in "${native[@]}"; do
      [ -n "${missing[$value]}" ] || { _PKG_INSTALLED["$value"]=1; present+=("$value"); }
    done
    # Updates are listed under the package that is really installed
    # (obs-studio-git for obs-studio), so map each name to it. -Qq resolves
    # provides and answers in argument order; every name here is installed.
    mapfile -t real < <(pacman -Qq "${present[@]}" 2>/dev/null)
    if [ ${#real[@]} -eq ${#present[@]} ]; then
      local i
      for i in "${!present[@]}"; do _PKG_REAL["${present[$i]}"]="${real[$i]}"; done
    fi
    # -Qu reads the local sync db (current after the pre-install update);
    # yay -Qua asks the AUR.
    while read -r value _; do _PKG_UPGRADABLE["$value"]=1; done < <(
      pacman -Qu 2>/dev/null
      command -v yay &>/dev/null && yay -Qua 2>/dev/null
    )
  elif is_debian; then
    while read -r value; do _PKG_INSTALLED["$value"]=1; done < <(
      dpkg-query -W -f='${db:Status-Status} ${Package}\n' 2>/dev/null | awk '$1 == "installed" { print $2 }')
    while IFS=/ read -r value _; do _PKG_UPGRADABLE["$value"]=1; done < <(
      apt list --upgradable 2>/dev/null | tail -n +2)
  fi

  if command -v flatpak &>/dev/null; then
    while read -r value; do _PKG_INSTALLED["$value"]=1; done < <(flatpak list --app --columns=application 2>/dev/null)
    while read -r value; do _PKG_UPGRADABLE["$value"]=1; done < <(flatpak remote-ls --updates --columns=application 2>/dev/null)
  fi
}


# package_mark <canonical> → "✓ ↑" (installed, update available), "✓"
# (installed), or nothing. Skipped-on-this-distro packages get nothing.
package_mark() {
  local backend value repo bin
  IFS=$'\x1f' read -r backend value repo bin < <(resolve_package "$1")

  case "$backend" in
    native | flatpak)
      [ -n "${_PKG_INSTALLED[$value]}" ] || return 0
      [ -n "${_PKG_UPGRADABLE[${_PKG_REAL[$value]:-$value}]}" ] && echo "✓ ↑" || echo "✓"
      ;;
    source)
      declare -F "installed_source_$value" >/dev/null \
        && "installed_source_$value" && echo "✓"
      ;;
  esac
  return 0
}


# Raw packages.txt lines of one category (override tails included).
_category_lines() {
  awk -v category="$1" '
    BEGIN { p=0 }
    /^#/ {
        if (p) { exit }
        gsub(/^#[ \t]*/, "");   # not \s: Ubuntu ships mawk, which lacks it
        sub(/[ \t]*\|.*$/, "");  # drop the " | guard" part of the header
        if ($0 == category) { p=1 }
        next
    }
    p && NF { print }
  ' "$INSTALL_DIR/packages.txt"
}


# Dependency lines of <parent> in <category>, "-" marker stripped.
_package_deps() {
  local line in_parent=0
  while IFS= read -r line; do
    if [[ $line == -* ]]; then
      [ $in_parent -eq 1 ] || continue
      line="${line#-}"
      printf '%s\n' "${line#"${line%%[![:blank:]]*}"}"
    else
      _split_package_line "$line"
      [ "$_PKG_NAME" = "$2" ] && in_parent=1 || in_parent=0
    fi
  done < <(_category_lines "$1")
}


# "(installed/total)" for a category; skipped-on-this-distro packages don't count,
# and neither do dependencies — the counter is about what the picker lists.
category_counter() {
  local line backend value repo bin total=0 done=0
  while IFS= read -r line; do
    [[ $line == -* ]] && continue
    _split_package_line "$line"
    IFS=$'\x1f' read -r backend value repo bin < <(resolve_package "$_PKG_NAME")
    [ "$backend" = skip ] && continue
    total=$((total + 1))
    [ -n "$(package_mark "$_PKG_NAME")" ] && done=$((done + 1))
  done < <(_category_lines "$1")
  echo "($done/$total)"
}


# ─── Package selection engine ─────────────────────────────────────────────────

# fzf picker (install/fzf_picker.sh) when fzf is there: every category on one
# screen. It hands back the names, install_packages shows its plan and asks;
# declining it — or nothing installable — brings the list back with the ticks
# kept. Without fzf, the gum category menu below.
_fzf_package_selection() {
  local state names rc
  local -a picked=()
  state=$(mktemp -d)
  names="$state/names"

  while bash "$INSTALL_DIR/fzf_picker.sh" --pick "$state" "$names"; do
    mapfile -t picked < "$names"
    install_packages "${picked[@]}"
    rc=$?
    [ $rc -eq 1 ] || break
    read -rp ":: Enter: back to the package list " _ </dev/tty
  done
  # The w marks, also when nothing new got installed (an installed package marked).
  if [ -f "$state/watch" ]; then
    local -a add=() del=()
    mapfile -t add < <(comm -13 <(sort "$state/watch.orig") <(sort "$state/watch") | sed 's/^P://')
    mapfile -t del < <(comm -23 <(sort "$state/watch.orig") <(sort "$state/watch") | sed 's/^P://')
    [ ${#add[@]} -gt 0 ] && _pkgwatch pw_watch_add "${add[@]}"
    [ ${#del[@]} -gt 0 ] && _pkgwatch pw_watch_remove "${del[@]}"
  fi
  [ ${#picked[@]} -eq 0 ] && print_styled_message "Skipping package installation"

  rm -rf "$state"
  return 0
}


# Function to handle interactive category selection and package selection
package_category_selection() {
  local package_file="$INSTALL_DIR/packages.txt"

  if fzf_ready; then
    _fzf_package_selection
    return
  fi

  require_gum "package installation" || return 1
  load_package_status

  while true; do
    local categories_array=()
    local category_status=()
    local picked picked_deps suffix line total_picked=0 total_deps=0

    # "✓ " prefix and "· N selected [+M]" = packages and dependencies picked in
    # this category; "(2/4)" = installed.
    while IFS= read -r category; do
      categories_array+=("$category")

      if [ -n "${SELECTED_PACKAGES[$category]}" ]; then
        picked=$(grep -c . <<< "${SELECTED_PACKAGES[$category]}")
        picked_deps=0
        while IFS= read -r line; do
          _split_package_line "$line"
          [ -n "${SELECTED_DEPS[$_PKG_NAME]}" ] || continue
          picked_deps=$((picked_deps + $(grep -c . <<< "${SELECTED_DEPS[$_PKG_NAME]}")))
        done <<< "${SELECTED_PACKAGES[$category]}"
        total_picked=$((total_picked + picked))
        total_deps=$((total_deps + picked_deps))
        suffix=""
        [ $picked_deps -gt 0 ] && suffix=" [+$picked_deps]"
        category_status+=("✓ $category $(category_counter "$category") · $picked selected$suffix")
      else
        category_status+=("  $category $(category_counter "$category")")
      fi
    done < <(get_all_categories)

    category_status+=("⏭️ Skip Package Installation")
    category_status+=("🚀 Start Installation")

    print_styled_message "Package Installation
Select Package Categories
(installed/total) per category
Selected: $total_picked package(s) + $total_deps dependencies
Navigate with arrows, ENTER to confirm"
    echo ""

    local choice
    choice=$(gum_choose_wrapper --height 30 "${category_status[@]}")

    if [ $? -ne 0 ]; then
      echo ""
      continue
    fi

    if [ "$choice" = "🚀 Start Installation" ]; then
      start_package_installation
      _gum_watch_selected
      break
    elif [ "$choice" = "⏭️ Skip Package Installation" ]; then
      print_styled_message "Skipping package installation"
      break
    else
      # Strip the "✓ " / "  " prefix, " · N selected [+M]" and " (n/m)" added above.
      local clean_choice="${choice#✓ }"
      clean_choice="${clean_choice#  }"
      clean_choice="${clean_choice% \[+*\]}"
      clean_choice="${clean_choice% · * selected}"
      clean_choice="${clean_choice% (*/*)}"
      select_packages_for_category "$clean_choice"
    fi
    echo ""
  done
}


# pkgwatch (scripts/functions/pkgwatch) in its own process: it sources
# common.sh itself and keeps its state there.
_pkgwatch() {
  [ -f "$FUNCTIONS_DIR/pkgwatch/pkgwatch.sh" ] || return 0
  bash "$FUNCTIONS_DIR/pkgwatch/pkgwatch.sh" "$@"
}


# Without fzf: after installing, which of the picked packages pkgwatch should
# check for updates; the ones it already watches come ticked.
_gum_watch_selected() {
  local category line chosen
  local -a parents=() pre=() keep=()
  local -A watched=()
  while IFS= read -r line; do [ -n "$line" ] && watched[$line]=1; done < <(_pkgwatch pw_watched)
  for category in "${!SELECTED_PACKAGES[@]}"; do
    while IFS= read -r line; do
      _split_package_line "$line"
      [ -n "$_PKG_NAME" ] || continue
      parents+=("$_PKG_NAME")
      [ -n "${watched[$_PKG_NAME]}" ] && pre+=(--selected "$_PKG_NAME")
    done <<< "${SELECTED_PACKAGES[$category]}"
  done
  [ ${#parents[@]} -gt 0 ] || return 0
  chosen=$(gum choose --no-limit "${pre[@]}" --header "Watch for updates with pkgwatch? (Space ticks, Enter)" \
    "${parents[@]}" </dev/tty) || return 0
  mapfile -t keep <<< "$chosen"
  local -a add=() del=()
  local -A picked=()
  for line in "${keep[@]}"; do [ -n "$line" ] && picked[$line]=1; done
  for line in "${parents[@]}"; do
    if [ -n "${picked[$line]}" ]; then [ -n "${watched[$line]}" ] || add+=("$line")
    else [ -n "${watched[$line]}" ] && del+=("$line"); fi
  done
  [ ${#add[@]} -gt 0 ] && _pkgwatch pw_watch_add "${add[@]}"
  [ ${#del[@]} -gt 0 ] && _pkgwatch pw_watch_remove "${del[@]}"
  return 0
}


# Category names from packages.txt, minus those whose header guard fails.
# Header: "# <name>" or "# <name> | <guard>" — same guard syntax as menu().
get_all_categories() {
  local header name guard
  while IFS= read -r header; do
    IFS='|' read -r name guard <<< "${header#\#}"
    read -r name <<< "$name"     # read trims surrounding whitespace
    read -r guard <<< "$guard"
    [ -n "$guard" ] && ! guard_passes "$guard" && continue
    printf '%s\n' "$name"
  done < <(grep '^#' "$INSTALL_DIR/packages.txt")
}


start_package_installation() {
  local -a names=()
  local category line

  print_styled_message "Preparing to install selected packages..."
  echo ""

  local -A seen=()
  local parent dep

  # A dependency shared by two parents (wl-clipboard) is installed once.
  _add_name() {
    _split_package_line "$1"   # trims the description and any padding
    [ -n "$_PKG_NAME" ] && [ -z "${seen[$_PKG_NAME]}" ] || return 0
    seen[$_PKG_NAME]=1
    names+=("$_PKG_NAME")
  }

  for category in "${!SELECTED_PACKAGES[@]}"; do
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      _add_name "$line"
      parent="$_PKG_NAME"
      while IFS= read -r dep; do
        [ -n "$dep" ] && _add_name "$dep"
      done <<< "${SELECTED_DEPS[$parent]}"
    done <<< "${SELECTED_PACKAGES[$category]}"
  done

  install_packages "${names[@]}"
}


# install_packages <canonical>... — the single entry point for installing
# anything listed in packages.txt, so every caller gets the per-distro mapping
# (PPAs, flatpak, source builds) instead of a raw pkg_install.
#
# Plan first, then execute. resolve_package sorts every name into a bucket per
# backend, so one run can mix repo packages, flatpaks and source builds.
install_packages() {
  local -a native=() flat=() snaps=() urls=() src=() skipped=()
  local -A repos=() flat_bin=()
  local name repo value_repo backend value bin
  _detect_pkg_mgr   # yay may have been installed earlier in this run

  for name in "$@"; do
    IFS=$'\x1f' read -r backend value repo bin < <(resolve_package "$name")
    for value_repo in ${repo//,/ }; do repos["$value_repo"]=1; done
    # A flatpak gets a shim named like the native command; the canonical name
    # minus "-bin" is right for all but a few (bin=code for VS Code).
    [ "$backend" = flatpak ] && flat_bin["$value"]="${bin:-${name%-bin}}"

    case "$backend" in
      native)  native+=("$value") ;;
      flatpak) flat+=("$value")   ;;
      snap)    snaps+=("$value")  ;;
      url)     urls+=("$value")   ;;
      source)  src+=("$value")    ;;
      skip)    skipped+=("$name") ;;
    esac
  done

  local total=$(( ${#native[@]} + ${#flat[@]} + ${#snaps[@]} + ${#urls[@]} + ${#src[@]} ))
  if [ $(( total + ${#skipped[@]} )) -eq 0 ]; then
    print_error_message "No packages selected!"
    return 1
  fi

  [ ${#repos[@]}  -gt 0 ] && echo "  • repos:   ${!repos[*]}"
  [ ${#native[@]} -gt 0 ] && echo "  • $PKG_MGR:  ${native[*]}"
  [ ${#flat[@]}   -gt 0 ] && echo "  • flatpak: ${flat[*]}"
  [ ${#snaps[@]}  -gt 0 ] && echo "  • snap:    ${snaps[*]}"
  [ ${#urls[@]}   -gt 0 ] && echo "  • url:     ${urls[*]}"
  [ ${#src[@]}    -gt 0 ] && echo "  • source:  ${src[*]}"
  # Loudly: a skipped package looks installed otherwise.
  [ ${#skipped[@]} -gt 0 ] && echo "  • SKIPPED on $DISTRO (no equivalent): ${skipped[*]}"
  echo ""

  if [ $total -eq 0 ]; then
    print_error_message "Nothing to install on $DISTRO"
    return 1
  fi

  print_styled_message "Total: $total packages"
  confirm_action "start installation" || return 1
  # No pkgwatch "installed by hand — watch it?" popups for what this run puts in.
  _pkgwatch pw_pause $$

  # Collect failures instead of aborting — one bad AUR build should not stop
  # the flatpaks behind it.
  local -a failed=()

  # Repos first — a package from a PPA cannot install before its PPA is added.
  for repo in "${!repos[@]}"; do
    print_styled_message "Adding repository $repo"
    add_repo "$repo" || failed+=("repo:$repo")
  done

  # apt and pacman abort the whole transaction on one unknown name, so filter
  # first. Checked only now, after the repos: PPA packages are invisible before.
  if [ ${#native[@]} -gt 0 ]; then
    local -a available=()
    echo ":: Checking availability of ${#native[@]} packages..."
    for value in "${native[@]}"; do
      if pkg_available "$value"; then
        available+=("$value")
      else
        print_error_message "Not found in $PKG_MGR repos: $value"
        failed+=("missing:$value")
      fi
    done
    native=("${available[@]}")
  fi

  if [ ${#native[@]} -gt 0 ]; then
    print_styled_message "Installing ${#native[@]} packages with $PKG_MGR"
    pkg_install "${native[@]}" || failed+=("$PKG_MGR")
  fi

  if [ ${#flat[@]} -gt 0 ]; then
    print_styled_message "Installing ${#flat[@]} flatpaks"
    for value in "${flat[@]}"; do
      flatpak_install "$value" || failed+=("flatpak:$value")
      # Also for apps installed by an earlier run, so a re-run adds the shim.
      if [ -n "${flat_bin[$value]}" ] && flatpak info "$value" &>/dev/null; then
        flatpak_shim "${flat_bin[$value]}" "$value" || failed+=("shim:${flat_bin[$value]}")
      fi
    done
  fi

  if [ ${#snaps[@]} -gt 0 ]; then
    print_styled_message "Installing ${#snaps[@]} snaps"
    for value in "${snaps[@]}"; do
      snap_install "$value" || failed+=("snap:$value")
    done
  fi

  for value in "${urls[@]}"; do
    print_styled_message "Installing from ${value##*/}"
    url_install "$value" || failed+=("url:$value")
  done

  for value in "${src[@]}"; do
    if ! declare -F "install_source_$value" >/dev/null; then
      print_error_message "No installer for '$value' (expected install_source_$value in $SYSTEM_DIR/sources.sh)"
      failed+=("source:$value")
      continue
    fi
    print_styled_message "Building $value from source"
    "install_source_$value" || failed+=("source:$value")
  done

  _pkgwatch pw_resume

  if [ ${#failed[@]} -gt 0 ]; then
    print_error_message "Failed: ${failed[*]}"
    return 2
  fi

  print_success_message "All packages installed successfully!"
}


# Function to handle package selection for a specific category
select_packages_for_category() {
  local category=$1

  print_styled_message "Selecting packages from: $category
✓ installed   ↑ update available
Navigate with arrows, SPACE to select
ENTER to confirm
ESC or ENTER without selection to cancel"
  echo ""

  local app_list
  app_list=$(get_packages_from_category "$category")

  if [ -z "$app_list" ]; then
    print_error_message "Category '$category' is empty or not found"
    return 1
  fi

  local options_array=()
  while IFS= read -r line; do
    options_array+=("$line")
  done <<<"$app_list"

  local selected

  # Re-select whatever was picked last time, so reopening a category is not a reset.
  if [ -n "${SELECTED_PACKAGES[$category]}" ]; then
    local cmd_args=("--multi" "--height" "15")
    while IFS= read -r pkg; do
      cmd_args+=("--selected" "$pkg")
    done <<<"${SELECTED_PACKAGES[$category]}"

    selected=$(gum_choose_wrapper "${cmd_args[@]}" "${options_array[@]}")
  else
    selected=$(gum_choose_wrapper --multi --height 15 "${options_array[@]}")
  fi

  local exit_code=$?

  if [ $exit_code -ne 0 ]; then
    echo ":: Selection cancelled"
    echo ""
    sleep 1
    return 0
  fi

  if [ -n "$selected" ]; then
    SELECTED_PACKAGES["$category"]="$selected"
    select_dependencies "$category" "$selected"
    local pkg_count=$(echo "$selected" | wc -l)
    print_success_message "Saved $pkg_count package(s) for $category"
  else
    unset SELECTED_PACKAGES["$category"]
    select_dependencies "$category" ""
    echo ":: No packages selected"
  fi

  echo ""
  sleep 1
}


# For every picked parent with dependencies, a second picker with them all
# pre-checked (or as picked last time) to uncheck what isn't wanted. Parents no
# longer picked lose theirs. Esc keeps the pre-checked set.
select_dependencies() {
  local category="$1" selected="$2" line parent options prev chosen
  local -A picked=()
  local -a parents=() args=() option_lines=()

  while IFS= read -r line; do
    [ -n "$line" ] || continue
    _split_package_line "$line"
    picked[$_PKG_NAME]=1
  done <<< "$selected"

  # Collected first: gum must not run inside a loop reading the category.
  while IFS= read -r line; do
    [[ $line == -* ]] && continue
    _split_package_line "$line"
    parents+=("$_PKG_NAME")
  done < <(_category_lines "$category")

  for parent in "${parents[@]}"; do
    if [ -z "${picked[$parent]}" ]; then
      unset "SELECTED_DEPS[$parent]"
      continue
    fi
    options=$(get_package_deps "$category" "$parent")
    [ -n "$options" ] || continue

    if [[ -v SELECTED_DEPS[$parent] ]]; then
      prev="${SELECTED_DEPS[$parent]}"
    else
      prev="$options"
    fi
    args=(--multi --height 15)
    while IFS= read -r line; do
      [ -n "$line" ] && args+=(--selected "$line")
    done <<< "$prev"
    mapfile -t option_lines <<< "$options"

    echo ""
    print_styled_message "$parent — dependencies
All checked: SPACE to uncheck what you don't need
ENTER to confirm"
    echo ""
    if chosen=$(gum_choose_wrapper "${args[@]}" "${option_lines[@]}"); then
      SELECTED_DEPS[$parent]="$chosen"
    else
      SELECTED_DEPS[$parent]="$prev"
    fi
  done
}


# Picker line of one package: "<name> (description)" plus the ✓ / ✓ ↑ mark at
# the end, so the package name stays the first word for parsing.
_picker_line() {
  local mark
  _split_package_line "$1"
  mark=$(package_mark "$_PKG_NAME")
  printf '%s%s' "$(_package_display_line "$1")" "${mark:+  $mark}"
}


# Picker lines of one category — parents only, "[+N]" when one has N dependencies.
get_packages_from_category() {
  local line i=-1
  local -a lines=() deps=()
  while IFS= read -r line; do
    if [[ $line == -* ]]; then
      [ $i -ge 0 ] && deps[i]=$(( ${deps[i]:-0} + 1 ))
    else
      i=$((i + 1))
      lines[i]="$line"
    fi
  done < <(_category_lines "$1")

  for i in "${!lines[@]}"; do
    printf '%s%s\n' "$(_picker_line "${lines[i]}")" "${deps[i]:+  [+${deps[i]}]}"
  done
}


# Picker lines of <parent>'s dependencies in <category>.
get_package_deps() {
  local line
  while IFS= read -r line; do
    printf '%s\n' "$(_picker_line "$line")"
  done < <(_package_deps "$1" "$2")
}


# ─── Execution helpers ────────────────────────────────────────────────────────

# Function to execute a command and check its success
execute_script() {
  "$@"
  check_success "Command execution: $*"
}


# Run a command after confirmation. Return codes follow menu(): 1 = declined
# (no mark), 2 = failed (✗), so a real failure is never shown as skipped.
# Prints the command and lets its output through, then a one-line result.
execute_command() {
  local message=$1
  local script=$2
  local rc

  printf '\n\e[1;35m==>\e[0m \e[1m%s\e[0m\n' "$message"
  confirm_step "$message" || return 1

  printf '\e[90m  → %s\e[0m\n' "${script//$HOME/\~}"
  bash -c ". $HOME/Dotfiles/scripts/lib/common.sh && $script"
  rc=$?
  if [ $rc -eq 0 ]; then
    printf '\e[32m  ✓ %s\e[0m\n' "$message"
  else
    printf '\e[31m  ✗ %s (exit %d)\e[0m\n' "$message" "$rc"
    STEP_FAILED=1
    return 2
  fi
}


# run_substeps <entry>... — a config step made of several actions, each its own
# function. entry = "Label|function|guard[|optional]", same format and guards
# as menu(). The fzf config menu lists them under the step and passes the ticked
# ones in STEP_ONLY (space-separated function names); unset runs every
# applicable one. An "optional" action is a per-machine tweak: it runs only when
# ticked by hand, or in the gum menu where every action asks first.
# Returns 2 when any action failed, 1 when nothing ran, else 0.
run_substeps() {
  local e label func guard opt rc ran=0 failed=0
  for e in "$@"; do
    IFS='|' read -r label func guard opt <<< "$e"
    [ -n "$guard" ] && ! guard_passes "$guard" && continue
    if [ -n "${STEP_ONLY+set}" ]; then
      [[ " $STEP_ONLY " == *" $func "* ]] || continue
    elif [ "$opt" = optional ] && [ -n "$STEPS_CONFIRMED" ]; then
      continue
    fi
    "$func"
    rc=$?
    [ $rc -eq 1 ] || ran=1
    [ $rc -ge 2 ] && failed=1
  done
  [ $failed -eq 1 ] && return 2
  [ $ran -eq 1 ] && return 0
  return 1
}


# Replace <target> with a symlink to <source>. Whatever was there before (a
# real config from another install) is kept as <target>.bak; a stale symlink is
# just replaced.
create_symlink() {
  local source=$1
  local target=$2

  # Target already resolves to source — either our link, or a path inside a
  # symlinked dir (~/.config/hypr/x when ~/.config/hypr -> Dotfiles/hypr).
  # Touching it would move the repo's own file to .bak and self-link it.
  if [ -e "$target" ] && [ "$(realpath "$target")" = "$(realpath "$source")" ]; then
    echo ":: Already linked: $target"
    return 0
  fi

  if [ -L "$target" ]; then
    echo ":: Replacing old symlink $target"
    rm "$target"
  elif [ -e "$target" ]; then
    local backup="${target}.bak"
    # mv into an existing .bak dir would nest instead of rename.
    [ -e "$backup" ] && backup="${target}.bak.$(date +%Y%m%d-%H%M%S)"
    echo ":: Backing up existing $target -> $backup"
    mv "$target" "$backup" || return 2
  fi

  mkdir -p "$(dirname "$target")"
  ln -s "$source" "$target"
  check_success "Created symlink from $source to $target"
}


# Reused by install.sh and post_install.sh
system_update() {
  execute_command "Update the system" 'pkg_upgrade'
}

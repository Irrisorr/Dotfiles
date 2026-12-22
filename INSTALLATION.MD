# Scripts Documentation

The two entry points (`install.sh`, `post_install.sh`) live at the repo root.
Everything else lives under `scripts/`, split so reusable helpers, the installer
data, the everyday aliases, and the backup tool stay separate.

The same scripts run on **Arch** (and its derivatives: CachyOS, EndeavourOS) and
on **Debian/Ubuntu**. The distro is detected at startup; everything that differs
between them goes through `lib/distro.sh` (package managers), `lib/paths.sh`
(file locations) and the per-distro tails in `packages.txt` — no other script
branches on the distro.

```
Dotfiles/
  install.sh         # installer entry point  (./install.sh)
  post_install.sh    # runs once after reboot  (./post_install.sh)
  systemd/user/      # user units config steps link into ~/.config/systemd/user (clipse-prune.service/.timer: configure_clipse;
                     #   pkgwatch.timer/.path, pkgwatch@.service, pkgwatch-popup@.service: configure_pkgwatch)
  etc/               # system files the config steps copy into /etc (udev/hwdb.d: keyboard fixes, configure_hwdb;
                     #   spicetify-reapply.sh + pacman.d/hooks, apt/apt.conf.d: spicetify after Spotify updates, configure_spicetify;
                     #   apparmor.d/postman: user namespaces for Postman's tarball on Ubuntu, install_source_postman;
                     #   modprobe.d/iwlwifi-no-11ax.conf: 802.11ax off for an AP that drops it, the `wifi` alias)
  scripts/
    lib/
      common.sh      # path constants + sources lib/  (source this everywhere)
      distro.sh      # distro detection + package-manager abstraction (pkg_*, flatpak, snap, url, add_repo)
      paths.sh       # resolvers for paths that differ between distros (polkit, portals, sddm, fish, python, console font, zen, vscode)
      gum.sh         # gum bootstrap + UI wrappers
      helpers.sh     # universal menu(), execute_*, create_symlink, package engine, system_update
    wrappers/        # tiny launchers called from WM configs (polkit agent, xdg portals), git (spicetify config filter) or matugen (VS Code, Telegram, Obsidian, Zed theme hooks), plus Chrome's launcher and clipse's history expiry (systemd timer)
    install/
      main.sh        # installer engine: sourcing + core steps + run_final_steps (no menus)
      packages.txt   # package inventory by category, one line per package for both distros
      system/        # system-level config functions (+ sources.sh: custom package installers)
      apps/          # per-app config functions (one file per app)
    functions/       # shell-alias functions shown in the `asd` menu (incl. alias_menu.sh)
      sync/          # an alias that needs its own folder
        sync.sh          # entry point: menu over the modules below
        sync_map.json    # dest -> [sources] mapping (used by modules/map.sh)
        modules/         # one sync per file: map.sh (the map), zen.sh (Sine mod settings), dms.sh (DMS session state)
      copyto/        # copy listed paths to a drive / folder / host
        copyto.sh        # parser, rsync runs, drive picker
        copy.example.txt # header for a new copy.txt
        copy.txt         # what it copies (gitignored)
      pkgwatch/      # update checks for a package list
        pkgwatch.sh      # checks, units' entry points, upgrade, menu
        picker.sh        # fzf callbacks of its pickers (no common.sh: runs on every key press)
        watch.example.txt # header for a new watch.txt
        watch.txt        # the packages it checks (gitignored)
```

## `common.sh` (constants + includes)

Source it at the top of any script:

```bash
. "$HOME/Dotfiles/scripts/lib/common.sh"
```

It exports the path constants — `DOTFILES_DIR`, `PRIVATE_DIR`, `SCRIPTS_DIR`,
`LIB_DIR`, `INSTALL_DIR`, `SYSTEM_DIR`, `APPS_DIR`, `FUNCTIONS_DIR`,
`CONFIG_DIR` — then sources `lib/distro.sh`, `lib/paths.sh`, `lib/gum.sh` and
`lib/helpers.sh` (in that order: the gum bootstrap needs `pkg_install`), so one
line gives you every constant and helper. It is guarded, so re-sourcing it in
the same shell is a no-op.

## `lib/` (reusable helpers)

* **`distro.sh`** — reads `/etc/os-release` (`ID`, then `ID_LIKE`) and sets:
  * `DISTRO` — the raw id (`cachyos`, `ubuntu`, ...)
  * `DISTRO_FAMILY` — `arch` | `debian` | `unknown`. **Branch on this**, not on
    `DISTRO`; `is_arch` / `is_debian` are the shorthands.
  * `PKG_MGR` — `yay` (if installed) or `pacman` on Arch, `apt` on Debian.

  Package functions, one per operation, so no caller ever writes `pacman` or
  `apt` itself: `pkg_install` (`--needed` on Arch), `pkg_refresh` (first thing
  the installer engine offers, before gum: keyrings + full `pacman -Syu` on
  Arch — never a bare `-Sy`, that's a partial upgrade — or `apt update` +
  `apt full-upgrade`), `pkg_sync`, `pkg_upgrade`
  (also runs `flatpak update` when flatpak is present; `-i` keeps every
  manager's prompts — the `upgrade` alias uses it, the installer doesn't), `pkg_installed`,
  `pkg_available`, `pkg_install_hint`. Other backends: `ensure_flatpak` /
  `flatpak_install` (Flathub, `--user`), `snap_install`, `url_install` (download
  a `.deb` / `.pkg.tar.zst` and install it with the native manager, so
  dependencies resolve), `add_repo` (a PPA on Debian, no-op on Arch).
  Standalone — does not source `gum.sh` / `helpers.sh`.
* **`paths.sh`** — resolvers for files that live in different places per distro.
  Each one is a **candidate list, first existing path wins**, Arch's path listed
  first — not an `if is_arch`: `find_polkit_agent` (+ `has_polkit_gnome` /
  `has_polkit_mate` for menu guards), `find_portal_binary`, `sddm_confd_dir`,
  `sddm_themes_dir`, `fish_bin`, `ensure_login_shell` (adds the shell to
  `/etc/shells` before `chsh` — Ubuntu rejects it otherwise), `python_site_dir`,
  `set_console_font`, `zen_profile_root`, `vscode_settings_path` (the native
  package's `settings.json`, or an old flatpak install's while there is no
  `~/.config/Code`; used by `configure_vscode` and `fonts`), `obsidian_vaults`
  (the vaults in Obsidian's `obsidian.json`, native or flatpak, that still
  exist; used by `configure_obsidian` and the snippet hook), `VAULT_DOCUMENTS` +
  `has_vault_documents` (menu guard of `link_documents_to_vault` in
  `system/xdg.sh`: `~/Documents` → link to the vault's `Быт/Документы`), `has_zed` (menu guard: Arch's
  `zeditor` or zed.dev's `zed`). Standalone like `distro.sh`.
* **`gum.sh`** — UI wrappers around `gum` (`gum_choose_wrapper`, `confirm_action`,
  `confirm_step`,
  `print_success_message`, `print_error_message`, `print_styled_message`,
  `check_success`). Installs gum on first use from the distro repos (on Ubuntu
  it is in universe since 26.04).
  `menu` and the package picker **require** gum (`require_gum`); the small
  helpers fall back to plain bash (`read`/`echo`) without it.
  `DOTFILES_NO_GUM_BOOTSTRAP=1` sources it without installing anything.
* **`fzf.sh`** — shared parts of the fzf pickers: `fzf_base_opts` (look, list /
  search modes, cycling, footer), `fzf_keys`, `fzf_visible_keys` /
  `fzf_pos_of` (put the cursor back after a reload — Ubuntu's fzf 0.67 has no
  `--id-nth`), and for the installer `fzf_ready` / `bootstrap_fzf`. Its top
  part needs no `common.sh`: fzf sources it on every key press.
* **`helpers.sh`** — generic, no app-specific code:
  * `menu` — the **universal menu** (see below). One function powers every menu.
  * Execution: `execute_script`, `execute_command`, `create_symlink`:
    * `execute_command "<message>" "<command>"` asks, then runs the command in
      a fresh bash with `common.sh` loaded, printing the command and its output
      and a one-line ✓ / ✗ result. Returns **1** when you decline (no mark in
      the menu) and **2** when the command fails (✗ in the menu).
    * A failed `execute_command` / `check_success` also sets `STEP_FAILED=1`,
      and `menu` shows ✗ for the step even if its function returned 0 — a step
      returns its *last* command's status, so an earlier failed action would
      otherwise still show ✓.
    * `confirm_step "<what>"` is the "run this step?" question at the top of a
      step (`execute_command` uses it too). It is skipped when a whole batch of
      steps was confirmed up front (`STEPS_CONFIRMED=1`). Real decisions inside
      a step (delete backups, overwrite a file) stay `confirm_action`.
    * `run_substeps "<Label|func|guard>"...` — a step made of several actions,
      one function each, same entry format and guards as `menu`. Runs the ones
      whose guard passes (only those named in `STEP_ONLY`, if set); returns 2
      when any failed. `configure_niri` and `configure_hyprland` declare theirs
      in a `<func>_steps` array.
    * `create_symlink <source> <target>` — whatever was at `<target>` before (a
      real config from an earlier install) is moved to `<target>.bak`; if a
      `.bak` already exists, the new one gets `.bak.<date-time>`. A stale
      symlink is simply replaced. If `<target>` already resolves to `<source>`
      it does nothing ("Already linked") — this also protects files reached
      through a linked dir (`~/.config/hypr/x` when `~/.config/hypr` is itself
      a link into Dotfiles). It creates the parent dir, so callers must **not**
      `mkdir -p` the target itself — that would leave an empty `.bak`.
  * Package engine: `package_category_selection`, `get_all_categories`,
    `get_packages_from_category`, `select_packages_for_category`,
    `start_package_installation`, `install_packages` (the one entry point for
    installing anything from `packages.txt`); `load_package_status`,
    `package_mark`, `category_counter` (the ✓ / ↑ marks and counters, see
    `packages.txt` below).
  * `system_update` — reused by both the installer and `post_install.sh`.
  * `fish_apply` / `fish_quote` — hand a fish command back to the calling fish
    shell (used by `set_env` / `delete_env`).

  One-shot, configuration-like logic does **not** live here — it sits where it is
  used (the cyrillic font and yay bootstrap are functions in
  `install/main.sh`; the per-app config is a function in its `install/*/<name>.sh` file).

## The universal `menu`

Every menu in the repo is one function in `lib/helpers.sh`:

```bash
menu <back_label> <entry>...
#   entry = "Label|function"          run `function` when picked
#           "Label|function|guard"    same, but hidden unless the guard passes
```

* **Custom labels** — the label shown in the terminal is decoupled from the
  function name (`"Package manager|package_commands"` shows `Package manager`).
* **Arguments** — words after the function name are passed to it
  (`"q  search installed|pkg_ask q"`); `menu` splits the field with `read -ra`.
* **Guards** — an optional third field hides the entry unless it passes. Several
  tokens can be joined with `+`, and all of them must pass:
  * `<command>` — that command exists (`"Zen Browser|configure_zen|zen-browser"`);
    full paths work too
  * `distro:<id>` — matches `$DISTRO` or `$DISTRO_FAMILY`
    (`"Install yay|install_yay|distro:arch"`)
  * `test:<func>` — runs a shell function and uses its exit status
    (`"Start GNOME polkit agent|start_polkit_gnome|test:has_polkit_gnome"`) —
    for checks that are not a plain command, like a binary that lives at a
    different path per distro
* **Nested menus** — a function passed to `menu` may itself call `menu` again;
  that becomes a submenu with its own back button. When the submenu returns, you
  land back in the parent. No exit-code plumbing — `return` from the loop is all
  it takes. `config_menu` and `package_commands` are exactly this.
* **Back / status** — the `<back_label>` entry (`"⬅️ Back"`, `"🚀 Finish"`) is
  always appended last; picking it returns. Each function's ✓/✗ is tracked and
  shown next to its label on the next pass.

## `install.sh` (root) + `install/main.sh`

The work is split so that **`install.sh` holds only the menus** and
**`install/main.sh` is the engine** — adding a configuration means touching
`install.sh` alone, never the engine.

`install/main.sh` (the engine) is `source`d by `install.sh`. It sources
`common.sh`, sources every config function (`system/*.sh` then `apps/*.sh`),
defines the core-step functions (`install_yay`, `set_cyrillic_font`,
`install_window_manager`), and defines `run_final_steps`. It runs no menu and
nothing top-level on its own.

`install.sh` (the entry point — `./install.sh`) sources the engine, then is just
the two menus and the final call:

```bash
. "$HOME/Dotfiles/scripts/install/main.sh"   # engine: everything except the menus

CONFIG_STEPS=(                               # one entry per config function
  "Niri ecosystem|configure_niri|niri"
  ...
)

config_menu() {                              # the configuration submenu
  # fzf_config.sh --menu with CONFIG_STEPS when fzf_ready, else:
  menu "<─ Back to main menu" "${CONFIG_STEPS[@]}"
}

menu ">>> Finish & continue <<<" \          # the first menu
  "Update system|system_update" \
  "Install yay|install_yay|distro:arch" \
  "Set cyrillic console font|set_cyrillic_font" \
  "Install Window Manager|install_window_manager" \
  "Install packages|package_category_selection" \
  "App / system configuration|config_menu"

run_final_steps                              # defined in the engine
```

* **First menu**: core steps plus `config_menu`. `system_update` (runs
  `pkg_upgrade`) lives in `lib/helpers.sh`; `install_yay`, `set_cyrillic_font`,
  `install_window_manager` are in the engine. `Install yay` only shows on Arch.
  `install_window_manager` goes through `install_packages`, so on Ubuntu niri
  gets its PPA like any other package.
* **`config_menu`**: shows `CONFIG_STEPS` — one entry per config function
  (system first, then apps), each with a guard — in the fzf menu
  (`install/fzf_config.sh --menu`), or with `menu` when fzf is missing. Esc /
  its back button returns to the first menu. **`CONFIG_STEPS` is the one place
  to edit when adding/removing a configuration.**
* **The fzf config menu** groups the steps into System / Apps by the folder
  their function lives in. Space ticks (a step with a `<func>_steps` array
  unfolds its actions, all ticked), Enter asks once for everything ticked — or
  the step under the cursor — then runs each in `script`, so prompts and sudo
  keep a real terminal while the output is logged. `STEPS_CONFIRMED=1` skips
  every `confirm_step`, `STEP_ONLY` carries the ticked actions. The list comes
  back with ✓ / ✗ (same exit codes as `menu`), the step's output in its preview.
* **`run_final_steps`** (in the engine, called by `install.sh` after the menus):
  list every backup `create_symlink` left in `~/.config` (`*.bak` and
  `*.bak.<date>`, dirs and files) and delete them all if you confirm — `find`
  does not follow symlinks, so nothing inside `~/Dotfiles` is touched through a
  linked config dir. Then write and enable the user unit
  `~/.config/systemd/user/dotfiles-post-install.service` (only on this machine,
  `WantedBy=graphical-session.target`): on the next login it runs
  `scripts/wrappers/post-install-once.sh`, which opens the default terminal with
  `post_install.sh` and removes the unit. As a fallback install the one-shot
  post-install fish hook (runs
  `~/Dotfiles/post_install.sh` on the next interactive shell, then deletes
  itself), then ask to reboot. Either way it prints a "configuration complete"
  message — reboot-now warns it's seconds away and that post-install runs on the
  next terminal; no-reboot says a reboot is recommended and post-install will run
  after it.

### How a config file works

Each file in `install/system/` and `install/apps/` defines one or more
`configure_*` functions — a normal sourced shell function, no markers, no eval:

```bash
#!/bin/bash
. "$HOME/Dotfiles/scripts/lib/common.sh"

# Menu guard: kitty
# About: Links the kitty config.
configure_kitty() {
  execute_command "Configure kitty" "create_symlink $HOME/Dotfiles/kitty $HOME/.config/kitty"
}
```

`# About:` is one sentence on what the step does, for the config menu's
preview (`_about` in `fzf_config.sh` reads it from the comment block right
above the function); every step and action has one.

The engine (`main.sh`) sources every such file, so the functions exist; then
`CONFIG_STEPS` (in `install.sh`) lists them with a label and (usually) a guard.
The old top-level `if command -v` check is now the menu's guard field — the
function body assumes its command is present.

**Adding a config step:** write `configure_<name>()` in a file under
`system/` or `apps/` (the engine globs the folder and sources it automatically),
then add one `"Label|configure_<name>|<guard>"` line to `CONFIG_STEPS` in
`install.sh`. The engine is never touched.

A step that does several independent things lists them as actions, one
function each:

```bash
configure_niri_steps=(
  "niri config|_niri_link_config"
  "hyprlock config|_niri_link_hyprlock|hyprlock"
)

configure_niri() {
  run_substeps "${configure_niri_steps[@]}"
}
```

## `post_install.sh` (root entry point)

Runs once after the reboot, triggered by the fish hook in
`~/.config/fish/conf.d/` (which deletes itself after firing). A gum `menu` of
steps that need something done by hand first. `_post_wait <title> <step>...`
prints the numbered steps and waits for Enter (`s` skips):

* `post_obsidian` — Syncthing brings `~/Obsidian`, every vault opened once,
  Obsidian closed → `link_documents_to_vault` (if `Быт/Документы` is there)
  and `configure_obsidian`.
* `post_spicetify` — Spotify started once (it writes `~/.config/spotify/prefs`,
  `has_spotify_prefs`) → the apply / Marketplace / Listening Stats actions of
  `configure_spicetify` (`STEP_ONLY`). In the config menu those actions are
  hidden until the prefs exist, and the step says to come here.
* `post_synthesis` (only on machines that want it) — `syn_install` from
  `functions/spicetify.sh`, then the Synthesis settings in Spotify: Enable
  playback, the placeholder folder, Connection test.
* `post_ime` — iMe started once (writes its `org.ime.desktop._<hash>.desktop`)
  → `_defapps_defaults`, so `tg://` / `ton://` open in it.
* `post_telegram` (guard `test:has_telegram_client`) — copies the path of
  `~/.local/share/matugen/dms.tdesktop-theme` with `wl-copy` and lists where
  to pick it and the font (`ft_ui` from `functions/fonts.sh`).
* `post_gh_auth`, `install_rustdesk` (latest release from GitHub's API:
  `.pkg.tar.zst` / `.deb`), `install_hypr_plugins` (guard `hyprpm`: only with
  Hyprland installed).

Last it offers a reboot.

## `packages.txt`

Categories delimited by `# Name` headers. A header can carry a guard, in the
same syntax as `menu` — the category only shows in the picker when it passes:

```
# niri Ecosystem | niri
# Hypr Ecosystem | hyprland
```

Each header is followed by **one line per package — the same line serves both
distros**:

```
<canonical> [<distro>:<backend>[=<value>]]... [(description)]
```

`<canonical>` is the Arch name. With no tail the package is installed with the
native manager under that name on every distro. A tail is only needed when a
distro actually differs:

```
neovim
sqlite                 ubuntu:apt=sqlite3 (needs for sync private dotfiles)
zen-browser-bin        ubuntu:source=zen (based on firefox | Ubuntu: upstream tarball, updates itself)
niri                   ubuntu:ppa=duxlabs/dux-repo (the compositor itself)
dux-shell              ubuntu:ppa=duxlabs/dux-repo ubuntu:ppa=duxlabs/dms ubuntu:apt=dms (panel bar)
clipse                 ubuntu:source=clipse (clipboard tui manager | Ubuntu: release binary, re-run to update)
anyrun                 ubuntu:skip (app launcher with plugins | Ubuntu: source only)
```

`neovim` has the same name everywhere; `sqlite` is renamed on Ubuntu; Zen is
upstream's tarball (`install_source_zen`); niri and dms come from a PPA (dms under another name as well);
clipse is built by `install_source_clipse`; anyrun is not installed on Ubuntu.
Everything after the name that is not in `(...)` is read as a tail token, so
notes always go inside the parentheses.

* `<distro>` matches `$DISTRO` or `$DISTRO_FAMILY` (`ubuntu:`, `debian:`, `arch:`)
* backends:
  * `apt` / `aur` / `pacman` — native manager, under this name
  * `flatpak=<app id>` — from Flathub. Also gets a shim in `/usr/local/bin`
    (`exec flatpak run <app id>`) named like the native command — the canonical
    name minus `-bin` (`postman-bin` → `postman`), so WM keybinds, menu
    guards and scripts call it the same way on both distros
  * `bin=<command>` — the shim's name when that default is wrong
    (`ubuntu:bin=code` for a VS Code flatpak, whose canonical name
    `visual-studio-code-bin` would give `visual-studio-code`)
  * `snap=<name>` — `<name>:classic` installs it without confinement
    (`--classic`), for IDEs and other tools that need the host
  * `url=<link>` — a `.deb` / `.pkg.tar.zst` installed with the native manager
  * `ppa=<owner/repo>` — a **modifier**, not a method: adds the repo, then the
    package installs natively. Pair it with `apt=` when the name differs too.
    Repeat it when dependencies live in a second PPA: `dms` is in
    `duxlabs/dms`, its runtime in `duxlabs/dux-repo`. `resolve_package` joins
    them with commas, `install_packages` adds each once
  * `source=<name>` — the escape hatch for anything needing a clone, a build or
    a vendor repo: runs `install_source_<name>` from `install/system/sources.sh`.
    Helpers there: `_deb_install <name> <url>` (a vendor `.deb` through apt, so
    dependencies resolve; Chrome's and VS Code's set up their apt repo
    themselves), `_from_flatpak <app id> <shim> [<path> <native path>]...`
    (moves an older Ubuntu flatpak install over to the native one: copies its
    data from `~/.var/app/<app id>/<path>` without overwriting anything,
    removes its `/usr/local/bin` shim, prints the `flatpak uninstall` line)
    (return 0/non-zero). Reach for it last — every other backend needs no code.
    An optional `installed_source_<name>` (returns 0 when installed) lets the
    picker mark it ✓
  * `skip` — nothing to install on this distro
* The picker never shows the tail, so both machines see an identical list.
* Descriptions are optional; package names never contain `(`.
* A line starting with `-` is a **dependency** of the package line above it —
  something that package needs for a feature, not a hard requirement. Same
  tail syntax as any other line:

  ```
  swayimg                ubuntu:source=swayimg (view images)
  - libjpeg-turbo        ubuntu:apt=libjpeg-turbo-progs (lossless JPEG rotation on Ctrl+S)
  - imagemagick (saving rotation of other formats)
  ```

  The picker lists only the parents (`swayimg ... [+2]`). Picking one opens a
  second list with its dependencies **all pre-checked** — uncheck what you
  don't need (Esc keeps them all). Unpicking the parent drops its dependencies;
  unchecking one dependency leaves everything else alone. A dependency several
  packages share (`wl-clipboard` under clipse and dux-shell) is written under
  each and installed once. The `(installed/total)` counter counts parents only.
* The parser sticks to POSIX `awk` / `sed` regexes (`[ \t]`, `[[:blank:]]`, never
  `\s` / `\w`): Arch's `awk` is gawk, but Ubuntu's is **mawk**, which silently
  doesn't match GNU escapes — that once made every category look empty.

**The picker** is `install/fzf_picker.sh` when fzf >= 0.59 is there
(`bootstrap_fzf` in `main.sh` installs it; `fzf_ready` checks it), else the gum
category menu below. fzf shows every category on one screen: Space ticks,
Ctrl-A ticks a whole category, `/` / Ctrl-F search (lib/fzf.sh: in list mode
the input is hidden and j/k move; in search mode every key types). Ticking a
package unfolds its `-` dependencies, all ticked. It hands the names to
`install_packages`, whose plan + "start installation?" is the confirmation —
declining it, or nothing installable, reopens the list with the ticks kept
(the cache and ticks live in a state dir `_fzf_package_selection` passes in).
fzf calls the script back on every key press (`--render`, `--toggle`,
`--watch`, `--preview`), so those modes only read that cache.

`w` (`--watch`) marks a package for pkgwatch: `<state>/watch` holds the marked
`P:` keys, `watch.orig` what `pw_watched` (watch.txt) gave at the start. After
the loop `_fzf_package_selection` adds the new marks (`pw_watch_add`) and drops
the removed ones (`pw_watch_remove`). The gum path asks the same with
`_gum_watch_selected` after `start_package_installation`. `w` is passed to
`fzf_base_opts` as an extra list-mode key, so searching still types it.
`install_packages` calls `pw_pause $$` after its confirm and `pw_resume` at the
end: `pw_ask_check` stays quiet while that pid lives, and resume takes the
`known` snapshot again, so the installer's packages never get the "watch it?"
popup. All pkgwatch calls go through `_pkgwatch` (runs `pkgwatch.sh` as its own
process; nothing when it is missing).

The gum menu marks the same things:

```
Selected: 2 package(s) + 3 dependencies   ← header: everything picked so far
✓ Browsers (3/4) · 2 selected             ← installed / available · picked here
zen-browser-bin (based on firefox)  ✓     ← installed
firefox  ✓ ↑                              ← installed, an update is available
vivaldi (based on chromium)               ← not installed
```

`load_package_status` collects it once per picker session in a few bulk
queries: `pacman -T` (resolves provides, so `obs-studio` counts via
`obs-studio-git`) + `pacman -Qu` + `yay -Qua` on Arch, `dpkg-query` + `apt list
--upgradable` on Ubuntu, `flatpak list` + `flatpak remote-ls --updates` for
flatpaks, and `installed_source_<name>` for custom installers. Packages skipped
on this distro get no mark and don't count. The marks sit at the end of the
line, so the package name is still the first word when the selection is parsed.

**Adding a package:** add one line under its category. Check the Ubuntu name
(`apt-cache policy <name>`, or Flathub for GUI apps) and add a `ubuntu:` tail
only if it differs.

**Installing** goes through `install_packages <canonical>...` (`lib/helpers.sh`)
— the picker (`start_package_installation`) and `install_window_manager` both
call it, so nothing bypasses the per-distro mapping. It:

1. resolves every name (`resolve_package`) into a bucket: repos, native,
   flatpak, snap, url, source, skipped
2. prints the plan — skipped packages are named out loud, otherwise they would
   look installed — and asks once
3. adds the repositories first (a PPA package can't install before its PPA)
4. checks every native name with `pkg_available` — apt and pacman abort the
   whole transaction on a single unknown name, so unknown ones are reported as
   `missing:<name>` and dropped, the rest still install
5. installs the native bucket in one transaction, then flatpaks, snaps, urls and
   source builds
6. collects failures and reports them at the end instead of stopping at the
   first one (returns 2 → ✗ in the menu)

## `wrappers/`

WM configs (`niri/conf/autostart.kdl`, `hypr/conf/autostart.conf`) are shared by
both machines, so they can't hold a binary path that differs per distro — the
polkit agent is under `/usr/lib/polkit-gnome/` on Arch but
`/usr/lib/policykit-1-gnome/` on Ubuntu. They call a wrapper instead, which
resolves the path through `lib/paths.sh`:

* `polkit-agent.sh [gnome|mate]` — starts the polkit agent (falls back to the
  other one)
* `xdg-portals.sh <portal>...` — restarts the xdg-desktop-portal stack (Hyprland
  only; under niri the portals are systemd user units)
* `niri-workspaces.sh` — not a launcher: stays running and moves named niri
  workspaces to their fallback monitor when the connected monitors change
  (`niri msg event-stream`, needs `jq`). Temporary, see "Workspace" in the README

Wrappers source **`paths.sh` only, never `common.sh`**, so the gum bootstrap can
never run during compositor startup, and they exit 0 when nothing is installed
instead of failing the session's autostart.

* `spicetify-config-filter.sh clean|smudge` — not for a WM: git runs it for
  `spicetify/config-xpui.ini` (`.gitattributes`). spicetify writes this
  machine's values into that file (`spotify_path`: `/opt/spotify` on Arch,
  `/usr/share/spotify` on Ubuntu; `prefs_path` with the user name; the
  `[Backup]` Spotify version). `clean` blanks them on commit and saves them in
  `.git/spicetify-machine.ini`; `smudge` puts them back when a pull rewrites the
  file — so one config serves both machines without conflicts. Git runs a
  filter only where it is registered (`git config filter.spicetify-config.*`),
  which `configure_spicetify` does per clone; an unregistered clone just gets the
  blank values, which spicetify fills in on its first run. A size change alone
  makes `git status` list the file with an empty diff: `git add` it (nothing is
  staged; `spicetify-reapply` does it after a Spotify update).
  Per-machine extensions (`local_exts`: `synthesis-spicetify.js`, its file in
  `.gitignore`): `clean` drops them from the `extensions` line, `smudge` adds
  back the ones whose file is in `spicetify/Extensions/` — so installing
  Synthesis on one machine never puts it into the others' config.
* `home-path-filter.sh clean|smudge` — git filter `home-path` for configs that
  only take absolute paths, now `dfiles/bookmarks.json` (Dux files drops a
  bookmark that isn't absolute). `clean` writes this user's `$HOME` as `@HOME@`
  (where a `"` or `/` follows) and the home bookmark's label, the user name, as
  `@USER@`; `smudge` puts them back. Registered per clone by `_niri_dux_files`
  (`_niri_home_path_filter`), which also smudges a file checked out before the
  filter existed. Everything else uses `~` / `$HOME`, which its app expands:
  qt5ct / qt6ct `color_scheme_path`, fastfetch's logo, hyprlock, hyprpaper,
  HyprPanel, fish (`$HOME/.local/bin`; `~/go/bin` in `fish/conf.d/paths.fish`).
* `vscode-soften.sh <roles.json>` — not for a WM either: the `post_hook` of
  `matugen/templates/vscode-soften.json` (`matugen/config.toml`). The template
  renders a few matugen roles (editor / side / raised / popup backgrounds,
  text, comment); the script sets them on fixed keys of DMS's "Dark" and
  default VS Code theme files (`~/.vscode{,-oss}/extensions/danklinux.dms-theme-*/themes`),
  replaces `on_surface` text with `on_surface_variant` lightened a little
  (`lighten: 8`) and sets the comment color. Its output is marked
  (`"dotfilesSoftened": true`), DMS's isn't. DMS writes those files in the
  same matugen run, before or after the hook, so the script patches a file as
  soon as it is unmarked (DMS has written it; within 0.1 s) and after 10 s
  anyway (DMS's VS Code template turned off). The hook runs it detached
  (`setsid -f`) so matugen doesn't wait. VS Code still shows DMS's colors for
  that moment, then ours. The files are JSONC: whole-line `//` comments are
  dropped before `jq`. Every patch starts from DMS's own version, kept in
  `~/.cache/matugen`, so a rerun with other colors doesn't stack on the last
  patch.
* `telegram-theme.sh <colors> <out.tdesktop-theme>` — the `post_hook` of
  `matugen/templates/telegram-colors.tdesktop-theme`. A Telegram palette can't
  carry the chat background, a `.tdesktop-theme` can: it is a zip of
  `colors.tdesktop-theme` and `background.png`. The script draws the background
  (an ImageMagick gradient between the two colors on the template's
  `// chat-background:` line), zips both with `python3 -m zipfile` (no `zip`
  needed on Ubuntu) and moves the zip over `~/.local/share/matugen/dms.tdesktop-theme`
  in one rename — Telegram watches the applied file and reloads it on change,
  so it never sees half a zip. Without `magick` the theme has no background.

* `obsidian-snippet.sh <colors.css>` — the `post_hook` of
  `matugen/templates/obsidian-colors.css`: copies it into
  `.obsidian/snippets/dms-colors.css` of every vault `obsidian_vaults` lists.
  Obsidian watches that folder and reloads the snippet; turning it on is
  `configure_obsidian`'s job, so the hook never fights a user who turned it off.

* `zed-soften.sh <roles.json>` — the `post_hook` of
  `matugen/templates/zed-soften.json`: builds `~/.config/zed/themes/dank-soft.json`
  ("DankShell Soft") from DMS's "DankShell Dark" with `jq` — fixed surface and
  text keys set from the roles, every syntax color picked by its key's prefix
  (keyword → primary, string → tertiary, ...). A separate file, so DMS's stays as
  it is; DMS writes its file in the same run, before or after the hook, so the
  script waits up to 10 s for one written within 5 s of the roles file (run
  detached). Written to a temp file next to it and moved over, so Zed never
  reads half a theme.
* `chrome-theme.sh [args]` — not a hook: the launcher entry `configure_chrome`
  makes (a copy of `google-chrome.desktop` in `~/.local/share/applications`)
  starts Chrome through it. While no Chrome runs (Chrome writes its settings
  back on exit) it writes the wallpaper's seed color (`~/.cache/matugen/chrome-color`)
  into every profile's `Preferences`: `browser.theme.user_color2` (ARGB as a
  signed 32-bit int), `color_variant2` 1 (tonal spot, as DMS's scheme), no
  GTK mode (`extensions.theme.system_theme` 0); then execs
  `/usr/bin/google-chrome-stable`.
* `post-install-once.sh` — run once by `dotfiles-post-install.service`, the user
  unit the installer leaves: disables and deletes that unit and the fish hook,
  waits 3 s for DMS and the portals, and opens `post_install.sh` in the terminal
  `xdg-terminals.list` names first (`defapps`), else kitty / alacritty / foot /
  ghostty / wezterm — through `niri msg action spawn` / `hyprctl dispatch exec`,
  so the terminal and what it starts aren't part of the finished oneshot unit.
* `clipse-prune.sh` — not a hook: run every 5 min by
  `systemd/user/clipse-prune.timer` (`configure_clipse` links and enables it).
  Drops unpinned items of clipse's history older than `pruneAfter` seconds
  (our key in `clipse/config.json`; clipse's own `deleteAfter` stays 0 — in
  1.2.1 it removes by shifting indexes and keeps the images), comparing the
  `recorded` strings (local time, sortable) with a cutoff; writes a temp file
  and moves it over, only when something changed. Then removes images in
  `tempDir` no item names, if older than a minute (`clipse -listen` saves the
  image just before the item).

## `functions/` (aliases + `asd` menu)

One file per alias, named after the function it defines. Each file sources
`common.sh`, defines its function, and ends with a dispatcher that runs the
function only when the file is executed directly (not when sourced):

```bash
#!/bin/bash
. "$HOME/Dotfiles/scripts/lib/common.sh"

# Rain animation
terminal_rain() { terminal-rain "$@"; }

[ "${BASH_SOURCE[0]}" = "$0" ] && terminal_rain "$@"
```

`scripts/functions/alias_menu.sh` (the `asd` menu) sources every `*.sh` under
`functions/` **recursively** (so the functions exist), then lists them in one
`menu` call with labels and guards. Recursion means an alias that needs its own
folder — assets, a JSON config, etc. — just gets a subfolder (e.g.
`functions/sync/`); only its `*.sh` is sourced, anything else is ignored:

```bash
menu "🚪 Exit" \
  "Environment variables (env, JAVA_HOME)|env_commands" \
  "Rain animation|rain_commands|terminal-rain" \
  "Package manager|package_commands"
```

Fish wrappers in `fish/functions/` just run the file and pass arguments:
`bash $HOME/Dotfiles/scripts/functions/terminal_rain.sh $argv`.

`system_packages.sh` defines `update_system` / `upgrade_system` (via `pkg_sync` / `pkg_upgrade`, so the same on both distros), and a `package_commands`
function that opens a submenu (it calls `menu` again). Having more than one entry
point, its dispatcher is generic (`… && "$@"`) so the caller — a fish wrapper or
the asd menu — names which function to run. `package_commands` sources `pkg.sh`
and builds one entry per `PKG_COMMANDS` line (`pkg_ask <name>`, which asks for
the argument), so the pkg commands sit in the same menu as update / upgrade.
`env_commands` (in `set_env.sh`) and `rain_commands` (in `terminal_rain.sh`)
are plain submenus.

`pkg.sh` is one command with subcommands: `PKG_COMMANDS` (name|args|description)
feeds the menu and `pkg help`, `pkg_main` runs `pkg_<name>` for a listed name
only, and every `pkg_<name>` branches on `is_arch` / `is_debian`. The dispatcher
calls `pkg_main "$@"`, so `pkg.fish` passes `$argv` straight through and the asd
menu calls `pkg_ask <name>`. `fish/completions/pkg.fish`
repeats the names — keep it in step with `PKG_COMMANDS`. Lists that change with
the locale are read with `LC_ALL=C` (`pacman -Sl`, `-Qi`, `-Qkk`).

`lnk.sh` doesn't use `create_symlink` (the installer's helper keeps every
backup without asking): `_lnk_make` moves an existing path to `.bak`, links, and
then asks about the backup. It refuses when the original lies inside the link
path (moving that aside would take the original along) and checks "already
linked" against `readlink` before anything else. `lnk dot` = `mv` + `_lnk_make`
back.

`desk.sh` sources `default_apps.sh` for `da_data_dirs` (XDG data dirs, user
first, plus the flatpak exports). `_desk_entries` keeps the first file per id,
like the launcher does, and prints `id path name nodisplay hidden mark mine`
with `-` for no mark: `read` with a tab IFS merges empty fields. `_desk_set`
rewrites one key inside `[Desktop Entry]` only, so `[Desktop Action …]`
sections keep theirs. After every change `update-desktop-database` runs on the
user dir.

`copyto/copyto.sh`: `ct_parse` turns `copy.txt` into `CT_SRC` (source path),
`CT_REL` (path at the destination: the `=>` name, else relative to `~`, else
without the leading `/`) and `CT_EXCL` (newline-separated patterns), plus
`CT_ALL_EXCL` from `exclude:` lines. Tokens are split with `read -a`, so
patterns like `*.log` are never globbed. `_ct_rsync` copies one line: a folder as
`src/` → `dst/` (contents into it), a file as file → file, with `--mkpath`;
restore swaps the two sides. `_ct_opts` picks `-a`, or for FAT-like
filesystems (from `findmnt -T` of the nearest existing parent)
`-rtL --no-perms --no-owner --no-group --modify-window=2`. Drives come from
`lsblk -J` (removable or hotplug, with a filesystem) via jq; recent destinations
are kept in `~/.local/state/copyto/recent`.

`pkgwatch/pkgwatch.sh` checks the packages in `pkgwatch/watch.txt` for updates.
`watch.txt` is gitignored; `pw_list_init` (from `pw_load`, `pw_watch_add` and
the menu's Edit) creates it from `watch.example.txt` when missing.
It reuses the package engine: `load_package_index` reads `packages.txt`, a
`watch.txt` line with a tail overrides that entry in `_PKG_SPEC`, and
`resolve_package` gives this distro's name (native / flatpak / skip). `pw_check
[local]` writes the report and `updates.tsv` to `~/.local/state/pkgwatch/`, in
the format of `picker.sh`: a `P` row per listed package with an update and `N`
rows for what that update pulls in (`_pw_brings`: `pacman -Sp` on
checkupdates' copy, `apt-get -s`). Exit 0 = updates, 1 = none, 2 = couldn't check
(`checkupdates` exits 1 offline). `local` doesn't download: pacman's sync dbs
are copied into checkupdates' copy where newer (`cp -u`), then `checkupdates -n`.

The pickers work like `install/fzf_picker.sh`: `_pw_fzf` runs fzf over
`<dir>/data.tsv`, and fzf calls `picker.sh --render/--toggle/--all/--preview`
on every key press, which keep the ticks in `<dir>/checked` and only read the
files in `<dir>` (no `common.sh`). On Arch `_pwp_breaks` dry-runs the ticked
packages after each tick (`breaks`) and all of them once at the start (`hints`,
the warning before ticking). `pw_pick_upgrade` → `pw_upgrade` upgrades only the
ticked packages: `_pw_resolve` asks about conflicts (exit 3 = back to the list),
then `pacman -Sy --needed` + `yay -S --needed` for the AUR, or `apt-get install
--only-upgrade`, plus `flatpak update`.

The units (`pw_units_link` links them, `pw_enable` / `pw_disable timer|path|ask`
are what the installer step and the menu call):

- `pkgwatch.timer` → `pkgwatch@timer.service`, `pkgwatch.path` (`PathChanged=`
  on `/var/lib/pacman/{sync,local}`, `/var/lib/apt/lists`, `/var/lib/dpkg/status`)
  → `pkgwatch@changed.service`. Both run `pw_service %i` under `flock`;
  `changed` first waits until `db.lck` is gone and no apt/dpkg runs (idle twice,
  5 s apart), checks with `local`, and restarts the popup only when
  `updates.tsv` has a `key version` the `notified` file doesn't. No updates
  closes the popup (`_pw_popup_close`: stop the unit, `CloseNotification` over
  gdbus).
- `pkgwatch-popup@updates|new.service` runs `pw_popup %i`: `stdbuf -oL
  notify-send -p -t 0 -A …`, keeping the id in `popup-<kind>.id` while it's shown
  so a restart replaces it (`-r <id>`). Open starts kitty through `systemd-run
  --user`, outside the popup unit, so a later restart doesn't kill an upgrade.
- `ask` (a flag file in the state dir): `pw_ask_check`, on `changed` runs,
  compares `pacman -Qqe` / `apt-mark showmanual` with the `known` snapshot; new
  names not covered by `watch.txt` (by name, resolved name or provider) go to
  `new` and `pkgwatch-popup@new`. `pw_watch_add` appends to `watch.txt`, on
  Ubuntu under the `packages.txt` name whose `ubuntu:apt=` is that package.

The config step **pkgwatch** (`install/apps/pkgwatch.sh`) installs
`pacman-contrib` / `libnotify` / `glib2` (Ubuntu: `libnotify-bin`,
`libglib2.0-bin`) when missing, then enables the timer, the path unit and,
optionally, asking about new packages.

Files the installer's config steps also source and call (`default_apps.sh`,
`fonts.sh`, `gowall.sh`, `spicetify.sh`, `pkgwatch/pkgwatch.sh`) end in `if [ "${BASH_SOURCE[0]}" = "$0" ];
then "$@"; fi` instead: the `&&` form returns 1 when sourced, which breaks
`. file && func`.

**Adding an alias:** drop a `<name>.sh` file here (or a subfolder with one, if it
needs its own assets) defining its function, then add a `"Label|<func>[|guard]"`
line to the `menu` call in `scripts/functions/alias_menu.sh`.

### `set-env` / `delete-env` and the current shell

All the logic lives in `set_env.sh` / `delete_env.sh`, which write the change to
`config.fish`. A bash child can't change its parent's env, so the fish wrapper
creates a temp file, passes it as `DOTFILES_FISH_OUT`, and after the script
exits sources it — the script puts a `set -gx NAME 'value'` / `set -e -g NAME`
line there via `fish_apply` (in `lib/helpers.sh`). The variable is live in the
current shell right away, no restart. Run from the `asd` menu there is no
wrapper, so the change only shows up in new terminals.

## `functions/sync/` (live configs → Dotfiles)

`sync.sh` is the one entry point: with no arguments it opens an fzf menu (gum
without fzf) of the modules in `modules/`, Space ticks several, Enter runs them;
`sync.sh zen map` runs modules by name without the menu (handy for fish
aliases). A module is `modules/<name>.sh` that sets `SYNC_TITLE` and `SYNC_DESC`
and defines `sync_module`; a new file shows up in the menu on its own. Modules
run in a subshell, so their helper names don't clash. Afterwards `sync.sh` shows
`git status` of Dotfiles — committing is up to you.

- `modules/zen.sh` — picks a Zen profile (from `profiles.ini` under
  `~/.config/zen` or the flatpak dir) and writes the settings of its Sine mods
  to `zen-browser/sine-prefs.js`: only the `prefs.js` lines whose keys the mods
  declare in their `preferences.json` (`"property"`). The mods themselves need no
  copying — the profile's `chrome/` is a symlink to `zen-browser/chrome`.
  `configure_zen` does the other direction, as three actions: link
  `zen-browser/*` into the profile (`chrome/` as a whole; Sine's engine `JS/`,
  `utils/` lands there too and is git-ignored), install Sine through its own
  `updater.sh` with the versions from Sine's `engine.json` (native package only:
  the bootloader goes into the root-owned browser dir via sudo — the step swaps
  its pkexec for sudo, which asks in the terminal), and put
  `sine-prefs.js` back into `prefs.js` (the profile's lines for those keys are
  dropped first; Zen must be closed).
- `modules/dms.sh` — the `DMS_SESSION_KEYS` of `~/.local/state/dms/session.json`
  (wallpaper transition and cycling, lock screen / greeter layout) →
  `dms/session.json`, the wallpaper path with `~`; `_niri_dms_session` merges
  them back.
- `modules/map.sh` — the files listed in `sync_map.json`, described below.

`sync_map.json` (next to `sync.sh`) is an array of objects. Two kinds of entry:

```json
[
  { "dest": "~/Dotfiles-private/zen-browser",
    "sources": ["~/.config/zen/*release*/zen-sessions.jsonlz4", "..."] },

  { "dest": "~/Dotfiles-private/zen-browser",
    "sqlite": "~/.config/zen/*release*/places.sqlite",
    "table": "zen_bookmarks_workspaces" }
]
```

* **file group** (`sources`) — copied with `cp -rf`. Sources may be **files or
  folders**; `~` expands to home and `*` globs are supported (expanded with
  `compgen -G`, so profile dirs with spaces match), so a changing profile-folder
  name still matches.
* **sqlite** (`sqlite` + `table`) — dumps a single table to `<dest>/<table>.sql`
  (e.g. `zen_bookmarks_workspaces`) instead of the whole database. The dump opens
  the DB with `file:<db>?immutable=1` (read-only, no locking), so it works even
  while Zen is running — no "database is locked" error.

Run it as `sync.sh map`, `sync-private`, or from the `asd` menu. It checks its dependencies and
tells you which package to install if one is missing (`jq` is required; `sqlite`
is required only when the map has table entries — those are skipped otherwise).
Before overwriting files that already exist in a dest, you get one
gum selection with **every conflicting file pre-selected** (= will be
overwritten) — unselect the ones you want to keep. An optional `"comment"` field
is ignored.

Nothing restores them automatically: copy what you need back from
`~/Dotfiles-private` by hand.

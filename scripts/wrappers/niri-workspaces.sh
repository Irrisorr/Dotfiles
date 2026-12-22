#!/bin/bash
#
# Named niri workspaces with a fallback monitor. Started by niri
# (niri/conf/autostart.kdl); when the set of connected monitors changes, moves
# each workspace to the first one of its list that is there. The list is in
# niri/conf/workspaces.kdl: the active open-on-output, then the commented ones.
#
# Temporary: niri after 26.04 does this itself with several open-on-output
# lines. How to switch over: README, "Workspace".

CONF="${XDG_CONFIG_HOME:-$HOME/.config}/niri/conf/workspaces.kdl"

# "workspace<TAB>monitor" lines, best monitor first; only workspaces that have
# a fallback.
wanted() {
  awk -F'"' '
    /^[ \t]*workspace[ \t]+"/ { ws = $2; n = m = 0; next }
    ws == "" { next }
    /^[ \t]*open-on-output[ \t]+"/ { main[++n] = $2 }
    /^[ \t]*\/\/[ \t]*open-on-output[ \t]+"/ { spare[++m] = $2 }
    /^[ \t]*}/ {
      if (n + m > 1) {
        for (i = 1; i <= n; i++) print ws "\t" main[i]
        for (i = 1; i <= m; i++) print ws "\t" spare[i]
      }
      ws = ""
    }' "$CONF"
}

# "connector<TAB>make model serial" of the monitors that are on.
monitors() {
  niri msg --json outputs | jq -r 'to_entries[] | select(.value.logical != null)
    | [.key, "\(.value.make) \(.value.model) \(.value.serial // "Unknown")"] | @tsv' | sort
}

workspaces() { niri msg --json workspaces; }

place() {
  local ws want con name now i focused
  local -A target=() got=()
  while IFS=$'\t' read -r ws want; do
    [ -z "${target[$ws]}" ] || continue
    while IFS=$'\t' read -r con name; do
      [[ ${want,,} == "${con,,}" || ${want,,} == "${name,,}" ]] && target[$ws]=$con
    done <<<"$1"
  done < <(wanted)

  focused=$(workspaces | jq -r '.[] | select(.is_focused) | .output')
  while IFS=$'\t' read -r ws now; do
    [ -n "${target[$ws]}" ] && [ "${target[$ws]}" != "$now" ] || continue
    niri msg action move-workspace-to-monitor --reference "$ws" "${target[$ws]}" || continue
    echo "$ws: $now -> ${target[$ws]}"
    got[${target[$ws]}]=1
  done < <(workspaces | jq -r '.[] | select(.name) | [.name, .output] | @tsv')

  for con in "${!got[@]}"; do
    # niri puts a moved workspace next to the active one: back to the order of
    # the config.
    i=0
    while IFS= read -r ws; do
      workspaces | jq -e --arg w "$ws" --arg o "$con" 'any(.[]; .name == $w and .output == $o)' >/dev/null || continue
      i=$((i + 1))
      niri msg action move-workspace-to-index --reference "$ws" "$i"
    done < <(awk -F'"' '/^[ \t]*workspace[ \t]+"/ { print $2 }' "$CONF")
    # A monitor just plugged in shows its empty workspace: show the first one.
    if workspaces | jq -e --arg o "$con" 'any(.[]; .output == $o and .is_active and .name == null and .active_window_id == null)' >/dev/null; then
      niri msg action focus-monitor "$con"
      niri msg action focus-workspace 1
      [ -n "$focused" ] && niri msg action focus-monitor "$focused"
    fi
  done
}

# Only a change of monitors counts: a workspace moved by hand stays there. No
# monitors at all is a moment of sleep or replugging.
last=""
niri msg --json event-stream | while IFS= read -r event; do
  [[ $event == '{"WorkspacesChanged"'* ]] || continue
  cur=$(monitors)
  [ -n "$cur" ] && [ "$cur" != "$last" ] || continue
  last=$cur
  place "$cur"
done

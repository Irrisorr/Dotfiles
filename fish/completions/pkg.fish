# Commands and descriptions match PKG_COMMANDS in scripts/functions/pkg.sh.
function __pkg_installed
    if type -q pacman
        pacman -Qq
    else
        dpkg-query -W -f='${Package}\n'
    end
end

set -l cmds q s i r info files owner provides why deps orphans clean explicit recent history big pacnew check unlock mirrors downgrade fp help
complete -c pkg -f
complete -c pkg -n "not __fish_seen_subcommand_from $cmds" -a q -d 'search installed packages'
complete -c pkg -n "not __fish_seen_subcommand_from $cmds" -a s -d 'search the repos (and the AUR)'
complete -c pkg -n "not __fish_seen_subcommand_from $cmds" -a i -d 'install; no name: pick'
complete -c pkg -n "not __fish_seen_subcommand_from $cmds" -a r -d 'remove with unneeded deps; no name: pick'
complete -c pkg -n "not __fish_seen_subcommand_from $cmds" -a info -d 'version, size, repo, description'
complete -c pkg -n "not __fish_seen_subcommand_from $cmds" -a files -d 'files of a package'
complete -c pkg -n "not __fish_seen_subcommand_from $cmds" -a owner -d 'package owning a file or command'
complete -c pkg -n "not __fish_seen_subcommand_from $cmds" -a provides -d 'package (any) with a file'
complete -c pkg -n "not __fish_seen_subcommand_from $cmds" -a why -d 'what depends on it'
complete -c pkg -n "not __fish_seen_subcommand_from $cmds" -a deps -d 'dependency tree'
complete -c pkg -n "not __fish_seen_subcommand_from $cmds" -a orphans -d 'remove unneeded dependencies'
complete -c pkg -n "not __fish_seen_subcommand_from $cmds" -a clean -d 'clean the package cache'
complete -c pkg -n "not __fish_seen_subcommand_from $cmds" -a explicit -d 'installed by hand, AUR'
complete -c pkg -n "not __fish_seen_subcommand_from $cmds" -a recent -d 'last installs/upgrades [N]'
complete -c pkg -n "not __fish_seen_subcommand_from $cmds" -a history -d 'history of a package'
complete -c pkg -n "not __fish_seen_subcommand_from $cmds" -a big -d 'largest packages [N]'
complete -c pkg -n "not __fish_seen_subcommand_from $cmds" -a pacnew -d '.pacnew / .dpkg-dist configs'
complete -c pkg -n "not __fish_seen_subcommand_from $cmds" -a check -d 'missing or changed files'
complete -c pkg -n "not __fish_seen_subcommand_from $cmds" -a unlock -d 'after a crashed update'
complete -c pkg -n "not __fish_seen_subcommand_from $cmds" -a mirrors -d 'rank the mirrors'
complete -c pkg -n "not __fish_seen_subcommand_from $cmds" -a downgrade -d 'install an older version'
complete -c pkg -n "not __fish_seen_subcommand_from $cmds" -a fp -d 'flatpak: list, unused, search'
complete -c pkg -n "not __fish_seen_subcommand_from $cmds" -a help -d 'list the commands'

complete -c pkg -n "__fish_seen_subcommand_from r info files why deps history check downgrade" -a '(__pkg_installed)'
complete -c pkg -n "__fish_seen_subcommand_from owner provides" -F
complete -c pkg -n "__fish_seen_subcommand_from fp" -a 'list unused search'

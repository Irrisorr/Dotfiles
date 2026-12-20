set -l cmds dot rm ls broken help
complete -c lnk -n "not __fish_seen_subcommand_from $cmds" -a dot -d 'move into Dotfiles, link left behind'
complete -c lnk -n "not __fish_seen_subcommand_from $cmds" -a rm -d 'remove a link, offer its .bak back'
complete -c lnk -n "not __fish_seen_subcommand_from $cmds" -a ls -d 'links in a folder'
complete -c lnk -n "not __fish_seen_subcommand_from $cmds" -a broken -d 'pick broken links to delete'
complete -c lnk -n "not __fish_seen_subcommand_from $cmds" -a help -d 'usage'
complete -c lnk -s y -d 'delete the backup without asking'

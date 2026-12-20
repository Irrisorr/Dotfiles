complete -c copyto -n __fish_use_subcommand -a restore -d 'copy back to the original paths'
complete -c copyto -n __fish_use_subcommand -a edit -d 'open copy.txt'
complete -c copyto -n __fish_use_subcommand -a help -d 'usage'
complete -c copyto -n __fish_use_subcommand -a '(__fish_complete_directories)' -d destination
complete -c copyto -n '__fish_seen_subcommand_from restore' -a '(__fish_complete_directories)'

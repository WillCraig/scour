#compdef scour
# zsh completion for scour.
#
# Source of truth: `scour --help` / `scour optimize` (no args) output from the
# Blood-built binary, cross-checked against docs/SPEC.md. Flags are offered
# only for the subcommands where they are valid — in particular --apply is
# offered only for `clean` and `optimize`, never for scan/analyze/doctor/
# status, and --permanent/--selection-file/--path only for `clean`.
# --category takes a comma-separated list; complete one id at a time and
# type the comma yourself (e.g. --category swift-build,rust-target).

_scour() {
  local context state line
  typeset -A opt_args

  _arguments -C \
    '(-h --help --version)'{-h,--help}'[Print help]' \
    '--version[Print version]' \
    '1: :->cmds' \
    '*:: :->args' && return 0

  case $state in
    cmds)
      _values 'scour command' \
        'scan:Find reclaimable items and report sizes (never modifies anything)' \
        'clean:Like scan, then trashes safe items only with --apply (dry run by default)' \
        'analyze:Read-only largest-paths tree over a target path' \
        'doctor:Check config, git, Full Disk Access, disk space, known locations' \
        'optimize:Run one named maintenance task (dry run by default)' \
        'status:Read-only system/disk pressure readout'
      ;;
    args)
      case $line[1] in
        scan)
          _arguments \
            '--json[Emit schema_version 1 JSON on stdout]' \
            '--progress[Emit NDJSON progress events on stderr]' \
            '--category=[Comma-separated category ids]:category:_values "category" derived-data xcresult swift-build rust-target node-modules next-build git-worktree scratch-clone homebrew-cache cargo-cache npm-cache pnpm-store python-cache simulator ios-backup time-machine-snapshot xctest-device device-support gradle-cache maven-cache bun-cache library-caches library-logs browser-cache trash installer orphan-leftover app-support-caches dev-app-caches dev-app-logs apple-caches package-manager-purge docker-desktop colima' \
            '--older-than=[Only consider items at least N days old (0 = no filter)]:days:' \
            '--root=[Root to scan for project-local artifacts (repeatable)]:directory:_files -/' \
            '--include-global-caches[Also scan known cache/DerivedData locations outside the named roots]' \
            '--fresh-build-days=[Minimum age for fresh DerivedData/.build/target items (default 1)]:days:' \
            '--config=[Config file (default ~/.config/scour/config.toml)]:file:_files' \
            '(-h --help)'{-h,--help}'[Print help]' \
            '*:root:_files -/'
          ;;
        clean)
          _arguments \
            '--json[Emit schema_version 1 JSON on stdout]' \
            '--apply[Actually remove items (without it, clean is a dry run; moves to Trash by default)]' \
            '--permanent[Hard-delete instead of moving items to Trash]' \
            '--clear-simulators[Full simulator clear via simctl only (dry-run by default; standalone clean mode)]' \
            '--progress[Emit NDJSON progress events on stderr]' \
            '--selection-file=[JSON selection file (schema_version 1, paths/categories)]:file:_files' \
            '--path=[One explicitly selected path (repeatable)]:path:_files' \
            '--category=[Comma-separated category ids]:category:_values "category" derived-data xcresult swift-build rust-target node-modules next-build git-worktree scratch-clone homebrew-cache cargo-cache npm-cache pnpm-store python-cache simulator ios-backup time-machine-snapshot xctest-device device-support gradle-cache maven-cache bun-cache library-caches library-logs browser-cache trash installer orphan-leftover app-support-caches dev-app-caches dev-app-logs apple-caches package-manager-purge docker-desktop colima' \
            '--older-than=[Only consider items at least N days old (0 = no filter)]:days:' \
            '--root=[Root to scan for project-local artifacts (repeatable)]:directory:_files -/' \
            '--include-global-caches[Also scan known cache/DerivedData locations outside the named roots]' \
            '--fresh-build-days=[Minimum age for fresh DerivedData/.build/target items (default 1)]:days:' \
            '--config=[Config file (default ~/.config/scour/config.toml)]:file:_files' \
            '(-h --help)'{-h,--help}'[Print help]' \
            '*:root:_files -/'
          ;;
        analyze)
          _arguments \
            '--json[Emit schema_version 1 JSON on stdout]' \
            '--top=[Max children kept per tree level, largest first (1-100, default 10)]:n:' \
            '--depth=[Max tree depth (0-10, default 3)]:n:' \
            '--config=[Config file (default ~/.config/scour/config.toml)]:file:_files' \
            '(-h --help)'{-h,--help}'[Print help]' \
            '*:path:_files'
          ;;
        doctor)
          _arguments \
            '--json[Emit schema_version 1 JSON on stdout]' \
            '--config=[Config file (default ~/.config/scour/config.toml)]:file:_files' \
            '(-h --help)'{-h,--help}'[Print help]'
          ;;
        optimize)
          _arguments \
            '--json[Emit schema_version 1 JSON on stdout]' \
            '--apply[Apply the task (without it, nothing is modified)]' \
            '--config=[Config file (default ~/.config/scour/config.toml)]:file:_files' \
            '(-h --help)'{-h,--help}'[Print help]' \
            '1:task:_values "task" flush-dns rebuild-launch-services clear-font-caches reset-quicklook-cache clear-icon-cache'
          ;;
        status)
          _arguments \
            '--json[Emit schema_version 1 JSON on stdout]' \
            '--config=[Config file (default ~/.config/scour/config.toml)]:file:_files' \
            '(-h --help)'{-h,--help}'[Print help]'
          ;;
      esac
      ;;
  esac
}

# When this file is sourced directly (not autoloaded as _scour), register it
# only if compdef is available, so plain `source scour.zsh` in a script
# without compinit does not error.
if (( $+functions[compdef] )); then
  compdef _scour scour
fi

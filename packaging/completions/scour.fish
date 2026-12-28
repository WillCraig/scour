# fish completion for scour.
#
# Source of truth: `scour --help` / `scour optimize` (no args) output from the
# Blood-built binary, cross-checked against docs/SPEC.md. Flags are offered
# only for the subcommands where they are valid — in particular --apply is
# offered only for `clean` and `optimize`, never for scan/analyze/doctor/
# status, and --permanent/--selection-file/--path only for `clean`.
# --category takes a comma-separated list; complete one id at a time and
# type the comma yourself (e.g. --category swift-build,rust-target).

# Subcommands (no file completion while choosing one).
complete -c scour -f -n '__fish_use_subcommand' -a scan -d 'Find reclaimable items and report sizes (never modifies anything)'
complete -c scour -f -n '__fish_use_subcommand' -a clean -d 'Like scan, then trashes safe items only with --apply (dry run by default)'
complete -c scour -f -n '__fish_use_subcommand' -a analyze -d 'Read-only largest-paths tree over a target path'
complete -c scour -f -n '__fish_use_subcommand' -a doctor -d 'Check config, git, Full Disk Access, disk space, known locations'
complete -c scour -f -n '__fish_use_subcommand' -a optimize -d 'Run one named maintenance task (dry run by default)'
complete -c scour -f -n '__fish_use_subcommand' -a status -d 'Read-only system/disk pressure readout'

# Top-level flags.
complete -c scour -f -n '__fish_use_subcommand' -s h -l help -d 'Print help'
complete -c scour -f -n '__fish_use_subcommand' -l version -d 'Print version'

# Flags common to every subcommand.
complete -c scour -n '__fish_seen_subcommand_from scan clean analyze doctor optimize status' -s h -l help -d 'Print help'
complete -c scour -n '__fish_seen_subcommand_from scan clean analyze doctor optimize status' -l json -d 'Emit schema_version 1 JSON on stdout'
complete -c scour -n '__fish_seen_subcommand_from scan clean analyze doctor optimize status' -l config -r -d 'Config file (default ~/.config/scour/config.toml)'

# scan/clean flags (--apply/--permanent/selection are clean-only, below).
complete -c scour -n '__fish_seen_subcommand_from scan clean' -l progress -d 'Emit NDJSON progress events on stderr'
complete -c scour -n '__fish_seen_subcommand_from scan clean' -l category -r -f -a 'derived-data xcresult swift-build rust-target node-modules next-build git-worktree scratch-clone homebrew-cache cargo-cache npm-cache pnpm-store python-cache simulator ios-backup time-machine-snapshot xctest-device device-support gradle-cache maven-cache bun-cache library-caches library-logs browser-cache trash installer orphan-leftover app-support-caches dev-app-caches dev-app-logs apple-caches package-manager-purge docker-desktop colima' -d 'Comma-separated category ids'
complete -c scour -n '__fish_seen_subcommand_from scan clean' -l older-than -r -f -d 'Only consider items at least N days old (0 = no filter)'
complete -c scour -n '__fish_seen_subcommand_from scan clean' -l root -r -d 'Root to scan for project-local artifacts (repeatable)'
complete -c scour -n '__fish_seen_subcommand_from scan clean' -l include-global-caches -d 'Also scan known cache/DerivedData locations outside the named roots'
complete -c scour -n '__fish_seen_subcommand_from scan clean' -l fresh-build-days -r -f -d 'Minimum age for fresh DerivedData/.build/target items (default 1)'

# clean only.
complete -c scour -n '__fish_seen_subcommand_from clean' -l apply -d 'Actually remove items (without it, clean is a dry run; moves to Trash by default)'
complete -c scour -n '__fish_seen_subcommand_from clean' -l permanent -d 'Hard-delete instead of moving items to Trash'
complete -c scour -n '__fish_seen_subcommand_from clean' -l clear-simulators -d 'Full simulator clear via simctl only (dry-run by default; standalone clean mode)'
complete -c scour -n '__fish_seen_subcommand_from clean' -l selection-file -r -d 'JSON selection file {"schema_version":1,"paths":[...],"categories":[...]}'
complete -c scour -n '__fish_seen_subcommand_from clean' -l path -r -d 'One explicitly selected path (repeatable)'

# analyze only (report-only: deliberately no --apply).
complete -c scour -n '__fish_seen_subcommand_from analyze' -l top -r -f -d 'Max children kept per tree level, largest first (1-100, default 10)'
complete -c scour -n '__fish_seen_subcommand_from analyze' -l depth -r -f -d 'Max tree depth (0-10, default 3)'

# optimize: task names, and --apply to actually run the task.
complete -c scour -n '__fish_seen_subcommand_from optimize' -f -a 'flush-dns' -d 'Flush the macOS DNS cache (report-only)'
complete -c scour -n '__fish_seen_subcommand_from optimize' -f -a 'rebuild-launch-services' -d 'Rebuild the Launch Services database (report-only)'
complete -c scour -n '__fish_seen_subcommand_from optimize' -f -a 'clear-font-caches' -d 'Clear user font caches'
complete -c scour -n '__fish_seen_subcommand_from optimize' -f -a 'reset-quicklook-cache' -d 'Reset user Quick Look thumbnail/preview cache'
complete -c scour -n '__fish_seen_subcommand_from optimize' -f -a 'clear-icon-cache' -d 'Clear user icon caches'
complete -c scour -n '__fish_seen_subcommand_from optimize' -l apply -d 'Apply the task (without it, nothing is modified)'

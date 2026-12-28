# bash completion for scour.
#
# Source of truth: `scour --help` / `scour optimize` (no args) output from the
# Blood-built binary, cross-checked against docs/SPEC.md. Flags are offered
# only for the subcommands where they are valid — in particular --apply is
# offered only for `clean` and `optimize`, never for scan/analyze/doctor/
# status, and --permanent/--selection-file/--path only for `clean`.
# --category takes a comma-separated list; complete one id at a time and
# type the comma yourself (e.g. --category swift-build,rust-target), or use
# the --category=<id> form.
#
# Self-contained on purpose: does not depend on bash-completion's
# _init_completion, so it also loads in a plain bash.

_scour() {
    local cur prev sub="" i
    cur="${COMP_WORDS[COMP_CWORD]}"
    prev=""
    if (( COMP_CWORD > 0 )); then
        prev="${COMP_WORDS[COMP_CWORD-1]}"
    fi

    # First subcommand word, if any (flags before it are not valid usage).
    for (( i = 1; i < COMP_CWORD; i++ )); do
        case "${COMP_WORDS[i]}" in
            scan|clean|analyze|doctor|optimize|status)
                sub="${COMP_WORDS[i]}"
                break
                ;;
        esac
    done

    local categories="derived-data xcresult swift-build rust-target node-modules next-build git-worktree scratch-clone homebrew-cache cargo-cache npm-cache pnpm-store python-cache simulator ios-backup time-machine-snapshot xctest-device device-support gradle-cache maven-cache bun-cache library-caches library-logs browser-cache trash installer orphan-leftover app-support-caches dev-app-caches dev-app-logs apple-caches package-manager-purge docker-desktop colima"
    local tasks="flush-dns rebuild-launch-services clear-font-caches reset-quicklook-cache clear-icon-cache"

    # --category=<partial-id> form.
    if [[ "$cur" == --category=* ]]; then
        local partial="${cur#--category=}" id
        COMPREPLY=()
        while IFS= read -r id; do
            COMPREPLY+=("--category=$id")
        done < <(compgen -W "$categories" -- "$partial")
        return 0
    fi

    # Value completion for flags that take a separate argument word.
    case "$prev" in
        --category)
            COMPREPLY=( $(compgen -W "$categories" -- "$cur") )
            return 0
            ;;
        --root)
            COMPREPLY=( $(compgen -d -- "$cur") )
            return 0
            ;;
        --config|--selection-file)
            COMPREPLY=( $(compgen -f -- "$cur") )
            return 0
            ;;
        --path)
            COMPREPLY=( $(compgen -d -- "$cur") $(compgen -f -- "$cur") )
            return 0
            ;;
        --older-than|--fresh-build-days|--top|--depth)
            COMPREPLY=()
            return 0
            ;;
    esac

    # No subcommand yet: offer subcommands, or top-level flags.
    if [[ -z "$sub" ]]; then
        if [[ "$cur" == -* ]]; then
            COMPREPLY=( $(compgen -W "--help -h --version" -- "$cur") )
        else
            COMPREPLY=( $(compgen -W "scan clean analyze doctor optimize status" -- "$cur") )
        fi
        return 0
    fi

    # Positional completion.
    if [[ "$cur" != -* ]]; then
        case "$sub" in
            scan|clean)
                COMPREPLY=( $(compgen -d -- "$cur") )
                return 0
                ;;
            analyze)
                COMPREPLY=( $(compgen -d -- "$cur") $(compgen -f -- "$cur") )
                return 0
                ;;
            optimize)
                local seen_task="" j
                for (( j = 2; j < COMP_CWORD; j++ )); do
                    case "${COMP_WORDS[j]}" in
                        --*) ;;
                        *) seen_task=1 ;;
                    esac
                done
                if [[ -z "$seen_task" ]]; then
                    COMPREPLY=( $(compgen -W "$tasks" -- "$cur") )
                else
                    COMPREPLY=()
                fi
                return 0
                ;;
            doctor|status)
                COMPREPLY=()
                return 0
                ;;
        esac
    fi

    # Flag completion, per subcommand (see docs/SPEC.md "Flags").
    local flags=""
    case "$sub" in
        scan)
            flags="--json --progress --category --older-than --root --include-global-caches --fresh-build-days --config --help -h"
            ;;
        clean)
            local clear_mode="" j
            for (( j = 2; j < COMP_CWORD; j++ )); do
                if [[ "${COMP_WORDS[j]}" == "--clear-simulators" ]]; then
                    clear_mode=1
                fi
            done
            if [[ -n "$clear_mode" ]]; then
                flags="--json --apply --config --help -h"
            else
                flags="--json --apply --permanent --progress --selection-file --path --category --older-than --root --include-global-caches --fresh-build-days --clear-simulators --config --help -h"
            fi
            ;;
        analyze)
            flags="--json --top --depth --config --help -h"
            ;;
        doctor|status)
            flags="--json --config --help -h"
            ;;
        optimize)
            flags="--json --apply --config --help -h"
            ;;
    esac
    COMPREPLY=( $(compgen -W "$flags" -- "$cur") )
    return 0
}

complete -F _scour scour

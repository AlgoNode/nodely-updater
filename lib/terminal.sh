# Render operator diagnostics on stderr so JSON and selected paths stay usable.
terminal_line() {
    if [[ ${terminal:-false} == true ]]; then printf '%s  %s\n' "$1" "$2" >&2; fi
}
use_terminal() {
    terminal=false
    if [[ -t 0 && -t 2 && ( -t 1 || ${1:-} == configure || ${1:-} == select-node ) ]]; then terminal=true; fi
}
terminal_error() {
    if [[ $terminal == true ]]; then terminal_line '🛑' "Stopped: $*"; else echo "$*" >&2; fi
    exit 1
}

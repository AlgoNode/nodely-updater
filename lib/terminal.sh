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

# Fixed QR matrices for the two public wizard URLs keep scheduler hosts dependency-free.
show_opt_in_wizard() {
    local members=$1 addr url
    [[ $terminal == true && -s $members ]] || return 0
    while IFS=$'\t' read -r addr _; do terminal_line '🔑' "Eligible sender: $addr"; done < "$members"
    terminal_line '📝' "Choose Application Call (appl), app $app, On Completion = Opt In. Leave application arguments empty."
    if ((EUID==0)); then trusted_path "$root/lib/lora-qr.json"; fi
    url=$(jq -er --arg g "$genesis" '.[$g].url // empty' "$root/lib/lora-qr.json") || return 0
    terminal_line '🔗' "Open the wizard, choose the sender above, review and sign: $url"
    jq -r --arg g "$genesis" '.[$g].modules[]' "$root/lib/lora-qr.json" |
        awk 'NR%2 {top=$0; next} {draw($0);top=""} END {if(top!="")draw("")}
        function draw(bottom, i,line,a,b) {
            for(i=1;i<=length(top);i++){a=substr(top,i,1)=="1";b=substr(bottom,i,1)=="1";line=line (a?(b?"█":"▀"):(b?"▄":" "))}
            printf "\033[30;107m%s\033[0m\n",line
        }' >&2
}

# Print only the confirmed change on stdout. All screen output goes to the terminal.
onboarding_menu() (
    local status=$1 directory=$2 initial=0 checked focus=0 key prefix arrow mark
    local pointers
    [[ $status != 'Nodely enabled ('* ]] || initial=1
    checked=$initial
    printf '\033[?1049h' >&2
    trap 'printf "\033[?1049l" >&2' EXIT
    trap 'exit 1' INT TERM HUP
    while true; do
        pointers=(' ' ' ' ' ' ' ')
        pointers[focus]='>'
        mark=' '; if ((checked)); then mark=x; fi
        printf '\033[H\033[2J' >&2
        printf 'NodeUp onboarding\nNode: %q\nUpgrade authorization\n' "$directory" >&2
        printf '%s ● Direct (native account or Réti validator owner)\n' "${pointers[0]}" >&2
        printf '%s\n' '  ○ Delegated account [unavailable: registry pending]' '' 'Algod telemetry' >&2
        printf '%s [%s] Nodely telemetry (anonymous when newly enabled)\n' "${pointers[1]}" "$mark" >&2
        printf '    Current: %s\n\n' "$status" >&2
        printf '%s [ Apply choices ]    %s [ Cancel ]\n' "${pointers[2]}" "${pointers[3]}" >&2
        printf 'Arrows/Tab: move  Space: select  Enter: confirm  q: cancel' >&2
        IFS= read -rsn1 key || return 1
        case $key in
            $'\033')
                IFS= read -rsn1 -t 1 prefix || return 1
                [[ $prefix == '[' || $prefix == O ]] || continue
                IFS= read -rsn1 -t 1 arrow || continue
                case $arrow in A|D) focus=$(((focus+3)%4));; B|C) focus=$(((focus+1)%4));; esac;;
            $'\t') focus=$(((focus+1)%4));;
            ' ') if ((focus == 1)); then checked=$((1-checked)); fi;;
            ''|$'\r')
                if ((focus == 3)); then return 1; fi
                if ((focus == 2)); then
                    if ((initial == checked)); then echo keep
                    elif ((checked)); then echo anon
                    else echo off; fi
                    return 0
                fi;;
            q|Q) return 1;;
        esac
    done
)

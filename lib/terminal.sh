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

read_menu_choice() {
    local maximum=$1
    while true; do
        printf 'Select 1–%s [1], or q to cancel: ' "$maximum" >&2
        IFS= read -r menu_choice || die 'onboarding cancelled'
        case $menu_choice in
            '') menu_choice=1; return;;
            q|Q) die 'onboarding cancelled';;
            [1-3]) if ((menu_choice <= maximum)); then return; fi;;
        esac
        printf 'Choose one of the listed numbers.\n' >&2
    done
}

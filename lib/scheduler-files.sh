# Three-way refresh for systemd and launchd. The saved template is the last
# installer input. Operator edits remain in the installed copy.
scheduler_stage() {
    local installed=$1 previous=$2 proposed=$3 output=$4
    if [[ -L $installed || -L $previous ]]; then die "linked scheduler definition: $installed"; fi
    if [[ ! -e $installed ]] || cmp -s "$installed" "$proposed"; then cp "$proposed" "$output"; return; fi
    [[ -f $previous ]] || die "existing unmanaged scheduler differs: $installed"
    if cmp -s "$previous" "$installed"; then cp "$proposed" "$output"
    elif cmp -s "$previous" "$proposed"; then cp "$installed" "$output"
    else diff3 -m "$installed" "$previous" "$proposed" > "$output" || die "conflicting scheduler edits: $installed"; fi
}
scheduler_remove() {
    local installed=$1 previous=$2
    [[ -f $previous && ! -L $previous ]] || die "no managed definition for $installed"
    if [[ ! -e $installed && ! -L $installed ]]; then return; fi
    [[ ! -L $installed && -f $installed ]] || die "unexpected scheduler file type: $installed"
    if ! cmp -s "$installed" "$previous"; then
        local saved
        saved=$(mktemp "$installed.saved.XXXXXXXX"); cp -p "$installed" "$saved"
        printf 'Saved customized definition %s\n' "$saved"
    fi
    rm -f -- "$installed"
}

# Merge launchd dictionary keys independently. Arrays, including triggers and
# program arguments, represent one setting. Empty arrays here encode absence.
scheduler_merge_plist() {
    jq -se '
      def member($v;$k): if $v|has($k) then [$v[$k]] else [] end;
      def merge($a;$b;$c):
        if $a==$b then $c elif $c==$b or $a==$c then $a
        elif ([$a,$b,$c]|all(.[];length==1 and (.[0]|type)=="object")) then
          [reduce ((($a[0]+$b[0]+$c[0])|keys_unsorted)[]) as $k ({};
             merge(member($a[0];$k);member($b[0];$k);member($c[0];$k)) as $v |
             if ($v|length)>0 then .[$k]=$v[0] else . end)]
        else error("conflicting launchd settings") end;
      select(length==3)|merge([.[0]];[.[1]];[.[2]])[0]' "$1"
}

scheduler_poll_idle() {
    case $(systemctl show --property=ActiveState --value "$1") in
        inactive|failed) return 0;;
        *) return 1;;
    esac
}

scheduler_disable_timer() {
    local timer=$1 service=$2 running=false
    # Keep the timer intact while a poll is running. Check again after
    # stopping it in case the timer fired between the first check and stop.
    scheduler_poll_idle "$service" || die 'retry after the current apply finishes'
    if systemctl is-active --quiet "$timer"; then running=true; fi
    systemctl stop "$timer"
    if ! scheduler_poll_idle "$service"; then
        if [[ $running == true ]]; then systemctl start "$timer"; fi
        die 'retry after the current apply finishes'
    fi
    systemctl disable "$timer"
}

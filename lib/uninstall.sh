# Sourced by the one-line installers from the verified release archive.
# shellcheck shell=bash
# The platform installer supplies paths and cleans up native_lock on exit.
# shellcheck disable=SC2154,SC2034
# shellcheck source=/dev/null
source "$source/updater.sh"

remove_linux_job() {
    local managed=$managed_scheduler
    if [[ -e $managed || -L $managed ]]; then
        trusted_path "$managed"
        trusted_path "$managed/config"
        [[ $(cat "$managed/config") == "$config_file" ]] || die 'scheduler belongs to another profile'
        /bin/bash "$source/install-scheduler.sh" --uninstall
    else
        local unit
        for unit in nodely-updater.timer nodely-updater.service; do
            [[ $(systemctl show --property=LoadState --value "$unit") == not-found ]] ||
                die "unmanaged $unit, remove the job manually first"
        done
    fi
}

remove_macos_job() {
    local managed=$prepared_dir/scheduler
    if [[ -e $managed || -L $managed ]]; then
        trusted_path "$managed/base.plist"
        [[ $(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:3' "$managed/base.plist") == "$config_file" ]] ||
            die 'scheduler belongs to another profile'
        /bin/bash "$source/examples/launchd/register.sh" --uninstall
    elif [[ -e /Library/LaunchDaemons/org.nodely.updater.plist ]] || launchctl print system/org.nodely.updater >/dev/null 2>&1; then
        die 'unmanaged LaunchDaemon, remove the job manually first'
    fi
}

remove_apt_exclusion() {
    local expected='Unattended-Upgrade::Package-Blacklist { "^algorand$"; };'
    [[ -e $apt_policy || -L $apt_policy ]] || return 0
    trusted_path "$apt_policy"
    [[ -f $apt_policy ]] || die "unexpected APT policy: $apt_policy"
    grep -Fxq "$expected" "$apt_policy" || return 0
    if [[ $(cat "$apt_policy") == "$expected" ]]; then
        rm -- "$apt_policy"
    else
        # Keep unrelated policy lines, ownership and permissions.
        sed -i '/^Unattended-Upgrade::Package-Blacklist { "\^algorand\$"; };$/d' "$apt_policy"
    fi
    say '⚠️ ' 'Removed the NodeUp APT exclusion. Unattended upgrades may now update algod.'
}

remove_launchctl_rule() {
    [[ -e $sudoers_file || -L $sudoers_file ]] || return 0
    trusted_path "$sudoers_file"
    # Match the entire generated rule, including the same launchd label twice.
    local rule='^([a-zA-Z0-9._-]+) ALL=\(root\) NOPASSWD: /bin/launchctl bootout system/([a-zA-Z0-9._-]+), /bin/launchctl bootstrap system /Library/LaunchDaemons/([a-zA-Z0-9._-]+)\.plist$'
    if [[ -f $sudoers_file && $(cat "$sudoers_file") =~ $rule && ${BASH_REMATCH[2]} == "${BASH_REMATCH[3]}" ]]; then
        rm -- "$sudoers_file"
    else
        say '⚠️ ' "Custom sudoers rule retained. Review $sudoers_file"
    fi
}

# The one-line installer owns one profile. Never move a tree used by a
# manually registered second instance, or overwrite another node's profile.
check_installed_target() {
    local os=$1 target=${2:-} saved profile
    if [[ -n $target && ( -e $config_file || -L $config_file ) ]]; then
        [[ -f $config_file && ! -L $config_file && ! -L $config_dir ]] || die 'unexpected profile path'
        jq -e --arg state "$state_dir" --arg data "$target" '.state_dir==$state and .data_dir==$data' "$config_file" >/dev/null ||
            die 'existing profile belongs to another node or state directory, use a separate manual installation'
    fi
    if [[ $os == Linux ]]; then
        for saved in "$managed_scheduler"-*/config; do
            [[ -f $saved ]] || continue
            trusted_path "$saved"
            profile=$(cat "$saved")
            if [[ $profile == "$config_dir/"* ]] || grep -Fq -- "$install_dir/updater.sh" "${saved%/*}"/*.service; then
                die "another scheduler uses this installation: $saved"
            fi
        done
    else
        for saved in "$prepared_dir"/scheduler-*/base.plist; do
            [[ -f $saved ]] || continue
            trusted_path "$saved"
            profile=$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:3' "$saved")
            if [[ $profile == "$config_dir/"* || $(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:1' "$saved") == "$install_dir/updater.sh" ]]; then
                die "another scheduler uses this installation: $saved"
            fi
        done
    fi
}

# Hold the same lock as apply throughout replacement or removal of the scripts.
lock_installed_state() {
    local os=$1 path
    [[ ! -L $state_dir && ( ! -e $state_dir || -d $state_dir ) ]] || die 'unexpected state directory'

    if [[ -d $state_dir ]]; then
        if [[ $os == Linux ]]; then
            [[ -f $state_dir/lock && ! -L $state_dir/lock ]] || die 'missing or unexpected updater lock, inspect the state directory'
            exec 9<"$state_dir/lock"
            flock -n 9 || die 'another poll is running'
        else
            shlock -p "$$" -f "$state_dir/native.lock" || die 'another poll is running'
            native_lock=$state_dir/native.lock
        fi
        for path in "$state_dir/transaction.json" "$state_dir/transaction.json.new"; do
            [[ ! -e $path && ! -L $path ]] || die 'interrupted transaction, run apply to recover before replacing or removing NodeUp'
        done
    fi
}

unlock_installed_state() {
    if [[ $1 == Linux ]]; then
        exec 9<&-
    elif [[ -n ${native_lock:-} ]]; then
        rm -f -- "$native_lock"
        native_lock=''
    fi
}

remove_installation() {
    local os suffix path
    os=$(uname -s)
    suffix=.removed-$(date -u +%Y%m%dT%H%M%SZ)-$$
    for path in "$install_dir" "$config_dir" "$state_dir"; do
        [[ ! -L $path && ( ! -e $path || -d $path ) ]] || die "unexpected installation path: $path"
        [[ ! -e $path$suffix && ! -L $path$suffix ]] || die "backup already exists: $path$suffix"
    done
    [[ -f $config_file && ! -L $config_file ]] || die "no standard profile at $config_file"
    jq -e --arg state "$state_dir" '.state_dir==$state and .app_id>0' "$config_file" >/dev/null ||
        die 'nonstandard profile or state directory, remove manually'
    for path in "$config_dir"/*.json "$config_dir"/nodes/*.json "$config_dir"/*/node.json; do
        [[ $path != "$config_file" && -f $path ]] || continue
        [[ ! -L $path ]] || die 'linked file in the profile directory, remove manually'
        if jq -e 'type=="object" and has("state_dir")' "$path" >/dev/null 2>&1; then
            die 'multiple profiles, remove manually'
        fi
    done
    if [[ -d $install_dir ]]; then
        trusted_path "$install_dir"
        [[ -f $install_dir/updater.sh ]] || die "unexpected scripts directory: $install_dir"
    fi
    check_installed_target "$os"
    lock_installed_state "$os"
    if [[ $os == Linux ]]; then
        remove_linux_job
        remove_apt_exclusion
    else
        remove_macos_job
        remove_launchctl_rule
    fi
    for path in "$config_dir" "$state_dir" "$install_dir"; do
        [[ -d $path ]] || continue
        mv -- "$path" "$path$suffix"
        if [[ $path == "$state_dir" && $os == Darwin ]]; then native_lock=$path$suffix/native.lock; fi
        say '📂' "Saved $path$suffix"
    done
}

# Inspect the distro's standard automatic-install jobs. Download-only timers
# do not install packages. Emit a reason only when an install might overlap.
timer_scheduled() {
    local state
    [[ -d /run/systemd/system ]] || return 1
    state=$(systemctl show "$1" -p LoadState -p ActiveState -p UnitFileState) || die "cannot inspect $1"
    grep -Eq '^(ActiveState=(active|activating)|UnitFileState=(enabled|enabled-runtime|linked|linked-runtime))$' <<< "$state"
}
dnf_apply_setting() {
    local file files=()
    for file in "$@"; do
        [[ -e $file ]] || continue
        [[ -r $file ]] || die 'cannot inspect DNF automatic configuration'
        files+=("$file")
    done
    if [[ -z ${files[0]:-} ]]; then echo no; return; fi
    awk 'BEGIN{setting="no"} {sub(/[;#].*$/,""); gsub(/^[ \t]+|[ \t]+$/,"")}
        /^\[/ {section=tolower($0)}
        section=="[commands]" && tolower($0) ~ /^apply_updates[ \t]*=/ {sub(/^[^=]*=[ \t]*/,""); setting=tolower($0)}
        END{print setting}' "${files[@]}"
}
apt_unattended_installed() { [[ -x /usr/bin/unattended-upgrade ]]; }
package_auto_reason() {
    local settings periodic timer service props value
    case $adapter in
      deb)
        apt_unattended_installed || return 0
        settings=$(apt-config dump) || die 'cannot inspect effective APT configuration'
        if awk 'tolower($1)=="unattended-upgrade::package-blacklist::" {gsub(/[";]/,"",$2); if($2=="algorand" || $2=="^algorand$") found=1} END{exit !found}' <<< "$settings"; then return 0; fi
        if grep -Eiq '^APT::Periodic::Enable "(0|false|no)";' <<< "$settings"; then return 0; fi
        periodic=$(awk 'tolower($1)=="apt::periodic::unattended-upgrade" {gsub(/[";]/,"",$2);print $2}' <<< "$settings")
        case $periodic in ''|0|false|no) return 0;; esac
        if timer_scheduled apt-daily-upgrade.timer || [[ ! -d /run/systemd/system && -x /etc/cron.daily/apt-compat ]]; then
            echo 'APT periodic unattended installation is scheduled and algorand has no verified exclusion'
        fi;;
      brew)
        local job=com.github.domt4.homebrew-autoupdate script
        script="$HOME/Library/Application Support/$job/brew_autoupdate"
        if [[ -e $HOME/Library/LaunchAgents/$job.plist ]] ||
           launchctl print "gui/$EUID/$job" >/dev/null 2>&1 ||
           launchctl print "user/$EUID/$job" >/dev/null 2>&1; then
            if [[ ! -r $script ]] || ! grep -Eq 'brew[[:space:]]+update([[:space:]]|$)' "$script"; then
                echo 'cannot establish the scope of the Homebrew autoupdate job'
            elif grep -Eq 'brew[[:space:]]+upgrade([[:space:]]|$)' "$script"; then
                echo 'Homebrew autoupdate is configured with package upgrades'
            fi
        fi;;
      rpm)
        for timer in dnf-automatic-install.timer dnf-automatic.timer dnf5-automatic.timer yum-cron.service; do
            if ! timer_scheduled "$timer"; then continue; fi
            case $timer in
                dnf-automatic-install.timer|yum-cron.service) echo "$timer may install algorand"; return;;
            esac
            service=${timer%.timer}.service
            props=$(systemctl show "$service" -p ExecStart -p DropInPaths -p FragmentPath) || die "cannot inspect $service"
            # DNF4 distributions can supply their default config explicitly.
            props=${props//\/etc\/dnf\/automatic.conf / }
            if grep -Eq '^DropInPaths=.+|^FragmentPath=/(etc|run)/|--installupdates|--setopt|/[^ ;}]+\.conf([ ;}]|$)' <<< "$props"; then
                echo "$service has custom installation policy"; return
            fi
            if [[ $timer == dnf5-automatic.timer ]]; then
                value=$(dnf_apply_setting /usr/share/dnf5/dnf5-plugins/automatic.conf /usr/share/dnf5/dnf5-plugins/automatic.conf.d/*.conf /etc/dnf/automatic.conf /etc/dnf/automatic.conf.d/*.conf)
            else value=$(dnf_apply_setting /etc/dnf/automatic.conf); fi
            case $value in false|no|0|off) ;; *) echo "$timer may install algorand (apply_updates=$value)"; return;; esac
        done;;
    esac
    return 0
}
check_package_writer() {
    [[ $adapter == deb || $adapter == rpm ]] || return 0
    local locks
    locks=$(lslocks --noheadings --notruncate --output PATH) || die 'cannot inspect package manager locks'
    if grep -Eq '/(dpkg/(lock|lock-frontend)|rpm/\.rpm\.lock)( \(deleted\))?$' <<< "$locks"; then
        die 'package manager transaction in progress'
    fi
}
check_package_policy() {
    local reason
    reason=$(package_auto_reason) || die 'cannot verify automatic package updates'
    if [[ -n $reason ]]; then
        if [[ $action == scheduler-preflight && ${force_scheduler:-false} == true ]]; then
            printf 'Forced scheduler registration: %s. Apply will still refuse this conflict.\n' "$reason" >&2
        else die "$reason"; fi
    fi
    check_package_writer
}

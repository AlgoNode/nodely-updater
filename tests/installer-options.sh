#!/bin/bash
# Test both Unix installers without discovering a real node or touching a scheduler.
# shellcheck disable=SC2034,SC2329
set -euo pipefail
root=$(cd -P -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
die() { echo "$*" >&2; exit 1; }
say() { :; }
for installer in "$root"/install-{linux,macos}.sh; do
    ! grep -Eq 'releases/latest|raw.githubusercontent.com/.*/main/' "$installer" || die 'floating release'
    # Stop before the platform checks, with the original argument parser and arithmetic.
    {
        sed '/^\[\[ $(uname -s)/,$d' "$installer"
        sed -n '/^expiry_round() {/,/^}/p' "$installer"
        # shellcheck disable=SC2016
        echo 'node_round=1000; echo "$release_base $(expiry_round)"'
    } > "$scratch/args"
    pinned=(--version 9.9.9 --archive-sha256 "$(printf '%064d' 0)")
    url=https://github.com/AlgoNode/nodely-updater/releases/download/v9.9.9
    [[ $(bash "$scratch/args" "${pinned[@]}") == "$url 31537000" ]]
    for preset in 7776000 31536000 63072000; do
        [[ $(bash "$scratch/args" "${pinned[@]}" --expiry "${preset}r") == "$url $((preset+1000))" ]]
    done
    [[ $(bash "$scratch/args" "${pinned[@]}" --expiry 64000000) == "$url 64000000" ]]
    for invalid in 90d 1y 2y 0 42r; do
        if bash "$scratch/args" "${pinned[@]}" --expiry "$invalid" 2>/dev/null; then die "accepted $invalid"; fi
    done
    for option in --yes --uninstall; do
        if bash "$scratch/args" "$option" --version 9.9.9 2>/dev/null; then die 'accepted missing digest'; fi
        if bash "$scratch/args" "$option" --archive-sha256 "$(printf '%064d' 0)" 2>/dev/null; then die 'accepted missing version'; fi
    done
    # In particular, ask must return the actual choice when the caller uses a local named reply.
    eval "$(sed -n '/^ask() {/,/^}/p; /^customize() {/,/^}/p' "$installer")"
    prompt_fd=0 setup=custom telemetry=on
    customize <<< $'n\n2\n1' 2>/dev/null
    # shellcheck disable=SC2154
    [[ $expiry_spec == 7776000r ]]
done
echo 'PASS Unix pinned release, expiry arguments and interactive grant length'

source=$root
# shellcheck source=lib/uninstall.sh
source "$root/lib/uninstall.sh"
trusted_path() { [[ $1 == "$scratch/"* && ! -L $1 ]] || die 'unexpected path'; }
# Only a stub registrar is present in the scratch release. Exercise a disabled
# managed timer and an already absent timer without touching the actual host.
source=$scratch
managed_scheduler=$scratch/managed prepared_dir=$scratch/prepared
systemctl() { echo not-found; }
cat > "$source/install-scheduler.sh" <<'STUB'
[[ $1 == --uninstall ]] || exit 1
touch "$(dirname "$0")/job-removed"
STUB
remove_macos_job() { touch "$scratch/job-removed"; }
shlock() { touch "$4"; }
uname() { echo "$platform"; }
for platform in Linux Darwin; do
    if [[ $platform == Linux ]] && ! command -v flock >/dev/null; then continue; fi
    config_dir=$scratch/etc-$platform state_dir=$scratch/state-$platform install_dir=$scratch/opt-$platform config_file=$config_dir/node.json
    apt_policy=$scratch/apt sudoers_file=$scratch/sudoers
    if [[ $platform == Linux ]]; then
        remove_linux_job
        [[ ! -e $scratch/job-removed ]]
        mkdir "$managed_scheduler"
        echo '/some/other/node.json' > "$managed_scheduler/config"
        if (remove_linux_job) 2>"$scratch/error"; then die 'removed a different profile'; fi
        grep -q 'another profile' "$scratch/error"
        echo "$config_file" > "$managed_scheduler/config"
    fi
    mkdir -m 700 "$config_dir" "$state_dir" "$install_dir"
    touch "$install_dir/updater.sh" "$state_dir/lock" "$config_dir/delegate.mnemonic" "$config_file.delegation-1.json"
    jq -n --arg d "$state_dir" '{state_dir:$d,app_id:7}' > "$config_file"
    printf '%s\n' 'keep' 'Unattended-Upgrade::Package-Blacklist { "^algorand$"; };' > "$apt_policy"
    echo 'user ALL=(root) NOPASSWD: /bin/launchctl bootout system/func.algorand, /bin/launchctl bootstrap system /Library/LaunchDaemons/func.algorand.plist' > "$sudoers_file"
    if (check_installed_target "$platform" '/some/other/node') 2>"$scratch/error"; then die 'replaced a second node'; fi
    grep -q 'another node' "$scratch/error"
    if [[ $platform == Linux ]]; then
        mkdir "$managed_scheduler-blue"
        echo "$config_file" > "$managed_scheduler-blue/config"
        if (remove_installation) 2>"$scratch/error"; then die 'moved a shared installation'; fi
        grep -q 'another scheduler' "$scratch/error"
        rm -r "$managed_scheduler-blue"
    fi
    cp "$config_file" "$config_dir/other.json"
    if (remove_installation) 2>"$scratch/error"; then die 'moved a second profile'; fi
    grep -q 'multiple profiles' "$scratch/error"
    rm "$config_dir/other.json"
    touch "$state_dir/transaction.json"
    if (remove_installation) 2>"$scratch/error"; then die 'removed installation mid-upgrade'; fi
    grep -q 'interrupted transaction' "$scratch/error"
    [[ -e $config_file && ! -e $scratch/job-removed ]]
    rm "$state_dir/transaction.json"
    if [[ $platform == Linux ]]; then
        exec 8<"$state_dir/lock"
        flock -n 8
        # B127: a held lock is waited for (here briefly), never taken over.
        if (lock_wait_seconds=2 lock_retry_seconds=1 remove_installation) 2>"$scratch/error"; then die 'removed installation while busy'; fi
        grep -q 'still holds the updater lock after 2 s' "$scratch/error"
        exec 8<&-
    fi
    (remove_installation)
    [[ -e $scratch/job-removed && ! -e $config_dir && ! -e $install_dir && ! -e $state_dir ]]
    ls "$config_dir".removed-*/{node.json,delegate.mnemonic,node.json.delegation-1.json} >/dev/null
    if [[ $platform == Linux ]]; then [[ $(cat "$apt_policy") == keep ]]; else [[ ! -e $sudoers_file ]]; fi
    rm "$scratch/job-removed"
done
echo 'PASS Unix uninstall blocks recovery and busy state, preserves private grant files and removes managed policy'

# An otherwise clean official branch is ahead of the approved formula.
(
    source "$root/lib/install.sh"
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    tmp=$scratch/recipe policy=$scratch/policy
    mkdir "$tmp"
    git init -q -b main "$tmp/tap"
    echo original > "$tmp/tap/recipe.rb"
    git -C "$tmp/tap" add recipe.rb
    git -C "$tmp/tap" -c user.email=fixture@example.invalid -c user.name=Fixture commit -qm approved
    commit=$(git -C "$tmp/tap" rev-parse HEAD)
    hash_file() { shasum -a 256 "$1" | cut -d' ' -f1; }
    hex64() { [[ $1 =~ ^[0-9a-f]{64}$ ]]; }
    jq -n --arg url "$tmp/tap" '{homebrew:{repository:$url,branch:"main",formula:"recipe.rb"}}' > "$policy"
    jq -n --arg c "$commit" --arg h "$(hash_file "$tmp/tap/recipe.rb")" '{tap_commit:$c,formula_sha256:$h}' > "$tmp/item"
    echo changed > "$tmp/tap/recipe.rb"
    git -C "$tmp/tap" -c user.email=fixture@example.invalid -c user.name=Fixture commit -qam changed
    brew() { echo "$tmp/tap"; }
    if (prepare_brew) 2>"$tmp/error"; then die 'accepted a changed tap'; fi
    grep -q 'incorrect Homebrew formula: local tap cannot fast-forward' "$tmp/error"
    [[ $(cat "$tmp/tap/recipe.rb") == changed ]]
)
echo 'PASS incompatible newer Homebrew formula is refused with guidance and left unchanged'

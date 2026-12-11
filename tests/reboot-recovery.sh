#!/bin/bash
# Boot a disposable QEMU guest twice. Only the guest's ext4 image persists.
# Supply a readable x86_64 kernel with built-in virtio block, devtmpfs and ext4.
set -euo pipefail
umask 022
kernel=${1:?supply a readable Linux kernel}; root=$(cd "$(dirname "$0")/.." && pwd)
lab=$(mktemp -d); trap 'rm -rf -- "$lab"' EXIT
disk=$lab/disk; fs=$lab/initrd
mkdir -p "$disk" "$fs"/{bin,dev,etc,proc,sys,tmp,root,persist,opt/nodeup/lib}
# A static busybox supplies init, mount and reboot. Use GNU tools where the
# production path relies on procps options, stat formatting or advisory locks.
cp "$(command -v busybox)" "$fs/bin/busybox"
for cmd in sh mount mkdir umount sync reboot poweroff ifconfig sleep chown chmod cat cp mv rm touch tr od cut head tail sort sed awk grep wc date mktemp dirname basename find df uname env hostname readlink tar gzip id; do ln -s busybox "$fs/bin/$cmd"; done
copy_exe() {
    local cmd=$1 src=$2 dep
    rm -f "$fs/bin/$cmd"; cp -L "$src" "$fs/bin/$cmd"
    while read -r dep; do mkdir -p "$fs/$(dirname "$dep")"; cp -L "$dep" "$fs/$dep"; done < <(ldd "$src" 2>/dev/null | awk '$2=="=>" && $3~/^\// {print $3} $1~/^\// {print $1}')
}
for cmd in bash jq curl openssl flock ps stat df readlink awk grep sed date; do copy_exe "$cmd" "$(type -P "$cmd")"; done
cp "$root/updater.sh" "$root/release-sources.json" "$fs/opt/nodeup/"; cp "$root"/lib/{*.sh,*.json,*.gpg,BUILD,VERSION} "$fs/opt/nodeup/lib/"
mkdir "$disk/bin"
for cmd in algod goal kmd; do
    exe=$(type -P "$cmd"); copy_exe "$cmd" "$exe"; mv "$fs/bin/$cmd" "$disk/bin/"
done
echo '{"Genesis":{"LastPartKeyRound":1000,"Wallets":[{"Name":"QA","Stake":100,"Online":true}]},"Nodes":[{"Name":"Node","Wallets":[{"Name":"QA","ParticipationOnly":false}]}]}' > "$lab/template"
goal network create --devMode -r "$lab/network" -n recoveryqa -t "$lab/template" >/dev/null
cp -R "$lab/network/Node" "$disk/data"
algocfg set -d "$disk/data" -p EndpointAddress -v '127.0.0.1:0'
# Make process name and permissions queries work in the minimal guest.
printf 'root:x:0:0:root:/root:/bin/bash\n' > "$fs/etc/passwd"
printf 'root:x:0:\n' > "$fs/etc/group"
cp "$root/tests/reboot-guest.sh" "$fs/init"; chmod 755 "$fs/init"; chmod -R go-w "$fs/opt"
(cd "$fs" && find . -print0 | cpio --null -o -H newc --owner=0:0 2>/dev/null | gzip -1) > "$lab/ram.gz"
truncate -s 900M "$lab/state.img"; mkfs.ext4 -q -F -d "$disk" "$lab/state.img"
accel=tcg; [[ ! -w /dev/kvm ]] || accel=kvm
timeout 500 qemu-system-x86_64 -accel "$accel" -m 1000 -smp 2 -display none -serial stdio -monitor none -net none \
    -kernel "$kernel" -initrd "$lab/ram.gz" -append 'console=ttyS0 quiet panic=-1' \
    -drive "file=$lab/state.img,format=raw,if=virtio" > "$lab/serial" || { tail -65 "$lab/serial"; exit 1; }
tr -d '\r' < "$lab/serial" | tail -50
grep -Fq 'PASS reboot restored the previous real daemon' "$lab/serial"

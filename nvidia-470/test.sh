#!/bin/bash
# Builds a kernel with the 580 driver's modules and 470's under their other
# names, and loads both in a virtual machine: in either order, with each
# driver's own programs, and as a control 470 under its own names.
# The drivers are built against only what the kernel's build leaves for that,
# and signed with a key that the kernel was told to trust, made here and thrown
# away after. Without that signature, or with another key's, it has to refuse them.
# There's no GPU in it, so what 470 does with one is only seen on a node.
# Everything of NVIDIA's is downloaded and stays in the work directory: 470's
# modules may not be passed on, as its licence only allows that unchanged.
# For Arch Linux, as root, with /dev/kvm: test.sh <work directory>
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/versions.env"
mkdir -p "$1"
cd "$1"

pacman -Syu --noconfirm --needed bc bison busybox clang cpio curl diffutils flex gcc kmod libelf lld llvm make openssl \
  patch perl python qemu-system-x86 tar xz zstd > pacman.log 2>&1 || { tail pacman.log; exit 1; }

# get <url> <sha256>
get() {
  curl --fail --silent --show-error --location --retry 5 --output "${1##*/}" "$1"
  echo "$2  ${1##*/}" | sha256sum --check --quiet
}
nvidia=https://download.nvidia.com/XFree86/Linux-x86_64
if [ ! -e linux/arch/x86/boot/bzImage ]; then
  get "https://cdn.kernel.org/pub/linux/kernel/v${KERNEL%%.*}.x/linux-$KERNEL.tar.xz" "$KERNEL_SHA256"
  rm -rf linux && mkdir linux
  tar xf "linux-$KERNEL.tar.xz" --strip-components=1 -C linux
  rm "linux-$KERNEL.tar.xz"
fi
rm -rf 470 580 patches
get "$nvidia/$V470/NVIDIA-Linux-x86_64-$V470.run" "$V470_SHA256"
get "$nvidia/$V580/NVIDIA-Linux-x86_64-$V580.run" "$V580_SHA256"
sh "NVIDIA-Linux-x86_64-$V470.run" --extract-only --target 470 > /dev/null
sh "NVIDIA-Linux-x86_64-$V580.run" --extract-only --target 580 > /dev/null
rm ./*.run
mkdir patches
curl --fail --silent --show-error --location --retry 5 \
  "https://codeload.github.com/joanbm/nvidia-470xx-linux-mainline/tar.gz/$PATCHES" | tar xz --strip-components=1 -C patches

# The drivers' key goes with the kernel it is trusted by, and the other is nobody's.
for name in drivers other; do
  [ -e $name.pem ] || openssl req -new -x509 -newkey rsa:4096 -sha512 -nodes -days 36500 -subj "/CN=$name" \
    -addext keyUsage=digitalSignature -addext basicConstraints=critical,CA:FALSE \
    -keyout $name.key -out $name.pem 2> /dev/null
done

export LLVM=1
if [ ! -e linux/arch/x86/boot/bzImage ]; then
  cp drivers.pem linux/certs/
  cd linux
  make defconfig kvm_guest.config > /dev/null
  # what Talos has too and a driver notices; the slab checks tell of two caches with one name
  scripts/config -e DEBUG_VM -e DEVICE_PRIVATE -e HMM_MIRROR -e MEMORY_HOTPLUG -e MEMORY_HOTREMOVE -e MODVERSIONS \
    -e MODULE_SIG -e MODULE_SIG_FORCE -e MODULE_SIG_SHA512 --set-str SYSTEM_TRUSTED_KEYS certs/drivers.pem \
    -e SLUB_DEBUG -e X86_KERNEL_IBT -e ZONE_DEVICE \
    -d DEBUG_INFO_BTF -d DRM_I915 -d SOUND -d WERROR -d WLAN
  make olddefconfig > /dev/null
  make -j"$(nproc)" bzImage modules > ../kernel.log 2>&1 || { grep -m9 error: ../kernel.log; exit 1; }
  cd ..
  echo "the kernel is built"
fi

# What other modules are built against, as distributions package it.
rm -rf devel
# shellcheck disable=SC2016 # for make
make -C linux run-command KBUILD_RUN_COMMAND='$(srctree)/scripts/package/install-extmod-build '"$PWD/devel" > /dev/null
cp linux/.config devel/
if grep -rlE 'BEGIN (RSA |EC |ENCRYPTED )?PRIVATE KEY' devel; then
  echo "the kernel's key may not be in there"
  exit 1
fi
du -sh devel

# nvidia-drm isn't wanted, so neither is what turns it on.
sed -n 's/^apply_patch \(.*\.patch\).*/\1/p' patches/extract_and_patch | grep -v '^enable-drm-' | while read -r name; do
  patch --directory=470/kernel --strip=1 --silent --forward < "patches/patches/$name"
done
cp -r 470/kernel 470/same
"$here/rename.sh" "$PWD/470/kernel"
# Only for this test: 580 has no setting to stay without a card.
sed -i 's/(!is_nvswitch_present)/(0)/' 580/kernel/nvidia/nv.c
for directory in 580/kernel 470/kernel 470/same; do
  # 470 wants to know of a kernel made by another compiler, and takes clang's version for one.
  make -C $directory CC=clang LD=ld.lld OBJDUMP=llvm-objdump -j"$(nproc)" SYSSRC="$PWD/devel" IGNORE_CC_MISMATCH=1 \
    NV_KERNEL_MODULES="nvidia nvidia-uvm" modules > build.log 2>&1 || { grep -iE 'error' build.log | head; exit 1; }
  echo "$directory is built"
done

rm -rf root out
mkdir -p root/{bin,dev,lib64,m/{470,580,other,same,unsigned},proc,sys,u} out
cp 470/kernel/*.ko root/m/470/
cp 470/same/*.ko root/m/same/
cp 580/kernel/*.ko root/m/580/
llvm-strip --strip-debug root/m/*/*.ko
cp root/m/470/nvidia-470.ko root/m/unsigned/
cp root/m/470/nvidia-470.ko root/m/other/
devel/scripts/sign-file sha512 other.key other.pem root/m/other/nvidia-470.ko
for module in root/m/{470,580,same}/*.ko; do
  devel/scripts/sign-file sha512 drivers.key drivers.pem "$module"
done
cp "$(command -v busybox)" root/bin/
install "$here/test/init" root/init
for version in 470 580; do
  mkdir "root/u/$version"
  cp $version/{nvidia-smi,libcuda.so.*.*,libnvidia-ml.so.*.*} "root/u/$version/"
  for library in cuda nvidia-ml; do
    ln -s "$(basename $version/lib$library.so.*.*)" "root/u/$version/lib$library.so.1"
  done
done
clang -O2 -Wall -Werror "$here/test/cuinit.c" -o root/bin/cuinit
clang -O2 -Wall -Werror -shared -fPIC "$here/names470.c" -o root/lib64/names470.so
for library in ld-linux-x86-64.so.2 libc.so.6 libdl.so.2 libm.so.6 libpthread.so.0 librt.so.1; do
  cp -L "/usr/lib/$library" root/lib64/
done
(cd root && find . | cpio --quiet -o -H newc | zstd -3 -q > ../initrd)

for test in 580-first 470-first same-names signatures; do
  timeout 120 qemu-system-x86_64 -enable-kvm -cpu host -smp 2 -m 1150 -nographic -no-reboot \
    -kernel linux/arch/x86/boot/bzImage -initrd initrd \
    -append "console=ttyS0 quiet panic=-1 initramfs_options=size=90% test=$test" < /dev/null 2>&1 | tr -d '\r' > "out/$test" ||
    echo "$test: qemu failed"
done

failed=0
# expect <test> <times> <what it is> <pattern>
expect() {
  local times
  times=$(grep -cE "$4" "out/$1" || true)
  if [ "$times" = "$2" ]; then
    echo "ok: $1: $3"
  else
    echo "FAILED: $1: $3: $times times, not $2"
    failed=1
  fi
}
# what follows "== <whose programs>" up to the next such line, in its place
on() { sed -n "/^== $2/,/^== /p" "out/$1" > "out/$1.$3"; }
for test in 580-first 470-first; do
  expect $test 4 "all modules load" '^loaded '
  expect $test 1 "580 has its own number" '^195 nvidiactl$'
  expect $test 1 "470 has another" '^120 nvidia-470-frontend$'
  on $test "580's programs on 580" 580
  expect $test.580 1 "580's nvidia-smi finds no card" 'No supported GPUs were found'
  on $test "470's programs on 470" 470
  expect $test.470 1 "470's CUDA starts and finds no card" '^cuInit=100 .*CUDA 11040$'
  on $test "470's programs on 580" mixed
  expect $test.mixed 1 "470's CUDA doesn't take 580 for its own" '^cuInit=803 '
  expect $test 1 "nothing stays behind" '^left: 0 0$'
  expect $test 0 "the kernel has no complaint" 'BUG|WARNING|Oops|Call Trace|duplicate|refused'
done
expect same-names 1 "470 under its own names is refused" '^refused same/nvidia.ko$'
expect signatures 1 "a driver without a signature is refused" '^refused unsigned/nvidia-470.ko$'
expect signatures 1 "so is one with another key's" '^refused other/nvidia-470.ko$'
expect signatures 2 "both for their signature" "can't insert .*: (Required key not available|Key was rejected by service)"
expect signatures 1 "the same driver with ours loads" '^loaded 470/nvidia-470.ko$'
[ $failed = 0 ] || { tail -n 200 out/*-*; exit 1; }

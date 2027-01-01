#!/bin/bash
# Gives the 470 driver's modules other names than 580's, in the kernel/ directory of NVIDIA's package,
# so that one kernel can have both: nvidia-470.ko and nvidia-470-uvm.ko.
# Only the part that comes as source changes; nv-kernel.o_binary asks for none of these names.
set -euo pipefail
cd "$1"
# The cards that 470 takes, by PCI device id, as it would also take those that 580 is for.
# 580 leaves these alone by itself: the Tesla K80, and the GTX 760s.
cards=(0x102d 0x1185 0x1187 0x1189 0x118e 0x1193 0x1199)
# In the range for local use, as NVIDIA's own, 195, is 580's.
major=120

# A kernel refuses a module that exports a name that it has already.
exported=$(grep -rhoE --include='*.c' '^ *(NV_)?EXPORT_SYMBOL(_GPL)?\((\w+)\)' nvidia nvidia-uvm | sed -E 's/.*\((\w+)\)/\1/' | sort -u)
test "$(wc -w <<< "$exported")" -gt 60
asked=$(nm --undefined-only nvidia/nv-kernel.o_binary | awk '{print $2}' | sort | comm -12 - <(echo "$exported"))
test -z "$asked" || { echo "the closed part asks for $asked"; exit 1; }
sed 's/.*/#define & nv470_&/' <<< "$exported" > common/inc/nv-470-names.h

# must <file> <sed expression>: fails when it changes nothing
must() {
  cp "$1" before
  sed -Ei "$2" "$1"
  ! cmp --silent "$1" before || { echo "$1: nothing to change for $2"; exit 1; }
  rm before
}
must Kbuild 's|^ccflags-y \+= -I\$\(src\)/common/inc$|&\nccflags-y += -include $(src)/common/inc/nv-470-names.h|'
must nvidia/nvidia.Kbuild 's/^obj-m \+= nvidia\.o/obj-m += nvidia-470.o/; s/^nvidia-y/nvidia-470-y/'
must nvidia-uvm/nvidia-uvm.Kbuild 's/^obj-m \+= nvidia-uvm\.o/obj-m += nvidia-470-uvm.o/; s/^nvidia-uvm-y/nvidia-470-uvm-y/'
must common/inc/nv-linux.h 's/^#define MODULE_BASE_NAME "nvidia"/#define MODULE_BASE_NAME "nvidia-470"/'
must common/inc/nv.h "s/^(#define NV_MAJOR_DEVICE_NUMBER) 195/\1 $major/"
must nvidia/nv-caps.c 's|driver/nvidia|driver/nvidia-470|'
grep -rlE --include='*.[ch]' '"driver/nvidia-(nv|uvm)|"nvidia-(caps|nvlink|nvswitch|uvm|frontend)"|KMEM_CACHE_CREATE\("' nvidia nvidia-uvm | while read -r file; do
  must "$file" 's/"driver\/nvidia-(nv|uvm)/"driver\/nvidia-470-\1/; s/"nvidia-(caps|nvlink|nvswitch|uvm|frontend)"/"nvidia-470-\1"/; s/KMEM_CACHE_CREATE\("/&470_/'
done

table=$(grep -rl --include='*.c' '^struct pci_device_id nv_pci_table' nvidia)
entries=$(printf '{ PCI_DEVICE(0x10de, %s) }, ' "${cards[@]}")
must "$table" "/^struct pci_device_id nv_pci_table/,/^\};/c struct pci_device_id nv_pci_table[] = { $entries{ } };"

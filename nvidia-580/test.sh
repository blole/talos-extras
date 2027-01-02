#!/bin/bash
# Upgrades a node of a Talos version before ours to the given installer, in a
# virtual machine, and checks that it comes back with the driver's modules
# accepted by its kernel and with NVIDIA's container runtime.
# The node takes our images only with this workflow's signature, which the
# third argument, one of ours without, is to show.
# It waits for the job `talos` to have made them, as the node takes a while to start.
# There's no GPU in it, so what the driver does with one is only seen on a node.
set -euo pipefail
installer=$1 talos=$2 unsigned=$3
old=v1.14.9
kubernetes=1.37.4
here=$(cd "$(dirname "$0")" && pwd)

mkdir -p vm
cd vm
export TALOSCONFIG=$PWD/talosconfig KUBECONFIG=$PWD/kubeconfig

for tool in "talosctl https://github.com/siderolabs/talos/releases/download/$old/talosctl-linux-amd64" \
  "kubectl https://dl.k8s.io/release/v$kubernetes/bin/linux/amd64/kubectl"; do
  curl --fail --silent --show-error --location --output "${tool% *}" "${tool#* }"
  chmod +x "${tool% *}"
done
PATH=$PWD:$PATH

# The Image Factory's schematic without any extension.
schematic=376567988ad370138ad8b2698212367b8edcb69b5fd68c80be1f2ec7d603b4ba
curl --fail --silent --show-error --location \
  "https://factory.talos.dev/image/$schematic/$old/metal-amd64.raw.zst" | zstd --decompress --quiet -o disk.raw
truncate --size=20G disk.raw
cp /usr/share/OVMF/OVMF_VARS_4M.fd vars.fd

qemu-system-x86_64 -enable-kvm -cpu host -smp 4 -m 8192 -machine q35 -display none \
  -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd -drive if=pflash,format=raw,file=vars.fd \
  -drive if=virtio,format=raw,file=disk.raw \
  -nic user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:50000-:50000,hostfwd=tcp:127.0.0.1:6443-:6443 &
trap 'status=$?; [ $status = 0 ] || timeout 20 talosctl dmesg | tail -150 || true; kill %1; exit $status' EXIT

# until <seconds> <command...>: tries it until it succeeds
until_ok() {
  local end=$((SECONDS + $1))
  shift
  until timeout 20 "$@" > try.log 2>&1; do
    [ $SECONDS -lt $end ] || { echo "gave up on: $*"; cat try.log; return 1; }
    sleep 5
  done
}

cat > verification.yaml <<END
apiVersion: v1alpha1
kind: ImageVerificationConfig
rules:
  - image: ${installer%/*}/*
    keyless:
      issuer: https://token.actions.githubusercontent.com
      subject: https://github.com/$GITHUB_WORKFLOW_REF
END

talosctl gen config test https://10.0.2.15:6443 --additional-sans=127.0.0.1 --install-disk=/dev/vda \
  --kubernetes-version="$kubernetes" --config-patch="@$here/test-node.yaml" \
  --config-patch=@verification.yaml
until_ok 300 talosctl apply-config --insecure --nodes=127.0.0.1 --file=controlplane.yaml
talosctl config endpoint 127.0.0.1
talosctl config node 127.0.0.1
until_ok 300 talosctl bootstrap
until_ok 300 talosctl kubeconfig --force "$KUBECONFIG"
kubectl config set-cluster test --server=https://127.0.0.1:6443
until_ok 600 kubectl wait node --all --for=condition=Ready --timeout=10s
kubectl get nodes --output=wide

"$here/../.github/wait-for-step" talos "Make and sign the installer"

echo "== an unsigned image"
if talosctl upgrade --image="$unsigned" --drain=false --wait --timeout=2m > unsigned.log 2>&1; then
  echo "was taken"
  exit 1
fi
tail -5 unsigned.log
grep --quiet --ignore-case -E 'signature|verif' unsigned.log

echo "== upgrade to $installer"
"$here/../.github/retry" talosctl upgrade --image="$installer" --drain=false --wait=false > upgrade.log 2>&1 || { tail -50 upgrade.log; exit 1; }
is_new() { talosctl version --short | grep -A5 Server | grep --quiet "Tag: *$talos\$"; }
export -f is_new
export talos
until_ok 600 bash -c is_new
until_ok 600 kubectl wait node --all --for=condition=Ready --timeout=10s
kubectl get nodes --output=wide
talosctl get extensions
talosctl read /proc/cmdline

echo "== driver"
# Without a card, nvidia.ko is loaded, says so and goes. A module that the
# kernel refuses never gets to say it.
until_ok 180 bash -c 'talosctl dmesg | grep "NVRM: No NVIDIA GPU found"'
if talosctl dmesg | grep -iE 'key was rejected|required key not available|module verification failed|disagrees about version|invalid module format'; then
  exit 1
fi
# The other modules then miss the symbols of nvidia.ko, but must find the kernel's.
if talosctl dmesg | grep 'nvidia.*: Unknown symbol' | grep -vE 'Unknown symbol (nv|nvidia_)'; then
  exit 1
fi

echo "== container runtime"
kubectl apply --filename="$here/test-pod.yaml"
until_ok 300 kubectl wait pod/runtime --for=jsonpath='{.status.phase}'=Succeeded --timeout=10s || {
  kubectl describe pod/runtime
  exit 1
}
kubectl logs pod/runtime

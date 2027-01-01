# talos-extras

Parts for [Talos Linux](https://www.talos.dev) that Sidero doesn't build, made on GitHub's own runners.

So far there is one: Talos 1.15 with NVIDIA's 580 driver.
Talos 1.15 comes with 620, which has dropped the Maxwell, Pascal and Volta cards; 580 is the last driver that runs them, and NVIDIA supports it until June 2028.

## Images

All are for amd64, under `ghcr.io/blole/talos-extras/`:

- `installer-nvidia-580`: what a node is installed or upgraded with.
  It has Talos, the driver, NVIDIA's container toolkit (Sidero's own from Talos 1.14, of the same driver version), gVisor and Realtek's firmware.
- `installer-nvidia-580-acpi-lax`: the same, with the kernel argument `acpi_enforce_resources=lax`.
- `kernel`, `nonfree-kmod-nvidia-580-pkg`, `nvidia-580`, `installer-base`, `imager`: the steps on the way there.

The kernel and the driver are tagged with a hash of what they're made from, and only built when that changes, as it takes an hour and a half.
Each run of the workflow makes the rest, tagged `<Talos version>-<run>`, and a run on `main` also tags the installers with just the Talos version.

## Signatures

GitHub vouches for the installers as made by this workflow ([cosign](https://docs.sigstore.dev), keyless), so that a node can refuse anything else under their name:

```yaml
apiVersion: v1alpha1
kind: ImageVerificationConfig
rules:
  - image: ghcr.io/blole/talos-extras/*
    keyless:
      issuer: https://token.actions.githubusercontent.com
      subject: https://github.com/blole/talos-extras/.github/workflows/build.yaml@refs/heads/main
```

Installers that a person approved also have a signature of blole.dev's own key, whose public half is [`image-signing.pub`](image-signing.pub).
That key isn't on GitHub, so a node that asks for it doesn't have to trust what happens there.
It's an ML-DSA-87 key, which a quantum computer couldn't forge signatures of either; Talos checks those from 1.15 on, and cosign doesn't yet:

```yaml
rules:
  - image: ghcr.io/blole/talos-extras/*
    publicKey:
      certificate: |
        -----BEGIN PUBLIC KEY-----
        ...
```

`signature.yaml` puts it with the image, which only a workflow here can do.

## How it works

Talos's kernel only loads modules signed with a key that is made during the kernel's build and thrown away after it.
So a driver of our own needs a kernel of our own, built together with it, and Talos has to be put together again around that kernel.
The workflow does it in that order, from Sidero's sources at the versions in `versions.env`:

1. The kernel, unchanged, and the driver (`nvidia-580/recipe`), from [siderolabs/pkgs](https://github.com/siderolabs/pkgs).
2. The driver as a system extension (`nvidia-580/extension`).
3. `installer-base` and `imager`, from [siderolabs/talos](https://github.com/siderolabs/talos), with that kernel.
4. The installers.
5. A test, `nvidia-580/test.sh`: a virtual machine with Talos 1.14 is upgraded to the installer, as a node would be.
   Only then does a run on `main` tag them with the plain version.

A kernel and a driver with different tags don't go together, as each build of the kernel has its own key.

## Licences

`nvidia-580/recipe/pkg.yaml` and the extension's files come from siderolabs/pkgs and siderolabs/extensions, and are under the [MPL 2.0](LICENSE), as is the rest here.
The driver itself is NVIDIA's, unmodified, under NVIDIA's own licence, which is in the extension as `/usr/local/share/doc/nvidia-580/LICENSE`.

# talos-extras

Parts for [Talos Linux](https://www.talos.dev) that Sidero doesn't build, made on GitHub's own runners.

So far there is one that is ready: Talos 1.15 with NVIDIA's 580 driver.
Talos 1.15 comes with 620, which has dropped the Maxwell, Pascal and Volta cards; 580 is the last driver that runs them, and NVIDIA supports it until June 2028.

## Images

All are for amd64, under `ghcr.io/blole/talos-extras/`:

- `installer-nvidia-580-acpi-lax`: what a node is installed or upgraded with.
  It has Talos, the driver, NVIDIA's container toolkit (Sidero's own from Talos 1.14, of the same driver version), gVisor and Realtek's firmware, and sets the kernel argument `acpi_enforce_resources=lax`, for fan control.
  For a node without that argument, or with more in it, give Talos's `imager` the images below, as the workflow does.
- `kernel`, `kernel-devel`, `nonfree-kmod-nvidia-580-pkg`, `nvidia-580`, `installer-base`, `imager`: the steps on the way there.

The kernel and the driver are tagged with a hash of what they're made from, and only built when that changes, as it takes an hour and a half.
Each run of the workflow makes the rest, with a version of its own such as `v1.15.0-blole.14`: Sidero's version and the run.
A node says that it runs that one, so it can't be taken for Sidero's, and a tag never moves.
`kernel-devel` also gets that name, for building a driver of your own for that version.
The installer's tag ends in `-untested`, until a run on `main` has tested it in a virtual machine and tags it without that.

## Signatures

GitHub vouches for the installer as made by this workflow ([cosign](https://docs.sigstore.dev), keyless), so that a node can refuse anything else under their name:

```yaml
apiVersion: v1alpha1
kind: ImageVerificationConfig
rules:
  - image: ghcr.io/blole/talos-extras/*
    keyless:
      issuer: https://token.actions.githubusercontent.com
      subject: https://github.com/blole/talos-extras/.github/workflows/build.yaml@refs/heads/main
```

An installer that a person approved also has a signature of blole.dev's own key, whose public half is [`image-signing.pub`](image-signing.pub).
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
The kernel also trusts one more key, `kernel/drivers.pem`, whose private half is not on GitHub.
With that and the image `kernel-devel`, which has Talos's compilers and what the kernel leaves for building drivers, its owner can build and sign a driver later and elsewhere.
Whoever uses these images for their own nodes should put a key of their own there, or leave it out.

The workflow does it in that order, from Sidero's sources at the versions in `versions.env`:

1. The kernel, unchanged, and the driver (`nvidia-580/recipe`), from [siderolabs/pkgs](https://github.com/siderolabs/pkgs).
2. The driver as a system extension (`nvidia-580/extension`).
3. `installer-base` and `imager`, from [siderolabs/talos](https://github.com/siderolabs/talos), with that kernel.
4. The installer.
5. A test, `nvidia-580/test.sh`: a virtual machine with Talos 1.14 is upgraded to the installer, as a node would be.
   Only then does a run on `main` tag them with the plain version.
   Its older Talos starts while the steps before are still at work.

A kernel and a driver with different tags don't go together, as each build of the kernel has its own key.

## Updates

`updates.yaml` looks every day for a newer Talos, three days old, and for a newer 580 driver in Talos 1.14, the last that came with it.
It changes `versions.env` and everything that goes with it in one pull request, and has the builds test that.
Once those have passed and the pull request is approved, it merges by itself.
The next minor version of Talos gets a pull request of its own once its `.1` is out.

## Licences

`nvidia-580/recipe/pkg.yaml` and the extension's files come from siderolabs/pkgs and siderolabs/extensions, and are under the [MPL 2.0](LICENSE), as is the rest here.
The driver itself is NVIDIA's, unmodified, under NVIDIA's own licence, which is in the extension as `/usr/local/share/doc/nvidia-580/LICENSE`.

## 470 beside 580

Kepler cards, such as the Tesla K80 and the GTX 760, need NVIDIA's 470 driver, and a kernel doesn't take two drivers that call their modules, devices and functions the same.
`nvidia-470/rename.sh` gives 470's other names, in the part that NVIDIA ships as source, so that one machine can run old and new cards.
`nvidia-470/test.sh` downloads both drivers, builds them and loads them side by side in a virtual machine, which has no GPU.

470's own programs check the numbers of their device files, which are 580's here.
So they need `NVreg_ModifyDeviceFiles=0` on the module, 470's files under the usual names (as in a container), and `names470.c` preloaded.

No image here has 470, as its licence only allows it to be passed on unchanged.

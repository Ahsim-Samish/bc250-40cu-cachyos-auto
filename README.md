# bc250-40cu-cachyos-auto

Automatic 40 CU unlock for the AMD BC-250 on **CachyOS**, surviving every
`linux-cachyos` kernel upgrade with **zero manual steps**.

The BC-250 ships with 24 of 40 RDNA2 CUs active. A small `amdgpu` patch
re-enables all 40 by writing two hardware registers during driver init.
Packaging that patch as a DKMS module is straightforward — *until* you
try it on CachyOS, where `linux-cachyos-headers` does not ship the
`drivers/gpu/drm/amd/` source tree, so the standard DKMS rebuild on
kernel upgrade silently fails and you lose your 40 CU on every
`pacman -Syu`.

This repo plugs that hole with:

1. A **pacman PostTransaction hook** that triggers on
   `linux-cachyos` / `linux-cachyos-headers` install/upgrade.
2. A helper that **downloads the matching kernel tarball** from the
   CachyOS GitHub release that corresponds to the new package version.
3. A wrapper that stages the missing `amd/` tree into the headers dir
   and re-runs the DKMS build for the *just-installed* kernel (not for
   the running one — that distinction matters during `-Syu`).
4. A single **bootstrap script** that sets all of that up on a clean
   system in one shot.

## Quick start (clean CachyOS install)

```bash
git clone https://github.com/<your-user>/bc250-40cu-cachyos-auto.git
cd bc250-40cu-cachyos-auto
sudo ./auto/bc250-bootstrap.sh
sudo reboot
```

After reboot, verify:

```bash
cat /sys/module/amdgpu/parameters/bc250_cc_write_mode   # expect: 3
sudo dmesg | grep active_cu_number                      # expect: 40
```

That is the entire setup. From this point on every `pacman -Syu` that
bumps `linux-cachyos` will rebuild the patched module against the new
kernel automatically; you only need to reboot.

## What gets installed

| Path | Purpose |
|------|---------|
| `/usr/local/bin/bc250-fetch-kernel-src` | Reads `pacman -Q linux-cachyos`, downloads the matching `cachyos-X.Y.Z-N.tar.gz` from the CachyOS releases, extracts to `/var/lib/bc250-amdgpu/kernel-src/`. Idempotent. |
| `/usr/local/bin/bc250-dkms-rebuild` | Wrapper invoked by the pacman hook. Picks the new `KVER`, calls the fetcher, runs `run-dkms-cachyos.sh` with `BC250_KVER=<new>`, regenerates initramfs. |
| `/usr/local/share/bc250-amdgpu/` | Repo payload: `run-dkms-cachyos.sh`, `dkms/`, `patch/`, `scripts/`. |
| `/etc/pacman.d/hooks/95-bc250-amdgpu.hook` | PostTransaction hook, priority 95 (after the upstream `dkms` hook), `Target = linux-cachyos`, `linux-cachyos-headers`. |
| `/var/lib/bc250-amdgpu/kernel-src/` | Extracted kernel sources. Populated automatically. |
| `/var/log/bc250-amdgpu/rebuild.log` | Full transcript of every rebuild the hook fires. |

## How the hook handles a kernel upgrade

```
pacman -Syu
  └── linux-cachyos 7.0.9-1 → 7.0.10-1
       └── PostTransaction hook 95-bc250-amdgpu fires
            └── bc250-dkms-rebuild
                 ├── PKGVER = 7.0.10-1                        (from pacman -Q)
                 ├── KVER   = 7.0.10-1-cachyos                (from /usr/lib/modules/*/build)
                 ├── bc250-fetch-kernel-src 7.0.10-1
                 │     └── curl -fL .../cachyos-7.0.10-1.tar.gz
                 │         → /var/lib/bc250-amdgpu/kernel-src/cachyos-7.0.10-1/
                 ├── BC250_KVER=7.0.10-1-cachyos run-dkms-cachyos.sh
                 │     ├── symlinks the staged amd/ subtree into
                 │     │   /usr/lib/modules/<KVER>/build/drivers/gpu/drm/
                 │     ├── dkms add/build/install for that exact KVER
                 │     └── restores the original headers tree on exit
                 └── dracut --force --kver <KVER>   (or mkinitcpio -P)
```

The hook runs with priority **95** so it fires after the upstream
`dkms` hook (priority 90) has had its first attempt and failed (because
`amd/` is not in the headers). Our hook then re-runs the build with the
sources actually present, and overwrites the failed result.

## Manual operation

If you ever need to rebuild manually (e.g. you reinstalled headers, or
want to retry a failed run):

```bash
sudo /usr/local/bin/bc250-dkms-rebuild
```

To force a fresh kernel source download:

```bash
sudo rm -rf /var/lib/bc250-amdgpu/kernel-src/cachyos-<ver>
sudo /usr/local/bin/bc250-dkms-rebuild
```

To uninstall everything the bootstrap added:

```bash
sudo dkms remove -m bc250-amdgpu -v 1.0 --all
sudo rm -f /etc/pacman.d/hooks/95-bc250-amdgpu.hook
sudo rm -f /usr/local/bin/bc250-{fetch-kernel-src,dkms-rebuild}
sudo rm -rf /usr/local/share/bc250-amdgpu /var/lib/bc250-amdgpu /var/log/bc250-amdgpu
sudo rm -f /etc/modprobe.d/bc250-40cu.conf
```

## Requirements

- AMD BC-250 (PCI ID `0x13FE`). The patch is a no-op on anything else.
- CachyOS (or Arch with `linux-cachyos` from the CachyOS repo).
- Secure Boot **disabled** in UEFI. The DKMS module is unsigned; with
  Secure Boot on, the kernel will refuse to load it.
- Internet access at `pacman -Syu` time so the hook can fetch the
  matching kernel tarball from `github.com/CachyOS/linux/releases`.

## Repo layout

```
auto/                    ← installer + hook + helpers
  bc250-bootstrap.sh         one-shot setup for a clean system
  bc250-fetch-kernel-src     downloads + extracts CachyOS kernel tarball
  bc250-dkms-rebuild         wrapper invoked by the pacman hook
  95-bc250-amdgpu.hook       pacman PostTransaction hook
run-dkms-cachyos.sh      ← stages amd/ tree, runs the DKMS build
dkms/                    ← DKMS module sources (dkms.conf, install.sh, …)
patch/                   ← bc250-40cu-amdgpu.patch
scripts/                 ← optional helpers (CU mask, benchmarks, …)
docs/                    ← background reading
```

## Troubleshooting

**Hook fired but module did not rebuild.** Check
`/var/log/bc250-amdgpu/rebuild.log`. The most common cause is
`linux-cachyos-headers` lagging behind `linux-cachyos` in the same
transaction; the hook will skip with a clear message. Re-run
`sudo /usr/local/bin/bc250-dkms-rebuild` after both are in sync.

**404 from GitHub.** Means CachyOS released a kernel that was not
tagged on `github.com/CachyOS/linux/releases` yet (rare). Wait for the
release to appear, then re-run the rebuild manually.

**`active_cu_number` still 24 after reboot.** Initramfs still carries
the old `amdgpu`. Re-run
`sudo dracut --force --kver $(uname -r)` (or `mkinitcpio -P`) and
reboot again.

## License

MIT. See `LICENSE`.

## Acknowledgements

The original `amdgpu` patch and the DKMS scaffolding it depends on are
not authored here — this repo only adds the CachyOS-specific automation
on top.

# Building the uConsole Raspberry Pi OS images with Docker

This branch (`uconsole_arm64`) builds Raspberry Pi OS Trixie images for the
ClockworkPi uConsole CM4 with pi-gen: a Lite image and a full desktop
image. pi-gen itself needs a Debian-based Linux host. The wrappers in this
folder run the whole build inside a Docker container, so it works on
Windows, macOS and Linux alike with only Docker installed.

They sit next to pi-gen's own `build-docker.sh` without changing it, so
merges from the upstream `arm64` branch stay conflict-free.

## Quick start

| Host | Command (from the repo root) |
|---|---|
| Windows (Docker Desktop) | `uconsole-docker\build.cmd` |
| macOS (Docker Desktop) | `uconsole-docker/build.sh` |
| Linux (Docker Engine) | `uconsole-docker/build.sh` |

The build settings (image name, user, stages) come from the `config` file
in the repo root, the same file pi-gen's own `build.sh` reads. The finished
images land in `deploy/` as `<build date>-ClockworkPi-uConsole-Trixie-lite.img`
and `<build date>-ClockworkPi-uConsole-Trixie.img`, uncompressed
(`DEPLOY_COMPRESSION=none` in `config`), with a `.info` package list for
each and pi-gen's `build.log`.

Run `build.cmd --help` or `build.sh --help` for every option. `build.cmd` is
a shortcut for `build.ps1` that works without changing the PowerShell
execution policy.

## Where the files go and how much disk it takes

pi-gen builds complete root filesystems: hundreds of thousands of small
files with Linux ownership, device nodes and case-sensitive names. A
Windows or macOS folder can't hold those properly or quickly, so the work
data lives on an **ext4 disk image file** in a folder you choose. The
container attaches it as a loop device. Only that one file and the
finished images touch your disk.

| What | Default location | Option |
|---|---|---|
| Work disk image `pi-gen-work.ext4` | `work/` in this repo | `--workdir DIR` |
| Finished images and `build.log` | `deploy/` in this repo | `--deploy DIR` |

Both default folders are ignored by git and left out of the Docker build
context. If you pick other folders, keep them outside the repo: anything
else in the repo is sent to Docker on every build.

| What | Size |
|---|---|
| Work disk (`--disk-size`, default 32 GiB) | 20.6 GiB used at the peak of a full build (Lite + desktop) |
| Lite image `.img` | 3.5 GB |
| Desktop image `.img` | 6.5 GB |
| `.img.bz2` copies made by `release.*` | 0.8 GB and 1.8 GB |

On Windows the work disk file takes its full size on the drive as soon as
it's created, so a build needs about **32 GB for the work disk plus 10 GB
for the images**. On Linux the work disk only takes the space actually
used. Raise `--disk-size` if you add stages or packages; the build stops
with "No space left on device" if the disk fills up. A full build takes
about 35 minutes on an x86 Windows PC with Docker Desktop.

Docker's own storage only holds the `pi-gen` build container image.
Remove it with `docker image rm pi-gen`.

## Rebuilding

Every build starts from an empty work disk, like a fresh container in
pi-gen's own Docker build. To keep the previous work, for example to rerun
only failed stages, add `--continue` (pi-gen's `CONTINUE=1`). pi-gen's
`SKIP` and `SKIP_IMAGES` files and `CLEAN=1` work as described in the main
[README](../README.md).

## Publishing a release on GitHub

Once a build is done, `release.cmd` (Windows) or `release.sh` (Linux,
macOS) uploads that build's images from `deploy/` as a GitHub release:

```
release.cmd --tag trixie-2026-12-09 --dry-run   # prepare and show, upload nothing
release.cmd --tag trixie-2026-12-09             # create a draft release
```

- **Draft first.** Without `--publish` the release is a draft: check it on
  GitHub, then press publish there.
- **Tied to the sources.** pi-gen writes the commit it built from into each
  image's `.info` file; the release tag points at that commit. The script
  refuses images from different commits and a commit that isn't pushed to
  GitHub yet. It picks the newest build date in `deploy/`; `--date` picks
  another.
- **Compression.** The images are compressed to `.img.bz2` for the release,
  since this branch's `config` builds them uncompressed.
- **GitHub's 2 GiB file limit.** An `.img.bz2` over 2 GiB is uploaded in
  2000 MiB parts numbered `.001`, `.002`, ... On Windows, 7-Zip opens the
  `.001` file and extracts the `.img` from all parts in one go; on Linux
  `cat` joins them. `SHA256SUMS` holds the checksum of each `.img`. The
  generated release notes give the steps for Windows and for Linux, and the
  microSD card size the images need.
- **Needs** the GitHub CLI (`gh`), logged in with `gh auth login`, and
  Docker for compressing and splitting (a small `pi-gen-release` image from
  [release.Dockerfile](release.Dockerfile)). The parts and notes go to
  `deploy/release/<tag>/` and can be deleted after uploading.

Run `release.cmd --help` or `release.sh --help` for every option.

## How it works

1. `build.*` builds pi-gen's own [Dockerfile](../Dockerfile) as the `pi-gen`
   image, the same way `build-docker.sh` does (Debian trixie base). The
   repo, including your `config`, is copied into it.
2. It runs that image as a **privileged** container (needed for loop
   devices, mounts and chroot) with the work folder, the deploy folder and
   the config file mounted in, and runs
   [`in-container.sh`](in-container.sh), which:
   - stops with a clear message if the checkout has Windows (CRLF) line
     endings;
   - restores every file's mode from git's index. Docker on Windows marks
     every copied file executable, and pi-gen depends on file modes: it
     runs `NN-run.sh` scripts only when executable and copies stage files
     into the OS with their modes;
   - makes sure arm64 programs can run (see below);
   - creates or reuses the ext4 work disk, mounts it at `/pi-gen/work`;
   - names the container after the image's `TARGET_HOSTNAME` from
     `config`, so packages that record the machine name at install time
     (the `ssl-cert` snakeoil certificate) get the device's name rather
     than the build machine's;
   - runs pi-gen's `build.sh` and copies `build.log` to the deploy folder.
3. **arm64 emulation.** The stages chroot into an arm64 root filesystem.
   On an arm64 host (Apple Silicon Mac, arm64 Linux) that runs natively.
   On x86 it needs qemu:
   - Docker Desktop (Windows, Intel Mac) has it set up already.
   - On Linux the container registers its own qemu-aarch64 with the host
     kernel when none is registered, as `build-docker.sh` does. That stays
     until the host reboots. No qemu install on the host is needed.

## Line endings on Windows

The repo's `.gitattributes` makes git check out every text file with LF
line endings, whatever `core.autocrlf` says. A clone made before it
existed still has CRLF files: commit or stash your changes, then run
`git rm -r --cached -q . && git reset --hard` once to refresh it.

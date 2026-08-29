## Why

Fresh Debian 13 hosts cannot reliably provision the configured developer runtimes: the current .NET repository is hard-coded to Debian 12, and the NodeSource path can silently resolve an older distro Node package instead of the requested major. Node releases used by the bootstrap also require `libatomic1` on Debian.

## What Changes

- Support Debian 13 in platform preflight while retaining Debian 12 support.
- Install the Microsoft package repository bootstrap package for the detected Debian or Ubuntu release before installing the configured .NET SDK channel.
- Install Node through a system-wide `fnm` installation under `/opt/fnm`, with the configured major selected as the default.
- Install `libatomic1` and `unzip` before provisioning Node through `fnm`.
- Expose the selected `node`, `npm`, and `npx` binaries system-wide and configure login shells to load `fnm`.
- Change the default Node major to 26 and .NET channel to 10.0.

## Capabilities

### New Capabilities

- `runtime-installation`: Reliable, version-configured Node and .NET runtime installation on supported Debian and Ubuntu hosts.

### Modified Capabilities

- None.

## ADDED Requirements

### Requirement: Supported Debian releases

The bootstrap preflight MUST accept Debian 12 and Debian 13 as supported Debian releases.

#### Scenario: Debian 13 preflight

- **WHEN** the target reports `ID=debian` and `VERSION_ID=13`
- **THEN** preflight proceeds past distro support validation

### Requirement: Node runtime installation

The developer-runtime module MUST install the configured Node major with `fnm` under a system-wide location, select it as the default version, and expose its `node`, `npm`, and `npx` commands through `/usr/local/bin`.

#### Scenario: Node 26 is requested on a host with Node 18

- **WHEN** `NODE_VERSION=26` and the existing `node` major is not 26
- **THEN** the module installs Node 26 with `fnm`, makes it the default, and subsequent `node --version` reports major 26

#### Scenario: Node runtime dependencies are missing

- **WHEN** the module provisions Node through `fnm`
- **THEN** it ensures both `libatomic1` and `unzip` are installed before downloading the runtime

### Requirement: .NET runtime installation

The developer-runtime module MUST install the Microsoft package repository bootstrap package matching the detected OS release before installing the configured .NET SDK channel.

#### Scenario: .NET 10 on Debian 13

- **WHEN** `DOTNET_CHANNEL=10.0` and the target is Debian 13 without the Microsoft repository package
- **THEN** the module downloads and installs `https://packages.microsoft.com/config/debian/13/packages-microsoft-prod.deb`, refreshes apt metadata, and installs `dotnet-sdk-10.0`

#### Scenario: .NET on Ubuntu 24.04

- **WHEN** the target is Ubuntu 24.04 without the Microsoft repository package
- **THEN** the module uses the Ubuntu 24.04 Microsoft repository package before installing the configured SDK channel

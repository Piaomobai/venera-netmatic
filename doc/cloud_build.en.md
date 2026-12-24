# Building the Windows, Linux, and Android versions on a cloud machine

[简体中文](cloud_build.md) | **English**

If you do not want to install the toolchains locally and are not using the release workflow, you can build on a cloud machine such as Grok Build. For iOS and macOS, see [building on a cloud Mac](cloud_mac_build.en.md). The contents match the [release workflow](../.github/workflows/test-release.yml), and everything is written to `cloud-dist/` (ignored by Git). The scripts do not publish a Release and do not build the Headless Docker image (see [Docker deployment](docker_headless.en.md)).

| Script | Runs on | Output |
|---|---|---|
| `tool/cloud_linux_build.sh` | Ubuntu 24.04 x86_64 | Linux x64 `tar.gz` |
| `tool/cloud_android_build.sh` | Ubuntu 24.04 x86_64 | 4 **unsigned** APKs |
| `tool/cloud_win_build.ps1` | Windows x64 | portable `zip` |
| `tool/sign_android_apks.sh` | the computer that holds the signing key | signed APKs |

## Linux

```bash
bash tool/cloud_linux_build.sh
```

Missing system packages are installed with `apt` (non-root users need `sudo`). During the build, `sqlite3_flutter_libs` downloads source code from sqlite.org, so a restricted network must allow that host.

## Android

```bash
ACCEPT_ANDROID_LICENSES=yes bash tool/cloud_android_build.sh
```

Setting `ACCEPT_ANDROID_LICENSES=yes` means you agree to the [Android SDK license terms](https://developer.android.com/studio/terms). The build needs access to dl.google.com and about 10 GB of disk space.

The cloud machine only produces unsigned APKs; **do not upload the keystore to it**. Download the 4 APKs to the computer that holds the key and sign them there:

```bash
bash tool/sign_android_apks.sh <keystore file> <APK directory>
```

- Requires Java and Android SDK build-tools (or point `APKSIGNER` to `apksigner`).
- Passwords are read from `key.properties` (`storePassword`, `keyPassword`, `keyAlias`) next to the keystore. Without that file you are prompted.
- After signing, the certificate is compared with the one used by earlier releases. If it differs, the output is deleted and an error is reported.

## Windows

Run in an administrator PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -File tool\cloud_win_build.ps1 -InstallTools
```

`-InstallTools` installs Visual Studio 2022 Build Tools and NuGet if they are missing; using it means you agree to the Build Tools license terms. The first installation takes a while. If the build says symlink support is required, turn on Developer Mode on that cloud machine.

## Verifying

Each script writes `SHA256SUMS-<platform>.txt` to `cloud-dist/`. Compare the SHA-256 of the downloaded files. Signing changes the APKs, so rely on the certificate check of the signing script for them.

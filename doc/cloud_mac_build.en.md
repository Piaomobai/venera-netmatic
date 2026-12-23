# Building the iOS and macOS versions on a cloud Mac

[简体中文](cloud_mac_build.md) | **English**

If your machine is short of disk space or you do not want to install Xcode, you can build on Grok Build's cloud Mac. The results are an unsigned iOS IPA and a macOS ZIP, with the same names and contents as those of the [release workflow](../.github/workflows/test-release.yml).

> On 2026-12-23 the 2.8.6 IPA and macOS ZIP were built on Grok Build's cloud Mac. The cloud Mac is still in beta and its interface may change. The [official documentation](https://docs.grok.com/build/agents-window/cloud-agent/macos) takes precedence.

## Platforms

| Platform | How to build |
|---|---|
| iOS, macOS | The cloud Mac described here, or the release workflow |
| Android | Your own machine or the release workflow. Do not put the signing key into Grok Build |
| Windows, Linux | The release workflow, or a machine running that system |
| Headless Docker | [Docker deployment](docker_headless.en.md) |

## Files

- `.cursor/environment.json`: sets the cloud environment to macOS, asks for Xcode 16.4 (the same as `macos-15` in the release workflow), and runs the setup script. Grok Build keeps Cursor's directory name. The build on 2026-12-23 actually used Xcode 27.2 instead of the version requested here. Check `xcodebuild -version` at the start of the build log for the version really used.
- `tool/cloud_mac_setup.sh`: installs Flutter 3.47.3 (verifying its SHA-256), Rust, and the Dart dependencies. It can be run repeatedly.
- `tool/cloud_mac_build.sh`: builds and packages. The results are placed in `cloud-dist/`.
- `tool/cloud_mac_env.sh`: version numbers shared by the two scripts. When you upgrade Flutter, change it together with `FLUTTER_VERSION` in the release workflow.

## Preparation

- Your plan must include Cloud Agents. The official list is Premium and above, Teams, and Enterprise; Free and Plus do not include them.
- The cloud Mac pulls the code from a remote Git repository, so Grok Build must be authorized to access it. The permissions it asks for include pushing branches and managing workflows. We recommend authorizing only a dedicated build repository without history, Actions secrets, or signing keys.
- According to the official documentation, teams with Privacy Mode turned on cannot use the cloud Mac. It does not say whether personal accounts are affected.

## Steps

1. Open [Integrations](https://grok.com/dashboard/integrations) and click **Connect** next to GitHub. During authorization choose **Selected repositories** and select only the repository to build. The app name on GitHub is still shown as Cursor.
2. Create an agent in Grok Build, switch the project in the upper left corner to the repository you authorized, and choose a branch that contains the files above.
3. Click **This Mac** next to it, choose **Cloud** under **Run on**, then click the system button next to Cloud and change **Ubuntu** to **macOS**.
4. Send:

   ```text
   Run bash tool/cloud_mac_setup.sh, then run bash tool/cloud_mac_build.sh all.
   Do not change the code, and do not commit, push, or create a PR.
   If it fails, stop and paste the last 80 lines of the log.
   When it succeeds, list the files in cloud-dist/ and the contents of SHA256SUMS.txt.
   ```

5. Open `cloud-dist/` in the agent's **Files** tab and download the `.ipa` and `.zip`.

To build a single platform, replace `all` with `ios` or `macos`.

## Getting the packages

The Artifacts tab on the web cannot download ZIP files at the moment. [Official staff suggest](https://forum.cursor.com/t/cloud-agent-sidebar-zip-download-missing-ticket-t-g14634/173491) keeping the files in the workspace and downloading them from the Files tab, which is why the script writes to `cloud-dist/` inside the workspace. Git ignores that directory. If the Files tab does not show it, ask the agent to copy the files to its own artifacts directory and download them with the [Cloud Agents API](https://docs.grok.com/build/agents-window/cloud-agent/api/endpoints):

```bash
# Create an API key in the Grok Build dashboard. This command prompts for it, so it stays out of the shell history.
read -rs GROK_KEY
curl -u "$GROK_KEY:" "https://api.cursor.com/v1/agents/<agent-id>/artifacts"
curl -u "$GROK_KEY:" "https://api.cursor.com/v1/agents/<agent-id>/artifacts/download?path=<path from the previous command>"
```

The last command returns a download address that is valid for 15 minutes. After downloading, run `shasum -a 256 <file>` and compare the result with `SHA256SUMS.txt`.

## Installing

- iOS: the IPA is unsigned. Sign it in your own way before installing.
- macOS: the app is not notarized. You may need to allow it under "System Settings → Privacy & Security" when you open it for the first time.

## Troubleshooting

- **Cloud is grayed out**: the current project is not connected to a Git repository. Finish steps 1 and 2 first, and do not choose a personal folder as the project.
- **There is no macOS option**: check whether your plan includes Cloud Agents and whether Privacy Mode is turned on.
- **No machine is available**: the number of cloud Macs is limited during the beta. Try again later.
- **The iOS platform is not installed**: change Xcode in `.cursor/environment.json` to `26.6` and try again.
- **The iOS version crashes as soon as it opens**: this happens when 2.8.6 or earlier is built with Xcode 27 (iOS 27 SDK). Use the code of 2.8.7 or later.
- **The setup script times out**: the default limit is 90 minutes. You can change it with **Install timeout** in the environment settings.

## Afterwards

You can remove Cursor or narrow the repositories it can access in your [GitHub application settings](https://github.com/settings/installations). According to the official documentation, virtual machine snapshots that contain code are deleted after 30 idle days and cannot be deleted earlier by hand.

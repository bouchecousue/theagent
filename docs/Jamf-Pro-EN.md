# Deploy TheAgent with Jamf Pro

[Français](Jamf-Pro.md) · **English**

This guide covers **TheAgent 1.0.12, build 13**, on Intel and Apple silicon Macs running macOS 14 or later. Start with a small pilot group enrolled in Jamf Pro. Include a Mac on Wi-Fi and, if possible, one connected over Ethernet.

**What to check on each pilot Mac** — Open an incident and look for network readings taken before and after the user clicked **My Internet Is Acting Up**. Even when Jamf reports a successful installation, check that TheAgent is taking readings in the user’s session.

## 1. Download and check the files

- [TheAgent-1.0.12-Jamf.pkg](https://github.com/bouchecousue/theagent/releases/download/v1.0.12/TheAgent-1.0.12-Jamf.pkg) installs the app in `/Applications`. The other package on the [1.0.12 release page](https://github.com/bouchecousue/theagent/releases/tag/v1.0.12) is the graphical installer.
- [TheAgent-Managed-Login-Items.mobileconfig](https://raw.githubusercontent.com/bouchecousue/theagent/v1.0.12/deploy/mdm/TheAgent-Managed-Login-Items.mobileconfig) approves the background service that listens for LLDP/CDP announcements over Ethernet. These announcements can identify the switch and port connected to the Mac.
- [TheAgent-Disable-Updates.mobileconfig](https://raw.githubusercontent.com/bouchecousue/theagent/v1.0.12/deploy/mdm/TheAgent-Disable-Updates.mobileconfig) is optional. Deploy this separate profile to keep updates under Jamf Pro control.

Sparkle uses the [appcast.xml](https://github.com/bouchecousue/theagent/releases/latest/download/appcast.xml) feed and an app archive ([TheAgent-1.0.12.zip](https://github.com/bouchecousue/theagent/releases/download/v1.0.12/TheAgent-1.0.12.zip) for this release). Use the same Jamf package with or without the update restriction. The ZIP and feed are for in-app updates only.

Check the files in the download folder before importing them. Run the last command only if you use the optional profile.

```sh
pkg=TheAgent-1.0.12-Jamf.pkg
shasum -a 256 "$pkg"
pkgutil --check-signature "$pkg"
spctl --assess --type install --verbose=4 "$pkg"
plutil -lint TheAgent-Managed-Login-Items.mobileconfig
plutil -lint TheAgent-Disable-Updates.mobileconfig
```

The Jamf package’s SHA-256 checksum should be `13e74e33e109ede03da75fb28f8eb35fecb8ce6bc2f966ded28695c9ab1aa584`. Check for a **Developer ID Installer** signature from team `KG594VW54K`, Gatekeeper acceptance and valid XML for each profile. Stop the import if any check fails.

## 2. Deploy profiles to the pilot group

In Jamf Pro, go to **Computers → Configuration Profiles → Upload**. Upload each selected `.mobileconfig` file separately. Select computer-level deployment and automatic installation, limit **Scope** to your pilot group and save.

Both profiles are unsigned XML. Review [Jamf’s notes on importing unsigned profiles](https://learn.jamf.com/r/en-US/jamf-pro-documentation-current/Uploading_a_Configuration_Profile_macOS). Check the settings after import and confirm each selected profile is installed on the pilot Macs **before deploying the package**.

### Manage updates with Jamf Pro

Starting with version 1.0.11, TheAgent honors the [managed preference](https://developer.apple.com/documentation/devicemanagement/managedpreferences) in the `fr.bouchecousue.theagent.mdm.disableupdates` profile. Check that the `com.apple.ManagedClient.preferences` payload sets `DisableAppUpdates` to the **Boolean** value `true` under `Forced` in the `fr.bouchecousue.theagent` domain.

Jamf Pro enrollment alone does not disable updates. While this preference is enforced, TheAgent blocks automatic and manual checks, including checks from the menu, and prevents in-app update installation. Jamf Pro can still install a new version by package.

### Approve the Ethernet service

| Setting | Expected value |
| --- | --- |
| Original profile identifier | `fr.bouchecousue.theagent.mdm` |
| Payload type | `com.apple.servicemanagement` |
| Rule | `RuleType = Label` |
| Service | `RuleValue = fr.bouchecousue.theagent.topologyd` |
| Signing team | `TeamIdentifier = KG594VW54K` |

Keep the exact service label and [Apple’s signing team constraint](https://developer.apple.com/documentation/devicemanagement/servicemanagementmanagedloginitems/rule) in **the same rule**. If you sign your own build, also update the signature checks in the app and the helper.

The profile does not install TheAgent, grant Local Network or Location access, or launch the app at login.

## 3. Install the package

1. If your principal distribution point is in the cloud, go to **Settings → Computer management → Packages → New** and upload the Jamf package. For a local distribution point, use your existing package transfer process. Check that the file is available on the distribution point serving the pilot Macs. [Uploading a package to Jamf Pro](https://learn.jamf.com/r/en-US/jamf-pro-documentation-current/Uploading_a_Package_to_Jamf_Pro).
2. Go to **Computers → Policies → New**. Name the policy **TheAgent 1.0.12 — Pilot**, set the trigger to **Recurring Check-in** and the execution frequency to **Once per computer**.
3. In **Packages**, add the package and select **Install**. In **Maintenance**, select **Update Inventory**. Limit **Scope** to the pilot Macs that have received the selected profiles and save. [Package deployment in Jamf Pro](https://learn.jamf.com/r/en-US/jamf-pro-documentation-current/Package_Deployment).

Before an update, ask users to finish any active incident captures. The [postinstall script](https://github.com/bouchecousue/theagent/blob/v1.0.12/Support/PackageScripts/postinstall) closes the current user’s running copy of TheAgent, attempts to register the helper again and launches the app in the menu bar. If nobody is signed in, the script exits without launching the app. Ask the user to open TheAgent at their next login. Installation can succeed even if the app fails to launch.

## 4. Verify each Mac

Check the package receipt, app version and signature. The two `plutil` commands should return `1.0.12` and `13`, respectively.

```sh
app=/Applications/TheAgent.app
pkgutil --pkg-info fr.bouchecousue.theagent.pkg
plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist"
plutil -extract CFBundleVersion raw -o - "$app/Contents/Info.plist"
codesign --verify --deep --strict --verbose=2 "$app"
```

Ask the user to complete the following checks.

1. Choose **Open TheAgent** from the menu bar or launch the app from **Applications**. Finish setup, even if you choose **Not Now** for a permission. You can close the main window. Leave the app running to keep collecting readings.
2. Review permissions under **Data & Privacy**. The app can request Local Network access on macOS 15 and later. Location access lets macOS share the Wi-Fi network name and access point address with TheAgent. When connected over Wi-Fi, check the network name under **Overview**.
3. Wait for two readings in **Timeline**, about 30 seconds apart. Click **My Internet Is Acting Up** and allow about two minutes for the capture to finish. Open **Incidents**, select the incident and check the timestamps before and after the click. The conclusion reflects conditions at the end of the capture, when the connection may have recovered.
4. If you use Ethernet discovery, go to **Data & Privacy → Ethernet LLDP/CDP Discovery → Privileged Helper**. Look for **Enabled**. With Ethernet as the active connection, click **Discover LLDP/CDP**. An empty result can mean the switch sent no announcements during the eight-second listening window.
5. If Jamf Pro manages updates, open **Data & Privacy → TheAgent Updates**. Look for “Your organization manages TheAgent updates on this Mac.” and confirm that **Check for Updates…** is unavailable in the menu.

**Built-in help** — Open **Help → TheAgent Help** or click **?** in the menu bar panel. **Getting started**, **A video call freezes** and **Troubleshooting** are available offline. The app and help follow the user’s macOS language preferences and support English and French.

History stays on the Mac for up to 90 days. Network tests contact external services listed in **Data & Privacy**. The user decides whether to share an incident with support.

## 5. Troubleshoot or roll back

| Symptom | First check |
| --- | --- |
| Package installed, no menu bar icon | Open TheAgent from Applications. Test a new login session as well. If the app should launch at every login, configure and test a separate login policy. |
| Icon visible, empty timeline | Open the main window, finish setup and check for new readings. |
| Approval Required | Check the installed profile, service label and signing team. Click **Refresh Status**. [Apple’s background task diagnostics](https://support.apple.com/guide/deployment/depdca572563/web) include `sfltool dumpbtm`. |
| Helper Unavailable for This Copy | Check the signature of the app in Applications. Its helper is bundled at `TheAgent.app/Contents/MacOS/TheAgentTopologyDaemon`. |

**To expand the rollout**, extend the scope of the selected profiles first, then the policy, one group at a time. Repeat the checks for each group. Create a separate policy for the next release so Macs that have already run the previous policy can receive the update.

**To restore in-app updates**, remove a pilot Mac from the scope of the update restriction profile only. Confirm its removal, quit and reopen TheAgent. Verify that update controls return and test a manual check before expanding the change. Leave the Ethernet profile in place.

**To stop the rollout**, disable the installation policy and any login policy for TheAgent. Existing installations remain in place. To remove the app from a pilot Mac, quit TheAgent and run the following command while the app is still installed.

```sh
/Applications/TheAgent.app/Contents/MacOS/TheAgent --unregister-helper
```

Check the JSON output and exit code. If unregistration fails, keep the app installed to troubleshoot the service. After a successful result, remove the app and exclude the Mac from the scope of each TheAgent profile. Handle retention of local history separately. Before reverting to a previous version, check that it can read existing data on a pilot Mac.

# TheAgent for Mac

[Français](README.md) · **English**　|　[Watch the 42-second video](https://youtu.be/29pnYYUoj9M) · [Download for Mac](https://github.com/bouchecousue/theagent/releases/latest) · [Deploy with Jamf Pro](https://github.com/bouchecousue/theagent/wiki/Jamf-Pro-EN)

Your video call freezes. By the time support calls back, everything works again. **TheAgent keeps network readings from around the time of the incident on your Mac** so you can see what happened after the call resumes.

[![TheAgent menu with sample readings. The Wi-Fi signal is weak, the router takes 110 ms to respond and the My Internet Is Acting Up button lets you flag the problem.](docs/images/TheAgent-en.png)](https://youtu.be/29pnYYUoj9M)

At BoucheCousue, we believe **everyone should be able to understand why their connection slows down**, at home or at work. That’s why we’re sharing TheAgent for free, including the source code. You can use it, adapt it to your needs and share your improvements under [GPLv3](LICENSE).

## The next time your connection drops

1. **Before a problem occurs**, open TheAgent in Applications and finish setup. Leave it running in the menu bar. Your Mac checks its connection about every 30 seconds.
2. **When the call freezes**, click the menu bar icon and choose **My Internet Is Acting Up**. TheAgent groups the available readings from the previous five minutes and keeps recording for about two more minutes.
3. **Once you’re back online**, open **Incidents**. Look at the readings around the time the call froze. The final assessment may already show a normal connection. Click **Share…** to review the summary, copy it into a message or save it as a text file. The summary omits the Wi-Fi network name and IP and MAC addresses. TheAgent sends nothing automatically.

In the video, the Wi-Fi signal is weak and even the router is slow to respond. Move closer to the access point, then compare response times in **Timeline**. If you forgot to click, check there anyway. You may still find readings from the time of the call.

TheAgent checks your Wi-Fi or Ethernet link, router, domain name resolution (DNS) and internet access (HTTPS). It suggests a [likely cause](docs/DIAGNOSTIC.md) based on those readings. A short interruption can fall between checks.

## Install and get help

- **macOS 14 or later** on Intel and Apple silicon Macs. Open the [latest release](https://github.com/bouchecousue/theagent/releases/latest), download [TheAgent-1.0.12.pkg](https://github.com/bouchecousue/theagent/releases/download/v1.0.12/TheAgent-1.0.12.pkg) and open it. The [TheAgent-1.0.12-Jamf.pkg](https://github.com/bouchecousue/theagent/releases/download/v1.0.12/TheAgent-1.0.12-Jamf.pkg) package is for managed installations.
- **Language** — TheAgent follows your Mac’s language preferences and supports English and French. To override the language for TheAgent, go to System Settings → General → Language & Region → Applications, then quit and reopen the app.
- **[Offline help](docs/Help.md) from 1.0.8 onwards** — Click **?** in the menu bar panel or choose **Help → TheAgent Help**. Search for “video call”, “Wi-Fi” or “share” to find step-by-step instructions.

## Update TheAgent

On a personal Mac, use the `.pkg` installer the first time you install TheAgent or to upgrade an older version that cannot check for updates yet.

In **Data & Privacy → TheAgent Updates**, click **Check for Updates…**. Daily checks are off by default. If you turn them on, you can also allow updates to install automatically when you quit TheAgent. macOS may require administrator approval.

TheAgent uses Sparkle to check for updates on GitHub over HTTPS without sending your diagnostics. Both the update feed and the downloaded archives are signed.

## What stays on your Mac

TheAgent keeps up to 90 days of history locally. After 48 hours it retains one reading every 15 minutes outside incidents. You can delete the history in **Data & Privacy**.

The **text summary (.txt)** uses the app’s language, English or French. **JSON exports** of a single incident or your entire history are always in English, even for older incidents. Network names, device names and raw data stay unchanged. The JSON file may include IP and MAC addresses or device identifiers. Review it before sharing it privately.

Local Network access lets TheAgent test the router. macOS requires Location Services permission to reveal the Wi-Fi name and the access point’s address. TheAgent does not record your location.

DNS and HTTPS checks use Cloudflare. To identify your provider, TheAgent queries Team Cymru using your public IP address and may consult the RIPE Database. It looks up manufacturers offline using [public IEEE records](docs/IEEE-OUI.md).

## For IT teams

The [Jamf Pro guide](https://github.com/bouchecousue/theagent/wiki/Jamf-Pro-EN) covers the profile, package, pilot group, checks in a signed-in session and removal. A [copy is included in this repository](docs/Jamf-Pro-EN.md). The [management profile](deploy/mdm/TheAgent-Managed-Login-Items.mobileconfig) approves the background service for LLDP/CDP Ethernet discovery. Local Network and Location Services permissions remain separate.

To manage updates exclusively through Jamf Pro, enforce the Boolean preference `DisableAppUpdates` with the value `true` in the `fr.bouchecousue.theagent` domain. TheAgent then disables manual and automatic checks and explains that your organization manages updates.

## Build and contribute

Use Xcode with Swift 6 and [XcodeGen](https://github.com/yonaskolb/XcodeGen). NetworkCheckKit is included in `Packages/`. Quit any running copy before testing a local build. The launch script closes other processes named TheAgent.

```sh
git clone https://github.com/bouchecousue/theagent.git
cd theagent
./script/build_and_run.sh
```

Quit the app before running the tests from the project directory.

```sh
xcodebuild -project TheAgent.xcodeproj -scheme TheAgent -destination 'platform=macOS' \
  CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= CODE_SIGN_STYLE=Manual test
```

Ethernet discovery requires [appropriate code signing](docs/DEPLOYMENT.md). See the [architecture notes](docs/PRODUCT_V1.md) for details. When [reporting an issue](https://github.com/bouchecousue/theagent/issues), include your macOS and TheAgent versions, the steps you took and what happened. Keep network exports and identifying screenshots out of public discussions.

Maintainers can use [publish.py](script/publish.py) to test, sign, notarize and publish both packages. See the [release guide in French](docs/DEPLOYMENT.md).

## Licence

© 2026 BoucheCousue. TheAgent and the bundled NetworkCheckKit source code are distributed under the [GNU General Public License, version 3 only](LICENSE) (`GPL-3.0-only`), without warranty. The [IEEE data](docs/IEEE-OUI.md) is documented separately.

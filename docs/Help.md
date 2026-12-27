# TheAgent Help

[Français](Aide.md) · **English** · [Watch the video](https://youtu.be/29pnYYUoj9M)

## Getting started

TheAgent regularly checks your Mac’s connection. If a video call freezes, you can review the readings from that moment, even after the connection recovers.

### 1. Open TheAgent

Launch TheAgent from Applications. If its icon is already in the menu bar, click it and choose “Open TheAgent”.

### 2. Finish setup

macOS may ask for Local Network access, then Location access to identify your Wi-Fi network. You can choose “Not Now” and revisit these permissions in Data & Privacy.

### 3. Leave the app running

After setup, TheAgent takes a reading about every 30 seconds. You can close the window and keep the menu bar icon active. Quitting the app stops monitoring.

## A video call freezes

Flag the problem as soon as it happens. TheAgent saves network readings without recording audio or video from your call.

### When the connection drops

Click TheAgent’s icon in the menu bar and choose “My Internet Is Acting Up”. The app gathers available readings from the previous 5 minutes and keeps taking readings for about 2 more minutes. Choose “Stop Incident Capture” to finish sooner.

### When the call resumes

Open Incidents and select the time you flagged the issue. Check readings close to the interruption. The conclusion reflects conditions at the end of the capture, when your connection may already have recovered.

### If Wi-Fi is the likely cause

If the signal is weak and the router repeatedly responds slowly, move closer to the access point or try an Ethernet cable. Click Refresh, then compare the readings in Timeline.

## Read the diagnosis

Overview shows the most recent reading from this Mac. Check the likely cause and the supporting observations before changing any settings.

### What does the score out of 100 mean?

A higher score means better results in these tests. “Reading awaiting confirmation” means that a change needs another check. Wait for the next reading or click Refresh. A dash may mean there isn’t enough data.

### Wi-Fi and local network

Wi-Fi signal strength helps you assess the wireless link. Gateway response time measures the round trip from your Mac to your router in milliseconds. If it differs sharply from the usual readings, measure again.

### DNS and Internet

DNS translates a website name into an IP address. The HTTPS test connects to a destination on the internet. If the router responds quickly and only DNS fails, mention this to your support team.

### What if everything looks normal?

A short interruption can fall between readings. The video call service may also have an issue the tests can’t detect. Note which service you used and when the call froze.

## Review and share

The interface and the text summary (.txt) use the language you choose in macOS. JSON exports are always in English, even for older incidents. TheAgent does not send anything automatically.

### Find a slowdown

In Timeline, find the network and time of the issue. Compare the readings before and after it. You may still find useful readings even if you forgot to flag the issue.

### Share a summary with support

Open Incidents and select a report. Wait for the capture to end or stop it, then click “Share…”. Review the text and click “Copy Summary” to paste it into your message, or “Save…” to create a text file (.txt).

### If support asks for detailed readings

“Export JSON…” saves only the selected incident and its readings. “Export…” in Data & Privacy includes your entire history. Both exports preserve network names, device names and raw data. They may include IP and MAC addresses or device identifiers. Use a private channel.

## Privacy and access

Your history stays on your Mac. Open Data & Privacy to review permissions and the services used for network tests.

### Why are these permissions needed?

Local Network access lets the app test your router and identify nearby equipment. macOS requires Location access to reveal the Wi-Fi network name and access point address. TheAgent does not record your location.

### Which services does the app contact?

DNS and HTTPS tests use Cloudflare. To identify your provider, TheAgent queries Team Cymru using your public IP address and may consult RIPE Database. MAC address vendor lookups run on your Mac. To check for updates, TheAgent contacts GitHub over HTTPS without sending your diagnostics.

### Keep or delete readings

History covers up to 90 days. After 48 hours, TheAgent keeps one reading per 15-minute interval outside incidents. Choosing Delete History… removes local readings and incidents after confirmation. Files you previously exported remain separate.

## Troubleshooting

First check the time of the latest reading. Missing information can depend on the permissions you granted or the network you’re using.

### No readings appear

Open the main window and finish setup. Check your Wi-Fi connection or cable, then click Refresh. In Data & Privacy, also check Local Network access.

### The Wi-Fi name is hidden

Check that your Mac is using Wi-Fi. Request Location access in Data & Privacy. If you previously denied permission, open Location Services in macOS, allow TheAgent if you wish, then return to the app.

### The gateway doesn’t respond but the internet works

Some routers ignore test requests called pings. If the HTTPS test succeeds, ask your support team whether this filtering is expected.

### No Ethernet equipment found

LLDP/CDP discovery requires an Ethernet connection, an approved background service and equipment that announces its presence. Check the service status in Data & Privacy. On a managed Mac, contact your IT team.

## Language and links

TheAgent is free and open source software from BoucheCousue. This guide is available offline. The links below require an internet connection.

### Change the language

TheAgent follows your macOS language preferences and supports English and French. To change only the app’s language, open System Settings → General → Language & Region → Applications. Choose TheAgent, then quit and reopen the app.

### Update TheAgent

In Data & Privacy, click “Check for Updates…”. Daily checks are off by default. If you turn them on, you can also choose to install updates when you quit TheAgent. macOS may require administrator approval. If your organization manages updates, a message appears in place of these options.

### Report an app issue

On GitHub, include your macOS and TheAgent versions, the steps you took and what happened. Keep network exports and screenshots containing personal information out of public discussions.

- [View the project on GitHub](../README.en.md)
- [Download the latest version](https://github.com/bouchecousue/theagent/releases/latest)
- [Deploy with Jamf Pro](Jamf-Pro-EN.md)

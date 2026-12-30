![NotchPulse for macOS. Local sessions on the left, remote sessions on the right. The lights change as work finishes or needs input.](docs/assets/notchpulse.gif)

<p align="center">
  <b><a href="https://github.com/EMDPLab/notchpulse-codex/releases/latest">Download for Mac</a></b> &nbsp; · &nbsp;
  <b><a href="docs/GETTING_STARTED.md">First-time setup</a></b> &nbsp; · &nbsp;
  <a href="#demo">21s demo</a> &nbsp; · &nbsp;
  <a href="README.ko.md">한국어</a> &nbsp; · &nbsp;
  <a href="docs/GUIDE.md">User guide</a> &nbsp; · &nbsp;
  <a href="LICENSE">MIT license</a>
</p>

**NotchPulse turns the edges of your MacBook notch into status lights for Codex.** Local sessions sit on the left. Remote sessions sit on the right. Each gets a small bar, so you can see a test run finish on your Mac while a session on another machine waits for your approval.

Click either side, then select a conversation to open it in Codex. You can aim for the top edge of the screen, including the gaps between the lights.

**Hover over either side** to see session names and why a bar is red. The preview distinguishes questions, approval requests and plan reviews when the agent supplies that information. Turn it off under **Indicator → Hover Preview**.

**First time here?** Local tasks appear automatically. For remote tasks, connect the computers in the ChatGPT desktop app first.

[Install](docs/GETTING_STARTED.md#install) · [Test locally](docs/GETTING_STARTED.md#local) · [Pair another computer](docs/GETTING_STARTED.md#remote) · [SSH](docs/GETTING_STARTED.md#ssh) · [Troubleshooting](docs/GETTING_STARTED.md#help)

## Demo

![A local task finishes. A remote task asks a question. After answering in Codex, select Done on the right to reopen the remote test results.](docs/assets/walkthrough-en.gif)

[Download the 21-second MP4](https://github.com/EMDPLab/notchpulse-codex/releases/download/v1.7.6/NotchPulse-demo-en.mp4) · Illustrated with sample sessions. Answer in Codex, then choose **Done** from the notch menu to read the result.

## Read the lights

| Signal | What it means |
| --- | --- |
| 🟠 Pulsing amber | The session is working. |
| 🔴 Steady red | A question or approval needs your attention. |
| 🟢 Bright green bar | Work finished. Pick the row to read the result. |
| 🔴 Double blink | The session was blocked or failed. |
| ➖ Thin gray line | The slot is free. |

Choose **Preview Signals → Idle vs Done** to compare the two for three seconds. At the default size, an empty slot is 4 pixels tall and a finished task is 10 pixels tall. You can click anywhere in the group.

Three lights stack on each side by default. A fourth session adds another column. After six, the last light groups the remaining sessions in a submenu. An unopened result stays green for up to 20 minutes. **Clear Completed** clears only the side you clicked.

**Opening a Codex session resets its light.** When macOS hands off the link, that slot returns to a thin gray line unless another session needs it. Other lights stay in place. A new question, a change in status or a new turn can light it again. Option-clicking to reveal a folder leaves the status alone.

**A task finishing flashes the entire notch green once.** The light fades in under a second and the completed bar stays green. Existing results stay quiet when the app starts. Try **Preview Signals → Done**.

![The remote bar changes from amber to green. A brief green glow follows the notch and fades away.](docs/assets/completion.gif)

**When any bar turns red, a soft red light follows both sides and the bottom of the notch.** The rim slowly brightens and dims until the last red bar clears. The bar stays steady for a question or approval and blinks twice for an error. Try **Preview Signals → Waiting for input** to see it for three seconds.

The amber glow stays close to the working bar. Low Power Mode, Reduce Motion and turning off **Indicator → Animate** keep the lights steady. NotchPulse listens for file changes instead of polling on a timer.

## Try it on your Mac

1. Download the **macOS arm64 ZIP** from [Releases](https://github.com/EMDPLab/notchpulse-codex/releases/latest). The prebuilt app requires Apple silicon and macOS 15 or later.
2. Unzip it, move **NotchPulse.app** to Applications and open it. The app lives in the menu bar. On a display without a notch, the two groups appear side by side.
3. Choose **Preview Signals → Multiple Sessions** for a three-second display check. For a [real local test](docs/GETTING_STARTED.md#local), ask Codex to summarize a project on this Mac. Watch the left side change from amber to green.
4. To monitor another computer, [connect the host](docs/GETTING_STARTED.md#remote), open a project on it from this Mac and send a request. Look for **Codex Remote** in the right menu.

The download is ad hoc signed and has no Apple notarization. macOS may block it on first launch. You can [build it locally](#build-from-source) with Xcode. A SHA-256 checksum accompanies each release.

**Upgrading from 1.6.1 or earlier?** Quit NotchPulse and replace the app once at its current location. Starting with 1.7.0, NotchPulse checks GitHub roughly hourly while running. It verifies the signed feed and ZIP and restarts only the indicator. Open **Updates → Check for Updates…** to check now. Turn off **Updates → Automatically Update** to stop background checks.

## What it can see

- **Local.** Codex and Claude Code work from local session files. Conversation links are specific to Codex. Optional hooks add event coverage and support for OpenCode 2 and Antigravity.
- **Remote.** Keep the Codex desktop app connected to the remote host. NotchPulse reads the host catalog and events already delivered to this Mac. There's nothing extra to install on the other computer. Remote links include the original host.
- **Limits.** A missing desktop event can delay or hide a status change. A working remote session expires after ten minutes of silence. Codex updates can change the underlying formats. See [how detection works](docs/ARCHITECTURE.md).
- **Privacy.** The updater contacts GitHub to check for and download releases. Session data, titles and folder paths stay on your Mac. Optional hooks write filtered status metadata locally. [Hook setup and removal](docs/GETTING_STARTED.md#agents) are manual.

## Build from source

With Xcode and Swift 6 installed, run the following in Terminal.

```sh
git clone https://github.com/EMDPLab/notchpulse-codex.git
cd notchpulse-codex
swift test
scripts/build-app.sh
open .build/NotchPulse.app
```

Swift Package Manager downloads the pinned [Sparkle](https://sparkle-project.org/) dependency for updates. For a custom build, switch off automatic updates to keep your changes. If a light gets stuck, [open an issue](https://github.com/EMDPLab/notchpulse-codex/issues/new) with your macOS version, agent version, whether the session was local or remote, and what you saw. Please leave out private session logs.

## Credits

NotchPulse adapts the status engine from [Stanislav Khromov’s sidepulse-swift](https://github.com/khromov/sidepulse-swift/tree/c338fadecddc513bd7c076a87f2b427de075915a), based in part on [Peter Kuhar’s SidePulse](https://github.com/inteliwear/sidepulse). It runs without external hardware. The original [MIT notices](LICENSE) are included in the source and app bundle.

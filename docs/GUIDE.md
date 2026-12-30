# NotchPulse user guide

[First-time setup](GETTING_STARTED.md) · [한국어 연결 안내](GETTING_STARTED.ko.md) · [21-second demo](../README.md#demo)

Small, rounded status lights extend directly from the Mac camera notch. Each bar shows the state of a session. Open **NotchPulse.app** to start it. There is no Dock icon or hardware requirement. The Apple silicon release runs on macOS 15 or later and is signed locally.

## Using the bars

**Local sessions appear on the left and Codex Remote sessions on the right.** The same colors mean the same states on both sides. Click either side for its session list, or hover for numbered labels. **Clear Completed** and signal previews apply to that side. Size, layout and animation settings apply to both.

Hold the pointer over a group for about a tenth of a second. **Hover Preview** shows up to six sessions. Numbers and colors match the bars. Each title comes from the conversation or falls back to the project name or a short identifier. Questions, command approvals, file changes and plan reviews get separate labels where available. The preview updates in place. Click to open the normal menu or move away to dismiss it. Turn off **Indicator → Hover Preview** before sharing your screen if titles are private.

![Sample sessions showing a command approval and a finished task](assets/hover.png)

Three lights stack vertically on each side by default. On a 2× Retina display, each rounded tip reaches 5 points beyond the camera’s safe area. The black background extends about 8 points. A second column fits inside the same click target. Move the pointer to the top edge of the screen above the bars and click to open the menu. Hovering highlights the button. The gaps between the bars and the space on either side respond to clicks too.

Read each column from top to bottom, starting on the left. Choose **Bars → Horizontal** to read left to right across rows, or **Bars → Vertical** to return to the compact layout. The app remembers your choice. Hover over the bars to see the numbered sessions. The numbers match the bar positions.

**Click a bar group, then choose a green Done row to open that conversation in Codex.** This works for running and waiting Codex sessions too. Remote rows open on their original host. The menu shows the conversation title when available. After macOS accepts a Codex link, the selected light resets. A new status or turn can relight it. A failed launch leaves the light alone. Option-click a local Codex row to reveal its working folder in Finder. Other providers keep their folder or session details action.

**Bars → Automatic** adds a second column when a fourth session appears on that side at the default size. Each side has its own capacity and position history. With larger bars or a shorter menu bar, the app fits as many as it can vertically before adding columns. You can also select 1 combined bar or a fixed group of 2, 3, 4 or 6 bars. The 20-pixel setting supports up to 4 bars. If the sessions outnumber the bars, the last bar combines the remaining sessions. Open that row in the menu for individual details.

Each session keeps its position as its status changes while there is space. A session’s subagents share its bar. Unopened results stay green even when another session is busy. **Clear Completed** frees those positions. Unused slots appear as thin gray lines. **Launch at Login** is optional.

| Signal | Meaning |
| --- | --- |
| Thin gray line | Idle |
| Cycling amber | Working or running a tool |
| Bright green bar | Done, until opened, cleared or 20 minutes have elapsed |
| Steady red | Input or permission needed |
| Double red blink | Blocked or failed |

Within a shared bar, errors take priority over requests for input, followed by work in progress and completed sessions. With two or more bars, use **Preview Signals → Idle vs Done** to compare the thin gray line and the full green bar for three seconds. **Multiple Sessions** also previews work and alerts. The ambient glow follows the working pulse and error blink. Low Power Mode, Reduce Motion and turning off **Indicator → Animate** disable the animations. The menu always provides a text label.

**Indicator** offers bar thicknesses of 10, 14 and 20 physical pixels. The bars turn upright in horizontal mode and adjust to fit shorter menu bars. Choose **Indicator → Local Left · Remote Right** for the default split layout. The two groups share a black background. Each retains at least 22 points of clickable width beside the camera across the full height of the menu bar. The middle of the camera area ignores clicks. It uses no Accessibility or Screen Recording permission. On Macs without a notch, the two groups sit side by side in a single menu bar item. To combine all sessions again, choose **Left of Notch**, **Right of Notch** or **Standard Menu Bar**. Reopening the running app opens its menu.

## Updates

**Upgrading from 1.6.1 or earlier?** Quit NotchPulse and replace the app once at its current location. Starting with 1.7.0, NotchPulse checks GitHub roughly hourly while running. It verifies the signed feed and ZIP and restarts only the indicator. Open **Updates → Check for Updates…** to check now. Turn off **Updates → Automatically Update** to stop background checks.

Use the **Updates** submenu on either side to see the installed version and last check time. Closing the menu lets a prepared update restart the app. The update keeps the app at the same path for hooks. macOS may ask for permission if the destination is read-only. If a check fails, the existing app keeps running. Try a manual check to see the error.

## What it watches

Codex and Claude Code work immediately when they write local session events. NotchPulse watches changes in their session folders and reads recent event metadata locally. It also recognizes existing SidePulse hook logs. Session data stays on the Mac. Only the updater contacts GitHub. The default setup leaves agent settings alone.

**Completion flash.** When a local or remote task finishes, the notch rim lights up green once for 0.85 seconds. The bar stays green. Opening a menu, clearing a result, or restarting the app does not replay that flash. **Preview Signals → Done** shows the effect. The flash requires a notch and follows the same motion settings as the other effects.

**Codex Remote** shows sessions on connected Codex hosts when Codex Desktop delivers their activity to this Mac. Click a bar to see its session name. NotchPulse uses the local Codex host catalog and desktop log events. The remote computer needs no additional helper. Keep Codex Desktop connected. Sessions that produce no events on this Mac are invisible to the indicator. Codex updates may change the event formats.

A remote question or approval notification turns its light steady red. Background progress leaves the light red. A successful message sent into that same turn (`turn/steer`) counts as a reply and restores amber. A new turn, completion, failure or interruption also clears the pending question. If Codex Desktop omits the notification, the app cannot detect the question.

After the initial scan, NotchPulse watches for changes to session files, desktop logs and databases. Desktop notifications can advance a pending batch of writes. NotchPulse keeps unclassified events in memory for up to one hour so a late host catalog can restore the session without a relaunch. A recent active turn on a known remote host can supply a missing start. A temporary database lock triggers up to three retries. These checks use local data and do not poll the remote computer.

Expiry uses cached timestamps. **Refresh Sessions** requests a fresh scan. Remote completion notifications turn the bar green. When the notification is missing, NotchPulse also checks the synced thread update and two desktop activity lists. A newer update and absence from both lists for the end check let the app infer completion after a six-second grace period. If there is insufficient evidence, the working bar expires after ten minutes of silence. Long silent tasks can therefore disappear until the next event.

Some agent versions omit permission dialogs, interruptions or errors from session files. For more complete event coverage, choose **Agent Hooks** and select the relevant agent. OpenCode 2 and Antigravity require hooks. New Codex hooks need approval in Codex via `/hooks`. An agent may need a new session before its settings take effect.

Settle on a location for the app before installing hooks. Each optional hook calls the helper inside that app. It stores local status metadata including session IDs, working folders, tool names and command fingerprints under `~/Library/Application Support/NotchPulse/logs`. These logs omit prompts, replies and command text. The helper keeps the agent's normal permission checks. Remove any hooks through the same menu before moving or deleting the app. Turn off **Launch at Login** and quit to stop the indicator.

## Build and test

Use Xcode with a Swift 6 toolchain. Swift Package Manager fetches Sparkle at the exact version in Package.resolved.

```sh
swift test
scripts/build-app.sh
open .build/NotchPulse.app
.build/NotchPulse.app/Contents/MacOS/NotchPulse --status
```

The last command lists the current aggregate, providers and modes. See [architecture](ARCHITECTURE.md) for the event flow and limitations.

## Credits

Adapted from [khromov/sidepulse-swift](https://github.com/khromov/sidepulse-swift), revision `c338fad`, including the status rules derived from [inteliwear/sidepulse](https://github.com/inteliwear/sidepulse). The [MIT license](../LICENSE) is also in the application bundle.

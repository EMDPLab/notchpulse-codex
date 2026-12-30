# Your first session in NotchPulse

[한국어](GETTING_STARTED.ko.md) · [Watch the demo](../README.md#demo) · [Download](https://github.com/EMDPLab/notchpulse-codex/releases/latest) · [Menu reference](GUIDE.md)

**Start with one local task.** Install NotchPulse on the Mac where you want to see the lights. It picks up local activity automatically. You do not need a NotchPulse account, API key, device code or hook for the first test.

| Where does the task run? | What to set up | Where to look |
| --- | --- | --- |
| This Mac | [Open a local Codex conversation](#local) | Left |
| Another Mac or Windows PC | [Connect the computers in the desktop app](#remote) | Right |
| A development machine reached over SSH | [Add the SSH project in the desktop app](#ssh) | Right |
| Claude Code, OpenCode or Antigravity | [Local agent setup](#agents) | Left |

The side follows **where the work runs**. If you use a phone to control a task that runs on this Mac, it is still local here.

<a id="install"></a>
## 1. Install and check the lights

1. Check **Apple menu → About This Mac**. The downloadable app needs an Apple silicon chip and macOS 15 or newer.
2. On the [latest release](https://github.com/EMDPLab/notchpulse-codex/releases/latest), select the **macOS arm64 ZIP**. Leave the source archives for building from source. To check the download, save **SHA256SUMS.txt** in the same folder as the ZIP, then run the following in Terminal if both are in Downloads.

   ```sh
   cd ~/Downloads
   shasum -a 256 -c SHA256SUMS.txt
   ```

   Look for the ZIP filename followed by **OK**. If it fails, stop and check that both files came from the same release.
3. Double-click the ZIP, move **NotchPulse.app** to **Applications** and open it. Keep the app there if you plan to install hooks.
4. Find the small bars at the top edge next to the camera. There is no Dock icon. Without a notch, the two groups sit together in the menu bar. With no recent sessions you should see three thin gray lines on each side.
5. Click **beside** the camera, then choose **Preview Signals → Multiple Sessions**. The selected side changes colors for three seconds. Choose **Idle vs Done** in the same menu to compare a thin gray line with a bright green bar. This checks the display. The next step checks real activity.

**Upgrading from 1.6.1 or earlier?** Quit NotchPulse and replace the app once at its current location. Starting with 1.7.0, NotchPulse checks GitHub roughly hourly while running. It verifies the signed feed and ZIP and restarts only the indicator. Open **Updates → Check for Updates…** to check now. Turn off **Updates → Automatically Update** to stop background checks.

If an update asks to access Documents, check the app location. Install in **Applications** or **~/Applications** before setting up hooks. Existing hooks still work when their old app path is a symbolic link to the installed app.

**If macOS blocks the app.** This build is ad hoc signed and has no Apple notarization. You can [build it yourself](../README.md#build-from-source). If the only warning is an unidentified developer or missing notarization, and you trust the downloaded app, try opening it once, then follow [Apple’s instructions](https://support.apple.com/en-us/102445) under **System Settings → Privacy & Security → Open Anyway**. Do not override a malware or damaged-app warning. The indicator does not need Accessibility, Screen Recording or Full Disk Access.

<a id="local"></a>
## 2. Start a local Codex task

1. In the [ChatGPT desktop app](https://help.openai.com/en/articles/20001276-moving-to-the-new-chatgpt-desktop-app), sign in and open **Codex**. Some versions are named **Codex**. Select a project folder on **this Mac**. If you already use the Codex CLI locally, a new task in that terminal also works for monitoring.
2. Start a fresh conversation. Try a read-only request in a project you know.

   > Summarize the top-level folders in this project in five bullets. Do not edit files.

3. Watch the **left** side. An available slot pulses amber, then turns green when the answer arrives. A short task can go straight to green. If all the lines stay gray after a few seconds, click the left side and choose **Refresh Sessions**.
4. Click the left group and select the row marked **Done**. Check its subtitle for the conversation title or project. The desktop app opens that Codex thread. Running and waiting rows also work. The desktop app must have access to the same thread to open it.
5. When macOS opens the link, that slot returns to a thin gray line unless another session needs it. Unopened results stay green for up to 20 minutes. Use **Clear Completed** to dismiss all remaining results on that side.

If this works and you only use local tasks, you're ready. **Launch at Login** is optional.

<a id="remote"></a>
## 3. Add a remote computer

**Already connected?** If you can already open that computer’s project from Codex on this Mac, jump to [the remote test](#verify). No second NotchPulse installation is needed.

Use the same ChatGPT account and workspace on both computers. Update the desktop apps. Only connect computers you trust and are authorized to control. A remote session can use the host’s files, tools and permissions.

| Computer | Steps in the ChatGPT desktop app |
| --- | --- |
| **Host** where the task runs | Open **Settings → Connections → Control this Mac** or **Control this PC**. Choose **Set up** or **Add**, allow connections and complete the verification shown. Keep this computer awake and online with the desktop app running. |
| **Viewing Mac** with NotchPulse | Open **Settings → Connections → Control other devices**. Choose **Set up** or **Add**. Follow the pairing prompts, check the host name and complete any verification requested on the devices. |
| **Viewing Mac** after pairing | In Codex, choose a project on that host. Check the project’s location before starting a conversation. Opening a local copy of the same folder still counts as local. |

The connection belongs to the desktop app. If **Control other devices** is missing, check app availability and workspace policy in [OpenAI’s remote connection guide](https://developers.openai.com/codex/remote-connections). You can skip SSH for a paired computer.

<a id="ssh"></a>
### Alternative for an SSH project

1. Use an SSH host you already have permission to access. On your Mac, verify that the named host in `~/.ssh/config` works in Terminal, for example `ssh devbox` with your own alias.
2. On the host, install and sign in to Codex if needed. Confirm that `codex --version` works in the remote login shell.
3. On the viewing Mac, open **Settings → Connections → SSH** in the desktop app. Add or enable the host, then open a project folder on it. See the [SSH setup instructions](https://developers.openai.com/codex/remote-connections).
4. Start the task in that connected project. A standalone SSH terminal does not automatically forward events to NotchPulse.

<a id="verify"></a>
### Test the right side

1. Start the same read-only request in the **remote project** from the viewing Mac. Keep the connection open. A new host appears once the desktop app reports its activity and identity.
2. Check the right group for an amber bar and a **Codex Remote** row. If the task asks for approval or input, the bar can turn steady red. Open the row, review the request and answer in Codex. Opening the row frees its slot. When work resumes, the session appears in amber again.
3. After completion, click the **right** group and select the green **Done** row. Confirm the conversation title and remote computer in Codex. Only the selected light resets. **Clear Completed** here leaves the left side alone.

NotchPulse only sees remote events delivered to this Mac. It cannot list every job running in the cloud or on a disconnected host. It does not store your remote credentials.

<a id="agents"></a>
## Optional agents and hooks

Local **Claude Code** is detected from its session files. Start a task in a new Claude Code session to test the left side. The jump to a specific conversation works for Codex. Other agents show a local folder or session details.

For extra events, or to enable **OpenCode 2** or **Antigravity**, open **Agent Hooks → [agent name]**. Review the configuration path and choose **Install**. For Codex, review the hook in `/hooks` and approve it only if the helper is the one in your installed app. Start a new session if needed. If the menu says **External SidePulse hooks**, the existing setup is preserved.

To remove a hook, select the same provider again and choose **Remove** before moving or deleting the app. Hooks write filtered metadata, including session IDs, folder paths and tool names, under `~/Library/Application Support/NotchPulse/logs`. For a full uninstall, remove those hooks, turn off **Launch at Login**, choose **Quit NotchPulse** and move the app to the Trash.

<a id="help"></a>
## If a light does not change

| Symptom | What to check |
| --- | --- |
| No lights | Reopen NotchPulse from Applications. Check the menu bar on a display without a notch. To restore the split layout, choose **Indicator → Local Left · Remote Right**. |
| Preview works, real tasks stay gray | Start a new task under the same macOS user. Use **Refresh Sessions**. The default locations are `~/.codex/sessions` and `~/.claude/projects`. An app launched from Finder may not inherit a custom `CODEX_HOME` or `CLAUDE_CONFIG_DIR` from your shell. |
| Only the left side works | First open the remote conversation in the desktop app on this Mac. Confirm that the host is online and the project location is remote. Try a new request from this Mac, wait about ten seconds and refresh. |
| Red or green never appears | Some desktop versions omit particular notifications. Check the conversation in Codex. A remote working light can disappear after ten minutes without events. |
| The wrong side opens, or clicking does nothing | Check the session title under the numbered row. For Codex, confirm the desktop app is installed and can open that project on the original host. Option-clicking a local row reveals its folder in Finder. |

For a read-only check during a task, run this command in Terminal.

```sh
/Applications/NotchPulse.app/Contents/MacOS/NotchPulse --status
```

Look for `codex` or `codex-remote` followed by the current state. The first line summarizes active work, so a completed session may appear below a zero active count. If you [report an issue](https://github.com/EMDPLab/notchpulse-codex/issues/new), share the app versions, local or remote location and expected color. Leave out credentials, pairing codes and raw session logs.

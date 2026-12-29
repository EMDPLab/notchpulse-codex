[Setup](https://github.com/EMDPLab/notchpulse-codex/blob/main/docs/GETTING_STARTED.md) · [한국어 설치 안내](https://github.com/EMDPLab/notchpulse-codex/blob/main/docs/GETTING_STARTED.ko.md) · [Demo](https://github.com/EMDPLab/notchpulse-codex#demo)

**Automatic updates** are on by default from 1.7.0. NotchPulse checks GitHub about once an hour while running, verifies the signed feed and archive, then restarts the indicator. Use **Updates → Check for Updates…** to check now.

**처음 설치하거나 1.6.1 이하에서 올리는 경우** 기존 앱을 종료하고 아래의 **macOS-arm64.zip**을 받아 압축을 푼 뒤 같은 위치에 앱을 놓고 실행하세요. 이후에는 자동 업데이트됩니다. **Updates → Automatically Update**에서 끌 수 있습니다.

**First install or upgrade from 1.6.1 and earlier** — quit NotchPulse, unzip the **macOS-arm64.zip** below, keep the same app location if you use hooks, and launch it. Requires Apple silicon and macOS 15 or later. The app is ad hoc signed and has no Apple notarization. macOS may block first launch. See the setup guide above.

To check the download, save **SHA256SUMS.txt** alongside the ZIP and run `shasum -a 256 -c SHA256SUMS.txt`. The app reads **appcast.xml** automatically.

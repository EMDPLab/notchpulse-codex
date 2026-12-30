![노치 왼쪽에는 로컬 세션, 오른쪽에는 원격 세션이 표시됩니다. 작업이 끝나거나 입력이 필요할 때 막대 색이 바뀝니다.](docs/assets/notchpulse.gif)

<p align="center">
  <b><a href="https://github.com/EMDPLab/notchpulse-codex/releases/latest">Mac용 다운로드</a></b> &nbsp; · &nbsp;
  <b><a href="docs/GETTING_STARTED.ko.md">처음 연결하기</a></b> &nbsp; · &nbsp;
  <a href="#demo">21초 데모</a> &nbsp; · &nbsp;
  <a href="README.md">English</a> &nbsp; · &nbsp;
  <a href="docs/GUIDE.md">상세 사용법 (영문)</a> &nbsp; · &nbsp;
  <a href="LICENSE">MIT 라이선스</a>
</p>

**NotchPulse는 맥북 노치 양옆에 Codex 세션 상태를 표시합니다.** 내 Mac에서 돌린 테스트가 끝나면 왼쪽 막대가 초록색으로 바뀝니다. 원격 컴퓨터에서 승인을 기다리는 작업이 있으면 오른쪽 막대가 빨간색으로 바뀝니다.

원하는 쪽을 클릭한 뒤 목록에서 대화 제목을 선택하면 해당 Codex 대화가 열립니다. 막대 사이의 빈틈과 화면 맨 위까지 클릭할 수 있습니다.

**노치 양옆에 마우스를 올리면** 막대 번호별로 세션 이름과 상태가 보입니다. 에이전트가 알려 준 내용에 따라 답변 요청, 명령 실행 승인, 파일 변경 승인, 계획 검토를 구분합니다. **Indicator → Hover Preview**에서 끌 수 있습니다.

**처음이신가요?** 이 Mac의 작업은 자동으로 감지합니다. 원격 작업은 ChatGPT 데스크톱 앱에서 컴퓨터를 먼저 연결하세요.

[설치와 첫 실행](docs/GETTING_STARTED.ko.md#install) · [로컬 테스트](docs/GETTING_STARTED.ko.md#local) · [다른 컴퓨터 연결](docs/GETTING_STARTED.ko.md#remote) · [SSH](docs/GETTING_STARTED.ko.md#ssh) · [문제 해결](docs/GETTING_STARTED.ko.md#help)

<a id="demo"></a>
## 21초 사용 데모

![로컬 작업이 완료되고 원격 세션에 질문이 도착합니다. Codex에서 답변한 뒤 노치 오른쪽의 Done 항목을 눌러 테스트 결과를 확인합니다.](docs/assets/walkthrough-ko.gif)

[한국어 MP4 다운로드](https://github.com/EMDPLab/notchpulse-codex/releases/download/v1.7.6/NotchPulse-demo-ko.mp4) · 예시 세션으로 구성한 애니메이션입니다. 질문에는 Codex에서 답하고, 작업이 끝나면 노치 옆 메뉴에서 **Done**을 선택하세요.

## 색상 읽는 법

| 표시 | 의미 |
| --- | --- |
| 🟠 밝기가 바뀌는 주황색 | 작업 중 |
| 🔴 계속 켜진 빨간색 | 답변 또는 승인 필요 |
| 🟢 밝은 초록색 막대 | 완료 |
| 🔴 두 번씩 깜박이는 빨간색 | 작업 중단 또는 오류 |
| ➖ 얇은 회색 선 | 빈자리 |

**Preview Signals → Idle vs Done**을 누르면 빈칸과 완료 표시를 3초간 나란히 볼 수 있습니다. 기본 크기에서 빈칸은 4픽셀, 완료는 10픽셀 두께입니다. 얇은 선을 정확히 겨냥할 필요 없이 해당 쪽의 막대 영역 어디든 클릭하세요.

각 방향에 세 칸씩 표시합니다. 세션이 네 개가 되면 두 번째 열이 생기고, 여섯 개를 넘으면 마지막 칸에 나머지 세션을 모아 보여줍니다. 아직 열어보지 않은 완료 항목은 최대 20분간 초록색으로 남습니다. **Clear Completed**를 누르면 선택한 쪽의 완료 표시만 지워집니다.

**메뉴에서 Codex 대화를 열면 해당 칸만 얇은 회색 선으로 돌아갑니다.** 빈자리가 필요했던 다른 세션이 있다면 그 자리를 이어받습니다. 새 질문이 오거나 상태가 바뀌거나 새 작업이 시작되면 다시 켜집니다. ⌥ Option 키와 함께 클릭해 폴더를 열 때는 상태가 유지됩니다.

**작업이 끝나면 노치 전체에 초록빛이 한 번 퍼집니다.** 1초 안에 빛이 사라지고 완료 막대만 초록색으로 남습니다. 앱을 켤 때 이미 완료된 작업은 다시 반짝이지 않습니다. **Preview Signals → Done**에서 미리 볼 수 있습니다.

![오른쪽의 원격 작업이 끝나면 노치 양옆과 아래가 한 번 초록빛으로 빛납니다.](docs/assets/completion.gif)

**빨간 막대가 하나라도 있으면 노치 양옆과 아래에 붉은빛이 퍼집니다.** 마지막 빨간 막대가 사라질 때까지 테두리가 천천히 밝아졌다 어두워집니다. 질문이나 승인 요청이 있으면 해당 막대가 계속 켜지고, 오류가 나면 두 번씩 깜빡입니다. **Preview Signals → Waiting for input**을 누르면 3초간 미리 볼 수 있습니다.

주황색은 작업 중인 막대 주변만 밝힙니다. 저전력 모드나 동작 줄이기를 사용하거나 **Indicator → Animate**를 끄면 빛이 움직이지 않습니다. 작업 상태는 파일 변경 알림으로 갱신합니다.

## 설치와 사용

1. [최신 릴리스](https://github.com/EMDPLab/notchpulse-codex/releases/latest)에서 **macOS arm64 ZIP**을 받으세요. 배포 파일은 Apple silicon Mac과 macOS 15 이상에서 작동합니다.
2. 압축을 풀고 **NotchPulse.app**을 응용 프로그램 폴더로 옮긴 뒤 실행하세요. 노치가 없는 화면에서는 메뉴 막대에 두 그룹이 나란히 나타납니다.
3. **Preview Signals → Multiple Sessions**로 3초간 표시등을 확인하세요. 실제 연결은 [로컬 테스트](docs/GETTING_STARTED.ko.md#local)로 확인할 수 있습니다. 이 Mac의 프로젝트에서 Codex에 폴더 요약을 요청하면 왼쪽이 주황색에서 초록색으로 바뀝니다.
4. 원격 작업에는 [컴퓨터 연결 안내](docs/GETTING_STARTED.ko.md#remote)를 따라 호스트를 추가하세요. 이 Mac에서 해당 호스트의 프로젝트를 열어 요청을 보내고 오른쪽의 **Codex Remote** 항목을 확인하세요.

배포 앱에는 임시 서명만 적용했습니다. Apple 공증을 받지 않아 macOS가 첫 실행을 차단할 수 있습니다. 아래 명령으로 직접 빌드할 수도 있습니다. 릴리스에는 파일 확인용 SHA-256 체크섬을 함께 제공합니다.

**1.6.1 이하에서 올린다면** NotchPulse를 종료하고 기존 위치에 앱을 한 번만 교체하세요. 1.7.0부터는 실행 중 약 한 시간마다 GitHub를 확인합니다. 새 버전이 있으면 업데이트 목록과 ZIP의 서명을 검증한 뒤 표시 앱만 재시작합니다. **Updates → Check for Updates…**로 바로 확인하거나 **Updates → Automatically Update**를 꺼서 자동 확인을 중지할 수 있습니다.

## 감지 범위와 개인정보

- **로컬**에서는 Codex와 Claude Code가 남긴 세션 파일을 읽습니다. 대화로 바로 이동하는 기능은 Codex에서 지원합니다. OpenCode 2와 Antigravity는 별도로 훅을 설정해야 합니다.
- **원격**에서는 Codex 데스크톱 앱이 이 Mac으로 전달한 이벤트와 호스트 목록을 사용합니다. 원격 컴퓨터에 별도 프로그램을 설치할 필요가 없습니다. Codex 연결을 유지해야 하며, 대화를 열 때는 원래 호스트를 지정합니다.
- **감지 한계**가 있습니다. Codex 이벤트가 누락되면 상태 전환이 늦거나 표시되지 않을 수 있습니다. 원격 작업 신호가 10분간 없으면 작업 중 표시가 사라집니다. Codex 업데이트에 따라 동작이 달라질 수 있습니다.
- **개인정보** · 업데이트 확인과 다운로드에만 GitHub를 사용합니다. 세션 정보, 대화 제목과 폴더 경로는 이 Mac에만 남습니다. 선택적으로 훅을 설치하면 일부 상태 정보를 로컬에 기록합니다. [훅 설정과 제거 방법](docs/GETTING_STARTED.ko.md#agents)을 참고하세요.

## 직접 빌드하기

Xcode와 Swift 6이 설치된 Mac에서 다음 명령을 실행하세요.

```sh
git clone https://github.com/EMDPLab/notchpulse-codex.git
cd notchpulse-codex
swift test
scripts/build-app.sh
open .build/NotchPulse.app
```

빌드할 때 Swift Package Manager가 업데이트용 [Sparkle](https://sparkle-project.org/)을 받습니다. 직접 수정한 앱을 계속 쓰려면 자동 업데이트를 끄세요.

표시가 실제 상태와 다르면 [이슈](https://github.com/EMDPLab/notchpulse-codex/issues/new)에 macOS와 에이전트 버전, 로컬 또는 원격 여부, 증상을 알려주세요. 개인 세션 로그는 올리지 마세요.

## 원본 프로젝트

Stanislav Khromov의 [sidepulse-swift](https://github.com/khromov/sidepulse-swift/tree/c338fadecddc513bd7c076a87f2b427de075915a)와 Peter Kuhar의 [SidePulse](https://github.com/inteliwear/sidepulse)를 바탕으로 만들었습니다. 별도 하드웨어 없이 작동합니다. 원본 [MIT 라이선스](LICENSE)는 소스와 앱에 모두 포함했습니다.

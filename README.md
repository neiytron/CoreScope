# CoreScope

Apple Silicon Mac용 종합 하드웨어 모니터. CPU-Z·HWMonitor처럼 **독립된 앱 창**으로 실행되고, **메뉴 막대에 원하는 정보를 원하는 형태로** 띄울 수 있습니다.

## 주요 기능

| 영역 | 내용 |
|---|---|
| CPU | 전체·사용자·시스템 사용률, **코어별 사용률·클럭**, 클러스터(P/E)별 사용률·클럭·활성 레지던시·DVFS 상태 분포, 부하 평균, 프로세스/스레드 수 |
| GPU | 장치·렌더러·타일러 사용률, **GPU 클럭**(DVFS), GPU 전력, GPU 온도, GPU 메모리, Metal 정보 |
| 온도 / 열 센서 | SMC 온도 센서 전체(P·E 코어 영역, GPU, SoC, 메모리, SSD, PMU, 무선 모듈 등) + IOHID 센서, 열 압력 상태 |
| 전력 | 시스템 전체·DC 입력(SMC), **CPU·GPU·ANE·DRAM·클러스터별 전력**(Energy Model), 에너지 구성 요소, 전압·전류 레일, 배터리 |
| 메모리 | 앱·와이어드·압축·캐시 구성, 메모리 압력, 스왑, 페이지 인/아웃, 압축/해제 속도 |
| 그 밖에 | 팬 RPM, 네트워크(인터페이스별), 디스크 처리량·IOPS·볼륨 용량, 전체 프로세스 목록, CPU-Z식 시스템 정보(캐시, 명령어 세트, 클럭 테이블) |
| 그래프 | 모든 지표의 상세 그래프를 작업 관리자처럼 2열 격자로 배치(1분~1시간, 테두리가 있는 그래프 영역, 시간 눈금선, 그래프 위·아래 모서리에 값 축 표시, 온도는 데이터에 맞춘 범위), 코어별 사용률은 클러스터별 코어 타일 격자, 마우스 오버로 시점별 값 확인, 기록이 기간보다 짧으면 기록된 구간만 표시(없는 구간을 채우거나 늘리지 않음) |
| 센서 | 300여 개 센서를 장치 › 분류 › 센서 계층으로 표시, 현재·최소·최대·평균·출처·키, 검색(이름·출처·키), 즐겨찾기, 인스펙터(기록 그래프), 메뉴 막대에 추가 |
| 메뉴 막대 | 26가지 지표 × 텍스트/그래프/막대/원형 × 레이블(없음/앞/위/아이콘) × 색상(단색/항목 색/값에 따라) — 순서·조합 자유, 하나로 합치거나 항목별로 분리. 단색 항목은 템플릿 이미지로 그려져 메뉴 막대 색·강조 표시를 그대로 따릅니다. 항목 폭은 최근 1분 동안 필요했던 만큼만 잡습니다(자리수가 바뀔 때마다 흔들리지 않음) |
| 언어 | 한국어 · English · 日本語 (설정 > 일반 > 언어, 또는 시스템 설정의 앱별 언어) |

메인 창을 닫아도 앱은 메뉴 막대에서 계속 실행됩니다. 설정 > 일반 > "Dock에서 숨기기"를 켜면 Dock 아이콘 없이 메뉴 막대에서만 동작합니다.

### 키보드

| 동작 | 단축키 |
|---|---|
| 페이지 이동 (개요 … 시스템 정보) | ⌘1 – ⌘9 |
| 그래프 기간 (1분 … 1시간) | ⌥⌘1 – ⌥⌘5 |
| 검색 (센서, 프로세스) | ⌘F |
| 최소·최대·클럭 분포 초기화 (보기 메뉴) | ⌥⌘R |
| 선택한 행 복사 (센서, 프로세스) | ⌘C |
| 메인 창 / 설정 | ⌘0 / ⌘, |

## 빌드

요구 사항: macOS 14 이상, Xcode 16 이상(프로젝트는 Xcode 16+ 동기화 폴더 형식), Apple Silicon Mac.

**Xcode**: `CoreScope.xcodeproj`를 열고 `CoreScope` 스킴으로 실행(⌘R).
기본 서명은 "Sign to Run Locally"(개발자 계정 불필요)입니다. 팀으로 서명하려면 두 타깃의 Signing & Capabilities에서 팀을 선택하세요.

**명령줄**:

```bash
scripts/build.sh            # Release → build/CoreScope.app
```

```bash
open build/CoreScope.app
```

앱은 샌드박스 없이 실행되어야 합니다(AppleSMC·IOReport 접근). `/Applications`로 복사해 사용해도 됩니다.

## 권한 헬퍼

macOS는 **CPU·ANE·DRAM 에너지 카운터**를 관리자 권한 프로세스에게만 갱신해 주고, **다른 사용자(root) 소유 프로세스의 통계**도 일반 앱에 공개하지 않습니다. CoreScope는 이 값을 추정하지 않고, 앱 실행 시 권한을 요청해 작은 헬퍼(LaunchDaemon)를 설치합니다.

- 설치: 실행 시 표시되는 안내에서 "헬퍼 설치…" → macOS 관리자 암호 입력 (설정 > 권한 헬퍼에서도 가능)
- 설치 위치: `/Library/PrivilegedHelperTools/app.corescope.helper`, `/Library/LaunchDaemons/app.corescope.helper.plist`
- 동작: 앱이 연결되어 있을 때만 측정하며, 설치한 사용자만 접근 가능한 소켓(`/var/run/app.corescope.helper.sock`)으로 값을 전달합니다. 에너지 카운터를 root로 직접 읽고, 갱신되지 않으면 Apple의 `powermetrics`로 전환합니다.
- `powermetrics` 모드: `powermetrics`는 DRAM·클러스터 전력을 내보내지 않습니다. 대신 에너지 카운터는 `powermetrics`가 샘플링하는 순간(10–15ms)에만 갱신되므로, 앱이 각 샘플에 맞춰 카운터를 읽어 같은 구간의 DRAM·성능/효율 클러스터·SoC 세부 전력을 구합니다. 그 구간의 CPU 에너지가 `powermetrics` 값과 5% 안에서 일치할 때만 사용하고, 아니면 그 샘플은 비워 둡니다.
- 제거: 설정 > 권한 헬퍼 > 제거, 또는

```bash
sudo launchctl bootout system/app.corescope.helper; sudo rm -f /Library/LaunchDaemons/app.corescope.helper.plist /Library/PrivilegedHelperTools/app.corescope.helper
```

헬퍼 없이도 정확히 측정되는 항목: CPU·GPU 사용률, 코어별 사용률, CPU·GPU 클럭, GPU 전력, 모든 온도 센서, 팬, 시스템 전체 전력(SMC), 전압·전류, 메모리, 네트워크, 디스크. 헬퍼가 필요한 값은 "권한 헬퍼 필요"로 표시되며 대체 추정값을 쓰지 않습니다.

## 측정 방식

| 값 | 출처 |
|---|---|
| CPU 사용률(전체·코어별) | `host_processor_info` 틱 차분 |
| CPU·GPU 클럭 | IOReport `CPU Stats`/`GPU Stats` DVFS 상태 레지던시 × `pmgr` 클럭 테이블(`powermetrics`와 같은 방식, 활성 시간 기준 평균) |
| CPU·ANE·DRAM·클러스터 전력 | IOReport `Energy Model` 에너지 카운터 차분(권한 헬퍼, 또는 헬퍼의 `powermetrics` 샘플과 같은 구간). 다른 프로세스가 띄엄띄엄 갱신하는 카운터를 앱 주기로 읽은 값은 쓰지 않습니다 |
| GPU 전력 | IOReport `GPU Energy` 카운터(권한 불필요) |
| 시스템 전력·전압·전류·팬 | AppleSMC 키 (`PSTR`, `PDTR`, `VD0R`, `ID0R`, `F0Ac` …) |
| 온도 | AppleSMC 온도 키 전체 + IOHIDEventSystem 센서. CPU 온도 = P·E 코어 영역 SMC 센서 평균/최고, GPU 온도 = GPU 영역 센서 평균/최고 |
| GPU 사용률·메모리 | IOAccelerator `PerformanceStatistics` |
| 메모리 | `host_statistics64`(활동 모니터와 같은 구성), `vm.swapusage`, `kern.memorystatus_*` |
| 네트워크·디스크 | `NET_RT_IFLIST2` 64비트 카운터, `IOBlockStorageDriver` 통계 |

SMC 키 중 의미가 공개되지 않은 키는 임의로 이름을 붙이지 않고 원래 키(예: `PHPC`)로 표시합니다.

## URL 스킴 (자동화용)

`corescope://page/<overview|cpu|gpu|memory|power|sensors|network|processes|system>`, `corescope://settings/<general|menubar|helper>`, `corescope://popover`, `corescope://hide`

## 프로젝트 구조

```
CoreScope.xcodeproj
CoreScope/          앱 타깃 (App, Core, Sampling, MenuBar, UI, Assets.xcassets)
CoreScopeHelper/    권한 헬퍼 타깃 (명령줄 도구, 앱 번들 Contents/MacOS에 포함)
Shared/             두 타깃 공용: CSensorKit(C: SMC·IOReport·HID, 브리징 헤더), IOReport 파서, 헬퍼 프로토콜
Config/Info.plist
scripts/            build.sh, make_icon.swift(앱 아이콘 생성 스크립트, 현재 아이콘은 적용하지 않음)
```

새 파일은 각 폴더에 추가하면 Xcode가 자동으로 해당 타깃에 포함합니다(동기화 폴더).

## 개발 팁

- `CORESCOPE_PROFILE=1 build/CoreScope.app/Contents/MacOS/CoreScope` — 측정 단계별 CPU 시간을 출력
- `open build/CoreScope.app --args -CSAppearance dark` — 시스템 설정을 바꾸지 않고 다크(또는 `light`) 모양으로 실행
- `CoreScopeHelper --dev --socket <경로>` — 헬퍼를 일반 권한으로 실행해 소켓 프로토콜 테스트(전력 값 없음)
- `sudo CoreScopeHelper --probe` — 헬퍼의 전력 샘플 3개를 JSON으로 출력

# Darktide DualSense

[![한국어](https://img.shields.io/badge/언어-한국어-blue?style=for-the-badge)](README.md)
[![English](https://img.shields.io/badge/Language-English-lightgrey?style=for-the-badge)](README.en.md)

Darktide PC(Steam)판에서 DualSense 적응형 트리거를 PS5판처럼 쓰게 해 주는 모드입니다. 손잡이 진동(햅틱)은 아직 안 만들었고 다음 단계에서 할 생각입니다.

지금은 베타입니다. 제 PC 한 대에서, 그것도 얼마 안 해 본 상태라 아래 "확인한 것과 못 한 것"을 먼저 읽어 주세요.

## 어떻게 동작하나

Darktide 게임 파일 안에는 PS5에서만 도는 트리거 코드가 들어 있습니다. 이 모드는 그 코드를 PC에서 돌리고, 나온 값을 USB로 연결된 DualSense에 보냅니다. 무기별 저항이나 사격 진동 같은 값은 PS5판 코드가 정한 그대로입니다. 제가 따로 만든 효과는 없습니다.

모드가 하는 일은 패드에 트리거 신호를 보내는 것뿐입니다. 게임 진행이나 다른 플레이어 화면에는 영향이 없습니다. 배포 파일은 Lua 파일만 있어서 실행 파일, DLL, 관리자 권한이 필요 없습니다. 게임 업데이트로 코드가 바뀌어 맞지 않는 부분이 생기면 그 기능만 꺼지고 게임은 그대로 돌아갑니다.

## 필요한 것

- Darktide Steam판
- [Darktide Mod Loader](https://github.com/Darktide-Mod-Framework/Darktide-Mod-Loader)와 [Darktide Mod Framework(DMF)](https://github.com/Darktide-Mod-Framework/Darktide-Mod-Framework)
- DualSense, 그리고 데이터가 통하는 USB 케이블

Bluetooth는 지원하지 않습니다. 무선으로 연결하면 채팅에 안내가 뜨고 트리거는 꺼진 채로 있습니다.

## 설치

1. Mod Loader와 DMF를 먼저 설치합니다. 방법은 각 저장소에 있습니다.
2. 게임을 끈 상태에서 zip을 `Warhammer 40,000 DARKTIDE\mods` 폴더에 풉니다. `mods\darktide_dualsense\darktide_dualsense.mod` 파일이 보이면 제대로 푼 겁니다.
3. `mods\mod_load_order.txt` 맨 아래에 `darktide_dualsense` 한 줄을 넣습니다.
4. 게임 업데이트 뒤에는 `toggle_darktide_mods.bat`를 다시 실행해야 합니다. 이 모드만이 아니라 모드 로더를 쓰는 모드 전부 그렇습니다.

USB로 연결한 채 게임에 들어가면 채팅에 "DualSense가 USB로 연결되었습니다. 적응형 트리거를 사용합니다."가 뜹니다.

## 설정

모드 옵션은 PS5판 옵션을 그대로 옮겼습니다. 근접 저항, 원거리 저항, 근접 진동, 원거리 진동을 각각 끔, 약하게, 강하게, 최대 중에서 고릅니다. 기본값은 PS5판처럼 강하게입니다.

강하게로 두면 게임이 저항은 절반, 진동은 3/4으로 줄여서 보냅니다. PS5판도 똑같이 줄입니다. 최대로 올려도 차이가 크지는 않았습니다. 패드에 값을 직접 걸어 봤을 때 "조금 더 세다" 정도였습니다.

Steam Input은 꺼 두는 걸 권합니다. 꺼야 게임이 PlayStation 버튼 그림을 보여 줍니다. 켜 둬도 트리거는 동작하는데 버튼 그림이 Xbox로 바뀝니다.

Windows 소리 설정은 트리거와 상관이 없어서 손댈 필요가 없습니다. 다만 알아 둘 게 하나 있습니다. 저는 DualSense 오디오를 4채널로 두고 게임 소리 일부를 패드로 보내고 있고, 시험도 그 상태로 했습니다. 이렇게 하면 게임 소리를 따라 손잡이가 계속 울리는데, 그 진동 때문에 약한 트리거 효과(사격할 때 방아쇠 떨림, 걸렸다가 딸깍 풀리는 느낌)가 잘 안 느껴졌습니다. 트리거 효과가 안 온다 싶으면 패드 오디오를 2채널(스테레오)로 바꿔서 비교해 보세요.

## 확인한 것과 못 한 것

시험한 PC는 제 PC 한 대입니다. 게임 버전 1.14.0-b839638, Windows 11, USB 연결이었습니다.

저는 Darktide를 시작한 지 얼마 안 됐습니다. 캐릭터가 아직 낮아서 가진 무기가 라이플이랑 삽뿐이었고, 게임 안에서 써 본 것도 이 두 개가 전부입니다.

- 삽은 근접 저항이 들어오는 걸 확인했습니다.
- 라이플은 게임 안에서 사격 떨림과 딸깍 느낌이 잘 안 느껴졌습니다. 패드에는 효과가 걸려 있었고, 게임을 끄고 같은 값을 패드에 직접 걸었을 땐 확실히 느껴졌습니다. 그래서 위에 쓴 4채널 손잡이 진동에 묻힌 걸로 보고 있는데, 아직 단정하지는 못합니다.
- 체인 무기, 플라즈마건, 화염방사기, 석궁, 쌍권총, 투척 무기는 게임 안에서 못 써 봤습니다. 게임의 트리거 코드를 PC에서 돌리는 시험은 이 무기들까지 다 통과했지만, 손으로 느껴 본 건 아닙니다.
- 다른 모드와 같이 켜 본 적이 없습니다. DMF와 이 모드만 켠 상태였습니다.
- PS5가 없어서 PS5판과 나란히 비교하지 못했습니다.

이 무기들을 가진 분이 써 보고 알려 주시면 정말 도움이 됩니다. 다른 모드랑 같이 쓰는 분도요.

## 문제가 있을 때

채팅창에 `/dualsense`를 치면 모드 상태가 나옵니다. 연결이 잘 됐으면 `state=running`, `pad=connected`가 보입니다.

버그를 알려 주실 때는 로그를 같이 보내 주세요.

1. 모드 옵션에서 "효과 변경 기록"을 켭니다.
2. 문제가 생기는 상황을 한 번 만들고 게임을 끕니다.
3. 게임을 다시 켜기 전에, 릴리스에 같이 올린 `collect_log.ps1`을 실행합니다.

```powershell
powershell -ExecutionPolicy Bypass -File collect_log.ps1 -Out dualsense-log.txt
```

이 스크립트는 가장 최근 Darktide 콘솔 로그에서 이 모드가 남긴 줄과, 계정 정보가 없는 엔진 줄 몇 가지만 골라 `dualsense-log.txt`에 저장합니다. 그 밖의 줄은 복사하지 않습니다. 그래도 올리기 전에 한 번 열어 보세요.

0단계 진단용으로 만든 `dtds_probe`는 이 모드와 같이 켜지 마세요. 둘 다 같은 패드에 신호를 보냅니다.

## 빌드와 시험

```powershell
powershell -ExecutionPolicy Bypass -File tools\build.ps1 -Zip
```

`dist\mods\` 아래에 설치 형태 그대로 조립하고 zip을 만듭니다. `-Install <Darktide 폴더>`를 붙이면 게임의 `mods` 폴더에 복사하고 `mod_load_order.txt`에 이름을 추가합니다(게임을 끈 상태에서).

```powershell
luajit tools\run_tests.lua
```

LuaJIT 2.1로 전체 시험을 돌립니다. 게임의 실제 트리거 코드로 돌리는 통합 시험은 Darktide 소스 미러 경로를 인자로 줄 때만 실행됩니다(미러는 저장소에 없습니다). `--real-pad`는 이 PC에 USB로 연결된 DualSense에 실제로 써 보는 시험을 더하고, `--coverage`는 줄 커버리지를 재고, `mod/`와 `shared/`가 80% 미만이면 실패로 끝냅니다(패드 없이도 됩니다).

## 게임 코드와 라이선스

게임 파일과 자산은 이 저장소에 넣지 않았습니다. PS5에서만 실행되는 호출 조건 몇 줄은 `core/derived.lua` 한 파일에 옮겨 적었고, 그 부분은 이 저장소 라이선스에 들어가지 않습니다. 제3자 고지와 함께 [NOTICE.md](NOTICE.md)에 적어 두었습니다. 나머지는 [MIT 라이선스](LICENSE)입니다.

이 프로젝트는 Fatshark, Sony Interactive Entertainment와 관련이 없습니다. Warhammer 40,000: Darktide는 Fatshark와 Games Workshop의 상표이고, DualSense는 Sony Interactive Entertainment의 상표입니다.

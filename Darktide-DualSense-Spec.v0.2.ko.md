# 다크타이드 PC 듀얼센스 구현 명세 v0.2

2026-12-10 · 설계 기준안 · Steam Windows판 / 표준 DualSense · v0.1 대체

목표는 PS5판에서 무기를 바꾸고, 쏘고, 맞히고, 능력을 쓸 때 손가락과 손바닥으로 받는 피드백을 PC에서 자동 재현하는 것이다. USB 연결이 첫 기준 환경이고 Bluetooth는 따로 판정한다.

이 문서의 근거 표기는 세 가지다.

- **[코드 확인]**: 공개 미러의 커밋 `53cc427`에서 Lua를 직접 읽어 확인했다. 현재 설치 빌드와 다를 수 있다.
- **[미확인]**: 게임 실행이나 패드 출력으로 확인해야 한다. 0단계 관문에서 판정한다.
- **[개발사 공개]**: Fatshark의 소개 글과 인터뷰에 근거한다.

## 0. v0.1에서 바뀐 것

| 항목 | v0.1 | v0.2 |
|---|---|---|
| 트리거 로직 | 무기·행동 경로를 관찰해 선택 규칙과 잔탄 계산을 다시 구현 | 게임에 들어 있는 `HapticTriggerEffects`와 `HapticTrigger`를 그대로 실행하고 최종 출력만 가로챈다 |
| 트리거 출력 | 외부 프로그램의 HID 쓰기 | 엔진의 `PS5Pad1.set_trigger_effect`를 먼저 시험하고(경로 A), 안 되면 외부 프로그램(경로 B) |
| 전송 | 로컬 데이터그램이 1차 후보 | 파일 증분 읽기가 1차 후보. 경로 A가 되면 트리거에는 전송이 필요 없다 |
| 잔탄 계산 계약 | 빌드 계산을 추적해 테스트에 고정 | 게임 코드를 실행하므로 계약에서 제외. 알려진 누적 동작만 기록 |
| 기존 진동과의 충돌 | 시험 후 표시 | 손잡이 햅틱을 켜면 게임 럼블을 억제하기로 결정 |
| 완료 판정 | 모든 무기·능력의 미검증 행 0 | 3단계 등급. 트리거는 코드 동등성으로 판정하고 실기 대조는 표본만 |
| 나머지 패드 기능(구 F7) | 조사 후 구현 항목 추가 | 범위 밖. 별도 프로젝트 |

## 1. 구현할 기능

| ID | 기능 | 재현해야 할 동작 | 단계 |
|---|---|---|---|
| F1 | 무기·행동 자동 전환 | 행동 설정의 트리거 템플릿을 쓰고, 없으면 무기 템플릿을 쓴다. 조건 함수가 있으면 그 결과를 쓴다. 무기 해제 시 양쪽 Off. [코드 확인] | 1 |
| F2 | 발사·잔탄 | 자동화기 발사 주기에 맞춘 트리거 진동. 잔탄 연동이 켜진 템플릿에서만 잔탄 30%, 20%, 10% 미만일 때 진폭에 +1.25, +1.5, +2.25를 더하고 8에서 자른다. [코드 확인] | 1 |
| F3 | 근접·체인 무기 | 근접 템플릿별 저항. 체인 무기는 회전 속도에 따라 트리거 진동 주파수가 바뀐다. [코드 확인] 절단 접촉의 손잡이 파형은 F5에서 다룬다. | 1 |
| F4 | 강도·억제·복원 | 트리거 켜기/끄기, 근접·원거리 각각의 저항과 진동 강도(off, subtle, strong, full). 메뉴가 열려 있거나 행동 불능이면 Off, 풀리면 현재 템플릿을 다시 적용한다. [코드 확인] | 1 |
| F5 | 손잡이 햅틱 | 발사, 절단, 포스 스태프, 직업 능력, 일부 환경 효과의 좌우 손잡이 파형. [개발사 공개] PC 사운드뱅크에 원본 파형이 있는지는 [미확인]. | 2 |
| F6 | 무선 | Bluetooth에서 트리거와 손잡이 햅틱 각각의 동작 여부. | 3 |

스피커, 라이트바, 터치패드, 자이로, 마이크 표시등은 이 명세의 범위 밖이다.

근거: [Fatshark의 PlayStation 공식 소개](https://blog.playstation.com/?p=398727) · [개발진 인터뷰](https://wccftech.com/warhammer-40k-darktide-ps5-q-ray-tracing-cost-benefit-wasnt-favorable/)

## 2. 구현 경로

### 2.1 0단계 관문: 엔진이 트리거를 직접 쓸 수 있는가

PC 분기의 `InputUtils.platform_device_list()`는 `PS5Pad1`을 장치 목록에 넣는다. [코드 확인] PC 엔진이 듀얼센스를 네이티브 장치로 안다는 뜻이지만, 트리거 효과 함수가 Windows에서 동작하는지는 [미확인]이다.

DMF 모드에서 아래를 차례로 확인하고 결과를 기록한다. Steam Input을 끈 상태와 켠 상태에서 각각 한다.

1. `rawget(_G, "PS5Pad1")`이 있는가.
2. 패드를 USB로 연결했을 때 `PS5Pad1.active()`가 참인가.
3. `PS5Pad1.set_trigger_effect`가 함수인가.
4. `PS5Pad1.set_trigger_effect(1, 2, 1, {3, 4})`를 호출하면 R2에 저항이 생기는가. 인자는 순서대로 트리거 인덱스(r2), 마스크(r2), 모드(feedback), {위치, 강도}다.
5. 모드를 0으로 호출하면 저항이 풀리는가.

판정은 다음과 같다.

- **1~5가 모두 통과**: 경로 A. 트리거는 Lua 모드만으로 구현한다.
- **하나라도 실패**: 경로 B. 같은 Lua 모드가 최종 파라미터를 내보내고 외부 프로그램이 HID로 쓴다.
- **Steam Input을 꺼야만 통과**: 경로 A를 쓰되 설치 안내에 이 조건을 적는다. Steam Input을 켠 사용자를 위해 경로 B를 선택지로 남길지는 1단계가 끝난 뒤 정한다.

### 2.2 트리거 공통 구조(경로 A와 B가 공유)

게임의 트리거 로직을 다시 만들지 않는다. 모드가 하는 일은 세 가지다.

**가. 게임 클래스를 그대로 실행한다.** 모드가 `HapticTriggerEffects` 인스턴스를 하나 만들어 자기 소유로 둔다. `Managers.input.haptic_trigger_effects`에 넣지 않고 `IS_PLAYSTATION`도 바꾸지 않는다. 이 플래그는 장치 목록, 저장 데이터, 설정 화면까지 가르기 때문이다. 매 프레임 `update(dt, t)`를 호출하고, 강도 설정은 모드 옵션에서 읽어 `set_haptic_trigger_*` 메서드로 넘긴다.

**나. PS5 전용 호출부를 관찰용 훅으로 되살린다.** 원본 함수의 결과와 게임 상태는 바꾸지 않는다. 대상은 여섯 곳이다. [코드 확인]

| 파일 | 넘겨야 할 호출 |
|---|---|
| `action_weapon_base.lua` | `set_haptic_trigger_template(action_settings, weapon_template, condition_func_params)`. 장착 슬롯이 없으면 `nil` |
| `action_shoot.lua` | 발사 시 `trigger_vibration(frequency)`, 발사 상태 종료·서버 보정·행동 종료 시 `stop_vibration()` |
| `action_unwield.lua` | `unwield()` |
| `chain_weapon_effects.lua` | 회전 강도에서 계산한 주파수로 `trigger_vibration(frequency)` |
| `ammo_count_effects.lua` | `set_ammo_count_percentage(0~100)` |
| `player_character_state_base.lua` | `on_character_state_enter`, `on_character_state_exit` |

호출부의 조건(`_is_local_unit`, `_is_human_controlled`)은 원본과 같게 지킨다. 그래야 동료의 사격이 내 트리거로 들어오지 않는다. 발사 주파수 계산(`auto_fire_time_haptics`, 버프 보정)처럼 호출부 안에 있는 식은 모드가 따라 적어야 하므로, 이 부분이 패치 때 어긋날 수 있는 유일한 지점이다. 빌드마다 원본과 대조한다.

**다. 최종 출력 메서드를 교체한다.** `HapticTrigger`의 `_set_no_effect`, `_set_weapon_effect`, `_set_feedback_effect`, `_set_multi_position_feedback_effect`, `_set_slope_feedback_effect`, `_set_vibration_effect`, `_set_multi_position_vibration_effect` 일곱 개를 교체 훅으로 바꾼다. 원본을 호출하면 안 된다. 원본은 장치 목록에서 처음으로 활성인 장치에 `set_trigger_effect`를 부르는데, PC 목록의 앞쪽은 마우스와 키보드다. [코드 확인] 교체한 메서드는 원본과 같은 배율·반올림을 적용한 뒤 출력 계층으로 넘긴다.

- 경로 A: `PS5Pad1.set_trigger_effect(trigger_index, trigger_mask, effect_mode, params)`
- 경로 B: 2.3의 전송으로 내보낸다.

모드와 파라미터는 아래와 같다. [코드 확인] 위치는 0~9, 강도와 진폭은 0~8이다.

| 값 | 모드 | 파라미터 |
|---|---|---|
| 0 | off | 없음 |
| 1 | feedback | 위치, 강도 |
| 2 | weapon | 시작 위치, 끝 위치, 강도 |
| 3 | vibration | 위치, 진폭, 주파수 |
| 4 | multi_position_feedback | 구간 10개의 강도 |
| 5 | slope_feedback | 시작 위치, 끝 위치, 시작 강도, 끝 강도 |
| 6 | multi_position_vibration | 주파수, 구간 10개의 진폭 |

**알려진 동작.** 다중 위치 진동 분기는 잔탄 보정값을 템플릿 테이블에 직접 더한다. 읽은 대로라면 저탄약 상태에서 발사가 이어질수록 진폭이 누적되어 8에 붙는다. [코드 확인, 실기 미확인] 기준은 "빌드 코드를 그대로 실행한 결과"이므로 고치지 않고 이 문서와 대응표에 기록한다. PS5 실기에서 같은 현상이 확인되지 않으면 그때 다시 판단한다.

근거: [선택 규칙](https://github.com/Aussiemon/Darktide-Source-Code/blob/53cc427fa92779b64077ca05d04fcd2b0ff092f5/scripts/managers/input/haptic_trigger_effects.lua) · [트리거 계산](https://github.com/Aussiemon/Darktide-Source-Code/blob/53cc427fa92779b64077ca05d04fcd2b0ff092f5/scripts/managers/input/haptic_trigger.lua) · [효과 설정](https://github.com/Aussiemon/Darktide-Source-Code/blob/53cc427fa92779b64077ca05d04fcd2b0ff092f5/scripts/settings/equipment/haptic_trigger_settings.lua) · [무기별 템플릿](https://github.com/Aussiemon/Darktide-Source-Code/blob/53cc427fa92779b64077ca05d04fcd2b0ff092f5/scripts/settings/equipment/haptic_trigger_templates.lua) · [장치 목록](https://github.com/Aussiemon/Darktide-Source-Code/blob/53cc427fa92779b64077ca05d04fcd2b0ff092f5/scripts/managers/input/input_utils.lua) · [DMF](https://github.com/Darktide-Mod-Framework/Darktide-Mod-Framework)

### 2.3 전송(경로 B의 트리거와 2단계 손잡이 햅틱에만 필요)

1차 후보는 **로컬 파일 증분 읽기**다. DMF가 쓰는 `Mods.lua.io`로 모드가 줄 단위 메시지를 덧붙이고 외부 프로그램이 끝에서부터 읽는다. [코드 확인: DMF가 `Mods.lua.io`와 `loadstring`을 사용] 소켓이 Lua에 노출되어 있는지는 [미확인]이며, 있으면 대체 후보로 올린다.

- 쓰기는 사건이 있을 때만 하고 프레임당 한 번으로 묶는다.
- 파일은 세션마다 새로 만들고 크기 상한을 둔다.
- 장치 탐색, HID 쓰기, 오디오 재생은 전부 외부 프로그램에서 한다.
- 4장의 지연 기준을 통과해야 배포 후보가 된다.

근거: [DMF 파일 입출력 구현](https://github.com/Darktide-Mod-Framework/Darktide-Mod-Framework/blob/master/dmf/scripts/mods/dmf/modules/core/io.lua)

### 2.4 손잡이 햅틱(2단계)

1. **PC에 원본 신호가 있는지 먼저 본다.** 템플릿에 `optional_wwise_vibration_event`가 있고 이름이 `play_ps5_rumble_...`인 Wwise 이벤트를 가리킨다. [코드 확인] 이 이벤트와 사운드뱅크가 PC 빌드에 있는지, 재생하면 패드로 무엇이 나가는지 확인한다. [미확인]
2. **없으면 직접 만든다.** 사건별 좌우 파형을 작성하고 "근사 재현"으로 표시한다. 사건은 2.2의 훅과 같은 방식으로 자기 캐릭터의 것만 잡는다. 총성이나 배경음을 통째로 진동으로 바꾸지 않는다. 동료의 사격과 음악에도 반응하기 때문이다.
3. **출력.** USB에서는 외부 프로그램이 WASAPI로 패드의 4채널 장치를 열고 3, 4번 채널에 좌우 파형을 보낸다. 1, 2번(스피커)은 무음으로 둔다. Windows 기본 재생 장치는 건드리지 않는다.
4. **기존 진동과의 관계(결정).** 듀얼센스의 호환 럼블과 오디오 햅틱은 같은 액추에이터를 쓰므로 둘을 동시에 내면 충돌할 가능성이 높다. [미확인] 손잡이 햅틱이 켜져 있는 동안 모드는 `InputManager:start_suppress_wwise_rumble()`로 게임 럼블을 억제하고, 꺼지거나 모드가 내려가면 `stop_suppress_wwise_rumble()`로 되돌린다. Steam Input의 럼블은 모드가 끌 수 없으므로 설치 안내에 끄는 방법을 적고, 외부 프로그램이 충돌을 감지하면 사용자에게 알린다.

근거: [게임 진동 관리](https://github.com/Aussiemon/Darktide-Source-Code/blob/53cc427fa92779b64077ca05d04fcd2b0ff092f5/scripts/managers/input/input_manager.lua) · [패드 HID·오디오 장치 대응](https://github.com/libsdl-org/SDL/issues/9197) · [USB 햅틱·트리거 출력 예제](https://github.com/Jellybit/DualSense-Haptic-Designer)

### 2.5 무선(3단계)

USB의 오디오 장치와 Bluetooth 전송 방식이 다르다. 경로 A의 트리거가 Bluetooth에서 되는지는 0단계 관문을 Bluetooth로 한 번 더 돌려 확인한다. Bluetooth 손잡이 햅틱은 공개 구현이 초기 단계이므로 패드·펌웨어·Windows 조합별로 결과만 기록하고, 트리거와 손잡이가 모두 검증된 조합만 "무선 전체 지원"으로 표시한다.

근거: [Windows 무선 전달 구현 사례](https://github.com/vingt-2/dualsense-companion) · [DSZ](https://github.com/MaximumFreak/dsz/wiki)

## 3. 구현자가 지켜야 할 계약

"적용" 열은 그 계약이 어느 구성에 걸리는지를 뜻한다. 공통은 모든 구성, 전송은 경로 B와 2단계다.

| 항목 | 적용 | 필수 동작 |
|---|---|---|
| 게임 플레이 | 공통 | 발사·명중·피해·인벤토리·네트워크 상태는 읽기만 한다. 훅은 원본의 반환값과 인자를 바꾸지 않는다. 입력을 만들어 내지 않는다. 동료의 행동을 내 무기의 피드백으로 바꾸지 않는다. [Fatshark 모딩 정책](https://forums.fatsharkgames.com/t/darktide-modding-policy/75407/1) |
| 플랫폼 플래그 | 공통 | `IS_PLAYSTATION`을 포함한 전역 플랫폼 값과 `Managers.input`의 필드를 바꾸지 않는다. 예외는 2.4의 럼블 억제 호출 한 쌍뿐이다. |
| 게임 자산 | 공통 | 트리거 템플릿, 설정 표, Wwise 자산을 저장소에 복사해 넣지 않는다. 실행 중인 게임에서 읽는다. 공개 미러는 링크로만 참조한다. |
| 중단과 복구 | 공통 | 모드 비활성, 게임 종료, 패드 분리 시 양쪽 트리거 Off와 햅틱 무음. 재연결 직후에는 Off에서 시작해 현재 템플릿을 다시 적용한다. 메뉴와 행동 불능 억제는 게임 클래스가 처리하므로 따로 만들지 않는다. |
| 업데이트 대응 | 공통 | 모드가 기대하는 클래스·메서드·호출부가 없으면 그 기능만 끄고 한 번 알린다. 게임을 멈추게 하지 않는다. 릴리스마다 게임 빌드, 모드 버전, 패드 펌웨어, 검증 날짜를 기록한다. |
| 상태와 사건 | 전송 | 트리거 상태는 좌우를 묶은 최신 스냅샷으로 보낸다. 1회성 햅틱은 사건 ID로 중복을 없앤다. 메시지는 규격 버전, 세션, 순번, 게임 시각, 종류, 데이터로 구성한다. |
| 순서와 유실 | 전송 | 순번이 뒤로 간 메시지는 버린다. 외부 프로그램이 나중에 붙으면 스냅샷만 복원하고 지난 사건은 재생하지 않는다. |
| 신호 끊김 | 전송 | 게임 쪽 신호가 500ms 넘게 없으면 외부 프로그램이 스스로 Off와 무음으로 돌린다. 외부 프로그램이 강제 종료된 뒤 패드에 효과가 남는지 실측하고, 남으면 복구 수단을 둔다. |
| 출력 소유권 | 전송 | 선택한 물리 패드의 HID와 오디오 장치를 같은 장치 컨테이너로 묶는다. 여러 햅틱을 섞은 뒤 진폭을 제한한다. DSX 등 다른 출력 프로그램과 겹치면 장치와 충돌 경로를 사용자에게 보여 준다. |

## 4. 구현 순서와 합격 기준

시간과 횟수는 개발 목표다.

| 단계 | 시험 | 통과 조건 |
|---|---|---|
| 0. 관문 | 2.1의 다섯 항목을 Steam Input 끔/켬, USB에서 실행 | 결과표를 채우고 경로 A/B를 확정한다. |
| 1a. 첫 시연 | 훈련장에서 볼터↔체인소드 50회 교체. 교체 취소, 회전 중 교체, 메뉴 열고 닫기 포함 | 장착 무기와 적용 템플릿 불일치 0회. 이전 무기 효과 잔류 0회. 메뉴가 열려 있는 동안 양쪽 Off. |
| 1b. 발사·상태 회귀 | 단발·점사·연사·빈 탄창·재장전 취소, 연사 직후 교체, 잔탄 30/20/10% 경계 양쪽, 다운과 구조 | 발사가 멈추면 한 주기 안에 기준 저항으로 돌아온다. 잔탄 보정은 연동이 켜진 템플릿에서만 바뀐다. 옆 플레이어의 사격으로 내 트리거가 반응하지 않는다. |
| 1c. 코드 동등성 | 모드가 따라 적은 호출부 식과 교체한 출력 메서드 일곱 개를 원본과 대조. 같은 입력에 대한 출력 파라미터를 기록 | 표본 입력 전부에서 원본 계산과 파라미터가 같다. 대조한 게임 빌드를 기록한다. |
| 1d. 장애 | 플레이 중 패드 분리·재연결, 모드 끄기, 게임 강제 종료 | 잔류 효과 0회. 재연결 뒤 현재 무기의 효과가 돌아온다. |
| 2a. USB 장치 시험 | 게임 밖에서 왼손만, 오른손만, 양손, 트리거와 동시 출력 | 지정 채널만 작동한다. 헤드셋으로 게임 소리가 계속 나온다. |
| 2b. 지연 | 60 FPS에서 사건 1,000회의 게임 관찰→출력 제출 시간 | p95 30ms 이하. 양쪽 시계를 보정하거나 공통 시계를 쓴다. 제출 시각과 물리 진동 시작은 따로 잰다. |
| 2c. 햅틱 회귀 | 1b와 같은 순서에 절단 접촉, 스태프 충전·방출·취소 추가 | 사건 수와 재생 수가 일치한다. 취소 뒤 유지 진동이 끝난다. 게임 럼블과 겹치지 않는다. |
| 3. 무선 | 0단계와 2a를 Bluetooth로 반복 | 조합별로 트리거와 손잡이 결과를 따로 기록한다. |

**PS5 대조.** 실기가 있을 때만 하고, 대상은 표본이다. 원거리 3종(볼터, 라스건, 자동화기 하나), 근접 2종(체인소드, 일반 근접 하나), 포스 스태프 1종을 같은 패드, 펌웨어, 강도 설정, 탄약량으로 5회씩 비교한다. 저항이 시작되는 깊이, 상대 강도, 반복·정지 시점을 본다. 손으로만 비교한 항목은 "체감 비교"로 표시한다.

**완료 등급.**

| 등급 | 조건 |
|---|---|
| 첫 시연 | 0단계와 1a 통과 |
| 트리거 지원 | 1a~1d 통과. 해당 게임 빌드에서 템플릿이 있는 모든 무기가 자동으로 포함된다. 무기별 실기 확인은 요구하지 않는다. |
| 햅틱 지원 | 2a~2c 통과. 사건별로 "원본 신호"인지 "근사 재현"인지 표시한 목록을 공개한다. PS5 실기로 확인하지 못한 사건 수를 함께 적는다. |

새 패치가 나오면 1c를 다시 돌린 빌드만 "지원"으로 표시한다.

# 다크타이드 PC 듀얼센스 구현 계획 v0.1

2026-12-10 · 기준 명세 v0.2 · 게임 1.14.1(공개 미러 `53cc427`) · Steam Windows판 · 독립 검토 1회 반영 · Bluetooth 목표 제외(2026-12-10) · 1단계 구현과 달라진 점은 11장(2026-12-10)

명세 v0.2를 실제로 동작하는 배포물로 만드는 절차다. 세 가지를 기준으로 짰다.

- 단계마다 관문을 두고, 통과해야 다음 단계로 간다.
- 개발 PC가 아닌 컴퓨터에서도 같은 결과가 나와야 한다.
- 게임 패치 뒤에도 게임을 멈추게 하지 않고, 바뀐 기능만 스스로 끈다.

근거 표기는 네 가지다.

- **[소스 확인]**: 이번에 1.14.1 공개 미러, DML·DMF 저장소, 공개 모드 저장소에서 직접 읽었다.
- **[이 PC 확인]**: 2026-12-10 개발 PC에서 읽기 전용으로 확인했다.
- **[공개 구현]**: SDL, Nielk1, Gaijin DagorEngine 등 공개 코드에 근거한다. 이 프로젝트에서 실측하지는 않았다.
- **[미확인]**: 0단계 진단에서 판정한다.

## 1. 요약

1. **출력 메서드를 베끼지 않는다.** 원본의 최종 출력은 지역 함수 `_set_trigger_effect` 하나로 모이고, 이 함수는 호출할 때마다 `InputUtils.platform_device_list()`를 새로 조회한다. 이 함수가 보는 `InputUtils` 업값을 프록시 장치 하나만 돌려주는 테이블로 바꾸면 원본의 배율·반올림·잔탄 보정이 그대로 실행되고, 모드는 결과만 받는다. 명세 v0.2의 "출력 메서드 7개 교체"와 그 동등성 시험이 필요 없어진다.
2. **훅은 클래스마다 건다.** 게임의 `class()`는 정의 시점에 부모 메서드를 자식 테이블로 복사한다. 부모만 훅하면 이미 정의된 자식은 원본 복사본을 계속 쓴다. 그래서 전역 `CLASSES`에서 자손을 모두 찾아 클래스 테이블마다 훅한다.
3. **트리거 경로가 셋이 된다.** DML이 모드에 LuaJIT FFI(`Mods.lua.ffi`)를 노출한다. 엔진 경로(A)가 안 되면 모드 안에서 Win32 HID로 직접 쓰는 경로(C)를 쓰고, 둘 다 안 될 때만 외부 프로그램 경로(B)로 간다.
4. **USB만 지원하고, 1단계 배포물은 Lua 파일뿐이다.** Bluetooth(무선, 명세의 F6)는 목표에서 뺐다. 실행 파일, DLL, 런타임 설치, 관리자 권한이 필요 없다. 백신 오탐, 런타임 누락, 프로세스 기동 순서 같은 이식성 문제가 1단계에서는 생기지 않는다.
5. **외부 프로그램은 2단계 손잡이 햅틱에서 처음 필요하다.** 전송의 1차 후보는 FFI 공유 메모리 링이고, 파일 증분 읽기는 FFI를 쓸 수 없게 됐을 때의 대비책이다.
6. **다른 PC 검증을 앞당긴다.** 기능보다 진단 모드를 먼저 만들어 외부 테스터 PC에서 돌리고, 그 결과로 경로를 확정한다.

## 2. 이번에 확인한 사실

### 2.1 출력 구조

| 사실 | 근거 | 계획에 주는 영향 |
|---|---|---|
| 최종 출력은 지역 함수 `_set_trigger_effect` 한 곳이다. 호출마다 `InputUtils.platform_device_list()`를 조회해 첫 활성 장치에 쓴다. PC 목록 순서는 마우스, 키보드, `Pad1`, `PS5Pad1`이다 | [소스 확인] `haptic_trigger.lua` 17~29행, `input_utils.lua` 301~316행 | 캡처가 가능하다. 원본을 그대로 부르면 마우스가 먼저 잡힌다 |
| `haptic_trigger.lua`에서 `InputUtils`를 쓰는 곳은 3행(require)과 18행뿐이다 | [소스 확인] | 업값을 바꿔도 이 모듈의 다른 코드에는 영향이 없다 |
| 출력 메서드는 매번 같은 모듈 테이블(`_weapon_params` 등)을 재사용한다 | [소스 확인] `haptic_trigger.lua` 262~341행 | 프록시는 받은 즉시 검증·인코딩하고 테이블을 보관하지 않는다 |
| PC에서는 `InputManager`가 `HapticTriggerEffects`를 만들지도, 갱신하지도 않는다 | [소스 확인] `input_manager.lua` 48~92행, 434행 | 실행 중인 `HapticTrigger`는 모드 인스턴스뿐이다. 패치로 게임이 PC에서 인스턴스를 만들기 시작하면 트리거 기능을 끈다(3.1) |
| PS5는 컨트롤러 레이아웃의 `haptic_trigger_effects_allowed`와 저장값 다섯 개를 콜백으로 적용한다. PC에서는 이 콜백이 등록되지 않는다 | [소스 확인] `input_manager.lua` 48~53행, 871~900행 | 모드가 같은 판단을 대신 해야 PS5와 같아진다 |
| 배율은 저항이 off 0, subtle 0.15, strong 0.5(기본), full 0.75이고 진동이 off 0, subtle 0.25, strong 0.75(기본), full 1이다. 원본은 `math.round(값 × 배율)`만 하고 모드별 유효 범위는 보지 않는다. 진동 주파수는 실수 그대로 넘긴다 | [소스 확인] `haptic_trigger_settings.lua`, `haptic_trigger.lua` 264~341행 | Nielk1 기준으로 무효인 값이 나올 수 있다. 가령 경사 모드의 시작 강도 1에 0.15를 곱하면 0이 된다. 범위 고정이 아니라 모드별 검증이 필요하다(3.3) |
| `trigger_vibration`은 템플릿에 `optional_wwise_vibration_event`가 있으면 `Managers.ui:play_2d_sound`를 부른다. 1.14.1에는 듀얼 스텁 좌우 두 곳뿐이다 | [소스 확인] `haptic_trigger.lua` 130~134행, `haptic_trigger_templates.lua` | 원본을 PC에서 돌리면 이 재생이 따라온다. 결과가 [미확인]이므로 기본값은 가로채서 햅틱 사건으로 바꾸고 재생하지 않는 것이다 |
| `trigger_vibration`의 다중 위치 진동 갈래는 템플릿의 `amplitude` 테이블을 제자리에서 고친다. 1.14.1 템플릿 중 이 모드를 쓰는 것은 0개다(`slope_feedback`은 1개) | [소스 확인] `haptic_trigger.lua` 116~121행, `haptic_trigger_templates.lua` | 명세 v0.2가 걱정한 템플릿 누적 오염은 1.14.1에서 일어나지 않는다. 이 모드를 쓰는 템플릿이 생기면 드리프트 감시가 알린다 |

### 2.2 호출부

| 사실 | 근거 | 계획에 주는 영향 |
|---|---|---|
| `class()`는 정의 시점에 부모의 메서드를 자식 테이블로 복사하고, 클래스를 전역 `CLASSES`에 등록한다 | [소스 확인] `class.lua` 22·97·100~106행 | 기반 클래스만 훅하면 이미 정의된 자식은 놓친다. 클래스마다 훅한다(3.2) |
| `_set_haptic_trigger_template`은 `ActionWeaponBase`에만 정의되고 재정의가 없다. 호출처는 기반의 `start`(99행), `finish`(133행), `server_correction_occurred`(169행)와 `action_shoot.lua` 194행, `action_throw_grenade.lua` 41행이다 | [소스 확인] `action_weapon_base.lua` 136~162행, 코드 검색 | 자손 전체(1.14.1 기준 약 70개)의 복사본을 감싸면 모든 호출처가 잡힌다 |
| 발사 진동은 `ActionShoot.fixed_update`에서 `_shoot` 바로 뒤에 일어난다. 같은 갈래의 끝에서 `_set_fire_state(next)`가 단발이면 `stop_vibration`을 부른다 | [소스 확인] `action_shoot.lua` 318~332·353·656~658행 | `fixed_update` 사후 훅은 정지 뒤에 진동을 다시 켠다. `_shoot` 사후 훅을 쓴다 |
| `ActionShoot`의 자손 6개(beam, flamer_gas, flamer_gas_burst, hit_scan, pellets, projectile)는 모두 `_shoot`을 따로 정의하고 super를 부르지 않는다. `_shoot` 호출은 320행 한 곳이다. 자손이 재정의한 `start`·`finish`·`fixed_update`·`server_correction_occurred`는 모두 super를 부른다 | [소스 확인] 자손 6개 파일 | `_shoot`은 자손마다, 정지 메서드는 `ActionShoot`과 자손 모두에 건다. super 호출로 두 번 실행되는 경우는 중복 제거한다 |
| 무기 해제 알림은 `ActionUnwield.start` 끝에 있다. 자손은 `ActionUnwieldToPrevious`, `ActionUnwieldToSpecific` 둘이다 | [소스 확인] `action_unwield.lua` 48~50행 | 세 클래스의 `start` 사후 훅 |
| 체인 무기 주파수는 난수가 섞인 지역 변수 `intensity`로 계산된다. `self._intensity`는 변화가 epsilon을 넘을 때만 갱신된다. 이 호출은 매 프레임 일어난다 | [소스 확인] `chain_weapon_effects.lua` 180~280행 | `self._intensity`로 근사한다. 원본을 다시 실행하면 난수 상태가 바뀌므로 재실행하지 않는다. 출력 계층의 중복 제거가 꼭 있어야 한다 |
| `AmmoCountEffects.update`는 끝에서 `self._ammo_percentage`에 새 값을 무조건 쓴다. 탄창이 그대로인 프레임에는 nil이 들어간다. `MeltagunAmmoCountEffects`는 `update`를 복사해 갖는다 | [소스 확인] `ammo_count_effects.lua` 32~48행, `meltagun_ammo_count_effects.lua` | 호출 전후 값을 비교해 새 값이 nil이 아니고 이전 값과 다를 때만 전달한다. 두 클래스 모두 훅한다 |
| `on_enter`·`on_exit` 호출부에는 로컬 유닛 조건이 없다 | [소스 확인] `player_character_state_base.lua` 77~87행 | 봇을 로컬에서 시뮬레이트하는 판에서는 봇의 행동 불능이 내 트리거를 끌 수 있다. 원본 동작이므로 유지하고 시험 항목에 넣는다 |

### 2.3 실행 환경과 외부 근거

| 사실 | 근거 | 계획에 주는 영향 |
|---|---|---|
| DML이 `Mods.lua = { debug, io, ffi, loadstring, os }`를 만든다 | [소스 확인] DML `binaries/mod_loader` 19~31행 | 경로 C, 업값 교체, 공유 메모리 전송, UTF-16 파일 API를 쓸 수 있다 |
| 공개 모드 여럿이 FFI로 Win32·Steam API를 부른다. 이름 충돌을 막기 위해 선언에 모드 접두사를 붙인다 | [소스 확인] deluxghost/darktide-mods의 `SimpleAudio`, `Realms` | 커뮤니티에서 쓰는 방식이다. 같은 위생 규칙을 따른다 |
| DMF 훅은 `hook_safe`, `hook`, `hook_origin`, `hook_require`이고, 수명주기 이벤트는 `on_enabled`, `on_disabled`, `on_unload`, `on_setting_changed`, `on_game_state_changed`다 | [소스 확인] DMF `hooks.lua`, `events.lua` | 설계에 그대로 쓴다 |
| 게임이 업데이트되면 모든 모드가 꺼진다. `toggle_darktide_mods.bat`를 다시 실행해야 한다 | [소스 확인] DML README | 설치 안내와 패치 대응 절차에 넣는다 |
| 트리거 효과 바이트와 모드별 유효 범위는 Nielk1 TriggerEffectGenerator(MIT)가 Sony 공식 효과 기준으로 정리했다. Off 0x05, Feedback 0x21, Weapon 0x25, Vibration 0x26이고, 다중 위치·경사 모드는 0x21·0x26의 구간 값으로 표현된다. 범위를 벗어나면 생성 함수가 실패를 돌려준다 | [공개 구현] | 경로 B·C 인코더와 검증 규칙의 기준이자 시험 벡터 출처 |
| Windows에서 Bluetooth HID 쓰기는 caps 길이 전체(547바이트) 버퍼를 요구한다. Bluetooth 여부는 장치 경로로 판정한다. 끊긴 Bluetooth 링크로 보낸 요청은 끝나지 않을 수 있다 | [공개 구현] Gaijin DagorEngine `dsPadHidWin.cpp` 24~28·81·86행 | 버퍼 길이는 caps에서 읽는다. Bluetooth는 목표가 아니므로 쓰지 않고, 연결 판정에만 경로 규칙을 쓴다. 언로드 때 끝나지 않은 I/O 블록은 일부러 해제하지 않는다(3.4) |
| 게임 코드에 EAC 클라이언트 처리가 있다(`EOS.has_eac_client`, 없으면 `loc_eac_error_not_running_eac` 오류). 이 PC 설치 폴더의 최상위에는 EasyAntiCheat 폴더가 없다 | [소스 확인] `state_game.lua`, `eac_client_manager.lua` · [이 PC 확인] | PC에서 EAC가 켜져 있는지는 [미확인]이다. 게임 프로세스에 외부 DLL을 넣지 않고, FFI는 Windows 시스템 DLL만 부른다 |
| 모딩 정책은 다른 플레이어에게 주는 영향, 서비스 안정성 저해, 진행 우회, 독성 행위를 금지한다. DLL·실행 파일·FFI에 관한 조항은 없다 | [소스 확인] 정책 원문 | 출력만 하는 클라이언트 모드는 허용 범위 안이다. 공개 전에 Fatshark에 한 번 확인한다 |
| GitHub에 Darktide용 DualSense 트리거 저장소가 없다(2026-12-10 검색). Nexus는 확인하지 못했다 | 검색 | 착수 전에 Nexus와 모딩 Discord를 한 번 더 확인한다 |
| 개발 PC: Steam 기본 라이브러리에 게임 설치, DML·DMF 미설치, DualSense USB 연결(HID와 오디오 인터페이스 모두 인식), Git·Rust·.NET·Python 있음, LuaJIT 없음, Windows 11 Home 빌드 26300 | [이 PC 확인] | 준비 단계에서 DML·DMF·LuaJIT을 설치한다. 일반 사용자가 쓰는 안정판 Windows에서 따로 검증해야 한다 |

## 3. 아키텍처

```
게임 Lua (1.14.1)
  호출부 훅 ─ CLASSES에서 찾은 클래스마다 건다. 관찰만 하고 원본의 인자·반환값·게임 상태는 바꾸지 않는다
        │  같은 프레임의 (인스턴스, 사건) 중복 제거
        ▼
  모드 소유 HapticTriggerEffects / HapticTrigger  ← 게임 원본 클래스를 그대로 실행
        │  배율·반올림·잔탄 보정·정지 타이머는 원본 코드
        ▼
  원본 지역 함수 _set_trigger_effect
        │  업값 InputUtils → 캡처 테이블 (platform_device_list가 { 프록시 }를 돌려줌)
        ▼
  프록시.set_trigger_effect(index, mask, mode, params)
        │  즉시 처리: 경로 A면 값 복사, 경로 C·B면 모드별 검증 후 효과 바이트 인코딩
        ▼
  출력 계층: 중복 제거 · 한 프레임의 L2/R2 병합 · 연결 상태
        ├─ 경로 A  PS5Pad1.set_trigger_effect (엔진)
        ├─ 경로 C  FFI Win32 HID, 비동기 쓰기 (모드 안, USB만)
        └─ 경로 B  동반 프로그램 (공유 메모리 전송)
```

출력 경로는 한 번에 하나만 활성이다. 두 경로가 같은 패드에 쓰면 서로 덮어쓴다.

### 3.1 캡처

```lua
-- 요지. features.lua의 존재 확인을 통과했을 때만 설치한다.
local debug = Mods.lua.debug
local InputUtils = require("scripts/managers/input/input_utils")
local HapticTrigger = require("scripts/managers/input/haptic_trigger")

local depth = 0                                  -- 모드 호출 구간의 깊이
local proxy = {
  active = function() return true end,
  set_trigger_effect = function(index, mask, mode, params)
    output.submit(index, mask, mode, params)     -- 안에서 즉시 검증·인코딩한다. params는 원본이 재사용하는 테이블이다
  end,
}
local proxy_list = { proxy }

-- 배포 바이트코드에는 업값 이름이 없을 수 있으므로 값의 동일성으로 찾는다.
local function upvalue_index(fn, wanted)
  for i = 1, 255 do
    local name, value = debug.getupvalue(fn, i)
    if name == nil then return nil end
    if value == wanted then return i end
  end
end

local function find_set_trigger_effect()
  for i = 1, 255 do
    local name, value = debug.getupvalue(HapticTrigger._set_weapon_effect, i)
    if name == nil then return nil end
    if type(value) == "function" and upvalue_index(value, InputUtils) then return value end
  end
end

-- 업값에 넣는 테이블은 전역에 하나만 두고 핫 리로드 때도 재사용한다.
DTDS_STATE = DTDS_STATE or { capture = setmetatable({}, { __index = InputUtils }) }
local capture = DTDS_STATE.capture

local function install_capture()                 -- 실패하면 대체 방식으로 간다
  capture.platform_device_list = function() return proxy_list end
  if DTDS_STATE.installed then return true end
  local fn = find_set_trigger_effect()
  local idx = fn and upvalue_index(fn, InputUtils)
  if not idx then return false end
  debug.setupvalue(fn, idx, capture)
  DTDS_STATE.installed = true
  return true
end

local function release_capture()                 -- on_disabled, on_unload
  capture.platform_device_list = nil             -- 통과 모드: __index로 원본 함수가 보인다
end

-- 대체 방식: 업값을 못 찾으면 전역 함수를 훅하고 모드 호출 구간에서만 프록시를 돌려준다.
local function install_fallback()
  mod:hook(InputUtils, "platform_device_list", function(func, ...)
    if depth > 0 then return proxy_list end
    return func(...)
  end)
end

local function call_guarded(method, ...)         -- 모드 인스턴스 호출은 전부 이 함수를 거친다
  depth = depth + 1
  local ok, err = pcall(method, ...)
  depth = depth - 1                              -- 중첩 호출에서도 바깥 구간이 유지된다
  if not ok then features.fail("trigger", err) end  -- 이 기능만 끄고 한 번 알린다
end
```

- 1순위는 업값 교체다. 전역 함수를 훅하지 않으므로 게임의 다른 `platform_device_list` 호출에는 영향이 없다. 업값을 못 찾으면 대체 방식으로 가고, 어느 쪽을 썼는지 진단 결과에 남긴다(G0-12).
- 업값은 한 번만 바꾼다. 해제할 때 되돌리지 않고, 넣어 둔 테이블을 통과 모드로 바꾼다. 업값을 여러 번 갈아 끼우면 핫 리로드 순서나 다른 코드가 쥔 옛 값을 따져야 하기 때문이다.
- 모드의 `HapticTriggerEffects` 호출은 매 프레임 `update`까지 전부 `call_guarded`를 거친다.
- `UIManager.play_2d_sound`는 `depth > 0`이고 이벤트 이름이 `play_ps5_rumble_`로 시작할 때만 가로챈다. 햅틱 사건으로 바꾸고, G0-11 결과가 나올 때까지 재생하지 않는다.
- 게임이 PC에서 자기 `HapticTriggerEffects`를 만들면 트리거 기능을 끄고 한 번 알린다. 업값 교체가 게임 인스턴스의 출력까지 가로채기 때문이다. `Managers.input.haptic_trigger_effects`가 생겼는지, 모드 밖에서 `HapticTriggerEffects.init`이 실행됐는지로 판정한다.
- `IS_PLAYSTATION`과 `Managers.input`의 필드는 건드리지 않는다(명세 §3 유지).

### 3.2 호출부 훅

`class()`가 정의 시점에 부모 메서드를 복사하므로 훅은 다음 규칙으로 건다.

1. 기준 클래스와 그 자손을 `CLASSES`에서 찾는다. 자손은 `super` 사슬로 판정한다.
2. 클래스 테이블마다 그 클래스가 직접 가진 메서드(`rawget`)를 감싼다. 복사본과 재정의를 똑같이 다룬다. 감싼 (클래스, 메서드)는 기록해 두고 다시 감싸지 않는다.
3. 재정의가 super로 부모를 부르면 훅이 두 번 실행된다. 같은 프레임 안의 (인스턴스, 사건)은 처음 한 번만 처리한다. 원본의 출력은 부모 쪽 몸체에서 일어나므로, 먼저 실행되는 부모 훅이 원본 순서와 같다.
4. 스캔은 모드 로드 때와 `on_game_state_changed` 때마다 한다. 로드 뒤 새로 생긴 자손은 진단 로그에 남긴다(G0-14).
5. `hook_origin`은 쓰지 않는다. 몸체를 재현하는 곳만 `hook`(원본 호출 뒤 재현)을 쓰고, 나머지는 `hook_safe`를 쓴다.

| 사건 | 원본 위치 (1.14.1) | 훅 대상 | 방식과 조건 | 재현 | 모드가 옮기는 것 |
|---|---|---|---|---|---|
| 템플릿 설정·해제 | `action_weapon_base.lua` 136~162행 | `ActionWeaponBase`와 자손 전체의 `_set_haptic_trigger_template` | `hook`. 원본을 부른 뒤 본문을 모드 인스턴스에 재현 | 정확 | 조건 2개, 분기 2개 |
| 발사 진동 | `action_shoot.lua` 318~332행. `_shoot` 직후, `_set_fire_state` 전 | 자손 6개의 `_shoot` | `hook_safe`. 로컬·사람 조작일 때. 재시뮬레이션이 아니라는 조건은 호출 위치가 보장한다 | 정확. `_fire_rate_settings`, `_scale_auto_fire_time_with_buffs`를 인스턴스에서 부른다 | 주파수 식 4행 |
| 발사 정지 | `_set_fire_state` 656~658, `server_correction_occurred` 661~671, `finish` 729~731행 | `ActionShoot`과 자손의 세 메서드 | `hook_safe`. 원본과 같은 조건 | 정확 | 조건만 |
| 무기 해제 | `action_unwield.lua` 48~50행 | `ActionUnwield`와 자손 2개의 `start` | `hook_safe`. 로컬·사람 조작일 때 | 정확 | 조건만 |
| 체인 회전 | `chain_weapon_effects.lua` 275~280행 | `ChainWeaponEffects._update_intensity` (자손 없음) | `hook_safe`. `self._intensity` 사용 | 근사. 오차는 `intensity_epsilon` 이내, 원본의 난수 변동은 재현하지 않는다 | 주파수 식 1행 |
| 잔탄 | `ammo_count_effects.lua` 32~48행 | `AmmoCountEffects`, `MeltagunAmmoCountEffects`의 `update` | `hook`. 호출 전후의 `_ammo_percentage`를 비교해, 새 값이 nil이 아니고 이전 값과 다르고 `_is_local_unit`일 때만 전달 | 정확 | 조건만 |
| 캐릭터 상태 | `player_character_state_base.lua` 77~87행 | `PlayerCharacterStateBase`와 자손 31개의 `on_enter`, `on_exit` | `hook_safe`. 1.14.1에서는 자손이 모두 super를 불러 기반 훅이 먼저 실행되고, 자손 훅은 중복 제거로 걸러진다 | 정확 | 없음 |

게임 코드에서 옮긴 조건과 식은 `core/derived.lua` 한 파일에 모은다. 위 표는 1.14.1 기준 감사표다. 구현 직전과 패치 때마다 최신 미러와 다시 대조한다.

### 3.3 출력 계층 규칙

- 받은 값은 즉시 처리하고 원본 테이블을 보관하지 않는다. 경로 A에는 값을 복사해 그대로 넘긴다(엔진의 처리가 곧 PS5 처리라고 본다). 경로 C·B에서는 모드별로 검증한 뒤 효과 바이트로 인코딩한다.
- 검증은 범위 고정(clamp)이 아니라 모드별 규칙이다. 기준은 Nielk1 생성기다[공개 구현].

| 모드 | 유효 범위 | Off가 되는 경우 |
|---|---|---|
| feedback | 위치 0~9, 강도 0~8 | 강도 0 |
| weapon | 시작 2~7, 끝 (시작+1)~8, 강도 0~8 | 강도 0 |
| vibration | 위치 0~9, 진폭 0~8, 주파수 0~255 | 진폭이나 주파수가 0 |
| multi_position_feedback | 10칸, 칸마다 강도 0~8 | 모든 칸이 0 |
| slope_feedback | 시작 0~8, 끝 (시작+1)~9, 양 끝 강도 1~8 | — |
| multi_position_vibration | 주파수 0~255, 10칸, 칸마다 진폭 0~8 | 주파수가 0이거나 모든 칸이 0 |

- 무효 입력을 PS5가 어떻게 처리하는지는 [미확인]이다. 우선 Off를 쓰고, (모드, 값) 조합마다 처음 한 번만 기록한다. 범위 고정을 쓰지 않는 이유는 PS5와 다른 효과를 조용히 만들어 내기 때문이다. G0-12가 1.14.1 템플릿과 배율의 무효 조합을 미리 뽑는다.
- 주파수는 원본이 실수로 넘긴다. PS5 엔진의 정수 변환 규칙이 [미확인]이므로 반올림을 쓰고 PS5 대조 표본으로 확인한다.
- 트리거마다 직전에 쓴 효과 바이트와 같으면 쓰지 않는다. 체인 무기는 매 프레임 호출하기 때문이다.
- 한 프레임의 L2·R2 변경은 출력 보고서 하나로 합친다. 쓰기가 끝나지 않았으면 최신 상태만 남긴다.
- 출력 보고서에서는 트리거 플래그만 켠다(SDL 기준 R2 0x04, L2 0x08)[공개 구현]. 라이트바, 럼블, 오디오 필드는 건드리지 않는다.
- 유지 재전송(기본 1초)은 0단계 G0-9 결과를 보고 켜거나 끈다.
- 모드 비활성, 언로드, 게임 종료 시 양쪽 Off를 한 번 보내고 핸들을 닫는다.

### 3.4 FFI 규칙 (경로 C와 2단계 전송)

| 규칙 | 이유 |
|---|---|
| 게임 스레드에서 기다리지 않는다. HID 쓰기는 OVERLAPPED 비동기로 하고, 완료는 다음 프레임에 `GetOverlappedResult`를 기다리지 않는 방식으로 확인한다 | 프레임 정지 방지 |
| `CreateFileW`, `HidD_*`, SetupAPI 열거도 오래 걸릴 수 있는 호출로 본다. 시작할 때, 메뉴 화면, 연결이 끊긴 뒤 백오프(2초부터)로만 부른다. 비용은 G0-13으로 잰다 | 전투 중 끊김 방지 |
| 출력 버퍼 길이는 하드코딩하지 않고 `HidP_GetCaps`의 `OutputReportByteLength`를 쓴다(공개 구현 기준 USB 48, Bluetooth 547) | Windows HID 클래스 드라이버는 이 길이의 버퍼를 요구한다[공개 구현] |
| USB와 Bluetooth는 장치 경로로 구분한다. 경로에 `{00001124-0000-1000-8000-00805f9b34fb}`, `bthenum`, `bthledevice`가 있으면 Bluetooth다. Bluetooth 패드에는 쓰지 않고 "USB로 연결하라"고 한 번 알린다 | 공개 구현의 판정 방식. Bluetooth는 목표가 아니고 보고서 형식도 다르다 |
| `ffi.cdef`의 타입·함수 이름에 `DTDS_` 접두사를 붙이고, Win32 함수는 `__asm__` 별칭으로 선언한다 | cdef는 LuaJIT 상태 전체가 공유한다. 다른 모드와 충돌하지 않게 한다 |
| 선언 전에 `pcall(ffi.typeof, ...)`로 이미 있는지 확인한다 | DMF 핫 리로드 때 같은 상태에 다시 선언된다 |
| 진행 중인 I/O의 버퍼와 OVERLAPPED는 전역 표에 붙잡아 둔다. 언로드 때는 Off를 보내고 완료를 최대 100ms 확인한 뒤 `CancelIoEx`와 `CloseHandle`을 부른다. 그래도 끝나지 않은 블록은 해제하지 않고 전역 표에 남긴다 | 장치가 사라진 요청은 늦게 끝나거나 끝나지 않을 수 있다[공개 구현]. 커널이 나중에 쓸 메모리를 GC가 풀면 게임이 죽는다 |
| 파일 경로는 UTF-8 → `MultiByteToWideChar(CP_UTF8)` → W 함수로 연다. `Mods.lua.io.open`에는 상대 경로만 넘긴다 | ANSI 코드 페이지에 없는 문자가 경로에 있으면 `io.open`이 실패한다 |
| `ffi.cast`로 만든 콜백을 다른 스레드에 넘기지 않는다 | LuaJIT은 다른 스레드에서 들어오는 콜백을 지원하지 않는다 |
| 소요 시간은 `QueryPerformanceCounter`로 잰다 | `os.clock`은 CPU 시간이라 대기 시간을 재지 못한다 |

### 3.5 동반 프로그램 (2단계부터)

- **필요 여부**: G0-15에서 게임 안 FFI로 진동이 나오면 진동 출력은 모드가 직접 한다. 이 프로그램은 게임 스레드에 올릴 수 없는 처리가 생길 때만 만든다.
- **언어**: Rust를 권장한다. 정적 CRT로 exe 하나가 되어 런타임 설치가 필요 없고, `windows` 크레이트로 WASAPI·SetupAPI·HID를 직접 쓴다. 개발 PC에 이미 설치돼 있다. C#이 더 익숙하면 .NET 8 NativeAOT도 같은 조건을 만족한다.
- **동작 방식**: 트레이에 상주하고, 관리자 권한과 네트워크를 쓰지 않는다. 자동 업데이트는 없고, 새 버전 확인은 사용자가 켰을 때만 한다.
- **장치 짝짓기**: HID와 오디오 장치를 ContainerId로 같은 패드끼리 묶는다(명세 §3 출력 소유권).
- **소유 분리**: 경로 C로 트리거를 쓰는 동안 동반 프로그램은 HID 출력 보고서를 쓰지 않는다. 트리거는 HID, 햅틱은 USB 오디오로 채널이 다르다.
- **전송**: `Local\` 이름 공간의 공유 메모리 링(단일 생산자·단일 소비자, 고정 크기), 이름 있는 이벤트, 하트비트 카운터로 구성한다. LuaJIT에는 원자 연산이 없으므로 게임 쪽은 내용을 다 쓴 뒤 순번을 마지막에 쓰고, 어느 쪽도 회전 대기하지 않는다. 게임 쪽 쓰기는 메모리 복사와 이벤트 신호 한 번으로 끝난다. 포트, 방화벽, 백신의 파일 검사와도 무관하다. 양쪽이 `QueryPerformanceCounter`를 쓰면 같은 시계가 되므로 명세 2b의 시계 보정이 필요 없다.

## 4. 이식성

| 변수 | 위험 | 대응 | 확인 |
|---|---|---|---|
| 설치 위치·경로 문자 | 다른 드라이브, ANSI 코드 페이지 밖의 문자 | 상대 경로나 W 함수만 쓴다. 사용자 폴더에는 쓰지 않고 모드 폴더 안에만 쓴다 | 테스터 표에 경로 유형 기록 |
| Windows 버전 | 개발 PC 빌드(26300)가 대다수 사용자의 Windows 10 22H2, 11 24H2·25H2와 다르다 | 안정판 PC에서 관문을 다시 돌린다 | 호환성 표 |
| 게임 배포판 | MS Store·Game Pass판에서 DML이 동작하는지 [미확인] | Steam판만 지원한다고 명시한다 | — |
| 게임 업데이트 | 모드가 전부 꺼진다. 호출부나 클래스 구조가 바뀔 수 있다 | 안내에 bat 재실행을 적는다. 모드는 기대 API가 없으면 그 기능만 끄고 한 번 알린다 | 7장 절차 |
| 패드 종류 | Edge(054C:0DF2)는 [미확인]. 여러 대가 연결될 수 있다 | 표준(054C:0CE6)을 먼저 지원하고 Edge는 "미검증"으로 표시한다. 여러 대면 첫 번째를 쓰고 옵션으로 고르게 한다 | 진단 출력 |
| 연결 | 충전 전용 케이블은 HID가 없다. Bluetooth는 지원하지 않는다 | 진단이 "패드 없음"과 원인 후보를 보여 준다. Bluetooth로 연결돼 있으면 USB 케이블로 연결하라고 알린다 | G0-7 |
| Steam Input·오버레이 | 경로 A 동작 여부, 경로 C 효과가 덮어써질 가능성 | Steam Input 켬·끔과 오버레이 켬·끔 네 조합 모두 관문 시험을 한다. 결과에 따라 유지 재전송이나 안내 | G0-1~5, G0-7~9 |
| 다른 패드 프로그램 | DSX, DS4Windows, HidHide(장치 숨김), ViGEm | 진단이 장치 열기 실패와 오류 코드를 보여 준다. 안내 문서에 충돌 목록을 둔다 | 테스터 표 |
| 오디오 효과 | Windows 오디오 향상이나 제조사 오디오 소프트웨어의 효과가 진동 파형을 바꾼다. 개발 PC는 듀얼센스 출력의 자동 음량 조절 때문에 세기 차이가 사라졌다 | WASAPI 공유 모드 RAW 스트림으로 효과를 건너뛴다. RAW를 거부하는 장치는 일반 출력으로 열고, 세기가 고르게 바뀐다는 것과 오디오 향상 끄는 법을 안내한다 | G0-15 `effects=`, `backend=` |
| 다른 모드 | FFI 선언 충돌, 같은 메서드 훅 | 접두사, `hook`·`hook_safe`만 쓴다(`hook_origin` 금지) | 인기 모드 묶음과 공존 시험 |
| 보안 소프트웨어 | 서명 없는 exe 오탐 | 1단계에는 exe가 없다. 2단계 exe는 CI 재현 빌드, SHA-256 공개, 코드 서명(SignPath 오픈소스 프로그램 등), 배포 전 VirusTotal 확인 | 릴리스 체크리스트 |
| 런타임 | VC++ 재배포 패키지, .NET 런타임 누락 | 정적 CRT나 NativeAOT 단일 exe | 깨끗한 VM에서 실행 |
| 언어 | 한국어·영어 사용자 | DMF 지역화 파일 ko/en | — |
| 성능 | 저사양 CPU | 모드의 프레임당 비용 상한(개발 목표 p99 0.1ms)을 디버그 계측으로 확인한다 | 1단계 관문 |

## 5. 절차와 관문

모든 단계는 같은 순서로 끝낸다. 코드 리뷰 → 관문 시험 → 결과 기록 → 태그. 리뷰 체크리스트에는 블로킹 호출, FFI 수명, 모드별 검증, 게임 상태 쓰기 금지, 훅 대상에 자손 클래스가 모두 들어갔는지를 반드시 넣는다.

### P. 준비 (약 2일)

1. 저장소를 만든다. 폴더명 오타를 고치고(`duelsense` → `dualsense`), MIT 라이선스와 Nielk1 MIT 고지를 넣고(배포 zip에도 포함), CONTRIBUTING에 "게임 코드·자산 미포함" 원칙을 적는다. `core/derived.lua` 머리에는 출처(게임 파일과 행)와 "게임 코드에서 옮긴 로직이며 MIT 허가 대상이 아니다"라는 고지를 단다.
2. 구조는 아래와 같다.
3. LuaJIT 2.1, busted, luacov, luacheck을 설치한다. GitHub Actions에서 순수 Lua 시험은 ubuntu-latest, Rust 빌드와 Windows 전용 시험은 windows-latest에서 돌린다.
4. 개발 PC에 DML·DMF를 설치하고 훈련장 진입까지 확인한다.
5. 명세 v0.3을 반영하고(8장) ADR 4건을 쓴다. 캡처 방식, 클래스별 훅, 경로 우선순위, 전송 방식.

```
darktide-dualsense/
├─ mod/darktide_dualsense/            배포 단위: DMF 모드 (Lua만)
│  ├─ darktide_dualsense.mod
│  └─ scripts/mods/darktide_dualsense/
│     ├─ darktide_dualsense.lua       진입점, 수명주기
│     ├─ darktide_dualsense_data.lua, darktide_dualsense_localization.lua
│     ├─ core/       capture, hooks, derived, output, validate, features, diag
│     ├─ hid/        win32_ffi, encoder, report, device
│     └─ transport/  shm, file        (2단계)
├─ probe/dtds_probe/                  0단계 진단 모드 (별도 배포)
├─ companion/                         2단계 Rust 동반 프로그램
├─ tests/lua/, tests/fixtures/
├─ tools/vectors_gen/, tools/log_analyzer/, tools/drift_check/
├─ docs/spec/, docs/plan/, docs/adr/, docs/compat.md
└─ .github/workflows/ci.yml, drift.yml, release.yml
```

### 0단계: 진단 모드 (약 1주, 외부 테스터 병행)

`dtds_probe`는 별도 모드다. 채팅 명령 하나가 항목 하나를 실행하고, 결과를 화면과 모드 폴더의 텍스트 파일에 남긴다. 네이티브 호출 직전마다 무엇을 하려는지 로그에 쓰고 flush한다. 게임이 멈추거나 죽어도 마지막 줄로 원인을 알 수 있다. 결과는 이슈 템플릿에 그대로 붙여 넣을 수 있는 형식으로 쓴다. 1단계부터는 같은 진단을 본 모드의 채팅 명령으로 옮긴다.

| ID | 확인 내용 | 판정에 쓰이는 곳 |
|---|---|---|
| G0-1~5 | 명세 §2.1 다섯 항목: `PS5Pad1` 존재, 활성, 함수, R2 저항 생성, 해제 | 경로 A |
| G0-6 | `Mods.lua.ffi`와 `Mods.lua.debug`가 있다 | 경로 C, 캡처, 전송 |
| G0-7 | SetupAPI로 DualSense를 찾는다. VID/PID, 장치 경로로 USB/Bluetooth 판정, caps의 출력 보고서 길이(USB 48 예상), 열기 성공 여부와 오류 코드, 각 소요 시간. Bluetooth 패드에는 쓰지 않는다 | 경로 C, 이식성 |
| G0-8 | USB 패드에 경로 C로 R2 feedback(위치 3, 강도 4)을 쓰고 손으로 확인한 뒤 Off로 해제한다. 비동기 쓰기 완료 시간 | 경로 C |
| G0-9 | G0-8 효과를 10초 동안 유지하면서 게임 럼블(피격, 폭발)을 일으킨다. 효과가 풀리는지, 풀린다면 언제인지 | 유지 재전송 여부, 안내 |
| G0-10 | 효과 전후의 입력 보고서를 비교해 트리거 상태를 읽어 낼 수 있는가. 커뮤니티 문서에 근거한 가설이다 | 하드웨어 자동 검증 |
| G0-11 | `play_ps5_rumble_dual_stub_left/right`를 PC에서 재생했을 때 무엇이 일어나는가(무음, 소리, 오류 로그, 패드 진동) | 3.1 가로채기 기본값, F5 |
| G0-12 | 캡처 설치 결과(업값 교체 성공인지 대체 방식인지), 게임 자체 `HapticTriggerEffects`가 없음. 1.14.1 템플릿 전체 × 저항·진동 배율 4단계를 모드 인스턴스에 넣어 프록시가 받은 값을 기대값과 비교하고, 모드별 규칙에 어긋나는 조합을 목록으로 뽑는다 | 캡처 동작, 3.3 무효 처리 |
| G0-13 | 각 항목이 게임 스레드에서 쓴 시간(QPC) | 3.4 블로킹 규칙 |
| G0-14 | 훅 커버리지. `CLASSES`에서 찾은 자손 수, 감싼 (클래스, 메서드) 목록, 훈련장에서 무기군별로 쏘기·무기 바꾸기·체인 무기 돌리기·투척을 했을 때 클래스별 훅 실행 횟수, 로드 뒤 새로 생긴 자손 | 3.2 |
| G0-15 | 손잡이 진동 출력. 게임 안 LuaJIT FFI로 DualSense USB 오디오의 3·4번 채널에 시험 파형 6가지를 쓴다. 기본은 WASAPI 공유 모드 RAW 스트림, 비교용으로 winmm waveOut. USB ID로 장치 찾기, Windows의 4채널 설정과 오디오 향상 상태, 열기 결과와 시간, 첫 샘플까지의 지연, 파형 계산 시간, 손 확인 | 3.5 동반 프로그램 필요 여부, 2단계 출력 방식 |

G0-7~9는 게임 안에서 Steam Input 켬·끔과 오버레이 켬·끔 네 조합으로 돌린다. G0-15는 2회차에 추가했다. Steam Input이 켜졌는지는 로그로도 확인한다(`Using input from: xbox_controller`). 2회차는 Steam Input을 끈 채로 해서 1회차와 같은 조합(Steam Input 끔, 오버레이 켬)이 됐다. Steam Input 켬·오버레이 켬은 2b와 2c로 따로 했다. 지금까지 오버레이는 모든 세션에서 켜져 있었다.

Steam Input이 실제로 패드를 넘겨받으면(2026-12-10) 게임 프로세스의 SetupAPI 목록에서 DualSense가 빠진다(HID 인터페이스 20→19). 게임은 Steam의 가상 Xbox 패드로 입력을 받는다(PS5Pad1 active=false, 버튼 안내도 Xbox). 패드의 USB 오디오 장치는 숨기지 않아 G0-15는 그대로 됐다. SetupAPI 아래 단계인 cfgmgr32 목록에는 패드가 있었고, CreateFileW와 기능 보고서(펌웨어) 읽기도 됐다. 보고서 길이(caps)를 읽는 단계만 실패했다. 진단 모드는 이제 그때 표준 DualSense의 알려진 길이(입력 64, 출력 48, 기능 64바이트)로 연다.

2c(2026-12-10, Steam Input 켬·오버레이 켬)에서 이 방식으로 열렸다. `c_r2`와 `c_off`가 패드 상태로 확인됐고, G0-9(`hold c`)는 두 번 모두 10초 동안 유지됐다(패드 상태 96번 중 96번, 풀림 0). 그래서 Steam Input 켬도 경로 C로 지원한다. 게임이 Xbox 패드로 보므로 버튼 안내는 Xbox 모양 그대로다. 오버레이 끔 조합은 3·4회차에서 확인한다. 엔진 쪽 경로(A, A2)는 Steam Input 켬에서 쓸 수 없다. 게임이 패드를 보지 못해(PS5Pad1 active=false) 엔진 함수가 아무것도 하지 않는다.

다른 PC에서 이 방식으로도 열리지 않으면 1단계 요구 조건은 "Darktide의 Steam Input 끄기"다. Steam Input 사용자(자이로 조준 등)까지 지원하려면 게임 밖 동반 프로그램(경로 B)이 필요하다. 게임이 켜져 있을 때 다른 프로세스에서도 패드가 숨겨지는지는 [미확인]이다. 게임이 꺼져 있을 때는 게임 밖에서 보였다.

판정은 다음과 같다.

- **G0-1~5 통과**: 경로 A. Steam Input 조건이 붙으면 설치 안내에 적는다.
- **G0-1~5 실패, G0-6~8 통과**: 경로 C.
- **A와 C 모두 통과**: 실행 중에 고른다. `PS5Pad1.active()`가 참이면 A, 아니면 C.
- **둘 다 실패**: 경로 B. 3.5의 전송을 1단계로 앞당긴다.
- **캡처**: 업값 교체가 실패하면 대체 방식으로 1단계를 진행한다. 둘 다 실패하면 명세 v0.2의 출력 메서드 교체로 돌아간다.
- **G0-15 통과**: 2단계 진동 출력은 게임 안 FFI의 RAW 스트림으로 한다. 3.5의 동반 프로그램은 게임 스레드에 올릴 수 없는 처리가 생길 때만 만든다. 실패하면 3.5대로 간다.

개발 PC의 결과(2026-12-10, 1·2·2b·2c·4회차):

- **경로 A 실패.** PC의 PS5Pad1에는 `set_trigger_effect`가 없다.
- **경로 A2는 일부만 된다.** Steam Input 끔에서 `set_trigger_effect_feedback(트리거 번호, 위치, 세기)`와 `set_trigger_effect_off(트리거 번호)`가 패드에 닿는다(트리거 번호 1 = R2). Steam Input 켬에서는 엔진이 패드를 보지 못해 쓸 수 없다. 엔진 함수는 다섯 가지뿐이라 PS5 근접 템플릿 대부분이 쓰는 multi-position 효과를 낼 수 없다.
- **경로 C 통과.** Steam Input 켬과 끔 모두에서 G0-8과 G0-9(KEPT)를 통과했고, 모든 효과 방식을 직접 쓴다.
- **캡처 통과.** 업값 교체로 설치됐다. 템플릿 36개의 전체 조합에서 기대값과 어긋난 것이 0이고, 무효 조합은 2개다(석궁 slope_feedback, 저항 off·subtle).
- **G0-15 통과.** RAW 스트림으로 냈다.
- **결론: 1단계는 경로 C 하나로 간다.** A2는 쓰지 않는다. 오버레이를 끈 조합은 오버레이를 켠 조건보다 나쁠 이유가 없어 따로 돌리지 않고, 테스터 호환성 표에서 본다.

진단 모드는 기능 구현 전에 테스터 3~5명에게 먼저 배포한다. Windows 빌드, Steam Input 설정, 패드 펌웨어 조합별 결과로 호환성 표 초안을 만든다.

### 1단계: 트리거 F1~F4, USB (2~3주)

1. **오프라인 단위 시험부터 쓴다.** 대상은 다음과 같다.
   - 인코더와 모드별 검증: 경계값, 무효 입력 → Off.
   - 출력 보고서: caps 길이에 맞춘 버퍼.
   - 출력 계층: 중복 제거, 병합.
   - 캡처: 가짜 모듈로 업값 탐색, 교체, 통과 모드 전환.
   - 훅 설치기: 가짜 `CLASSES`로 자손 탐색, 복사본과 재정의, super 호출 중복 제거, 재스캔.
   - 잔탄 전후 비교: nil 프레임.
   - 수명주기 상태 기계: 연결, 끊김, 재연결, 언로드 → Off.

   인코더 기대값은 `tools/vectors_gen`에서 Nielk1의 C# 코드를 실행해 JSON으로 만들고, 저장소에는 결과만 둔다. 게임 없이 실행되는 모듈의 커버리지는 80% 이상이다.
2. **게임 밖 장치 시험.** 같은 `hid/*.lua`를 단독 LuaJIT으로 실행해 실제 패드에 7모드를 차례로 쓴다. 게임을 켜지 않고 경로 C를 검증할 수 있다.
3. **감사표 대조.** 3.2 표를 구현 직전의 최신 미러와 대조한 뒤 훅을 구현한다.
4. **게임 내 통합.** `features.lua`가 시작할 때 기대 클래스·메서드·호출부를 확인하고, 없는 기능만 끈다. 옵션은 켜기·끄기, 근접·원거리 저항과 진동 각 4단계, 레이아웃 허용 플래그 존중, 디버그 로그다.
5. **디버그 로그와 분석기.** 게임 시각, 사건, 적용 템플릿, 출력 바이트를 모드 폴더에 남긴다. `tools/log_analyzer`가 불변식을 검사한다. 단발 발사 뒤 진동이 남지 않는다, 메뉴가 열린 동안 Off, 해제 후 Off, 장착 무기와 템플릿 불일치 0 같은 것들이다.

시험은 명세 1a~1d에 아래를 더한다.

| 추가 시험 | 통과 조건 |
|---|---|
| 단발·연발·체인·투척 무기 | 발사 뒤 정지 순서가 원본과 같다. 단발 뒤 진동이 남지 않는다 |
| 훅 커버리지 | G0-14 목록의 자손 클래스가 모두 감싸져 있고, 무기군별 실행 횟수가 0이 아니다 |
| 무효 효과 입력 | Off로 바뀌고 조합마다 한 번만 기록된다 |
| 봇이 있는 판에서 봇이 다운되고 구조됨 | 결과를 기록한다. 내 트리거가 꺼지면 원본 동작으로 문서화한다 |
| 듀얼 스텁 연사 | `play_ps5_rumble_*`가 G0-11에서 정한 대로 처리된다 |
| 인기 모드 묶음과 공존 | 오류 0, 프레임 비용 상한 유지 |
| 핫 리로드 10회 | 핸들·I/O 누수 0, 재선언 오류 0, 캡처 테이블 재사용 |
| 프레임 비용 | 모드 비용 p99 0.1ms 이하(개발 목표) |

**관문 1**: 명세의 "트리거 지원" 등급, 위 추가 시험, 서로 다른 PC 3대 이상에서 USB로 1a 통과.

### 1.5단계: 베타와 첫 공개

- 배포물은 zip 하나(`mods/darktide_dualsense/...`)이고 LICENSE와 Nielk1 고지를 함께 넣는다. 안내에는 DML·DMF 선행 설치, `mod_load_order.txt`에 `dmf` 다음 줄로 추가, 게임 업데이트 후 bat 재실행, Steam Input 조건, USB 전용을 적는다.
- 공개 전에 Fatshark 모딩 담당이나 공식 모딩 커뮤니티에 FFI로 HID에 쓰는 모드임을 알리고 의견을 묻는다.
- GitHub Releases와 Nexus에 같은 파일을 올린다. 버전은 SemVer를 쓰고, 릴리스 노트에 검증한 게임 빌드, DMF 버전, 패드 펌웨어, 날짜를 적는다.
- 이슈 템플릿은 진단 결과 첨부를 필수로 한다. 호환성 표는 `docs/compat.md`에 둔다.

### 2단계: 손잡이 햅틱 F5 (3~5주, 조사 결과에 따라)

0단계에서 잰 것(2026-12-10, 펌웨어 0x0110002A, 윈도우 볼륨 100%):

- 게임 안 FFI(winmm waveOut)로 3·4번 채널에 쓴 파형 여섯 가지가 모두 손잡이로 나왔다. 쓰기 뒤 재생 위치가 움직이기까지 12~27 ms였다. 패드 스피커로는 새지 않았다. Steam Input이 실제로 켜져 게임이 패드를 Xbox 패드로 볼 때도 여섯 가지가 모두 나왔다. Steam Input은 패드의 오디오 장치를 숨기지 않는다.
- 다만 세기가 신호를 따라가지 않았다. Steam Input을 끈 2회차에서는 25%·50%·100%가 구별되지 않았고, Steam Input을 켠 2b·2c에서는 2%·4%·8%가 거의 느껴지지 않았다. 원인은 Steam Input이 아니라 Windows 오디오 향상이다(2026-12-10 확인). 개발 PC는 듀얼센스 스피커 출력에 오디오 향상(효과 APO)이 켜져 있고, 그 자동 음량 조절이 winmm과 일반 WASAPI 공유 모드 출력에 모두 걸린다. 게임 밖에서 잰 동작은 다음과 같다.
  - 약한 소리를 키운다. 150 Hz 4%가 효과 없이는 가속도 약 45인데, 효과를 거치면 약 950이다.
  - 16% 이상은 약 2200으로 맞춘다.
  - 센 소리 뒤 몇 초 동안 소리를 누른다. 100% 뒤 0.2초의 25%는 평소의 약 60%이고, 약 2초 뒤 돌아온다. 50% 뒤의 4%는 7.8초 뒤에도 평소의 약 72%다.
- WASAPI 공유 모드 RAW 스트림(`AUDCLNT_STREAMOPTIONS_RAW`)과 배타 모드는 이 처리를 건너뛴다. 이 장치는 RAW를 지원한다고 보고한다. RAW로 잰 오른쪽 진동(가속도 RMS)은 다음과 같다.

  | 세기 | 4% | 8% | 16% | 25% | 50% | 75% | 100% |
  |---|---|---|---|---|---|---|---|
  | 150 Hz | 43 | 128 | 376 | 610 | 1277 | 1893 | 2280 |
  | 80 Hz | 48 | 952 | 1368 | 1782 | 3094 | 4116 | 5218 |

  150 Hz는 16% 위로 신호에 거의 비례한다. 80 Hz는 4%와 8% 사이에서 갑자기 움직이기 시작하고 그 위로는 완만하게 커진다. 둘 다 100%까지 포화가 없다. 패드 자체에는 자동 음량 조절이 없다(센 소리 뒤에도 그대로다).
- 그래서 0단계 초기에 적은 "150 Hz는 10%, 80 Hz는 25%, 200 Hz는 12~25%에서 포화한다"는 오디오 향상이 만든 값이라 버린다.
- 2단계 진동 출력은 게임 안 FFI의 RAW 스트림으로 한다(진단 모드와 같은 방식). RAW를 거부하는 장치(`AUDCLNT_E_RAW_MODE_UNSUPPORTED`)는 일반 공유 모드로 열고, 세기가 고르게 바뀐다는 것과 듀얼센스 출력의 오디오 향상 끄는 법을 안내한다. 배타 모드는 쓰지 않는다. 장치를 독점해 같은 장치의 게임 소리와 음성 채팅이 끊긴다. 듀얼센스를 기본 통신 장치로 쓰는 사용자도 있다.
- 진동 파형은 게임 프로세스의 기본 오디오 세션으로 나가므로 볼륨 믹서에서 듀얼센스로 나가는 Darktide 음량이 그대로 곱해진다. RAW 스트림도 같은 세션이다. 볼륨은 효과 처리와 따로 적용되므로 RAW에도 곱해질 것으로 본다[추정]. 게임 소리 일부를 패드 스피커로 듣는 사용자가 그 음량을 낮추면 진동도 약해진다. 2단계에서 진동만 따로 세션을 쓸지는 기록을 보고 정한다.
- 파형을 한 번에 계산하면 게임 스레드가 그만큼 멈춘다. 0.6초 파형에 6~7 ms, 2.5초 스윕에 43 ms였다. 2단계에서는 20 ms 안팎의 블록으로 나눠 매 프레임 조금씩 흘려 보낸다.
- 손으로는 200 Hz 위가 약하고 윙윙거리는 소리로 샌다(winmm으로 낸 스윕). 4회차에서 RAW 스윕으로 다시 본다. 진동 파형은 대략 40~150 Hz에 두고, 사건별 세기는 위 RAW 표를 기준으로 나눈다.
- 측정 스크립트는 `tools/measure_haptics.lua`다. 기본이 RAW이고 `winmm`으로 비교한다. 다른 패드·펌웨어·PC에서 곡선이 같은지 테스터에게 돌려 볼 수 있다.
- DualSense가 Windows 기본 통신 장치일 때 음성 채팅이 열리면, Windows의 통신 감지(기본값: 다른 소리를 80% 줄임)가 진동 출력까지 줄이는지 [미확인]. 이 PC는 설정값이 없어 기본값이다. 진단 모드가 설정값과 같은 장치의 다른 세션 수를 기록한다.

1. **조사.** 게임 럼블이 PC에서 어디로 가는지(Steam Input 켬·끔), G0-11 결과, 사건별 "원본 신호/근사 재현" 목록을 정한다.
2. **출력 골격.** G0-15가 남은 회차에서도 통과하면 게임 안 FFI의 RAW 스트림으로 3·4번 채널에 블록 단위로 쓴다(3.5). 실패하면 동반 프로그램으로 한다. 어느 쪽이든 장치 짝짓기, 무음 기본값, 500ms 타임아웃, 로그를 갖춘다. 게임 없이 명세 2a를 통과한다.
3. **전송과 지연.** 공유 메모리 링과 QPC 공통 시계로 명세 2b를 잰다.
4. **사건 파형.** 럼블 억제 호출 한 쌍, Steam Input 럼블 충돌 감지. 명세 2c.

**관문 2**: 명세 2a~2c. 동반 프로그램을 만들었다면 깨끗한 VM에서 실행, 서명된 exe, 백신 오탐 0도 통과해야 한다.

### 무선(F6)은 목표에서 제외

2026-12-10에 Bluetooth를 목표에서 뺐다. 모드는 Bluetooth 연결을 감지하면 쓰지 않고 USB 연결을 안내만 한다. 나중에 다시 넣으려면 별도 결정과 명세 개정이 필요하다. 참고로 확인해 둔 사실은 다음과 같다[공개 구현].

- Bluetooth 출력 보고서는 0x31이고, 78바이트 끝에 CRC32가 붙으며, Windows에서는 caps 길이(547바이트) 버퍼로 써야 한다.
- 이 보고서를 보내면 패드가 확장 보고 모드로 바뀌어 다른 프로그램의 입력 처리가 달라질 수 있다.

## 6. 시험 체계

| 층 | 대상 | 도구 | 자동화 | 필요한 것 |
|---|---|---|---|---|
| Lua 단위 | 인코더·검증, 보고서, 출력 계층, 캡처, 훅 설치기, 잔탄 비교, 수명주기 | busted, luacov | CI (ubuntu) | 없음 |
| 교차 구현 벡터 | Nielk1 C# 결과와 Lua 인코더 결과 비교, 무효 입력 포함 | dotnet | CI | 없음 |
| Rust 단위·통합 | 프로토콜, 링, 타임아웃, 혼합 | cargo test | CI (windows) | 없음 |
| 장치 | 경로 C 7모드, 동반 프로그램 2a | 단독 LuaJIT, Rust CLI | 판정은 손, 로그는 자동 | 패드 |
| 게임 시나리오 | 명세 1a~1d·2c, 추가 시험, 훅 커버리지 | 체크리스트, 디버그 로그, log_analyzer | 반자동 | 게임, 패드 |
| 소스 드리프트 | 감시 블록 해시, 자손 목록, 템플릿의 모드 사용 수 | GitHub Actions 일일 실행 | 자동 | 없음 |
| 런타임 계약 | 기대 API 존재 | 모드 내장 | 자동 | 게임 |

커버리지 80% 기준은 게임 없이 실행되는 Lua 모듈과 Rust 코드에 적용한다. 훅 코드는 게임 런타임 안에서만 돌기 때문에 시나리오 표, 커버리지 로그, 로그 분석으로 판정한다.

## 7. 게임 패치 대응 절차

1. `drift.yml`이 매일 공개 미러의 최신 커밋을 읽어 감시 대상을 비교한다. 미러는 CI에서 읽기만 하고 저장소에 넣지 않는다. 감시 대상은 다음과 같다.
   - 3.2 표의 원본 위치 블록
   - `haptic_trigger.lua`, `haptic_trigger_effects.lua`, `haptic_trigger_settings.lua`
   - `InputUtils.platform_device_list`
   - `class.lua`
   - 기준 클래스별 자손 목록과 각 자손의 재정의 목록
   - 템플릿 파일의 필드 이름 집합과 모드별 사용 수
2. 해시가 바뀌면 이슈를 자동으로 연다. 다음 두 경우는 이슈에 따로 표시한다.
   - 자손 클래스가 새로 생겼다.
   - 템플릿이 `multi_position_vibration`을 쓰기 시작했다. 원본이 템플릿을 제자리에서 고치는 갈래다.
3. 검토 → 옮긴 식 갱신 → 장치 시험 → 1a·1d 스모크 시험 → "검증한 빌드" 표 갱신 → 릴리스.
4. 패치 당일에는 bat 재실행을 공지한다. 모드는 기능 검사로 스스로 보호한다.
5. DML·DMF가 깨지면 상위 프로젝트의 수정을 기다린다. 안내 문서에 의존성으로 명시한다.

## 8. 명세 v0.3에 반영할 항목

| 위치 | 변경 |
|---|---|
| §2.2 다 | 출력 메서드 7개 교체 → 캡처(업값 교체 1순위, 전역 훅 대체, 둘 다 실패 시 v0.2 방식). 프록시의 즉시 처리 계약 |
| §2.1 | 경로 C 추가. 판정 규칙 A → C → B. 한 번에 출력 경로 하나 |
| §2.2 나 | 클래스 복사 규칙(클래스마다 훅, 같은 프레임 중복 제거, 재스캔). 호출부별 훅 지점, 방식, 재현 정확도. 발사 진동은 `_shoot` 사후. 잔탄 nil 규칙. 체인 근사 허용 오차. `on_enter` 봇 주의 |
| §2.2 | 원본 부작용(`play_2d_sound`) 처리 규칙, 레이아웃 허용 플래그 |
| §2.3 | 전송 1차 후보를 공유 메모리로. 파일은 대비책. QPC 공통 시계 |
| §3 | 범위 고정 대신 모드별 검증과 무효 입력 → Off. FFI 규칙: 비차단 대상에 열기·열거 포함, 버퍼 길이는 caps, 경로로 Bluetooth 판정, 언로드 대기 상한과 의도적 누수, 접두사, 핫 리로드, UTF-16 경로 |
| §3 | 게임 프로세스에 외부 DLL 금지. EAC 상태 [미확인] 명시 |
| §4 1c | 대상을 호출부에서 옮긴 식으로 줄이고, 방법은 소스 해시 감시와 검토로 바꾼다 |
| §4 | 추가 시험: 정지 순서, 훅 커버리지, 무효 입력, 봇, 듀얼 스텁, 모드 공존, 핫 리로드, 프레임 비용. "템플릿 누적 오염" 항목은 뺀다. 1.14.1에는 해당 갈래를 쓰는 템플릿이 없고, 드리프트 감시가 대신 지킨다 |
| §2.5 | 무선(F6) 삭제. Bluetooth 연결 감지와 USB 안내만 남긴다 |

## 9. 위험

| 위험 | 대응 | 조기 신호 |
|---|---|---|
| 경로 A·C가 모두 실패한다(예: 다른 프로그램이 HID를 독점) | 경로 B로 1단계를 진행한다. 일정이 1~2주 늘어난다 | G0 결과 |
| Steam Input이 게임 안에서 패드를 숨긴다(확인됨, 2026-12-10) | cfgmgr32 목록으로 찾고, caps를 못 읽으면 알려진 보고서 길이로 열기(개발 PC 2c에서 됨). 안 되면 Steam Input 끄기를 요구 조건으로 안내하고, Steam Input 사용자 지원은 경로 B로 따로 판단한다 | G0-7 |
| Windows 오디오 향상이나 제조사 오디오 효과가 진동 세기를 바꾼다(확인됨, 2026-12-10) | RAW 스트림으로 효과를 건너뛴다. RAW를 못 쓰는 장치는 기록하고, 오디오 향상 끄는 법을 안내한다 | G0-15 `effects=`·`backend=`, 4번 패턴 |
| Steam Input이나 오버레이가 트리거 상태를 덮어쓴다 | 유지 재전송. 안 되면 Steam Input 끄기를 안내한다 | G0-9 |
| DML이 FFI나 debug 노출을 없앤다 | 경로 A가 있으면 A, 없으면 파일 전송과 경로 B. debug가 없으면 캡처 대체 방식 | DML 릴리스 노트 |
| 패치로 호출부가 바뀐다 | 드리프트 감시, 기능별 자기 차단 | drift 이슈 |
| 패치로 자손 클래스가 늘거나 재정의 방식이 바뀌어 훅이 빠진다 | 로드·상태 변경 때 재스캔, G0-14 커버리지, 드리프트 감시의 자손 목록 | drift 이슈, 커버리지 로그 |
| 무효 효과 입력을 PS5는 Off가 아닌 다른 방식으로 처리한다 | PS5 대조 표본으로 확인한 뒤 규칙을 바꾼다 | G0-12 목록 |
| 게임 스레드가 멈춘다 | 비동기만 허용, 리뷰 체크리스트, 프레임 비용 계측 | G0-13, 디버그 계측 |
| 게임이 강제 종료된 뒤 패드에 효과가 남는다 | 다음 실행 시 시작하자마자 Off를 보낸다. 동반 프로그램이 있으면 게임 프로세스 종료를 감지해 Off를 보낸다. 실제로 남는지는 1d에서 잰다 | 1d |
| EAC가 PC에서 켜져 있거나 나중에 켜진다 | 외부 DLL 금지, FFI는 시스템 DLL만, 출력 전용. 켜진 정황이 보이면 공개 전에 Fatshark에 문의한다 | 게임 폴더의 EasyAntiCheat, 실행 시 EAC 오류 |
| 정책이 바뀐다 | 출력 전용·읽기 전용 원칙을 지키고 정책 글을 지켜본다 | 공지 |
| 상표 | 이름에 PlayStation 로고나 상표를 쓰지 않고 "for DualSense" 같은 서술형을 쓴다 | — |

## 10. 첫 주 할 일

1. 개발 PC에 DML·DMF를 설치하고 훈련장 진입을 확인한다.
2. 저장소를 만든다(이름 정정, 라이선스, CI 골격). LuaJIT과 busted를 설치한다.
3. 진단 모드의 G0-1~9, G0-12, G0-14를 구현해 이 PC에서 Steam Input·오버레이 네 조합으로 돌린다.
4. 결과로 경로를 확정하고 명세 v0.3과 ADR 4건을 쓴다.
5. 진단 모드를 외부 테스터에게 배포한다.

일정은 1인 기준 추정이다. 준비 2일, 0단계 1주, 1단계 2~3주, 베타 1~2주, 2단계 3~5주.

## 11. 1단계 구현에서 달라진 것 (2026-12-10)

1단계(경로 C, USB)를 구현하면서 위 계획과 달라진 점이다. 위 본문은 계획 당시 그대로 두고, 달라진 점은 여기에만 적는다.

### 11.1 경로와 범위

- 0단계 결과에 따라 1단계는 경로 C(모드 안에서 FFI로 USB HID에 쓰기)만 구현했다. 경로 A와 B는 만들지 않았다.
- 출력은 1장 1항대로다. 모드가 게임의 `HapticTriggerEffects`를 따로 하나 만들어 그대로 돌리고, 출력 함수의 `InputUtils` 업값을 바꿔 결과를 받는다. 게임이 자체 인스턴스(`Managers.input.haptic_trigger_effects`)를 돌리고 있으면 기능을 켜지 않는다.

### 11.2 훅 (3.2)

| 계획 | 구현 | 이유 |
|---|---|---|
| 같은 프레임 안의 (인스턴스, 사건)은 처음 한 번만 처리 | 같은 객체의 같은 사건이 다른 호출 안에서 다시 불릴 때(super 사슬)만 한 번으로 친다. 가장 안쪽 호출이 기반 메서드가 끝나는 지점에서 처리하고, 바깥 훅은 처리된 것을 보고 넘어간다 | 프레임 기준은 한 프레임에 따로 두 번 일어난 사건 중 하나를 버린다. 가장 안쪽 지점이 원본의 PS5 호출 위치와 같다 |
| 몸체를 재현하는 곳만 `hook`, 나머지는 `hook_safe` | 모두 `hook`. 원본의 인자와 반환값은 바꾸지 않는다 | 중첩을 알려면 호출 전후를 모두 봐야 한다 |
| 스캔은 모드 로드 때와 상태 변경 때 | 기능이 시작할 때와 게임 상태에 들어갈 때마다. `GameplayStateRun`에 들어왔는데도 없는 기준 클래스가 있으면 로그에 남기고 플레이어에게 한 번 알린다 | 무기 클래스 6계열은 첫 임무를 불러오는 중에 정의된다(0단계, `GameplayInitStepExtensions`까지) |
| — | 훅이 한 번 실행될 때마다 약 160바이트짜리 기록을 하나 만든다(JIT를 끈 상태에서 잼). 가장 잦은 호출부가 프레임당 한 번이라 초당 수십 KB다 | 호출 안의 호출과 오류로 끊긴 호출이 서로 섞이지 않게 하는 값이다. 상한은 시험으로 묶었다 |

- 발사 진동 처리기에는 원본 위치(`ActionShoot.fixed_update`)를 적어 두고, 감사 시험(11.6)이 `_shoot`가 그곳에서만 불리는지 확인한다.

### 11.3 출력과 연결 (3.3, 3.4)

- **유지 재전송은 하지 않는다.** 바뀌지 않은 트리거는 다시 쓰지 않는다. 돌고 있는 진동 효과를 다시 쓰면 처음부터 다시 시작될 수 있다.
- **대신 1초마다 입력 보고서를 읽는다.** 패드에 아무것도 보내지 않고도, 가만히 있는 패드와 뽑힌 패드를 구별한다.
- 쓰기는 한 번에 하나만 진행한다. 끝나면 마지막으로 보낸 효과와 달라진 트리거만 보고서 하나에 담는다(그 트리거의 플래그만 켠다). 다시 연결한 뒤에는 양쪽을 모두 쓴다.
- **연결 판정:**
  - 쓰기 하나를 끝내고 3초를 버틴 연결만 "연결됨"으로 알린다.
  - 그런 연결만 "끊김"으로 알리고 곧바로 다시 찾는다.
  - 열렸지만 버티지 못한 패드는 "불안정"으로 한 번만 알린다. 없는 패드처럼 2초부터 두 배씩 10초까지 늦춰 가며 다시 찾는다. 채팅이 연결과 끊김 알림으로 가득 차지 않게 하기 위해서다.
- 쓰기나 읽기가 2초 넘게 끝나지 않으면 핸들을 닫는다.
- 읽기 때문에 끊긴 패드(실패든 2초 초과든)에는 먼저 Off를 보낸다. 쓰기는 아직 받을 수 있어서, 보내지 않으면 마지막 효과가 트리거에 남는다. 쓰기 때문에 끊긴 패드에는 보내지 않는다.
- 닫을 때는 마지막 Off를 보내고 최대 100ms 기다린 뒤, 남은 I/O를 취소하고 20ms를 더 본다. 그래도 끝나지 않은 버퍼는 넘겨받은 표에 남긴다. 넘겨받은 표가 없으면 모듈의 표에 남긴다. 취소 때문에 끝난 마지막 Off는 "dropped"로 기록한다.
- 패드는 SetupAPI로 먼저 찾는다. 거기서 못 찾거나 목록을 못 읽으면 cfgmgr32 목록을 본다. caps를 못 읽으면 DualSense(0x0CE6)만 알려진 길이(입력 64, 출력 48)로 연다. DualSense Edge는 길이를 추측하지 않는다.
- 설정은 PS5 빌드처럼 바뀐 설정마다 그 setter 하나만 부른다. 켜기·끄기 setter가 현재 효과를 곧바로 다시 적용하기 때문이다. 설정과 컨트롤러 레이아웃은 1초마다 다시 읽는다.

### 11.4 시작, 중지, 알림

- **늦게 시작한다.** 모드를 불러올 때가 아니라 첫 `update`에서 시작하고, DMF가 모드를 켜 둔 때만 시작한다. 꺼진 동안에는 훅, 캡처, 패드, 알림 중 어느 것도 시작하지 않는다. DMF는 꺼진 모드에도 `update`와 `on_game_state_changed`를 보내기 때문이다.
- DMF 진입점(update, 상태 변경, 설정 변경, 켜기·끄기)은 모두 보호 래퍼 안에서 돈다. 어디서든 오류가 나면 기능을 끄고 양쪽에 Off를 보내고, 플레이어에게 한 번 알린다. 그 뒤에 다시 켜려면 모드를 다시 불러와야 한다.
- 채팅 알림 규칙은 `core/notices.lua` 한 곳에 모았다. 패드 문제 알림은 한 번만 하고, 증명된 연결이 생기면 다시 알릴 수 있게 된다.
- 채팅 알림 자체가 실패하면(DMF의 echo 오류) 로그에만 남기고 넘어간다. 알림 때문에 기능이 멈추거나 게임 호출이 실패하지 않는다.
- FFI는 있는데 Windows HID 함수를 불러오지 못하면 "FFI 없음"이 아니라 그 사실을 알린다.
- PS5 진동용 사운드 이벤트(`play_ps5_rumble_*`, 듀얼 스텁 권총 템플릿 2개)는 모드가 게임 코드를 돌리는 동안에만 버린다(`shared/sound_guard.lua`). 진단 모드도 같은 모듈을 쓴다.

### 11.5 코드 배치와 배포

- 계획의 `hid/*.lua`는 `shared/hid.lua`, `features.lua`는 `core/trigger_feature.lua`가 됐다.
- `shared/`에는 모드와 진단 모드가 함께 쓰는 모듈을 둔다: class_scan, clock, effects, hid, pad_finder, sound_guard, trigger_capture. `tools/build.ps1`은 각 모드의 Lua 코드가 이름으로 부르는 모듈만 복사한다. `motion_curve`는 2단계용이라 지금은 어느 모드에도 들어가지 않는다.
- 게임 코드에서 옮긴 조건과 식은 계획대로 `core/derived.lua`에 모았다. 처리기마다 원본 위치(`source`)를 적고, MIT 허락 밖이라는 고지를 파일에 둔다.
- 설치(`-Install`)는 `<이름>.new`에 복사한 뒤 옛 폴더를 지우고 이름을 바꾼다. `mod_load_order.txt`는 BOM 없는 UTF-8로 쓴다.

### 11.6 시험 (5장 1단계 1항, 6장, 7장)

| 계획 | 구현 |
|---|---|
| busted, luacov, CI(ubuntu) | 자체 하네스(`tests/support/harness.lua`)와 `tools/run_tests.lua`. 커버리지는 디버그 훅으로 실행된 줄을 기록한다. 따로 설치할 것 없이 LuaJIT 2.1 하나로 돈다. CI는 아직 없다 |
| 인코더 기대값을 Nielk1 C# 코드로 생성(`tools/vectors_gen`) | 0단계 G0-10에서 패드가 입력 보고서로 되돌려 준 바이트와, 문서화된 바이트 배치에서 손으로 유도한 값을 쓴다. C# 교차 실행은 하지 않았다 |
| HID는 장치 시험으로만 | 가짜 Win32(`tests/support/fake_win32.lua`) 위에서 실제 `shared/hid.lua`와 실제 FFI 타입으로 실패 경로까지 시험한다(`tests/hid_test.lua`). 그래서 커버리지 80% 판정에 패드가 필요 없다. 실제 패드 시험은 `--real-pad`로 한다 |
| 매일 CI의 `drift.yml`이 감시 블록 해시를 비교 | `tests/call_site_audit_test.lua`가 소스 미러를 받아 로컬에서 검사한다(아래) |

호출부 감사 시험이 확인하는 것:

- 기준 클래스가 모두 있는지
- 효과 인스턴스를 쓰는 줄마다 PS5에서만 참인 조건 안에 있는지. `if`나 `elseif`의 조건이 `IS_PLAYSTATION`을 그대로 요구해야 한다(부정, 비교, `or`는 안 된다). 함수 맨 위의 `if not IS_PLAYSTATION then return end` 뒤도 인정한다
- 그런 호출이 모두 처리기와 짝지어지고 같은 메서드를 부르는지
- 처리기에 적은 원본 위치가 그대로인지
- 재정의가 부모를 부르는지

1.14.1에서는 호출부 10곳에 문제가 0건이다. 실제 게임 파일에 일부러 넣은 변경 7가지도 모두 잡았다: super 호출 2곳 삭제, 조건 삭제, 메서드 바꿈, 조건이 있는 함수에 조건 밖 호출 추가, `or` 조건, 맨 위 return 삭제.

2026-12-10 결과: 시험 20회 실행(검사 1,703개)이 실제 패드를 포함해 전부 통과했다. `mod/`와 `shared/`의 줄 커버리지는 98.2%이고, 패드 없이는 97.5%다.

### 11.7 아직 하지 않은 것

- `tools/log_analyzer`(디버그 로그 불변식 검사), `drift.yml`, CI.
- 게임 안 시험 전부:
  - 1단계 추가 시험 표의 항목(정지 순서, 훅 커버리지, 봇, 모드 공존, 핫 리로드 10회, 프레임 비용)
  - 관문 1의 PC 3대
- PS5 대조:
  - G0-12에서 나온 무효 조합 2건. 둘 다 석궁 오른쪽이다: 저항 "끔"의 `slope_feedback(3,5,0,0)`과 저항 "약하게"의 `slope_feedback(3,5,1,0)`. 지금은 Off를 쓴다. "약하게"도 PS5에서 Off인지는 [미확인]이다.
  - 주파수 반올림 규칙.
- 마지막 상태 변경 뒤에 정의된 클래스는 다음 상태 변경 때 감싸진다.
- 3초 넘게 버티다 끊기기를 되풀이하는 패드는 그때마다 "연결됨"과 "끊김"을 알린다. 3초 안에 끊기는 패드만 "불안정"으로 한 번 알린다.
- 기능이 실패한 뒤 다시 켜려면 모드를 다시 불러와야 한다.
- 0단계 진단 모드와 함께 켠 경우는 시험하지 않았다. 둘 다 패드에 쓰므로 함께 켜지 않는다.

## 근거

- 게임 소스 1.14.1:
  - [haptic_trigger.lua](https://github.com/Aussiemon/Darktide-Source-Code/blob/53cc427fa92779b64077ca05d04fcd2b0ff092f5/scripts/managers/input/haptic_trigger.lua)
  - [haptic_trigger_effects.lua](https://github.com/Aussiemon/Darktide-Source-Code/blob/53cc427fa92779b64077ca05d04fcd2b0ff092f5/scripts/managers/input/haptic_trigger_effects.lua)
  - [haptic_trigger_settings.lua](https://github.com/Aussiemon/Darktide-Source-Code/blob/53cc427fa92779b64077ca05d04fcd2b0ff092f5/scripts/settings/equipment/haptic_trigger_settings.lua)
  - [haptic_trigger_templates.lua](https://github.com/Aussiemon/Darktide-Source-Code/blob/53cc427fa92779b64077ca05d04fcd2b0ff092f5/scripts/settings/equipment/haptic_trigger_templates.lua)
  - [input_utils.lua](https://github.com/Aussiemon/Darktide-Source-Code/blob/53cc427fa92779b64077ca05d04fcd2b0ff092f5/scripts/managers/input/input_utils.lua)
  - [input_manager.lua](https://github.com/Aussiemon/Darktide-Source-Code/blob/53cc427fa92779b64077ca05d04fcd2b0ff092f5/scripts/managers/input/input_manager.lua)
  - [class.lua](https://github.com/Aussiemon/Darktide-Source-Code/blob/53cc427fa92779b64077ca05d04fcd2b0ff092f5/scripts/foundation/utilities/class.lua)
  - [action_weapon_base.lua](https://github.com/Aussiemon/Darktide-Source-Code/blob/53cc427fa92779b64077ca05d04fcd2b0ff092f5/scripts/extension_systems/weapon/actions/action_weapon_base.lua)
  - [action_shoot.lua](https://github.com/Aussiemon/Darktide-Source-Code/blob/53cc427fa92779b64077ca05d04fcd2b0ff092f5/scripts/extension_systems/weapon/actions/action_shoot.lua)
  - [action_unwield.lua](https://github.com/Aussiemon/Darktide-Source-Code/blob/53cc427fa92779b64077ca05d04fcd2b0ff092f5/scripts/extension_systems/weapon/actions/action_unwield.lua)
  - [chain_weapon_effects.lua](https://github.com/Aussiemon/Darktide-Source-Code/blob/53cc427fa92779b64077ca05d04fcd2b0ff092f5/scripts/extension_systems/visual_loadout/wieldable_slot_scripts/chain_weapon_effects.lua)
  - [ammo_count_effects.lua](https://github.com/Aussiemon/Darktide-Source-Code/blob/53cc427fa92779b64077ca05d04fcd2b0ff092f5/scripts/extension_systems/visual_loadout/wieldable_slot_scripts/ammo_count_effects.lua)
- 모드 기반:
  - [Darktide Mod Loader](https://github.com/Darktide-Mod-Framework/Darktide-Mod-Loader)
  - [Darktide Mod Framework](https://github.com/Darktide-Mod-Framework/Darktide-Mod-Framework)
  - [FFI를 쓰는 공개 모드 예](https://github.com/deluxghost/darktide-mods)
- 트리거와 HID:
  - [Nielk1 TriggerEffectGenerator (MIT)](https://gist.github.com/Nielk1/6d54cc2c00d2201ccb8c2720ad7538db)
  - [Linux hid-playstation](https://raw.githubusercontent.com/torvalds/linux/master/drivers/hid/hid-playstation.c)
  - [Gaijin DagorEngine dsPadHidWin.cpp](https://github.com/GaijinEntertainment/DagorEngine/blob/main/prog/engine/drv/hid_dspad_pc/dsPadHidWin.cpp)
- 정책: [Darktide Modding Policy](https://forums.fatsharkgames.com/t/darktide-modding-policy/75407)

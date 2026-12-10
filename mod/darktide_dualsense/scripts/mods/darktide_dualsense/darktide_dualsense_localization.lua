-- Texts of the options screen and the chat notices. DMF passes each text through string.format,
-- so none of them may contain a percent sign. tests/localization_test.lua checks that, and that
-- every option and every notice the code uses has an English and a Korean text.

return {
	mod_name = {
		en = "Darktide DualSense",
		ko = "Darktide DualSense",
	},
	mod_description = {
		en = "The PS5 version's adaptive triggers for a DualSense on USB. The trigger effects come from the game's own code, unchanged; this mod only delivers them to the controller.",
		ko = "PS5판의 적응형 트리거를 USB로 연결한 DualSense에서 재현합니다. 트리거 효과는 게임에 들어 있는 코드가 그대로 만들고, 모드는 그 결과를 컨트롤러에 전달만 합니다.",
	},
	cmd_description = {
		en = "Darktide DualSense: show the mod's status",
		ko = "Darktide DualSense: 모드 상태 보기",
	},
	cmd_dev_description = {
		en = "Darktide DualSense: investigation tools for the grip haptics work (rec, sum, play, rumble)",
		ko = "Darktide DualSense: 손잡이 햅틱 개발용 조사 도구 (rec, sum, play, rumble)",
	},

	trigger_effects_enabled = {
		en = "Adaptive triggers",
		ko = "적응형 트리거",
	},
	trigger_effects_enabled_description = {
		en = "Trigger resistance and vibration that follow the weapon in your hands.",
		ko = "들고 있는 무기에 맞춘 트리거 저항과 진동을 켭니다.",
	},
	respect_controller_layout = {
		en = "Follow the PS5 layout rule",
		ko = "PS5 조작 방식 규칙 따르기",
	},
	respect_controller_layout_description = {
		en = "The PS5 version turns the effects off for controller layouts that move attacking off the triggers. Untick to keep the effects on with every layout.",
		ko = "PS5판은 공격을 트리거가 아닌 버튼으로 옮긴 조작 방식에서 효과를 끕니다. 체크를 풀면 모든 조작 방식에서 효과를 유지합니다.",
	},
	trigger_strength = {
		en = "Trigger effect strength",
		ko = "트리거 효과 세기",
	},
	trigger_strength_description = {
		en = "For the triggers only; the grip haptics have their own strength above. The same four levels as the PS5 version, which starts at Strong.",
		ko = "트리거에만 적용됩니다. 손잡이 햅틱 세기는 위에 따로 있습니다. PS5판과 같은 네 단계이고, PS5판의 기본값은 강하게입니다.",
	},
	melee_resistance_strength = {
		en = "Melee weapons: resistance",
		ko = "근접 무기 저항",
	},
	melee_resistance_strength_description = {
		en = "How hard the triggers push back while a melee weapon is out.",
		ko = "근접 무기를 들었을 때 트리거가 버티는 힘입니다.",
	},
	ranged_resistance_strength = {
		en = "Ranged weapons: resistance",
		ko = "원거리 무기 저항",
	},
	ranged_resistance_strength_description = {
		en = "How hard the triggers push back while a ranged weapon is out.",
		ko = "원거리 무기를 들었을 때 트리거가 버티는 힘입니다.",
	},
	melee_vibration_strength = {
		en = "Melee weapons: vibration",
		ko = "근접 무기 진동",
	},
	melee_vibration_strength_description = {
		en = "Trigger vibration of a revving chain weapon.",
		ko = "체인 무기를 가동할 때의 트리거 진동입니다.",
	},
	ranged_vibration_strength = {
		en = "Ranged weapons: vibration",
		ko = "원거리 무기 진동",
	},
	ranged_vibration_strength_description = {
		en = "Trigger vibration while firing.",
		ko = "사격할 때의 트리거 진동입니다.",
	},
	strength_off = {
		en = "Off",
		ko = "끔",
	},
	strength_subtle = {
		en = "Subtle",
		ko = "약하게",
	},
	strength_strong = {
		en = "Strong",
		ko = "강하게",
	},
	strength_full = {
		en = "Full",
		ko = "최대",
	},
	grip_haptics_enabled = {
		en = "Grip haptics (experimental)",
		ko = "손잡이 햅틱 (실험)",
	},
	grip_haptics_enabled_description = {
		en = "Sends the game's own controller vibration to the DualSense grips. The game normally sends it to the first four-channel audio device, which may be your speakers. Needs the pad's audio set to four channels. Untick to give the vibration back to the game.",
		ko = "게임 자체의 컨트롤러 진동을 DualSense 손잡이로 보냅니다. 게임은 원래 첫 번째 4채널 오디오 장치로 보내는데, 그 장치가 스피커일 수 있습니다. 패드 오디오가 4채널로 설정되어 있어야 합니다. 체크를 풀면 진동을 게임에 돌려줍니다.",
	},
	grip_haptics_strength = {
		en = "Grip haptics strength",
		ko = "손잡이 햅틱 세기",
	},
	grip_haptics_strength_description = {
		en = "Strong is the game's own level. The game's vibration strength slider still applies on top of this.",
		ko = "강하게가 게임 본래의 세기입니다. 게임 설정의 진동 세기 슬라이더도 여기에 함께 적용됩니다.",
	},
	debug_log = {
		en = "Log effect changes",
		ko = "효과 변경 기록",
	},
	debug_log_description = {
		en = "Writes every trigger effect change to the console log as DTDS lines. For troubleshooting only.",
		ko = "트리거 효과가 바뀔 때마다 콘솔 로그에 DTDS 줄로 남깁니다. 문제를 찾을 때만 켜세요.",
	},

	msg_connected = {
		en = "DualSense connected by USB. Adaptive triggers are on.",
		ko = "DualSense가 USB로 연결되었습니다. 적응형 트리거를 사용합니다.",
	},
	msg_lost = {
		en = "DualSense disconnected. Adaptive triggers come back when it is plugged in again.",
		ko = "DualSense 연결이 끊겼습니다. 다시 꽂으면 적응형 트리거가 돌아옵니다.",
	},
	msg_missing_absent = {
		en = "No DualSense on USB. Adaptive triggers start when one is plugged in.",
		ko = "USB로 연결된 DualSense가 없습니다. 연결하면 적응형 트리거가 시작됩니다.",
	},
	msg_missing_bluetooth = {
		en = "The DualSense is on Bluetooth. Adaptive triggers need a USB cable.",
		ko = "DualSense가 블루투스로 연결되어 있습니다. 적응형 트리거는 USB 케이블 연결에서만 동작합니다.",
	},
	msg_missing_open = {
		en = "A DualSense was found but could not be opened. Close other programs that control it, or plug it in again.",
		ko = "DualSense를 찾았지만 열 수 없습니다. 컨트롤러를 제어하는 다른 프로그램을 닫거나 다시 꽂아 보세요.",
	},
	msg_missing_unstable = {
		en = "A DualSense was found, but its USB connection keeps dropping or it does not take commands. Check the cable and close other programs that control it. The mod keeps trying.",
		ko = "DualSense를 찾았지만 USB 연결이 계속 끊기거나 명령을 받지 않습니다. 케이블을 확인하고 컨트롤러를 제어하는 다른 프로그램을 닫아 보세요. 모드는 계속 다시 시도합니다.",
	},
	msg_missing_error = {
		en = "Looking for the DualSense failed. See the DTDS lines in the console log.",
		ko = "DualSense를 찾는 중 오류가 났습니다. 콘솔 로그의 DTDS 줄을 확인하세요.",
	},
	msg_hooks_missing = {
		en = "Some adaptive trigger effects may be missing: this game version no longer has part of the code the mod attaches to. Look for a mod update. The /dualsense command shows the details.",
		ko = "일부 적응형 트리거 효과가 빠질 수 있습니다. 이 게임 버전에는 모드가 연결하는 코드 일부가 없습니다. 모드 업데이트를 확인하세요. 자세한 내용은 /dualsense 명령으로 볼 수 있습니다.",
	},
	msg_unavailable_ffi = {
		en = "Adaptive triggers are off: the mod loader gives mods no way to reach the controller (no FFI). Update the Darktide Mod Loader.",
		ko = "적응형 트리거를 쓸 수 없습니다. 모드 로더가 컨트롤러 접근 기능(FFI)을 제공하지 않습니다. Darktide Mod Loader를 최신으로 바꿔 주세요.",
	},
	msg_unavailable_hid = {
		en = "Adaptive triggers are off: the Windows controller functions the mod needs did not load. See the DTDS lines in the console log.",
		ko = "적응형 트리거를 쓸 수 없습니다. 모드에 필요한 Windows 컨트롤러 기능을 불러오지 못했습니다. 콘솔 로그의 DTDS 줄을 확인하세요.",
	},
	msg_unavailable_native = {
		en = "The game is running its own trigger effects, so Darktide DualSense stays off.",
		ko = "게임이 자체 트리거 효과를 실행하고 있어 Darktide DualSense는 꺼진 채로 둡니다.",
	},
	msg_unavailable_game = {
		en = "Adaptive triggers are off: this game version no longer has the trigger code this mod runs. Look for a mod update.",
		ko = "적응형 트리거를 쓸 수 없습니다. 이 게임 버전에는 모드가 실행하는 트리거 코드가 없습니다. 모드 업데이트를 확인하세요.",
	},
	msg_unavailable_capture = {
		en = "Adaptive triggers are off: the mod could not attach to the game's trigger code. Look for a mod update.",
		ko = "적응형 트리거를 쓸 수 없습니다. 게임의 트리거 코드에 연결하지 못했습니다. 모드 업데이트를 확인하세요.",
	},
	msg_failed = {
		en = "Adaptive triggers stopped after an error and both triggers were reset. See the DTDS lines in the console log.",
		ko = "오류가 나서 적응형 트리거를 멈추고 두 트리거를 초기화했습니다. 콘솔 로그의 DTDS 줄을 확인하세요.",
	},
	msg_load_failed = {
		en = "Darktide DualSense could not load its files. Install the mod again.",
		ko = "Darktide DualSense 파일을 불러오지 못했습니다. 모드를 다시 설치하세요.",
	},
}

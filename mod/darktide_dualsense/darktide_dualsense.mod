return {
	run = function ()
		assert(rawget(_G, "new_mod"), "darktide_dualsense needs the Darktide Mod Framework (load it before this mod).")

		new_mod("darktide_dualsense", {
			mod_script = "darktide_dualsense/scripts/mods/darktide_dualsense/darktide_dualsense",
			mod_data = "darktide_dualsense/scripts/mods/darktide_dualsense/darktide_dualsense_data",
			mod_localization = "darktide_dualsense/scripts/mods/darktide_dualsense/darktide_dualsense_localization",
		})
	end,
	packages = {},
}

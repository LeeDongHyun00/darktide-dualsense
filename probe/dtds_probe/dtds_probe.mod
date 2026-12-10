return {
	run = function ()
		assert(rawget(_G, "new_mod"), "dtds_probe needs the Darktide Mod Framework (load it before this mod).")

		new_mod("dtds_probe", {
			mod_script = "dtds_probe/scripts/mods/dtds_probe/dtds_probe",
			mod_data = "dtds_probe/scripts/mods/dtds_probe/dtds_probe_data",
			mod_localization = "dtds_probe/scripts/mods/dtds_probe/dtds_probe_localization",
		})
	end,
	packages = {},
}

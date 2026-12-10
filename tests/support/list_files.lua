-- Lists the files under a folder and its subfolders: sorted paths with forward slashes, filtered
-- by an optional Lua pattern. Used by tools/run_tests.lua and by tests that read a source mirror.
--
-- Returns a function: paths = list_files(folder, pattern)

local IS_WINDOWS = package.config:sub(1, 1) == "\\"

return function (folder, pattern)
	local command = IS_WINDOWS and ('dir /b /s /a-d "' .. folder:gsub("/", "\\") .. '" 2>nul')
		or ('find "' .. folder .. '" -type f 2>/dev/null')
	local pipe = assert(io.popen(command))
	local files = {}

	for line in pipe:lines() do
		local path = line:gsub("\\", "/")

		if not pattern or path:find(pattern) then
			files[#files + 1] = path
		end
	end

	pipe:close()
	table.sort(files)

	return files
end

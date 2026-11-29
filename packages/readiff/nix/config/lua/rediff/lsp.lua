local M = {}
local fetching = {}
local spinner = { "|", "/", "-", "\\" }
local frame = 1
local animating = false

local function tick()
	-- A server may exit without sending the final progress notification.
	for id in pairs(fetching) do
		local client = vim.lsp.get_client_by_id(id)
		if not client or client:is_stopped() then
			fetching[id] = nil
		end
	end
	animating = next(fetching) ~= nil
	vim.cmd.redrawstatus()
	if animating then
		frame = frame % #spinner + 1
		vim.defer_fn(tick, 120)
	end
end

-- In a large repository, one language server can use several gigabytes, and
-- every readiff instance starts its own. On a host without swap, running out
-- of memory stalls the whole machine for hours before the kernel OOM killer
-- acts. One memory-capped slice for all of this user's readiff language
-- servers makes the kernel kill a server instead.
local language_server_slice = "rediff-lsp.slice"

local function cap_language_server_memory()
	local has_systemd_tools = vim.fn.executable("systemctl") == 1 and vim.fn.executable("systemd-run") == 1
	if vim.fn.has("linux") == 0 or not has_systemd_tools then
		return
	end

	local set_limit = { "systemctl", "--user", "set-property", "--runtime", language_server_slice, "MemoryMax=50%" }
	if vim.system(set_limit):wait().code ~= 0 then
		return
	end

	-- Every server starts here, including those whose cmd is a function.
	local start = vim.lsp.rpc.start
	vim.lsp.rpc.start = function(cmd, dispatchers, extra_spawn_params)
		local scoped_cmd = {
			"systemd-run",
			"--user",
			"--scope",
			"--quiet",
			"--collect",
			"--slice=" .. language_server_slice,
			"--",
		}
		return start(vim.list_extend(scoped_cmd, cmd), dispatchers, extra_spawn_params)
	end
end

function M.statusline()
	return next(fetching) and (" · " .. spinner[frame] .. " Fetching flake inputs ") or ""
end

function M.setup()
	vim.api.nvim_create_autocmd("LspProgress", {
		callback = function(event)
			local data = event.data
			if data.params.token ~= "nil/flakeArchiveProgress" then
				return
			end
			if data.params.value.kind == "begin" then
				fetching[data.client_id] = true
			elseif data.params.value.kind == "end" then
				fetching[data.client_id] = nil
			end
			if not animating and next(fetching) then
				tick()
			else
				vim.cmd.redrawstatus()
			end
		end,
	})
	vim.lsp.config("nil_ls", { settings = { ["nil"] = { nix = { flake = { autoArchive = true } } } } })
	vim.lsp.config("lua_ls", { settings = { Lua = { workspace = { checkThirdParty = false } } } })
	vim.lsp.config("gopls", {
		-- gopls negotiates token support during initialization.
		init_options = { semanticTokens = true },
		settings = { gopls = { semanticTokens = true } },
	})
	cap_language_server_memory()
	vim.lsp.enable({ "lua_ls", "nil_ls", "pyright", "ts_ls", "gopls", "rust_analyzer" })
end

return M

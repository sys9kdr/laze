--- `:Laze` command wiring: requiring registers nothing, `setup(api)` registers. Surface: docs/extras.md.

local M = {}

local SUBCOMMANDS = { "update", "clean", "health", "reload" }

---@param candidates string[]
---@param arglead string
---@return string[]
local function filter_prefix(candidates, arglead)
	return vim.tbl_filter(function(s)
		return s:sub(1, #arglead) == arglead
	end, candidates)
end

---@param arglead string
---@return string[]
local function plugin_ids(arglead)
	local compiled = require("laze").get_compiled()
	local ids = {}
	for id in pairs(compiled and compiled.registry or {}) do
		if id:sub(1, #arglead) == arglead then
			ids[#ids + 1] = id
		end
	end
	table.sort(ids)
	return ids
end

-- Command modifiers that may precede `:Laze` on the typed line; completion
-- receives the whole line, so they must not shift the subcommand position.
local MODIFIERS = {
	silent = true,
	["silent!"] = true,
	noautocmd = true,
	vertical = true,
	vert = true,
	horizontal = true,
	tab = true,
	botright = true,
	topleft = true,
	aboveleft = true,
	belowright = true,
	keepalt = true,
	keepjumps = true,
	keepmarks = true,
	keeppatterns = true,
	lockmarks = true,
	noswapfile = true,
	sandbox = true,
	confirm = true,
	hide = true,
}

local function complete(arglead, cmdline, _)
	local args = vim.split(cmdline, "%s+", { trimempty = true })
	while args[1] and MODIFIERS[args[1]] do
		table.remove(args, 1)
	end
	local trailing = cmdline:match("%s$") ~= nil
	-- Still on the subcommand: "Laze <here>", "Laze <here>x", or "Laze ".
	if #args < 2 or (not trailing and #args == 2) then
		return filter_prefix(SUBCOMMANDS, arglead)
	end
	-- `:Laze reload <name>`: the explicit per-plugin retry.
	if args[2] == "reload" and (#args == 2 or (#args == 3 and not trailing)) then
		return plugin_ids(arglead)
	end
	return {}
end

---@param api { update: fun(), clean: fun(bang?: boolean), health: fun(), reload: fun(name?: string) }
function M.setup(api)
	vim.api.nvim_create_user_command("Laze", function(cmd)
		local sub = cmd.fargs[1]
		local bang = cmd.bang
		-- Vim only recognizes a bang attached to the command name, so the documented and typed form
		-- (`:Laze clean!`) arrives as a trailing bang on the subcommand; map it back.
		if sub ~= nil and sub:sub(-1) == "!" then
			sub = sub:sub(1, -2)
			bang = true
		end
		if sub == "update" then
			api.update()
		elseif sub == "clean" then
			api.clean(bang)
		elseif sub == "health" then
			api.health()
		elseif sub == "reload" then
			-- Optional plugin name: force that one plugin's load; without it, rebuild the plan.
			api.reload(cmd.fargs[2])
		else
			vim.notify("laze: unknown subcommand (expected one of: update clean health reload)", vim.log.levels.WARN)
		end
	end, {
		nargs = "+",
		bang = true,
		complete = complete,
		desc = "laze: maintenance (update/clean/health/reload)",
	})
end

return M

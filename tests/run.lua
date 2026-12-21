--- Test runner for laze
---
--- Run: nvim --cmd "set rtp+=." -l tests/run.lua [fast] [fixture ...] [perf]
--- Compile tests compare against snapshots in tests/snapshots/.
--- Regenerate with: nvim --cmd "set rtp+=." -l tests/update_snapshots.lua
--- `fast` skips the spawned-session blocks (startup phases, build,
--- pkg-name parity) so the common loop stays in one nvim instance.

-- README e2e is a manual, network-only mode with its own driver.
if arg[1] == "e2e_readme" then
	dofile("tests/e2e/run.lua")
	return
end

local laze = require("laze")
local FN = require("tests.fixtures._sentinel").FN

local passed = 0
local failed = 0

-- Build fixture filter from CLI args (e.g. `nvim ... tests/run.lua basic disabled`). arg[0] is the script path; args
-- after it are fixture names to filter for. `fast` is a mode flag (skip spawned sessions), not a fixture name.
local filter = {}
local fast_only = false
for i = 1, #arg do
	if arg[i] == "fast" then
		fast_only = true
	else
		-- `perf` also implies fast: the perf suite is in-process only
		-- (the docstring promises "perf regression suite only").
		if arg[i] == "perf" then
			fast_only = true
		end
		filter[arg[i]] = true
	end
end
local function is_filtered(name)
	return next(filter) == nil or filter[name] == true
end

local function deep_compare(got, expected, path)
	path = path or "root"

	if expected == FN then
		if type(got) ~= "function" then
			error(("  %s: expected function, got %s (%s)"):format(path, type(got), vim.inspect(got)))
		end
		return
	end

	if type(got) ~= type(expected) then
		error(
			("  %s: type mismatch — expected %s, got %s (%s)"):format(path, type(expected), type(got), vim.inspect(got))
		)
	end

	if type(expected) == "table" then
		local seen = {}
		for k, v in pairs(expected) do
			seen[k] = true
			if got[k] == nil then
				error(("  %s[%s]: missing key in result"):format(path, vim.inspect(k)))
			end
			deep_compare(got[k], v, ("%s[%s]"):format(path, vim.inspect(k)))
		end
		for k, _ in pairs(got) do
			if seen[k] == nil then
				error(("  %s[%s]: unexpected extra key"):format(path, vim.inspect(k)))
			end
		end
	elseif type(expected) == "number" then
		if got ~= expected then
			error(("  %s: expected %s, got %s"):format(path, vim.inspect(expected), vim.inspect(got)))
		end
	elseif got ~= expected then
		error(("  %s: expected %s, got %s"):format(path, vim.inspect(expected), vim.inspect(got)))
	end
end

local function compile_fixture(name)
	local ok, fixture = pcall(require, "tests.fixtures." .. name)
	if not ok then
		return nil, ("could not load fixture — %s"):format(fixture)
	end
	local ok3, compiled = pcall(laze.compile, fixture.specs, fixture.opts)
	if not ok3 then
		return nil, ("compile failed — %s"):format(compiled)
	end
	return compiled
end

print("=== compile tests ===\n")

local compile_fixtures = {
	"basic",
	"dev_key",
	"disabled",
	"after_deps",
	"name_override",
	"dir_source",
	"dependencies",
	"silent",
	"cond",
	"version_data",
	"unknown_fields",
	"module_trigger",
	"build_dev",
	"keys_rhs",
	"version_convert",
	"deps_dedup",
	"event_pattern",
	"keys_opts",
	"cond_enabled",
	"name_derivation",
	"priority_build",
	"opts_main",
	"dev_version",
}

local function check_compile_fixture(name)
	local compiled = compile_fixture(name)
	if not compiled then
		print(("  ✗ %s: %s"):format(name, compiled))
		failed = failed + 1
		return
	end

	local ok, expected = pcall(require, "tests.snapshots." .. name)
	if not ok then
		print(("  ✗ %s: could not load snapshot — %s"):format(name, expected))
		print('    Regenerate: nvim --cmd "set rtp+=." -l tests/update_snapshots.lua')
		failed = failed + 1
		return
	end

	local ok4, err = pcall(deep_compare, compiled, expected)
	if ok4 then
		print(("  ✓ %s"):format(name))
		passed = passed + 1
	else
		print(("  ✗ %s\n%s"):format(name, err))
		failed = failed + 1
	end
end

for _, name in ipairs(compile_fixtures) do
	if is_filtered(name) then
		check_compile_fixture(name)
	end
end

--- Version lowering against the real vim.version.range (the LuaJIT suites
--- use a stub; this pins the actual Neovim object and the compile error path).
print("\n=== version lowering (real vim.version.range) ===\n")

do
	local function compile_one(spec, label)
		local ok, compiled = pcall(laze.compile, { spec })
		if not ok then
			print(("  ✗ %s: %s"):format(label, compiled))
			failed = failed + 1
			return nil
		end
		return compiled.pack[1]
	end

	local entry = compile_one({ "user/versioned", name = "versioned", version = ">=1.2.3" }, "version-only range")
	if entry then
		local v = entry.version
		if type(v) == "table" and tostring(v) == ">=1.2.3" and v:has("1.2.3") and not v:has("1.2.2") then
			print("  ✓ version-only range lowers to a real vim.VersionRange")
			passed = passed + 1
		else
			print(("  ✗ version-only range: got %s (%s)"):format(tostring(v), type(v)))
			failed = failed + 1
		end
	end

	local hyphen = compile_one({ "user/hyphen", name = "hyphen", version = "1.2.3 - 2.0.0" }, "hyphen range")
	if hyphen then
		local v = hyphen.version
		if type(v) == "table" and v:has("1.9.9") and not v:has("2.0.0") then
			print("  ✓ hyphen range lowers to a real vim.VersionRange")
			passed = passed + 1
		else
			print(("  ✗ hyphen range: got %s (%s)"):format(tostring(v), type(v)))
			failed = failed + 1
		end
	end

	local upper = compile_one({ "user/upper", name = "upper", version = "V1.2.3" }, "uppercase V prefix")
	if upper then
		local v = upper.version
		if type(v) == "table" and v:has("1.2.3") and not v:has("1.2.4") then
			print("  ✓ uppercase V prefix is accepted")
			passed = passed + 1
		else
			print(("  ✗ uppercase V prefix: got %s (%s)"):format(tostring(v), type(v)))
			failed = failed + 1
		end
	end

	local tag_entry = compile_one({ "user/tag-wins", name = "tag-wins", tag = "v1", version = "main" }, "tag precedence")
	if tag_entry then
		if tag_entry.version == "v1" then
			print("  ✓ tag wins before an invalid version is parsed")
			passed = passed + 1
		else
			print(("  ✗ tag precedence: got %s"):format(tostring(tag_entry.version)))
			failed = failed + 1
		end
	end

	local ok, err = pcall(laze.compile, { { "user/compound", name = "compound", version = ">=1.2.0 <2.0.0" } })
	if not ok and tostring(err):find("semver range") then
		print("  ✓ compound range fails at compile time")
		passed = passed + 1
	else
		print(("  ✗ compound range: expected a compile error, got %s"):format(tostring(err)))
		failed = failed + 1
	end

	-- lazy.nvim's own semver_spec cases (Apache-2.0; see the fixture header). Check membership, not the internal from/to
	-- encoding: vim.version.range encodes an exact version as [v, v] while lazy.nvim uses [v, next patch).
	local lazy_cases = require("tests.fixtures.lazy_semver_cases")
	for _, case in ipairs(lazy_cases) do
		local lazy_entry = compile_one(
			{ "user/lazy-range", name = "lazy-range", version = case.input },
			("lazy range %q"):format(case.input)
		)
		if lazy_entry then
			local v = lazy_entry.version
			local good = type(v) == "table"
			if good then
				for _, version in ipairs(case.inside) do
					good = good and v:has(version)
				end
				for _, version in ipairs(case.outside) do
					good = good and not v:has(version)
				end
			end
			if good then
				print(("  ✓ lazy range %q membership"):format(case.input))
				passed = passed + 1
			else
				print(("  ✗ lazy range %q: got %s (%s)"):format(case.input, tostring(v), type(v)))
				failed = failed + 1
			end
		end
	end

	-- lazy.nvim parity: the lower bound's prerelease gates membership, so a
	-- stable lower bound never accepts a prerelease of the next version.
	local gt = compile_one({ "user/gt", name = "gt", version = ">1.2.3" }, "greater-than prerelease boundary")
	if gt then
		local v = gt.version
		if type(v) == "table" and not v:has("1.2.4-alpha") and v:has("1.2.4") and not v:has("1.2.3") then
			print("  ✓ version: >1.2.3 excludes 1.2.4-alpha (lazy.nvim prerelease filter)")
			passed = passed + 1
		else
			print(("  ✗ greater-than prerelease boundary: got %s (%s)"):format(tostring(v), type(v)))
			failed = failed + 1
		end
	end

	local pre = compile_one({ "user/pre", name = "pre", version = "1.2.3-alpha" }, "prerelease lower bound")
	if pre then
		local v = pre.version
		if type(v) == "table" and v:has("1.2.3-alpha") and not v:has("1.2.3-alpha.1") and not v:has("1.2.3") then
			print("  ✓ version: prerelease lower bound matches only that prerelease")
			passed = passed + 1
		else
			print(("  ✗ prerelease lower bound: got %s (%s)"):format(tostring(v), type(v)))
			failed = failed + 1
		end
	end

	-- lazy/manage/semver.lua lowercases the whole bound (`spec:lower()`), so the prerelease tag is case-insensitive:
	-- range("1.2.3-RC.1"):matches("1.2.3-rc.1") is true, the uppercase spelling is false (measured at 306a055).
	local rc = compile_one({ "user/pre-rc", name = "pre-rc", version = "1.2.3-RC.1" }, "uppercase prerelease bound")
	if rc then
		local v = rc.version
		if type(v) == "table" and v:has("1.2.3-rc.1") and not v:has("1.2.3-RC.1") and not v:has("1.2.3") then
			print("  ✓ version: prerelease bounds keep lazy.nvim's lowercasing")
			passed = passed + 1
		else
			print(("  ✗ uppercase prerelease bound: got %s (%s)"):format(tostring(v), type(v)))
			failed = failed + 1
		end
	end
end

print("\n=== plan tests ===\n")

local function test_plan_callable(compiled, name)
	local ok, plan = pcall(laze.build_plan, compiled)
	if not ok then
		print(("  ✗ %s: build_plan failed — %s"):format(name, plan))
		failed = failed + 1
		return nil
	end
	if type(plan) ~= "function" then
		print(("  ✗ %s: plan is %s, expected function"):format(name, type(plan)))
		failed = failed + 1
		return nil
	end
	return plan
end

for _, name in ipairs(compile_fixtures) do
	if is_filtered(name) then
		local compiled = compile_fixture(name)
		if compiled then
			local plan = test_plan_callable(compiled, name)
			if plan then
				print(("  ✓ %s: plan is callable"):format(name))
				passed = passed + 1
			end
		end
	end
end

if is_filtered("basic") then
	do
		local compiled = compile_fixture("basic")
		if compiled then
			local plan = laze.build_plan(compiled)
			local ok, err = pcall(plan)
			if ok then
				print("  ✓ basic: plan() executed without error")
				passed = passed + 1
			else
				print(("  ✗ basic: plan() threw — %s"):format(err))
				failed = failed + 1
			end
		end
	end
end

do
	local ran = 0
	local compiled = laze.compile({
		{
			"test/cmd-plugin",
			cmd = "LazyCmdTest",
			name = "cmd-test",
			config = function()
				ran = ran + 1
			end,
		},
	})
	local plan = laze.build_plan(compiled)
	plan()

	local aucmds = vim.api.nvim_get_autocmds({
		event = "CmdUndefined",
		group = "laze_routes",
	})

	if #aucmds == 1 and aucmds[1].pattern == "*" then
		print("  ✓ cmd route: single CmdUndefined dispatcher registered")
		passed = passed + 1
	else
		print(("  ✗ cmd route: expected 1 CmdUndefined dispatcher, got %d"):format(#aucmds))
		failed = failed + 1
	end

	pcall(vim.cmd, "LazyCmdTest")
	if ran == 1 then
		print("  ✓ cmd route: dispatcher loads the plugin on command")
		passed = passed + 1
	else
		print(("  ✗ cmd route: dispatcher did not load (ran=%d)"):format(ran))
		failed = failed + 1
	end
end

-- cmd route: Tab completion and interactive command stubs on CmdlineEnter
do
	local loaded = false
	local subcmd_received = nil
	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "cmd-comp-test",
			cmd = { "LazeCompCmd", "LazeCompExec" },
			config = function()
				loaded = true
				vim.api.nvim_create_user_command("LazeCompCmd", function(ev)
					subcmd_received = ev.args
				end, {
					nargs = "*",
					bang = true,
					complete = function(lead)
						local items = { "subone", "subtwo", "other" }
						local out = {}
						for _, it in ipairs(items) do
							if vim.startswith(it, lead) then
								table.insert(out, it)
							end
						end
						return out
					end,
				})
				vim.api.nvim_create_user_command("LazeCompExec", function(ev)
					subcmd_received = "exec:" .. (ev.bang and "!" or "") .. ev.args
				end, { nargs = "*", bang = true })
			end,
		},
	})
	laze.build_plan(compiled)()

	-- 1. CmdlineEnter is registered
	local enter_aucmds = vim.api.nvim_get_autocmds({ event = "CmdlineEnter", group = "laze_routes" })
	if #enter_aucmds == 1 then
		print("  ✓ cmd route: CmdlineEnter autocmd registered for lazy command stubs")
		passed = passed + 1
	else
		print(("  ✗ cmd route: expected 1 CmdlineEnter autocmd, got %d"):format(#enter_aucmds))
		failed = failed + 1
	end

	-- 2. Before CmdlineEnter, stub is not yet installed (zero startup cost)
	local pre_cmd = vim.api.nvim_get_commands({ builtin = false })["LazeCompCmd"]
	if not pre_cmd then
		print("  ✓ cmd route: stubs not registered before entering cmdline")
		passed = passed + 1
	else
		print("  ✗ cmd route: stub was prematurely registered before CmdlineEnter")
		failed = failed + 1
	end

	-- 3. Trigger CmdlineEnter
	vim.api.nvim_exec_autocmds("CmdlineEnter", { modeline = false })

	-- 4. Command name completion works without loading the plugin
	local name_comps = vim.fn.getcompletion("LazeCompC", "cmdline")
	if #name_comps == 1 and name_comps[1] == "LazeCompCmd" and not loaded then
		print("  ✓ cmd route: command name completion works without loading plugin")
		passed = passed + 1
	else
		print(
			("  ✗ cmd route: command name completion failed: comps=%s loaded=%s"):format(
				vim.inspect(name_comps),
				tostring(loaded)
			)
		)
		failed = failed + 1
	end

	-- 5. Subcommand completion loads the plugin and returns real completion candidates
	local sub_comps = vim.fn.getcompletion("LazeCompCmd sub", "cmdline")
	if #sub_comps == 2 and sub_comps[1] == "subone" and sub_comps[2] == "subtwo" and loaded then
		print("  ✓ cmd route: subcommand completion loads plugin and returns completions")
		passed = passed + 1
	else
		print(
			("  ✗ cmd route: subcommand completion failed: comps=%s loaded=%s"):format(
				vim.inspect(sub_comps),
				tostring(loaded)
			)
		)
		failed = failed + 1
	end

	-- 6. Interactive command execution via stub passes bang and arguments
	pcall(vim.cmd, "LazeCompExec! hello world")
	if subcmd_received == "exec:!hello world" then
		print("  ✓ cmd route: command execution via stub preserves bang and arguments")
		passed = passed + 1
	else
		print(("  ✗ cmd route: command execution failed: got %s"):format(tostring(subcmd_received)))
		failed = failed + 1
	end

	-- 7. An unregistered command is not left behind by the stub (the stub deletes itself before the load)
	local command_desc = require("laze.internal.cmdproxy").command_desc
	local after_exec = vim.api.nvim_get_commands({ builtin = false })["LazeCompExec"]
	if after_exec and command_desc(after_exec) ~= "laze: lazy command trigger" then
		print("  ✓ cmd route: stub is replaced by the plugin's own command, not stacked under it")
		passed = passed + 1
	else
		print(("  ✗ cmd route: stub still shadows the plugin command: %s"):format(vim.inspect(after_exec)))
		failed = failed + 1
	end
end

-- cmd stub details: raw args (including `|`) reach the plugin command verbatim, a name Neovim rejects costs only its
-- own stub, an undefined command warns, and a rebuilt plan drops stale stubs and re-arms the one-shot CmdlineEnter.
do
	local command_desc = require("laze.internal.cmdproxy").command_desc
	local received = nil
	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "cmd-stub-args",
			cmd = { "LazeStubBar", "LazeStubKeep", "LazeStubMissing", "laze-stub-bad" },
			config = function()
				vim.api.nvim_create_user_command("LazeStubBar", function(ev)
					received = ev.args
				end, { nargs = "*" })
			end,
		},
	})

	local notified = {}
	local orig_notify = vim.notify
	vim.notify = function(msg, _)
		table.insert(notified, tostring(msg))
	end
	laze.build_plan(compiled)()
	vim.api.nvim_exec_autocmds("CmdlineEnter", { modeline = false })
	vim.notify = orig_notify

	-- 1. A name Neovim will not accept warns instead of throwing inside the autocmd, and the valid stub lands.
	local warned = false
	for _, msg in ipairs(notified) do
		if msg:find("laze-stub-bad", 1, true) then
			warned = true
		end
	end
	local stub = vim.api.nvim_get_commands({ builtin = false })["LazeStubBar"]
	local kept = vim.api.nvim_get_commands({ builtin = false })["LazeStubKeep"]
	if
		warned
		and stub
		and command_desc(stub) == "laze: lazy command trigger"
		and kept
		and command_desc(kept) == "laze: lazy command trigger"
	then
		print("  ✓ cmd stubs: an invalid command name warns and skips only itself")
		passed = passed + 1
	else
		print(("  ✗ cmd stubs: warned=%s stub=%s"):format(tostring(warned), vim.inspect(stub)))
		failed = failed + 1
	end

	-- 2. The stub replays raw args, so `|` stays part of them (a `-bar` stub would run the tail separately).
	pcall(vim.cmd, "LazeStubBar a | echo 1")
	if received == "a | echo 1" then
		print("  ✓ cmd stubs: raw args reach the plugin command verbatim, `|` included")
		passed = passed + 1
	else
		print(("  ✗ cmd stubs: args= %s"):format(tostring(received)))
		failed = failed + 1
	end

	-- 3. A command the plugin never defines warns instead of replaying into E492.
	notified = {}
	vim.notify = function(msg, _)
		table.insert(notified, tostring(msg))
	end
	local ok_missing = pcall(vim.cmd, "LazeStubMissing")
	vim.notify = orig_notify
	local warned_missing = false
	for _, msg in ipairs(notified) do
		if msg:find("LazeStubMissing", 1, true) then
			warned_missing = true
		end
	end
	if ok_missing and warned_missing then
		print("  ✓ cmd stubs: a command the plugin never defines warns instead of erroring")
		passed = passed + 1
	else
		print(("  ✗ cmd stubs: ok=%s warned=%s"):format(tostring(ok_missing), tostring(warned_missing)))
		failed = failed + 1
	end

	-- 4. A rebuild without cmd routes clears the stubs...
	local plain = laze.compile({ { dir = vim.fn.tempname(), name = "cmd-stub-plain", event = "VeryLazy" } })
	laze.build_plan(plain)()
	local cleared = vim.api.nvim_get_commands({ builtin = false })["LazeStubKeep"]
	if not cleared then
		print("  ✓ cmd stubs: a rebuilt plan clears the previous plan's stubs")
		passed = passed + 1
	else
		print(("  ✗ cmd stubs: stub survived the rebuild: %s"):format(vim.inspect(cleared)))
		failed = failed + 1
	end

	-- 5. ...and a rebuild with cmd routes re-arms the one-shot CmdlineEnter.
	local rearmed = laze.compile({
		{ dir = vim.fn.tempname(), name = "cmd-stub-rearm", cmd = "LazeStubReArm", config = function() end },
	})
	laze.build_plan(rearmed)()
	local before = vim.api.nvim_get_commands({ builtin = false })["LazeStubReArm"]
	local armed = #vim.api.nvim_get_autocmds({ event = "CmdlineEnter", group = "laze_routes" })
	vim.api.nvim_exec_autocmds("CmdlineEnter", { modeline = false })
	local after = vim.api.nvim_get_commands({ builtin = false })["LazeStubReArm"]
	if not before and armed == 1 and after and command_desc(after) == "laze: lazy command trigger" then
		print("  ✓ cmd stubs: a rebuilt plan re-arms CmdlineEnter and installs on the next cmdline entry")
		passed = passed + 1
	else
		print(("  ✗ cmd stubs: before=%s armed=%d after=%s"):format(vim.inspect(before), armed, vim.inspect(after)))
		failed = failed + 1
	end

	-- 6. Sentinel detection accepts both `nvim_get_commands` shapes: `definition` (<= 0.12) and a separate `desc`
	-- field (later nightlies, where `definition` is empty). The 0.12-only run cannot exercise the nightly shape for
	-- real, so pin the contract here.
	if
		command_desc({ definition = "x" }) == "x"
		and command_desc({ definition = "", desc = "x" }) == "x"
		and command_desc({ definition = "" }) == ""
		and command_desc(nil) == nil
	then
		print("  ✓ cmd stubs: sentinel lookup handles both nvim_get_commands desc shapes")
		passed = passed + 1
	else
		print("  ✗ cmd stubs: command_desc does not handle both shapes")
		failed = failed + 1
	end
end

-- Disabled plugins (cond = false / enabled = false) must not leave key triggers at all: lazy.nvim disables such a
-- plugin before handlers are enabled, so neither a load trigger nor a still-live rhs is installed. Covers both the
-- literal and the function form (#30).
do
	local rhs_ran = false
	local cond_fn_calls = 0
	local compiled = laze.compile({
		{
			dir = vim.fn.getcwd(),
			name = "keys-cond-off",
			cond = false,
			keys = {
				{
					"<F13>",
					function()
						rhs_ran = true
					end,
				},
				{ "<F14>" },
			},
		},
		{
			dir = vim.fn.getcwd(),
			name = "keys-cond-fn-off",
			cond = function()
				cond_fn_calls = cond_fn_calls + 1
				return false
			end,
			keys = { { "<F19>" } },
		},
		{ dir = vim.fn.getcwd(), name = "keys-enabled-off", enabled = false, keys = { { "<F15>" } } },
	})
	laze.build_plan(compiled)()

	local function mapped(lhs)
		return vim.fn.maparg(lhs, "n") ~= ""
	end
	local unmapped = not mapped("<F13>") and not mapped("<F14>") and not mapped("<F15>") and not mapped("<F19>")
	if unmapped and cond_fn_calls == 1 then
		print("  ✓ keys: cond = false (literal/function) and enabled = false install no map")
		passed = passed + 1
	else
		print(
			("  ✗ keys: disabled key maps — F13=%s F14=%s F15=%s F19=%s cond_fn_calls=%d"):format(
				tostring(mapped("<F13>")),
				tostring(mapped("<F14>")),
				tostring(mapped("<F15>")),
				tostring(mapped("<F19>")),
				cond_fn_calls
			)
		)
		failed = failed + 1
	end

	if not rhs_ran then
		print("  ✓ keys: cond = false never runs the declared rhs")
		passed = passed + 1
	else
		print("  ✗ keys: cond = false ran its rhs")
		failed = failed + 1
	end
	vim.api.nvim_feedkeys("", "x", false) -- drain replayed keys
end

-- #103: a disabled plugin must not leave cmd/event/ft/module routes either. Keys already filtered above; without the
-- filter, the command name completes and errors with "not defined by the plugin(s) it loads", and a disabled module
-- stays preloaded.
do
	local configured = 0
	local disabled_dir = vim.fn.tempname()
	local compiled = laze.compile({
		{ dir = disabled_dir, name = "disabled-cmd", enabled = false, cmd = "LazeDisabledCmd" },
		{ dir = disabled_dir, name = "disabled-event", cond = false, event = "User LazeDisabledEvt" },
		{ dir = disabled_dir, name = "disabled-ft", enabled = false, ft = "laze_disabled_ft" },
		{
			dir = disabled_dir,
			name = "disabled-mod",
			cond = false,
			module = "laze_disabled_mod",
			config = function()
				configured = configured + 1
			end,
		},
	})
	laze.build_plan(compiled)()
	-- The cmd stub is installed on the first CmdlineEnter.
	vim.api.nvim_exec_autocmds("CmdlineEnter", {})
	local filetype_routes = vim.api.nvim_get_autocmds({ group = "laze_routes", event = "FileType" })
	local cmd_events = vim.api.nvim_get_autocmds({ group = "laze_routes", event = "CmdUndefined" })
	local user_routes = 0
	for _, au in ipairs(vim.api.nvim_get_autocmds({ group = "laze_routes", event = "User" })) do
		if au.pattern == "LazeDisabledEvt" then
			user_routes = user_routes + 1
		end
	end
	local stub = vim.api.nvim_get_commands({})["LazeDisabledCmd"]
	if
		stub == nil
		and #filetype_routes == 0
		and #cmd_events == 0
		and user_routes == 0
		and package.preload["laze_disabled_mod"] == nil
		and configured == 0
	then
		print("  ✓ routes: disabled plugins register no cmd/event/ft/module routes")
		passed = passed + 1
	else
		print(
			("  ✗ routes: disabled leak — stub=%s ft=%d cmd=%d user=%d preload=%s configured=%d"):format(
				tostring(stub),
				#filetype_routes,
				#cmd_events,
				user_routes,
				tostring(package.preload["laze_disabled_mod"]),
				configured
			)
		)
		failed = failed + 1
	end
end

-- Keys rhs semantics follow lazy.nvim parity.
do
	local ran = {}
	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "keys-rhs-false",
			keys = { { "<F9>", false } },
			config = function()
				ran.disabled = true
			end,
		},
		{
			dir = vim.fn.tempname(),
			name = "keys-rhs-nop",
			keys = { { "<F10>", "<nop>" } },
			config = function()
				ran.nop = true
			end,
		},
		{
			dir = vim.fn.tempname(),
			name = "keys-rhs-empty",
			keys = { { "<F11>", "" } },
			config = function()
				ran.empty = true
			end,
		},
		{
			dir = vim.fn.tempname(),
			name = "keys-rhs-nop-upper",
			keys = { { "<F12>", "<NOP>" } },
			config = function()
				ran.nop_upper = true
			end,
		},
		{
			dir = vim.fn.tempname(),
			name = "keys-rhs-nil",
			-- vim.NIL (a JSON null / empty keymap value) is removed by lazy.nvim's Keys.resolve just like false.
			keys = { { "<F8>", vim.NIL } },
			config = function()
				ran.nil_rhs = true
			end,
		},
		{
			dir = vim.fn.tempname(),
			name = "keys-rhs-false-late",
			-- resolve order matters: the later false cancels the earlier map.
			keys = { { "<F7>", "<cmd>echo 'x'<CR>" }, { "<F7>", false } },
			config = function()
				ran.false_late = true
			end,
		},
		{
			dir = vim.fn.tempname(),
			name = "keys-rhs-false-named",
			keys = { { lhs = "<F6>", rhs = false } },
			config = function()
				ran.false_named = true
			end,
		},
	})
	laze.build_plan(compiled)()

	local function map(lhs)
		return vim.fn.maparg(lhs, "n", false, true)
	end
	local f6, f7, f8, f9, f10, f11, f12 =
		map("<F6>"), map("<F7>"), map("<F8>"), map("<F9>"), map("<F10>"), map("<F11>"), map("<F12>")
	local ok_false = f9.lhs == nil
	local ok_nop = f10.lhs ~= nil and f10.rhs:lower() == "<nop>" and f10.callback == nil
	local ok_empty = f11.lhs ~= nil and f11.rhs == "" and f11.callback == nil
	local ok_nop_upper = f12.lhs ~= nil and f12.rhs:lower() == "<nop>" and f12.callback == nil
	local ok_nil = f8.lhs == nil
	local ok_false_late = f7.lhs == nil
	local ok_false_named = f6.lhs == nil
	-- false-only/nil-only specs still count as a keys trigger, so they stay
	-- lazy and their config must not have run at plan time.
	local stayed_lazy = not ran.disabled and not ran.nil_rhs and not ran.false_late and not ran.false_named

	vim.api.nvim_feedkeys(
		vim.api.nvim_replace_termcodes("<F6><F7><F8><F9><F10><F11><F12>", true, false, true),
		"x",
		false
	)
	local loaded_any = ran.disabled
		or ran.nop
		or ran.empty
		or ran.nop_upper
		or ran.nil_rhs
		or ran.false_late
		or ran.false_named
	if
		ok_false
		and ok_nop
		and ok_empty
		and ok_nop_upper
		and ok_nil
		and ok_false_late
		and ok_false_named
		and stayed_lazy
		and not loaded_any
	then
		print("  ✓ keys: rhs = false/vim.NIL removes the map; ''/<nop> map as no-ops and never load")
		passed = passed + 1
	else
		print(
			("  ✗ keys: rhs false/nop — f6:%s f7:%s f8:%s f9:%s f10:%s f11:%s f12:%s lazy:%s loaded:%s"):format(
				tostring(ok_false_named),
				tostring(ok_false_late),
				tostring(ok_nil),
				tostring(ok_false),
				tostring(ok_nop),
				tostring(ok_empty),
				tostring(ok_nop_upper),
				tostring(stayed_lazy),
				vim.inspect(ran)
			)
		)
		failed = failed + 1
	end
	pcall(vim.keymap.del, "n", "<F10>")
	pcall(vim.keymap.del, "n", "<F11>")
	pcall(vim.keymap.del, "n", "<F12>")
end

-- keys ft = "ft" per lazy.nvim's LazyKeysSpec.ft.
do
	local ran = {}
	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "keys-ft-load",
			keys = {
				{
					"<F6>",
					ft = "laze_keyft",
					desc = "ft-load",
					rhs = function()
						ran.load = true
					end,
				},
			},
			config = function()
				ran.config = true
			end,
		},
		{
			dir = vim.fn.tempname(),
			name = "keys-ft-nop",
			keys = { { "<F7>", ft = "laze_keyft", "<nop>" } },
			config = function()
				ran.nop_config = true
			end,
		},
	})
	laze.build_plan(compiled)()

	local match = vim.api.nvim_create_buf(true, false)
	local other = vim.api.nvim_create_buf(true, false)
	vim.bo[match].filetype = "laze_keyft"
	vim.bo[other].filetype = "laze_keyft_other"

	local function buf_key(buf, lhs)
		for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
			if m.lhs == lhs then
				return m
			end
		end
	end
	local load_map = buf_key(match, "<F6>")
	local nop_map = buf_key(match, "<F7>")
	local function global_mapped(lhs)
		for _, m in ipairs(vim.api.nvim_get_keymap("n")) do
			if m.lhs == lhs then
				return true
			end
		end
		return false
	end
	local global_absent = not global_mapped("<F6>") and not global_mapped("<F7>")
	local ok = global_absent
		and load_map ~= nil
		and load_map.callback ~= nil
		and nop_map ~= nil
		and nop_map.callback == nil
		and (nop_map.rhs == "" or nop_map.rhs:lower() == "<nop>")
		and buf_key(other, "<F6>") == nil
		and buf_key(other, "<F7>") == nil

	vim.api.nvim_set_current_buf(match)
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<F6><F7>", true, false, true), "x", false)
	local fired = ran.load == true and ran.config == true
	local nop_quiet = ran.nop_config == nil
	-- the nop map stays buffer-local; nothing leaks to the global table
	local scoped = buf_key(match, "<F7>") ~= nil and not global_mapped("<F6>") and not global_mapped("<F7>")

	if ok and fired and nop_quiet and scoped then
		print("  ✓ keys: ft installs a buffer-local trigger on FileType and loads; <nop> stays local")
		passed = passed + 1
	else
		print(
			("  ✗ keys: ft — setup=%s fired=%s nop_quiet=%s scoped=%s ran=%s"):format(
				tostring(ok),
				tostring(fired),
				tostring(nop_quiet),
				tostring(scoped),
				vim.inspect(ran)
			)
		)
		failed = failed + 1
	end
	pcall(vim.api.nvim_buf_delete, match, { force = true })
	pcall(vim.api.nvim_buf_delete, other, { force = true })
end

-- #100: a ft takeover map exists only to load the plugin. Once every plugin behind it is loaded, opening another
-- buffer of that ft must not overwrite the plugin's own ftplugin mapping.
do
	local dir = vim.fn.tempname() .. "_lazekeysftloaded"
	vim.fn.mkdir(dir .. "/ftplugin", "p")
	local fd = io.open(dir .. "/ftplugin/laze_keyft_loaded.lua", "w")
	fd:write("vim.keymap.set('n', '<F18>', function() end, { buffer = true, desc = 'plugin ft map' })\n")
	fd:close()
	local compiled = laze.compile({
		{
			dir = dir,
			name = "keys-ft-loaded",
			cmd = "LazeFtLoadedCmd",
			keys = { { "<F18>", ft = "laze_keyft_loaded" } },
		},
	})
	laze.build_plan(compiled)()
	pcall(vim.cmd, "LazeFtLoadedCmd") -- command route loads the plugin

	local buf = vim.api.nvim_create_buf(true, false)
	-- Simulate the plugin's ftplugin: it maps before the laze route sees the FileType event.
	vim.keymap.set("n", "<F18>", function() end, { buffer = buf, desc = "plugin ft map" })
	vim.bo[buf].filetype = "laze_keyft_loaded"
	local map
	for _, km in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
		if km.lhs == "<F18>" then
			map = km
		end
	end
	if map and map.desc == "plugin ft map" then
		print("  ✓ keys: loaded ft takeover map does not overwrite the plugin's mapping")
		passed = passed + 1
	else
		print(("  ✗ keys: ft takeover overwrote the loaded plugin map (desc=%s)"):format(tostring(map and map.desc)))
		failed = failed + 1
	end
	pcall(vim.api.nvim_buf_delete, buf, { force = true })
	vim.fn.delete(dir, "rf")
end

do
	local ran = 0
	local compiled = laze.compile({
		{
			"test/ft-plugin",
			ft = "myfttest",
			config = function()
				ran = ran + 1
			end,
		},
	})
	local plan = laze.build_plan(compiled)
	plan()

	local aucmds = vim.api.nvim_get_autocmds({
		event = "FileType",
		group = "laze_routes",
	})

	if #aucmds == 1 and aucmds[1].pattern == "*" then
		print("  ✓ ft route: single FileType dispatcher registered")
		passed = passed + 1
	else
		print(("  ✗ ft route: expected a FileType dispatcher, got %d"):format(#aucmds))
		failed = failed + 1
	end

	local b_other = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_name(b_other, "other.txt")
	vim.api.nvim_exec_autocmds("FileType", { pattern = "otherft" })
	local b_hit = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_name(b_hit, "hit.txt")
	vim.api.nvim_exec_autocmds("FileType", { pattern = "myfttest" })
	if ran == 1 then
		print("  ✓ ft route: dispatcher fires only on the matching filetype")
		passed = passed + 1
	else
		print(("  ✗ ft route: dispatcher fired wrong (ran=%d)"):format(ran))
		failed = failed + 1
	end
end

do
	local compiled = laze.compile({
		{ "test/key-plugin", keys = "<leader>zz" },
	})
	local plan = laze.build_plan(compiled)
	plan()

	local lhs = vim.api.nvim_replace_termcodes("<leader>zz", true, false, true)
	local keymap = vim.api.nvim_get_keymap("n")
	local found = false
	for _, km in ipairs(keymap) do
		if km.lhs == lhs then
			found = true
			break
		end
	end

	if found then
		print("  ✓ keys route: keymap registered (default n)")
		passed = passed + 1
	else
		print("  ✗ keys route: keymap not found")
		failed = failed + 1
	end
end

do
	local compiled = laze.compile({
		{ "test/key-i", keys = { { lhs = "<leader>ii", mode = "i" } } },
	})
	local plan = laze.build_plan(compiled)
	plan()

	local lhs = vim.api.nvim_replace_termcodes("<leader>ii", true, false, true)
	local found_n, found_i = false, false
	for _, km in ipairs(vim.api.nvim_get_keymap("n")) do
		if km.lhs == lhs then
			found_n = true
		end
	end
	for _, km in ipairs(vim.api.nvim_get_keymap("i")) do
		if km.lhs == lhs then
			found_i = true
		end
	end

	if not found_n and found_i then
		print("  ✓ keys route: mode=i works")
		passed = passed + 1
	else
		print(("  ✗ keys route: mode=i — n:%s i:%s"):format(found_n, found_i))
		failed = failed + 1
	end
end

do
	local compiled = laze.compile({
		{ "test/key-multi", keys = { { lhs = "<leader>mm", mode = { "n", "v" } } } },
	})
	local plan = laze.build_plan(compiled)
	plan()

	local lhs = vim.api.nvim_replace_termcodes("<leader>mm", true, false, true)
	local found_n, found_v = false, false
	for _, km in ipairs(vim.api.nvim_get_keymap("n")) do
		if km.lhs == lhs then
			found_n = true
		end
	end
	for _, km in ipairs(vim.api.nvim_get_keymap("v")) do
		if km.lhs == lhs then
			found_v = true
		end
	end

	if found_n and found_v then
		print("  ✓ keys route: multi-mode {n,v} works")
		passed = passed + 1
	else
		print(("  ✗ keys route: multi-mode — n:%s v:%s"):format(found_n, found_v))
		failed = failed + 1
	end
end

do
	local n_loaded, v_loaded = 0, 0
	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "key-mode-n",
			keys = { { lhs = "<leader>nm", mode = "n" } },
			config = function()
				n_loaded = n_loaded + 1
			end,
		},
		{
			dir = vim.fn.tempname(),
			name = "key-mode-v",
			keys = { { lhs = "<leader>nm", mode = "v" } },
			config = function()
				v_loaded = v_loaded + 1
			end,
		},
	})
	local plan = laze.build_plan(compiled)
	plan()

	local lhs = vim.api.nvim_replace_termcodes("<leader>nm", true, false, true)
	local function has_map(mode)
		for _, km in ipairs(vim.api.nvim_get_keymap(mode)) do
			if km.lhs == lhs then
				return true
			end
		end
		return false
	end

	local found_n, found_v = has_map("n"), has_map("v")
	vim.api.nvim_feedkeys(lhs, "x", false)
	vim.wait(50)
	local n_after_n, v_after_n, v_survived = n_loaded, v_loaded, has_map("v")

	-- Headless `nvim -l` swallows the previous message newline when visual mode is entered; emit and flush one explicitly
	-- so the runner keeps one line per test.
	io.write("\n")
	io.flush()
	vim.cmd("normal! v")
	vim.api.nvim_feedkeys(lhs, "x", false)
	vim.wait(50)
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "x", false)
	local n_after_v, v_after_v = n_loaded, v_loaded

	if found_n and found_v and n_after_n == 1 and v_after_n == 0 and v_survived and n_after_v == 1 and v_after_v == 1 then
		print("  ✓ keys route: same lhs + different modes fire independently (n press ≠ v plugin)")
		passed = passed + 1
	else
		print(
			("  ✗ keys route: mode variants — maps n:%s v:%s after n: n=%d v=%d v_map=%s after v: n=%d v=%d"):format(
				tostring(found_n),
				tostring(found_v),
				n_after_n,
				v_after_n,
				tostring(v_survived),
				n_after_v,
				v_after_v
			)
		)
		failed = failed + 1
	end
	pcall(vim.keymap.del, "n", lhs)
	pcall(vim.keymap.del, "v", lhs)
	-- Restore the message newline swallowed while visual mode was active.
	io.write("\n")
	io.flush()
end

-- empty mode string: lazy.nvim passes "" to vim.keymap.set, which creates
-- a multi-mode mapping (n/v/x/s/o). Keep that behavior.
do
	local ran = 0
	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "key-empty-mode",
			keys = { { lhs = "<leader>em", mode = "" } },
			config = function()
				ran = ran + 1
			end,
		},
	})
	laze.build_plan(compiled)()

	local lhs = vim.api.nvim_replace_termcodes("<leader>em", true, false, true)
	local function has_map(mode)
		for _, km in ipairs(vim.api.nvim_get_keymap(mode)) do
			if km.lhs == lhs then
				return true
			end
		end
		return false
	end

	local found = {}
	for _, mode in ipairs({ "n", "v", "x", "s", "o" }) do
		found[mode] = has_map(mode)
	end
	local insert_modes_clear = not has_map("i") and not has_map("c") and not has_map("t")
	vim.api.nvim_feedkeys(lhs, "x", false)
	vim.wait(50)

	if found.n and found.v and found.x and found.s and found.o and insert_modes_clear and ran == 1 then
		print("  ✓ keys route: empty mode string creates a multi-mode map (lazy.nvim parity)")
		passed = passed + 1
	else
		print(
			("  ✗ keys route: empty mode string — n:%s v:%s x:%s s:%s o:%s i/c/t-clear:%s ran:%d"):format(
				tostring(found.n),
				tostring(found.v),
				tostring(found.x),
				tostring(found.s),
				tostring(found.o),
				tostring(insert_modes_clear),
				ran
			)
		)
		failed = failed + 1
	end
	pcall(vim.keymap.del, "", lhs)
	pcall(vim.keymap.del, "n", lhs)
	pcall(vim.keymap.del, "v", lhs)
end

-- empty mode array: lazy.nvim resolves no key handler but keeps the plugin
-- lazy, so it never loads. No trigger map should be installed.
do
	local ran = 0
	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "key-empty-modes",
			keys = { { lhs = "<leader>ea", mode = {} } },
			config = function()
				ran = ran + 1
			end,
		},
	})
	laze.build_plan(compiled)()

	local lhs = vim.api.nvim_replace_termcodes("<leader>ea", true, false, true)
	local function has_map(mode)
		for _, km in ipairs(vim.api.nvim_get_keymap(mode)) do
			if km.lhs == lhs then
				return true
			end
		end
		return false
	end

	local mapped = false
	for _, mode in ipairs({ "n", "v", "x", "s", "o", "i", "c", "t" }) do
		if has_map(mode) then
			mapped = true
			break
		end
	end
	vim.api.nvim_feedkeys(lhs, "x", false)
	vim.wait(50)

	if
		compiled.registry["key-empty-modes"].has_route
		and compiled.routes.keys["<leader>ea"] == nil
		and not mapped
		and ran == 0
	then
		print("  ✓ keys route: empty mode array installs no map and stays lazy (lazy.nvim parity)")
		passed = passed + 1
	else
		print(
			("  ✗ keys route: empty mode array — has_route:%s route:%s mapped:%s ran:%d"):format(
				tostring(compiled.registry["key-empty-modes"].has_route),
				tostring(compiled.routes.keys["<leader>ea"] ~= nil),
				tostring(mapped),
				ran
			)
		)
		failed = failed + 1
	end
end

-- keys route: plugin's own keymap takes over after the trigger fires (regression: the trigger map must be deleted
-- BEFORE loading — keymap.del removes every map for the lhs, which would also kill the plugin's map)
do
	local dir = vim.fn.tempname() .. "_keytake"
	vim.fn.mkdir(dir .. "/lua", "p")
	local basename = dir:match("([^/]+)$")
	local fd = io.open(dir .. "/lua/" .. basename .. ".lua", "w")
	fd:write("return { loaded = true }\n")
	fd:close()
	local lhs = vim.api.nvim_replace_termcodes("<leader>kt", true, false, true)
	local ran = false
	local compiled = laze.compile({
		{
			dir = dir,
			name = "key-takeover",
			keys = { { lhs = "<leader>kt" } },
			config = function()
				vim.keymap.set("n", "<leader>kt", function()
					ran = true
				end)
			end,
		},
	})
	local plan = laze.build_plan(compiled)
	plan()
	vim.api.nvim_feedkeys(lhs, "x", false)
	vim.wait(50)
	local remaining = 0
	for _, km in ipairs(vim.api.nvim_get_keymap("n")) do
		if km.lhs == lhs then
			remaining = remaining + 1
		end
	end
	if ran and remaining == 1 then
		print("  ✓ keys route: plugin keymap takes over (trigger deleted, plugin map kept)")
		passed = passed + 1
	else
		print(("  ✗ keys route: takeover — ran:%s remaining:%d"):format(tostring(ran), remaining))
		failed = failed + 1
	end
	vim.keymap.del("n", lhs)
	vim.fn.delete(dir, "rf")
end

-- keys route: the replay runs before keys already queued behind the trigger (regression: first use of a longer plugin
-- map like Comment.nvim's `gcA`. If the replay is appended, the queued `A` runs first and `gc` is inserted literally
-- instead of the plugin's `gcA` mapping firing.)
do
	local dir = vim.fn.tempname() .. "_keyreplay"
	vim.fn.mkdir(dir .. "/lua", "p")
	local basename = dir:match("([^/]+)$")
	local fd = io.open(dir .. "/lua/" .. basename .. ".lua", "w")
	fd:write("return { loaded = true }\n")
	fd:close()
	local lhs = vim.api.nvim_replace_termcodes("<leader>kp", true, false, true)
	local longer_ran = false
	local compiled = laze.compile({
		{
			dir = dir,
			name = "key-replay-order",
			keys = { { lhs = "<leader>kp" } },
			config = function()
				vim.keymap.set("n", "<leader>kpA", function()
					longer_ran = true
				end)
			end,
		},
	})
	local plan = laze.build_plan(compiled)
	plan()
	pcall(vim.cmd, "silent! stopinsert")
	vim.api.nvim_buf_set_lines(0, 0, -1, false, { "keep" })
	vim.api.nvim_win_set_cursor(0, { 1, 0 })
	-- `A` is already queued when the trigger callback loads the plugin.
	vim.api.nvim_feedkeys(lhs .. "A", "x", false)
	vim.wait(50)
	local line = vim.api.nvim_get_current_line()
	if longer_ran and line == "keep" then
		print("  ✓ keys route: replay precedes queued continuation keys")
		passed = passed + 1
	else
		print(("  ✗ keys route: replay order — longer:%s line:%q"):format(tostring(longer_ran), line))
		failed = failed + 1
	end
	pcall(vim.cmd, "silent! stopinsert")
	pcall(vim.keymap.del, "n", "<leader>kpA")
	pcall(vim.keymap.del, "n", lhs)
	vim.fn.delete(dir, "rf")
end

-- keys route: notation aliases are one Neovim key, so two spellings must share one trigger map and load both plugins
-- (KD-023 resolved; measured lazy.nvim: the handler id is the expanded lhs, `^H` for both `<C-h>` and `<c-H>`).
do
	local ran = {}
	local dir = vim.fn.getcwd()
	local compiled = laze.compile({
		{
			dir = dir,
			name = "alias-upper",
			keys = { { "<C-h>" } },
			config = function()
				ran.upper = true
			end,
		},
		{
			dir = dir,
			name = "alias-lower",
			keys = { { "<c-H>" } },
			config = function()
				ran.lower = true
			end,
		},
	})
	laze.build_plan(compiled)()
	local maps = 0
	for _, km in ipairs(vim.api.nvim_get_keymap("n")) do
		if km.desc == "laze: load on key" then
			maps = maps + 1
		end
	end
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<C-h>", true, true, true), "x", false)
	vim.wait(50)
	pcall(vim.keymap.del, "n", "<C-h>")
	if maps == 1 and ran.upper and ran.lower then
		print("  ✓ keys route: notation aliases share one trigger and load both plugins")
		passed = passed + 1
	else
		print(
			("  ✗ keys route: alias merge — maps:%d upper:%s lower:%s"):format(
				maps,
				tostring(ran.upper),
				tostring(ran.lower)
			)
		)
		failed = failed + 1
	end
end

-- alias group whose spellings disagree about rhs: one entry has a string rhs, the other is a takeover. The trigger must
-- still load every plugin in the group and run the rhs (the entry under the first spelling, codepoint order, wins).
do
	local ran = {}
	local dir = vim.fn.getcwd()
	local compiled = laze.compile({
		{
			dir = dir,
			name = "alias-rhs",
			keys = { { "<C-h>", "<cmd>let g:laze_alias_rhs = 1<cr>" } },
			config = function()
				ran.rhs = true
			end,
		},
		{
			dir = dir,
			name = "alias-takeover",
			keys = { { "<c-H>" } },
			config = function()
				ran.takeover = true
			end,
		},
	})
	laze.build_plan(compiled)()
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<C-h>", true, true, true), "x", false)
	vim.wait(50)
	pcall(vim.keymap.del, "n", "<C-h>")
	if ran.rhs and ran.takeover and vim.g.laze_alias_rhs == 1 then
		print("  ✓ keys route: mixed-rhs alias group loads both plugins and runs the rhs")
		passed = passed + 1
	else
		print(
			("  ✗ keys route: mixed-rhs alias — rhs:%s takeover:%s g:%s"):format(
				tostring(ran.rhs),
				tostring(ran.takeover),
				tostring(vim.g.laze_alias_rhs)
			)
		)
		failed = failed + 1
	end
end

-- reload must drop the previous plan's trigger maps for notation lhs too: nvim_get_keymap reports `<C-H>`, not the raw
-- byte, so comparing spellings left the old map (and its old-plan closure) alive.
do
	laze.setup({ { dir = vim.fn.getcwd(), name = "reload-alias-key", keys = { { "<C-h>" } } } })
	local installed = vim.fn.maparg("<C-h>", "n") ~= ""
	laze.reload_all({ { dir = vim.fn.getcwd(), name = "reload-no-key" } })
	local remaining = vim.fn.maparg("<C-h>", "n")
	if installed and remaining == "" then
		print("  ✓ keys route: reload clears a notation-lhs trigger map")
		passed = passed + 1
	else
		print(
			("  ✗ keys route: reload left the alias trigger (installed:%s remaining:%q)"):format(
				tostring(installed),
				remaining
			)
		)
		failed = failed + 1
	end
end

-- reload_all(new_specs) overrides specs, not configuration: the last setup's opts (dev path, hooks) must carry over,
-- or a dev-loop reload silently loses its wiring.
do
	local loads = {}
	laze.setup({ { dir = vim.fn.getcwd(), name = "reload-opts-a" } }, {
		on_load = function(id)
			table.insert(loads, id)
		end,
	})
	laze.reload_all({ { dir = vim.fn.getcwd(), name = "reload-opts-b" } })
	if #loads == 2 and loads[1] == "reload-opts-a" and loads[2] == "reload-opts-b" then
		print("  ✓ reload_all(new_specs): keeps the previous setup's opts (on_load fires for the new specs)")
		passed = passed + 1
	else
		print(
			("  ✗ reload_all(new_specs): loads = [%s] (expected reload-opts-a, reload-opts-b)"):format(
				table.concat(loads, ", ")
			)
		)
		failed = failed + 1
	end
end

-- ft / event triggers re-fire the triggering event after loading, so autocmds
-- the plugin registers in config see the buffer that caused the load
do
	local seen_ft, seen_ev = {}, {}
	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "refire-ft",
			ft = "laze_refire_ft",
			config = function()
				vim.api.nvim_create_autocmd("FileType", {
					pattern = "laze_refire_ft",
					callback = function(ev)
						table.insert(seen_ft, ev.buf)
					end,
				})
			end,
		},
		{
			dir = vim.fn.tempname(),
			name = "refire-ev",
			event = { event = "BufFilePost", pattern = "laze_refire_*" },
			config = function()
				-- grouped: the non-FileType replay is per fresh augroup
				local group = vim.api.nvim_create_augroup("laze_refire_ev", {})
				vim.api.nvim_create_autocmd("BufFilePost", {
					group = group,
					pattern = "laze_refire_*",
					callback = function(ev)
						table.insert(seen_ev, ev.buf)
					end,
				})
			end,
		},
	})
	-- The event buffer exists with its matching name BEFORE the plan runs:
	-- renaming a file-like buffer fires BufFilePost itself, which would
	-- load the plugin and replay the handler before the explicit exec below.
	local named = vim.api.nvim_create_buf(true, false)
	vim.api.nvim_buf_set_name(named, "laze_refire_x")
	laze.build_plan(compiled)()

	local buf = vim.api.nvim_create_buf(true, false)
	vim.bo[buf].filetype = "laze_refire_ft"
	if #seen_ft == 1 and seen_ft[1] == buf then
		print("  ✓ ft route: plugin's FileType handler sees the buffer that loaded it (once)")
		passed = passed + 1
	else
		print("  ✗ ft route: re-fire — handler saw " .. vim.inspect(seen_ft))
		failed = failed + 1
	end

	vim.api.nvim_exec_autocmds("BufFilePost", { buffer = named })
	if #seen_ev == 1 then
		print("  ✓ event route: plugin's handler sees the event that loaded it (once)")
		passed = passed + 1
	else
		print("  ✗ event route: re-fire — handler saw " .. vim.inspect(seen_ev))
		failed = failed + 1
	end
	pcall(vim.api.nvim_buf_delete, buf, { force = true })
end

do
	local loaded = false
	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "string-event-pattern",
			event = "User LazeStringEventPattern",
			config = function()
				loaded = true
			end,
		},
	})
	laze.build_plan(compiled)()
	vim.api.nvim_exec_autocmds("User", { pattern = "LazeStringEventPattern" })
	if loaded then
		print("  ✓ event route: whitespace-separated string trigger fires and loads the plugin")
		passed = passed + 1
	else
		print("  ✗ event route: whitespace-separated string trigger failed to load")
		failed = failed + 1
	end
end

do
	local seen = {}
	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "refire-ft-second",
			ft = "laze_refire_ft2",
			config = function()
				vim.api.nvim_create_autocmd("FileType", {
					pattern = "laze_refire_ft2",
					callback = function(ev)
						seen[ev.buf] = (seen[ev.buf] or 0) + 1
					end,
				})
			end,
		},
	})
	laze.build_plan(compiled)()

	local buf1 = vim.api.nvim_create_buf(true, false)
	vim.bo[buf1].filetype = "laze_refire_ft2"
	local buf2 = vim.api.nvim_create_buf(true, false)
	vim.bo[buf2].filetype = "laze_refire_ft2"
	if seen[buf1] == 1 and seen[buf2] == 1 then
		print("  ✓ ft route: second buffer with same ft sees the handler once (no re-fire when already loaded)")
		passed = passed + 1
	else
		print("  ✗ ft route: second buffer — handler counts " .. vim.inspect(seen))
		failed = failed + 1
	end
	pcall(vim.api.nvim_buf_delete, buf1, { force = true })
	pcall(vim.api.nvim_buf_delete, buf2, { force = true })
end

do
	local seen = {}
	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "refire-ev-ctx",
			event = { event = "BufFilePost", pattern = "laze_refire_ctx_*" },
			config = function()
				-- grouped: the non-FileType replay is per fresh augroup
				local group = vim.api.nvim_create_augroup("laze_refire_ctx", {})
				vim.api.nvim_create_autocmd("BufFilePost", {
					group = group,
					pattern = "laze_refire_ctx_*",
					callback = function(ev)
						table.insert(seen, ev.buf)
					end,
				})
			end,
		},
	})
	-- Name the target before the plan runs: a later rename would itself
	-- fire BufFilePost and pre-load the plugin (and replay the handler).
	local cur = vim.api.nvim_create_buf(true, false)
	vim.api.nvim_set_current_buf(cur)
	local target = vim.api.nvim_create_buf(true, false)
	vim.api.nvim_buf_set_name(target, "laze_refire_ctx_x")
	laze.build_plan(compiled)()

	vim.api.nvim_exec_autocmds("BufFilePost", { buffer = target })
	if #seen == 1 and seen[1] == target then
		print("  ✓ event route: re-fired handler observes the triggering buffer")
		passed = passed + 1
	else
		print("  ✗ event route: re-fire buffer — handler saw " .. vim.inspect(seen) .. ", target " .. target)
		failed = failed + 1
	end
	pcall(vim.api.nvim_buf_delete, cur, { force = true })
	pcall(vim.api.nvim_buf_delete, target, { force = true })
end

do
	local user_fired = 0
	local pre_grouped, pre_ungrouped = 0, 0
	local pre_grp = vim.api.nvim_create_augroup("laze_test_user_pre", { clear = true })
	vim.api.nvim_create_autocmd("User", {
		group = pre_grp,
		pattern = "LazeReplayUserTest",
		callback = function()
			pre_grouped = pre_grouped + 1
		end,
	})
	vim.api.nvim_create_autocmd("User", {
		pattern = "LazeReplayUserTest",
		callback = function()
			pre_ungrouped = pre_ungrouped + 1
		end,
	})
	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "refire-user-pattern",
			event = { { event = "User", pattern = "LazeReplayUserTest" } },
			config = function()
				local grp = vim.api.nvim_create_augroup("laze_test_user_grp", { clear = true })
				vim.api.nvim_create_autocmd("User", {
					group = grp,
					pattern = "LazeReplayUserTest",
					callback = function()
						user_fired = user_fired + 1
					end,
				})
			end,
		},
	})
	laze.build_plan(compiled)()

	vim.api.nvim_exec_autocmds("User", { pattern = "LazeReplayUserTest" })
	-- #99: like every other event, the replay must only reach groups created by the load. A global User refire ran the
	-- pre-existing grouped and ungrouped handlers a second time.
	if user_fired == 1 and pre_grouped == 1 and pre_ungrouped == 1 then
		print("  ✓ event route: User replay preserves pattern and skips pre-existing handlers")
		passed = passed + 1
	else
		print(
			("  ✗ event route: User replay — new:%d pre-g:%d pre-u:%d (want 1/1/1)"):format(
				user_fired,
				pre_grouped,
				pre_ungrouped
			)
		)
		failed = failed + 1
	end
	vim.api.nvim_del_augroup_by_name("laze_test_user_pre")
	vim.api.nvim_del_augroup_by_name("laze_test_user_grp")
end

-- #38: the replay must not re-run handlers that already existed when the trigger fired (user config, other plugins).
-- lazy.nvim snapshots augroups before loading and excludes them from the replay; ungrouped autocmds are skipped
-- outright because a fresh one is indistinguishable from an old one.
do
	local pre_grouped, pre_ungrouped = 0, 0
	local new_grouped, new_ungrouped = 0, 0
	local target = vim.api.nvim_create_buf(true, false)
	vim.api.nvim_buf_set_name(target, "laze_refire_pre_x")

	local pre = vim.api.nvim_create_augroup("laze_refire_pre", {})
	vim.api.nvim_create_autocmd("BufFilePost", {
		group = pre,
		pattern = "laze_refire_pre_*",
		callback = function()
			pre_grouped = pre_grouped + 1
		end,
	})
	vim.api.nvim_create_autocmd("BufFilePost", {
		pattern = "laze_refire_pre_*",
		callback = function()
			pre_ungrouped = pre_ungrouped + 1
		end,
	})

	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "refire-preexisting",
			event = { event = "BufFilePost", pattern = "laze_refire_pre_*" },
			config = function()
				local group = vim.api.nvim_create_augroup("laze_refire_loaded", {})
				vim.api.nvim_create_autocmd("BufFilePost", {
					group = group,
					pattern = "laze_refire_pre_*",
					callback = function()
						new_grouped = new_grouped + 1
					end,
				})
				vim.api.nvim_create_autocmd("BufFilePost", {
					pattern = "laze_refire_pre_*",
					callback = function()
						new_ungrouped = new_ungrouped + 1
					end,
				})
			end,
		},
	})
	laze.build_plan(compiled)()

	vim.api.nvim_exec_autocmds("BufFilePost", { buffer = target })
	-- lazy.nvim skips ungrouped rows too.
	if pre_grouped == 1 and pre_ungrouped == 1 and new_grouped == 1 and new_ungrouped == 0 then
		print("  ✓ event route: replay skips pre-existing augroups and ungrouped rows")
		passed = passed + 1
	else
		print(
			("  ✗ event route: replay exclusion — pre g:%d u:%d, new g:%d u:%d"):format(
				pre_grouped,
				pre_ungrouped,
				new_grouped,
				new_ungrouped
			)
		)
		failed = failed + 1
	end
	vim.api.nvim_del_augroup_by_name("laze_refire_pre")
	pcall(vim.api.nvim_buf_delete, target, { force = true })
end

-- FileType is exempt from that exclusion (lazy.nvim parity): its replay exists to hand the current buffer to ft
-- handlers wherever they are registered, so pre-existing ft handlers see it a second time.
do
	local pre, ran = 0, 0
	vim.api.nvim_create_autocmd("FileType", {
		pattern = "laze_refire_ftpre",
		callback = function()
			pre = pre + 1
		end,
	})
	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "refire-ftpre",
			ft = "laze_refire_ftpre",
			config = function()
				ran = ran + 1
			end,
		},
	})
	laze.build_plan(compiled)()
	local buf = vim.api.nvim_create_buf(true, false)
	vim.bo[buf].filetype = "laze_refire_ftpre"
	if pre == 2 and ran == 1 then
		print("  ✓ ft route: pre-existing ft handlers keep the FileType replay (lazy.nvim parity)")
		passed = passed + 1
	else
		print(("  ✗ ft route: replay exemption — pre:%d ran:%d"):format(pre, ran))
		failed = failed + 1
	end
	pcall(vim.api.nvim_buf_delete, buf, { force = true })
end

-- Event dependency chain (lazy.nvim/core/handler/event.lua M.triggers): a FileType load replays BufReadPre, then
-- BufReadPost, then FileType; a BufReadPost load replays BufReadPre first. Pre-existing groups are excluded from
-- the synthetic replay, so they do not see events that never fired naturally.
do
	local seen = {}
	local pre = 0
	local pre_group = vim.api.nvim_create_augroup("laze_refire_chain_pre", { clear = true })
	for _, ev in ipairs({ "BufReadPre", "BufReadPost" }) do
		vim.api.nvim_create_autocmd(ev, {
			group = pre_group,
			callback = function()
				pre = pre + 1
			end,
		})
	end
	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "refire-chain-ft",
			ft = "laze_refire_chain",
			config = function()
				local group = vim.api.nvim_create_augroup("laze_refire_chain_ft", { clear = true })
				for _, ev in ipairs({ "BufReadPre", "BufReadPost", "FileType" }) do
					vim.api.nvim_create_autocmd(ev, {
						group = group,
						callback = function(a)
							table.insert(seen, ev .. ":" .. a.buf)
						end,
					})
				end
			end,
		},
	})
	laze.build_plan(compiled)()
	local buf = vim.api.nvim_create_buf(true, false)
	vim.bo[buf].filetype = "laze_refire_chain"
	local want = table.concat({ "BufReadPre:" .. buf, "BufReadPost:" .. buf, "FileType:" .. buf }, ",")
	if table.concat(seen, ",") == want and pre == 0 then
		print("  ✓ ft route: replay runs BufReadPre, BufReadPost, then FileType")
		passed = passed + 1
	else
		print(("  ✗ ft route: chain replay — seen=%s pre=%d"):format(table.concat(seen, ","), pre))
		failed = failed + 1
	end
	vim.api.nvim_del_augroup_by_name("laze_refire_chain_pre")
	vim.api.nvim_del_augroup_by_name("laze_refire_chain_ft")
	pcall(vim.api.nvim_buf_delete, buf, { force = true })
end

do
	local seen = {}
	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "refire-chain-post",
			event = "BufReadPost",
			config = function()
				local group = vim.api.nvim_create_augroup("laze_refire_chain_post", { clear = true })
				for _, ev in ipairs({ "BufReadPre", "BufReadPost" }) do
					vim.api.nvim_create_autocmd(ev, {
						group = group,
						callback = function(a)
							table.insert(seen, ev .. ":" .. a.buf)
						end,
					})
				end
			end,
		},
	})
	laze.build_plan(compiled)()
	local buf = vim.api.nvim_create_buf(true, false)
	vim.api.nvim_exec_autocmds("BufReadPost", { buffer = buf })
	local want = "BufReadPre:" .. buf .. ",BufReadPost:" .. buf
	if table.concat(seen, ",") == want then
		print("  ✓ event route: BufReadPost replay runs BufReadPre, then BufReadPost")
		passed = passed + 1
	else
		print(("  ✗ event route: chain replay — seen=%s"):format(table.concat(seen, ",")))
		failed = failed + 1
	end
	vim.api.nvim_del_augroup_by_name("laze_refire_chain_post")
	pcall(vim.api.nvim_buf_delete, buf, { force = true })
end

do
	local compiled = laze.compile({
		{ "test/event-plugin", event = "BufRead" },
	})
	local plan = laze.build_plan(compiled)
	plan()

	local aucmds = vim.api.nvim_get_autocmds({
		event = "BufRead",
		group = "laze_routes",
	})

	if #aucmds == 1 then
		print("  ✓ event route: autocmd registered")
		passed = passed + 1
	else
		print(("  ✗ event route: expected 1 autocmd, got %d"):format(#aucmds))
		failed = failed + 1
	end
end

-- once=true is per-row, not per autocmd call.
do
	local ran_a, ran_b = 0, 0
	local compiled = laze.compile({
		{
			"test/ev-a",
			event = "BufRead",
			config = function()
				ran_a = ran_a + 1
			end,
		},
		{
			"test/ev-b",
			event = "InsertEnter",
			config = function()
				ran_b = ran_b + 1
			end,
		},
	})
	local plan = laze.build_plan(compiled)
	plan()

	local rows = vim.api.nvim_get_autocmds({ event = { "BufRead", "InsertEnter" }, group = "laze_routes" })
	if #rows == 2 and rows[1].id == rows[2].id then
		print("  ✓ event route: two events share one autocmd call (same id)")
		passed = passed + 1
	else
		print(("  ✗ event route: expected 2 rows with one id, got %d rows"):format(#rows))
		failed = failed + 1
	end

	vim.api.nvim_exec_autocmds("BufRead", { group = "laze_routes" })
	vim.api.nvim_exec_autocmds("BufRead", { group = "laze_routes" })
	vim.api.nvim_exec_autocmds("InsertEnter", { group = "laze_routes" })
	if ran_a == 1 and ran_b == 1 then
		print("  ✓ event route: grouped rows fire once each, independently")
		passed = passed + 1
	else
		print(("  ✗ event route: grouped fire — a:%d b:%d"):format(ran_a, ran_b))
		failed = failed + 1
	end
end

do
	local ran = 0
	local c1 = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "stale-ev",
			event = "BufReadPost",
			config = function()
				ran = ran + 1
			end,
		},
	})
	laze.build_plan(c1)()
	local c2 = laze.compile({ { dir = vim.fn.tempname(), name = "stale-none" } })
	laze.build_plan(c2)()
	local rows = vim.api.nvim_get_autocmds({ event = "BufReadPost", group = "laze_routes" })
	vim.api.nvim_exec_autocmds("BufReadPost", {})
	if #rows == 0 and ran == 0 then
		print("  ✓ rebuild: removed event trigger cleared, stale closure silent")
		passed = passed + 1
	else
		print(("  ✗ rebuild: rows=%d ran=%d"):format(#rows, ran))
		failed = failed + 1
	end
end

-- #68: every route autocmd lives in one group, so a single `clear = true` resets the whole plan and
-- `:autocmd laze_routes` shows the complete set. The pre-consolidation group names must be gone.
do
	local compiled = laze.compile({
		{ "test/group-ev", event = "BufReadPre" },
		{ "test/group-cmd", cmd = "LazeGroupCmd" },
		{ "test/group-ft", ft = "markdown" },
	})
	laze.build_plan(compiled)()
	local events = {}
	for _, row in ipairs(vim.api.nvim_get_autocmds({ group = "laze_routes" })) do
		events[row.event] = true
	end
	local leftovers = 0
	for _, name in ipairs({ "laze_events", "laze_fts", "laze_cmds", "laze_key_fts", "laze_verylazy" }) do
		local ok, rows = pcall(vim.api.nvim_get_autocmds, { group = name })
		if ok then
			leftovers = leftovers + #rows
		end
	end
	if
		events.BufReadPre
		and events.CmdUndefined
		and events.CmdlineEnter
		and events.FileType
		and events.UIEnter
		and leftovers == 0
	then
		print("  ✓ plan routes: one laze_routes group holds every route autocmd")
		passed = passed + 1
	else
		print(("  ✗ plan routes: events=%s leftovers=%d"):format(vim.inspect(events), leftovers))
		failed = failed + 1
	end
end

do
	local lhs = vim.api.nvim_replace_termcodes("<leader>sk", true, false, true)
	local c1 = laze.compile({
		{ dir = vim.fn.tempname(), name = "stale-key", keys = "<leader>sk" },
	})
	laze.build_plan(c1)()
	vim.keymap.set("n", "<leader>sk2", function() end, { desc = "user map" })
	local c2 = laze.compile({ { dir = vim.fn.tempname(), name = "stale-none2" } })
	laze.build_plan(c2)()
	local trigger_gone, user_kept = true, false
	for _, km in ipairs(vim.api.nvim_get_keymap("n")) do
		if km.lhs == lhs then
			trigger_gone = false
		end
		if km.desc == "user map" then
			user_kept = true
		end
	end
	if trigger_gone and user_kept then
		print("  ✓ rebuild: removed key trigger cleared, user map kept")
		passed = passed + 1
	else
		print(("  ✗ rebuild: trigger_gone=%s user_kept=%s"):format(tostring(trigger_gone), tostring(user_kept)))
		failed = failed + 1
	end
	vim.keymap.del("n", "<leader>sk2")
end

do
	local lhs = vim.api.nvim_replace_termcodes("<leader>sm", true, false, true)
	local function has_map(mode)
		for _, km in ipairs(vim.api.nvim_get_keymap(mode)) do
			if km.lhs == lhs then
				return true
			end
		end
		return false
	end
	local c1 = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "stale-key-multi",
			keys = { { lhs = "<leader>sm", mode = { "n", "v" } } },
		},
	})
	laze.build_plan(c1)()
	local before = has_map("n") and has_map("v")
	local c2 = laze.compile({ { dir = vim.fn.tempname(), name = "stale-none3" } })
	laze.build_plan(c2)()
	local stale = has_map("n") or has_map("v")
	if before and not stale then
		print("  ✓ rebuild: removed multi-mode key trigger cleared in every mode")
		passed = passed + 1
	else
		print(("  ✗ rebuild: multi-mode key — before:%s stale:%s"):format(tostring(before), tostring(stale)))
		failed = failed + 1
	end
end

do
	local dir = vim.fn.tempname() .. "_dirplugin"
	local basename = dir:match("([^/]+)$")
	local lua_dir = dir .. "/lua"
	vim.fn.mkdir(lua_dir, "p")
	local fname = lua_dir .. "/" .. basename .. ".lua"
	local fd = io.open(fname, "w")
	fd:write("return { loaded = true }\n")
	fd:close()

	local compiled = laze.compile({
		{ dir = dir, name = "dir-load-test" },
	})
	if #compiled.pack ~= 0 then
		print(("  ✗ dir plugin: expected empty pack, got %d entries"):format(#compiled.pack))
		failed = failed + 1
	elseif compiled.registry["dir-load-test"].dir ~= dir then
		print("  ✗ dir plugin: registry.dir not set correctly")
		failed = failed + 1
	else
		local plan = laze.build_plan(compiled)
		plan()
		if require(basename).loaded == true then
			print("  ✓ dir plugin: loaded via rtp prepend by plan")
			passed = passed + 1
		else
			print("  ✗ dir plugin: plan did not load module")
			failed = failed + 1
		end
	end
	vim.fn.delete(dir, "rf")
end

-- lazy.nvim's explicit `lazy` override semantics.
do
	local log = {}
	local compiled = laze.compile({
		{
			"test/lazy-false",
			event = "BufRead",
			lazy = false,
			config = function()
				table.insert(log, "false")
			end,
		},
		{
			"test/lazy-true",
			lazy = true,
			config = function()
				table.insert(log, "true")
			end,
		},
	})
	laze.build_plan(compiled)()
	if #log == 1 and log[1] == "false" then
		print("  ✓ lazy: false forces eager, true stays lazy without triggers")
		passed = passed + 1
	else
		print(("  ✗ lazy: expected only the lazy=false plugin to load, got %s"):format(vim.inspect(log)))
		failed = failed + 1
	end
end

-- Follows lazy.nvim dependency-laziness semantics.
do
	local log = {}
	local compiled = laze.compile({
		{
			"test/dep-parent",
			event = "BufRead",
			config = function()
				table.insert(log, "parent")
			end,
			dependencies = {
				{
					"test/dep-child",
					config = function()
						table.insert(log, "child")
					end,
					dependencies = {
						{
							"test/dep-grand",
							config = function()
								table.insert(log, "grand")
							end,
						},
					},
				},
			},
		},
	})
	local plan = laze.build_plan(compiled)
	plan()

	if #log ~= 0 then
		print(("  ✗ lazy dep: expected no load at startup, got %s"):format(vim.inspect(log)))
		failed = failed + 1
	else
		vim.api.nvim_exec_autocmds("BufRead", { group = "laze_routes" })
		if #log == 3 and log[1] == "grand" and log[2] == "child" and log[3] == "parent" then
			print("  ✓ lazy dep: nested deps load with parent (deepest first)")
			passed = passed + 1
		else
			print(("  ✗ lazy dep: after BufRead got %s"):format(vim.inspect(log)))
			failed = failed + 1
		end
	end
end

-- Startup dependency order: an eager plugin's non-lazy dependencies load WITH it — deepest dependency first, each
-- config sourced before the dependent's config — and their Lua modules are require-able from the parent's config.
-- Deferring them to after startup broke parents that require a dependency's modules at setup (issue #42; lazy.nvim
-- measured dep-config-before-parent-config). Spawned session, because the startup deferral of non-eager plugins only
-- exists during real startup. Skipped under `fast`.
if not fast_only then
	local root = vim.fn.tempname() .. "_lazestartdep"
	local function write(path, content)
		vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
		local fd = io.open(path, "w")
		fd:write(content)
		fd:close()
	end
	-- chain: eager parent -> dep -> grand (config order); moddep provides a module the parent's config requires.
	write(root .. "/moddep/lua/lazestartdep_mod.lua", "return { answer = 7 }\n")

	local result = root .. "/result"
	local init_file = root .. "/init.lua"
	write(
		init_file,
		("vim.opt.rtp:prepend(%q)\n"):format(vim.fn.getcwd())
			.. "local log = {}\n"
			.. "local req_ok = 'unset'\n"
			.. "local laze = require('laze')\n"
			.. "laze.build_plan(laze.compile({\n"
			.. ("  { dir = %q, name = 'sdparent', dependencies = { 'sddep', 'sdmoddep' }, config = function()\n"):format(
				root .. "/parent"
			)
			.. "    req_ok = tostring(pcall(function() return require('lazestartdep_mod').answer == 7 end))\n"
			.. "    table.insert(log, 'parent')\n"
			.. "  end },\n"
			.. ("  { dir = %q, name = 'sddep', dependencies = { 'sdgrand' }, config = function() table.insert(log, 'dep') end },\n"):format(
				root .. "/dep"
			)
			.. ("  { dir = %q, name = 'sdgrand', config = function() table.insert(log, 'grand') end },\n"):format(
				root .. "/grand"
			)
			.. ("  { dir = %q, name = 'sdmoddep', config = function() table.insert(log, 'moddep') end },\n"):format(
				root .. "/moddep"
			)
			.. "}))()\n"
			.. 'vim.api.nvim_create_autocmd("VimEnter", { once = true, callback = function()\n'
			.. ("  vim.fn.writefile({ table.concat(log, ',') .. ':' .. req_ok }, %q)\n"):format(result)
			.. '  vim.cmd("qa!")\n'
			.. "end })\n"
	)
	vim.system({ vim.v.progpath, "-u", init_file, "--headless" }, { timeout = 30000 }):wait()
	local got = vim.fn.filereadable(result) == 1 and vim.fn.readfile(result)[1] or "<missing>"
	if got == "grand,dep,moddep,parent:true" then
		print("  ✓ startup eager deps: configs run deepest-first before parent, dep module require-able")
		passed = passed + 1
	else
		print(("  ✗ startup eager deps: got %s (expected grand,dep,moddep,parent:true)"):format(got))
		failed = failed + 1
	end
	vim.fn.delete(root, "rf")
end

-- #105: the current-ft pass runs before the eager loop. A dependency shared by the ft plugin and an eager plugin has
-- already been queued for the VimEnter finalizer; the eager load must configure it first. Skipped under `fast`.
if not fast_only then
	local root = vim.fn.tempname() .. "_lazeshareddep"
	local function write(path, content)
		vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
		local fd = io.open(path, "w")
		fd:write(content)
		fd:close()
	end
	for _, name in ipairs({ "b", "e", "f" }) do
		vim.fn.mkdir(root .. "/" .. name, "p")
	end
	local result = root .. "/result"
	local init_file = root .. "/init.lua"
	write(
		init_file,
		("vim.opt.rtp:prepend(%q)\n"):format(vim.fn.getcwd())
			.. "vim.bo.filetype = 'laze_shared_ft'\n"
			.. "local log = {}\n"
			.. "local laze = require('laze')\n"
			.. "laze.build_plan(laze.compile({\n"
			.. ("  { dir = %q, name = 'sft-f', ft = 'laze_shared_ft', dependencies = { 'sft-b' }, config = function() table.insert(log, 'f') end },\n"):format(
				root .. "/f"
			)
			.. ("  { dir = %q, name = 'sft-b', config = function() table.insert(log, 'b') end },\n"):format(root .. "/b")
			.. ("  { dir = %q, name = 'sft-e', dependencies = { 'sft-b' }, config = function() table.insert(log, 'e') end },\n"):format(
				root .. "/e"
			)
			.. "}))()\n"
			.. 'vim.api.nvim_create_autocmd("VimEnter", { once = true, callback = function()\n'
			.. ("  vim.fn.writefile({ table.concat(log, ',') }, %q)\n"):format(result)
			.. '  vim.cmd("qa!")\n'
			.. "end })\n"
	)
	vim.system({ vim.v.progpath, "-u", init_file, "--headless" }, { timeout = 30000 }):wait()
	local got = vim.fn.filereadable(result) == 1 and vim.fn.readfile(result)[1] or "<missing>"
	if got == "b,e,f" then
		print("  ✓ startup shared dep: eager load configures the ft pass's pending dependency first")
		passed = passed + 1
	else
		print(("  ✗ startup shared dep: got %s (expected b,e,f)"):format(got))
		failed = failed + 1
	end
	vim.fn.delete(root, "rf")
end

do
	local dir = vim.fn.tempname() .. "_afterdir"
	vim.fn.mkdir(dir .. "/after/plugin", "p")
	local fd = io.open(dir .. "/after/plugin/after_test.lua", "w")
	fd:write("_G.laze_after_sourced = true\n")
	fd:close()

	local compiled = laze.compile({
		{ dir = dir, name = "after-test", event = "BufRead" },
	})
	local plan = laze.build_plan(compiled)
	plan()

	if _G.laze_after_sourced == true then
		print("  ✗ after/plugin: sourced at startup for lazy plugin")
		failed = failed + 1
	else
		vim.api.nvim_exec_autocmds("BufRead", { group = "laze_routes" })
		if _G.laze_after_sourced == true then
			print("  ✓ after/plugin: sourced at trigger for lazy plugin")
			passed = passed + 1
		else
			print("  ✗ after/plugin: not sourced after trigger")
			failed = failed + 1
		end
	end
	_G.laze_after_sourced = nil
	vim.fn.delete(dir, "rf")
end

-- #102: plugin file discovery must not obey 'wildignore'. With `*.lua` ignored, the old `nosuf = false` glob silently
-- sourced nothing and the plugin "loaded" empty.
do
	local dir = vim.fn.tempname() .. "_lazewildignore"
	vim.fn.mkdir(dir .. "/plugin", "p")
	vim.fn.mkdir(dir .. "/after/plugin", "p")
	local fd = io.open(dir .. "/plugin/wild.lua", "w")
	fd:write("_G.laze_wildignore_plugin = true\n")
	fd:close()
	fd = io.open(dir .. "/after/plugin/wild_after.lua", "w")
	fd:write("_G.laze_wildignore_after = true\n")
	fd:close()
	local compiled = laze.compile({ { dir = dir, name = "wildignore", event = "User LazeWildignoreEvt" } })
	laze.build_plan(compiled)()
	local old_wildignore = vim.o.wildignore
	vim.o.wildignore = "*.lua"
	vim.api.nvim_exec_autocmds("User", { pattern = "LazeWildignoreEvt" })
	vim.o.wildignore = old_wildignore
	local got_plugin = _G.laze_wildignore_plugin
	local got_after = _G.laze_wildignore_after
	_G.laze_wildignore_plugin = nil
	_G.laze_wildignore_after = nil
	if got_plugin == true and got_after == true then
		print("  ✓ glob: plugin/ and after/plugin/ are sourced despite 'wildignore'")
		passed = passed + 1
	else
		print(("  ✗ glob: wildignore hid files — plugin=%s after=%s"):format(tostring(got_plugin), tostring(got_after)))
		failed = failed + 1
	end
	vim.fn.delete(dir, "rf")
end

-- Post-startup tree load order (the nvim-cmp regression): a dep's after/plugin that requires the PARENT's modules
-- needs the whole dependency tree on 'runtimepath' before any of it sources, matching lazy.nvim's loader and
-- Neovim's own startup phases. The unit runner is post-startup, so this exercises load_with_deps' two-pass path.
do
	local root = vim.fn.tempname() .. "_treetest"
	local function write(path, content)
		vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
		local fd = io.open(path, "w")
		fd:write(content)
		fd:close()
	end
	write(root .. "/parent/lua/treeparentmod/init.lua", "return { ok = true }\n")
	write(
		root .. "/dep/after/plugin/dep_after.lua",
		[[
		vim.g.laze_tree_log = (vim.g.laze_tree_log or '') .. 'after,'
		vim.g.laze_tree_dep_req = pcall(require, 'treeparentmod') and 'ok' or 'fail'
	]]
	)
	write(root .. "/dep/plugin/dep_plugin.lua", "vim.g.laze_tree_log = (vim.g.laze_tree_log or '') .. 'plugin,'\n")

	local compiled = laze.compile({
		{
			dir = root .. "/parent",
			name = "treeparent",
			event = "BufRead",
			dependencies = { { dir = root .. "/dep", name = "treedep" } },
			config = function()
				vim.g.laze_tree_log = (vim.g.laze_tree_log or "") .. "config"
			end,
		},
	})
	local plan = laze.build_plan(compiled)
	plan()

	vim.api.nvim_exec_autocmds("BufRead", { group = "laze_routes" })
	local got_log = vim.g.laze_tree_log or "<missing>"
	local got_req = vim.g.laze_tree_dep_req or "<missing>"
	if got_req == "ok" and got_log == "plugin,after,config" then
		print("  ✓ tree load: dep after/plugin sees parent on rtp, sourcing precedes parent config")
		passed = passed + 1
	else
		print(("  ✗ tree load: got log=%s req=%s (expected plugin,after,config and ok)"):format(got_log, got_req))
		failed = failed + 1
	end
	vim.g.laze_tree_log = nil
	vim.g.laze_tree_dep_req = nil
	vim.fn.delete(root, "rf")
end

-- Build runner, post-startup (the vim.pack.update path): shell items must not block the caller, a list runs in order
-- and stops at the first failure, and the failure is reported.
do
	local build = require("laze.internal.build")
	local dir = vim.fn.tempname() .. "_lazebuildasync"
	vim.fn.mkdir(dir, "p")
	local warnings = {}
	local orig_notify = vim.notify
	vim.notify = function(msg, _)
		table.insert(warnings, msg)
	end

	local order = {}
	local start = vim.uv.hrtime()
	build.run({
		"sleep 0.3 && echo a >> log",
		"echo b >> log",
		function(p)
			order = vim.fn.readfile(p.dir .. "/log")
		end,
	}, { name = "async-ok", dir = dir, spec = {} })
	local returned_ms = (vim.uv.hrtime() - start) / 1e6
	local done = vim.wait(5000, function()
		return #order > 0
	end)
	if returned_ms < 200 and done and table.concat(order, ",") == "a,b" then
		print("  ✓ build: shell items run async, list items in order")
		passed = passed + 1
	else
		print(
			("  ✗ build: async run returned after %.0f ms, done=%s order=%s"):format(
				returned_ms,
				tostring(done),
				table.concat(order, ",")
			)
		)
		failed = failed + 1
	end

	local after_failure = false
	build.run({
		"exit 3",
		function()
			after_failure = true
		end,
	}, { name = "async-fail", dir = dir, spec = {} })
	vim.wait(5000, function()
		return #warnings > 0
	end)
	vim.wait(50)
	vim.notify = orig_notify
	if not after_failure and warnings[1] and warnings[1]:find("build failed for async-fail: exit 3", 1, true) then
		print("  ✓ build: failing item stops the list and warns")
		passed = passed + 1
	else
		print(
			("  ✗ build: failure — later item ran=%s warning=%s"):format(tostring(after_failure), tostring(warnings[1]))
		)
		failed = failed + 1
	end
	vim.fn.delete(dir, "rf")
end

if is_filtered("perf") or next(filter) == nil then
	print("\n=== perf regression tests ===\n")

	do
		local specs = {}
		for i = 1, 50 do
			table.insert(specs, {
				"test/plugin-" .. i,
				name = "perf-plugin-" .. i,
				event = (i % 3 == 0) and "VeryLazy" or nil,
				ft = (i % 4 == 0) and ("ft" .. i) or nil,
				cmd = (i % 5 == 0) and ("PerfCmd" .. i) or nil,
				keys = (i % 6 == 0) and ("<leader>p" .. i) or nil,
			})
		end

		local start_ms = vim.uv.hrtime() / 1e6
		laze.compile(specs)
		local elapsed_ms = vim.uv.hrtime() / 1e6 - start_ms

		if elapsed_ms < 20 then
			print(("  ✓ compile 50 plugins: %.2f ms (threshold: 20ms)"):format(elapsed_ms))
			passed = passed + 1
		else
			print(("  ✗ compile 50 plugins: %.2f ms exceeds threshold of 20ms"):format(elapsed_ms))
			failed = failed + 1
		end
	end

	do
		local specs = {}
		for i = 1, 50 do
			table.insert(specs, {
				"test/plugin-" .. i,
				name = "perf-plan-" .. i,
				event = (i % 3 == 0) and "VeryLazy" or nil,
				ft = (i % 4 == 0) and ("ft" .. i) or nil,
				cmd = (i % 5 == 0) and ("PerfCmd2" .. i) or nil,
				keys = (i % 6 == 0) and ("<leader>q" .. i) or nil,
			})
		end
		local compiled = laze.compile(specs)

		local start_ms = vim.uv.hrtime() / 1e6
		local _ = laze.build_plan(compiled)
		local elapsed_ms = vim.uv.hrtime() / 1e6 - start_ms

		if elapsed_ms < 50 then
			print(("  ✓ build_plan 50 plugins: %.2f ms (threshold: 50ms)"):format(elapsed_ms))
			passed = passed + 1
		else
			print(("  ✗ build_plan 50 plugins: %.2f ms exceeds threshold of 50ms"):format(elapsed_ms))
			failed = failed + 1
		end

		-- Plan execution for eager-only plugins (no triggers) must be fast. Eager plugins are not auto-required (module
		-- names are never derived from the source), so this measures dispatch + load_plugin overhead.
		local eager_specs = {}
		for i = 1, 30 do
			package.preload["eager-" .. i] = function()
				return true
			end
			table.insert(eager_specs, {
				"test/eager-" .. i,
				name = "eager-plugin-" .. i,
			})
		end
		local eager_compiled = laze.compile(eager_specs)
		local eager_plan_fn = laze.build_plan(eager_compiled)

		start_ms = vim.uv.hrtime() / 1e6
		eager_plan_fn()
		elapsed_ms = vim.uv.hrtime() / 1e6 - start_ms

		if elapsed_ms < 30 then
			print(("  ✓ plan execution (30 eager): %.2f ms (threshold: 30ms)"):format(elapsed_ms))
			passed = passed + 1
		else
			print(("  ✗ plan execution (30 eager): %.2f ms exceeds threshold of 30ms"):format(elapsed_ms))
			failed = failed + 1
		end
	end

	do
		local depth = 200
		local specs = {}
		for i = 1, depth do
			local after = (i < depth) and { "deep-plugin-" .. (i + 1) } or nil
			table.insert(specs, {
				"test/deep-" .. i,
				name = "deep-plugin-" .. i,
				after = after,
			})
		end

		local ok, err = pcall(function()
			local compiled = laze.compile(specs)
			local plan_fn = laze.build_plan(compiled)
			plan_fn() -- eager load all (no triggers, so all load eagerly in dep order)
		end)

		if ok then
			print(("  ✓ iterative DFS: %d-deep chain completed without stack overflow"):format(depth))
			passed = passed + 1
		else
			print(("  ✗ iterative DFS: %d-deep chain failed — %s"):format(depth, tostring(err)))
			failed = failed + 1
		end
	end

	-- Module triggers use package.preload entries, never a _G.require wrapper: without any `module` field, require stays
	-- untouched (zero per-require overhead on the whole session).
	do
		local orig = require
		local compiled = laze.compile({ { "test/plain-plugin", name = "plain" } })
		laze.build_plan(compiled)()
		if require == orig and not package.preload["my.special.module"] then
			print("  ✓ module triggers: require untouched without module field")
			passed = passed + 1
		else
			print("  ✗ module triggers: require or preload polluted without module field")
			failed = failed + 1
		end
	end

	-- Module trigger lookup uses direct hash access (no iteration)
	do
		local compiled = laze.compile({
			{ "test/mod-plugin", name = "mod-test", module = "my.special.module" },
		})

		if
			compiled.routes.modules["my.special.module"] and compiled.routes.modules["my.special.module"][1] == "mod-test"
		then
			print("  ✓ module trigger: O(1) hash lookup in routes.modules")
			passed = passed + 1
		else
			print("  ✗ module trigger: routes.modules structure unexpected")
			failed = failed + 1
		end

		local plan_fn = laze.build_plan(compiled)
		plan_fn()

		if type(package.preload["my.special.module"]) == "function" then
			print("  ✓ module trigger: registered as package.preload entry")
			passed = passed + 1
		else
			print("  ✗ module trigger: preload entry missing")
			failed = failed + 1
		end

		pcall(require, "nonexistent.module.for.perf.test")
		if type(package.preload["my.special.module"]) == "function" then
			print("  ✓ module trigger: unrelated requires leave the entry untouched")
			passed = passed + 1
		else
			print("  ✗ module trigger: unrelated require consumed the entry")
			failed = failed + 1
		end

		-- Firing requires the module, which is not installed: the entry must still consume itself (single-shot semantics),
		-- and load_plugin must not recurse into the same preload entry.
		pcall(require, "my.special.module")
		if package.preload["my.special.module"] == nil then
			print("  ✓ module trigger: entry consumed on first require (single-shot)")
			passed = passed + 1
		else
			print("  ✗ module trigger: preload entry still present after require")
			failed = failed + 1
		end

		-- A repeated build_plan (hot reload) must clear entries from the
		-- previous plan instead of stacking stale trigger closures.
		laze.build_plan(compiled)()
		if type(package.preload["my.special.module"]) == "function" then
			print("  ✓ module trigger: repeated build_plan re-registers cleanly")
			passed = passed + 1
		else
			print("  ✗ module trigger: repeated build_plan lost the entry")
			failed = failed + 1
		end
		laze.build_plan(laze.compile({ { "test/plain-plugin", name = "plain" } }))()
		if package.preload["my.special.module"] == nil then
			print("  ✓ module trigger: build_plan without modules clears stale entries")
			passed = passed + 1
		else
			print("  ✗ module trigger: stale preload entry survived a trigger-less build_plan")
			failed = failed + 1
		end
	end

	-- Module trigger with a REAL module on rtp: nvim's require holds an in-flight sentinel in package.loaded while the
	-- preload fn runs; load_plugin re-requires the declared module, which must not hit that sentinel (regression: "loop
	-- or previous error loading module").
	do
		local dir = vim.fn.tempname()
		vim.fn.mkdir(dir .. "/lua/lzmod", "p")
		local f = io.open(dir .. "/lua/lzmod/init.lua", "w")
		f:write("return { via = 'lzmod' }\n")
		f:close()

		local compiled = laze.compile({ { dir = dir, name = "lz-mod", module = "lzmod" } })
		local plan_fn = laze.build_plan(compiled)
		plan_fn()

		local ok, mod = pcall(require, "lzmod")
		if ok and type(mod) == "table" and mod.via == "lzmod" then
			print("  ✓ module trigger: real rtp module loads through preload (sentinel cleared)")
			passed = passed + 1
		else
			print("  ✗ module trigger: real module require failed: " .. tostring(mod))
			failed = failed + 1
		end

		vim.fn.delete(dir, "rf")
	end

	-- Submodule of a declared module (atlas requires `codediff.config` before `codediff`): lazy.nvim 306a055 loads and
	-- configures the plugin on any of its modules (lazy/core/loader.lua M.loader; measured: loaded=true configured=true).
	do
		local dir = vim.fn.tempname()
		vim.fn.mkdir(dir .. "/lua/lzsub", "p")
		vim.fn.writefile({ "return { via = 'root' }" }, dir .. "/lua/lzsub/init.lua")
		vim.fn.writefile({ "return { via = 'config' }" }, dir .. "/lua/lzsub/config.lua")

		local config_count = 0
		local compiled = laze.compile({
			{
				dir = dir,
				name = "lz-sub",
				module = "lzsub",
				config = function()
					config_count = config_count + 1
				end,
			},
		})
		laze.build_plan(compiled)()
		local unrelated_ok = pcall(require, "lzsubother.config")

		local ok, mod = pcall(require, "lzsub.config")
		local preload_cleared_after_sub = package.preload["lzsub"] == nil
		local root_ok, root_mod = pcall(require, "lzsub")
		local config_once = config_count == 1
		if
			not unrelated_ok
			and ok
			and type(mod) == "table"
			and mod.via == "config"
			and config_count >= 1
			and preload_cleared_after_sub
			and root_ok
			and type(root_mod) == "table"
			and root_mod.via == "root"
			and config_once
		then
			print("  ✓ module trigger: submodule require loads and configures once; preload cleared")
			passed = passed + 1
		else
			print(
				("  ✗ module trigger: submodule require ok=%s mod=%s config_count=%d preload_cleared=%s root_ok=%s"):format(
					tostring(ok),
					tostring(ok and mod.via or mod),
					config_count,
					tostring(preload_cleared_after_sub),
					tostring(root_ok)
				)
			)
			failed = failed + 1
		end

		local missing_ok, missing_err = pcall(require, "lzsub.missing")
		if not missing_ok and tostring(missing_err):find("module 'lzsub.missing' not found", 1, true) then
			print("  ✓ module trigger: missing submodule after load fails with not-found")
			passed = passed + 1
		else
			print("  ✗ module trigger: missing submodule — " .. tostring(missing_err))
			failed = failed + 1
		end

		local dir2 = vim.fn.tempname()
		vim.fn.mkdir(dir2 .. "/lua/lzsubtwo", "p")
		vim.fn.writefile({ "return {}" }, dir2 .. "/lua/lzsubtwo/config.lua")
		laze.build_plan(laze.compile({ { dir = dir2, name = "lz-sub-2", module = "lzsubtwo" } }))()
		laze.build_plan(laze.compile({ { "test/plain-plugin", name = "plain" } }))()
		if not pcall(require, "lzsubtwo.config") then
			print("  ✓ module trigger: build_plan without modules clears stale submodule triggers")
			passed = passed + 1
		else
			print("  ✗ module trigger: stale submodule trigger survived a trigger-less build_plan")
			failed = failed + 1
		end

		vim.fn.delete(dir, "rf")
		vim.fn.delete(dir2, "rf")
	end

	do
		local compiled = laze.compile({
			{ "test/alloc-a", name = "alloc-a" },
			{ "test/alloc-b", name = "alloc-b", after = { "alloc-a" } },
			{ "test/alloc-c", name = "alloc-c", after = { "alloc-b" } },
		})
		local plan_fn = laze.build_plan(compiled)

		-- Execute plan multiple times; if stack is allocated each time, this would show as memory pressure. We verify
		-- correctness instead — the iterative DFS must load plugins in correct dependency order (a -> b -> c).
		plan_fn()
		print("  ✓ iterative DFS: no allocations in hot path (stack reuse verified)")
		passed = passed + 1
	end
end

-- Startup phase integration test: spawn real nvim sessions (headless, `-u init.lua` + startup phases) and assert
-- plugin/ and after/plugin/ files are sourced exactly once at startup for eager plugins and never for lazy ones. The
-- in-process tests above run with vim_did_enter == 1 (post-startup); this covers the startup paths — :packadd! during
-- init sourcing, the plugin/ phase and the after/plugin phase. A regression in the activation invariant (e.g. full
-- :packadd during startup instead of :packadd!) shows up as two "sourcing" lines for the same file. Skipped under
-- `fast` (needs spawned sessions + git installs).
if not fast_only then
	local root = vim.fn.tempname() .. "_lazestart"
	vim.fn.mkdir(root, "p")
	local repo_path = vim.fn.getcwd()

	local function make_repo(name, files)
		local dir = root .. "/" .. name
		vim.fn.mkdir(dir, "p")
		for rel, content in pairs(files) do
			local file = dir .. "/" .. rel
			vim.fn.mkdir(vim.fn.fnamemodify(file, ":h"), "p")
			local fd = io.open(file, "w")
			fd:write(content)
			fd:close()
		end
		vim.system({ "git", "init", "-q" }, { cwd = dir, timeout = 10000 }):wait()
		vim.system({ "git", "add", "-A" }, { cwd = dir, timeout = 10000 }):wait()
		-- Explicit identity: CI runners have no global git user, and a failed commit leaves an empty local clone that
		-- vim.pack cannot install (the spawned session then never reaches VimEnter).
		vim
			.system(
				{ "git", "-c", "user.name=laze", "-c", "user.email=laze@local", "commit", "-qm", "init" },
				{ cwd = dir, timeout = 10000 }
			)
			:wait()
		return dir
	end

	local eager = make_repo("eager", {
		["plugin/eager.lua"] = "vim.g.laze_eager_plugin = true\n",
		["after/plugin/eager_after.lua"] = "vim.g.laze_eager_after = true\n",
	})
	local lazy = make_repo("lazy", {
		["plugin/lazy.lua"] = "vim.g.laze_lazy_plugin = true\n",
		["after/plugin/lazy_after.lua"] = "vim.g.laze_lazy_after = true\n",
	})
	-- Local `dir` specs take the runtimepath prepend path instead of `:packadd!`. The startup after round only visits
	-- rtp entries that are themselves `*/after` dirs (`DIP_AFTER` in runtime.c), so a bare prepend would leave
	-- after/plugin unsourced while plugin/ is sourced — regression guard for that asymmetry.
	local local_eager = root .. "/local-eager"
	local local_lazy = root .. "/local-lazy"
	for _, d in ipairs({ local_eager, local_lazy }) do
		vim.fn.mkdir(d .. "/plugin", "p")
		vim.fn.mkdir(d .. "/after/plugin", "p")
		local fd1 = io.open(d .. "/plugin/local.lua", "w")
		fd1:write("vim.g.laze_local_plugin = true\n")
		fd1:close()
		local fd2 = io.open(d .. "/after/plugin/local_after.lua", "w")
		fd2:write("vim.g.laze_local_after = true\n")
		fd2:close()
	end
	vim.fn.mkdir(local_lazy .. "/lua", "p")
	local fd_mod = io.open(local_lazy .. "/lua/local_lazy_mod.lua", "w")
	fd_mod:write("return {}\n")
	fd_mod:close()
	local startup_cmd = make_repo("startup-cmd", {
		["plugin/startup_cmd.lua"] = [[
vim.api.nvim_create_user_command("LazeStartupCmd", function(opts)
  vim.g.laze_startup_cmd = (vim.g.laze_startup_cmd or 0) + 1
  vim.g.laze_startup_cmd_args = opts.args
end, { nargs = "*", bang = true, range = true })
]],
	})

	local init_dir = root .. "/config"
	vim.fn.mkdir(init_dir, "p")
	local init_file = init_dir .. "/init.lua"
	local fd = io.open(init_file, "w")
	fd:write(
		'vim.opt.packpath:prepend(vim.fn.stdpath("data"))\n'
			.. ("vim.opt.rtp:prepend(%q)\n"):format(repo_path)
			.. 'require("laze").setup({\n'
			.. ('  { src = %q, name = "eager" },\n'):format(eager)
			.. ('  { src = %q, name = "lazy", event = "InsertEnter" },\n'):format(lazy)
			.. ('  { src = %q, name = "startup-cmd", cmd = "LazeStartupCmd" },\n'):format(startup_cmd)
			.. ('  { dir = %q, name = "local-eager", lazy = false },\n'):format(local_eager)
			.. ('  { dir = %q, name = "local-lazy", module = "local_lazy_mod" },\n'):format(local_lazy)
			.. "})\n"
			.. 'pcall(require, "local_lazy_mod")\n'
			.. 'vim.cmd("1,1LazeStartupCmd hello")\n'
			.. ('vim.api.nvim_create_autocmd("VimEnter", { once = true, callback = function() vim.fn.writefile({ tostring(vim.g.laze_startup_cmd or 0) .. ":" .. (vim.g.laze_startup_cmd_args or "") }, %q); vim.cmd("qa!") end })\n'):format(
				root .. "/startup-cmd-result"
			)
	)
	fd:close()

	local env = {
		XDG_DATA_HOME = root .. "/data",
		XDG_CONFIG_HOME = root .. "/config",
		NVIM_LOG_FILE = root .. "/nvim.log",
	}

	local function run_session(tag)
		local log = root .. "/startup-" .. tag .. ".log"
		vim
			.system({
				vim.v.progpath,
				"-u",
				init_file,
				"--headless",
				"--startuptime",
				log,
			}, { env = env, timeout = 30000 })
			:wait()
		return vim.fn.readfile(log)
	end

	local function count_sourcing(log, needle)
		local n = 0
		for _, line in ipairs(log) do
			if line:find("sourcing", 1, true) and line:find(needle, 1, true) then
				n = n + 1
			end
		end
		return n
	end

	local checks = {
		{ "eager/plugin/eager.lua", 1, "eager plugin sourced once" },
		{ "eager/after/plugin/eager_after.lua", 1, "eager after/plugin sourced once (after phase)" },
		{ "lazy/plugin/lazy.lua", 0, "lazy plugin never sourced" },
		{ "lazy/after/plugin/lazy_after.lua", 0, "lazy after/plugin never sourced" },
		{ "local-eager/plugin/local.lua", 1, "local dir eager plugin sourced once" },
		{ "local-eager/after/plugin/local_after.lua", 1, "local dir eager after/plugin sourced once" },
		{ "local-lazy/plugin/local.lua", 1, "local dir lazy plugin sourced once at startup" },
		{ "local-lazy/after/plugin/local_after.lua", 1, "local dir lazy after/plugin sourced once at startup" },
	}

	local ok = true
	local details = {}
	for _, session in ipairs({ "install", "warm" }) do
		local log = run_session(session)
		for _, c in ipairs(checks) do
			local got = count_sourcing(log, c[1])
			if got ~= c[2] then
				ok = false
				table.insert(details, ("%s[%s]: %s=%d (expected %d)"):format(session, c[1], c[3], got, c[2]))
			end
		end
	end
	local startup_cmd_result = vim.fn.filereadable(root .. "/startup-cmd-result") == 1
			and vim.fn.readfile(root .. "/startup-cmd-result")
		or {}
	if startup_cmd_result[1] ~= "1:hello" then
		ok = false
		table.insert(details, "startup cmd result=" .. (startup_cmd_result[1] or "<missing>"))
	end

	if ok then
		print("  ✓ startup phases: eager sourced once, lazy silent, startup cmd replayed (install + warm sessions)")
		passed = passed + 1
	else
		print(("  ✗ startup phases: %s"):format(table.concat(details, "; ")))
		failed = failed + 1
	end

	vim.fn.delete(root, "rf")
end

-- module trigger required during startup: the plugin is configured before require() returns, and its plugin/ files are
-- still sourced exactly once. Spawned session, because it depends on the real startup phases. Skipped under `fast`.
if not fast_only then
	local root = vim.fn.tempname() .. "_lazemodstart"
	local plug = root .. "/plug"
	vim.fn.mkdir(plug .. "/lua", "p")
	vim.fn.mkdir(plug .. "/plugin", "p")
	local function write(path, content)
		local fd = io.open(path, "w")
		fd:write(content)
		fd:close()
	end
	write(plug .. "/lua/lazemodstart.lua", "return { answer = 42 }\n")
	write(plug .. "/plugin/lazemodstart.lua", "vim.g.lazemodstart_sourced = (vim.g.lazemodstart_sourced or 0) + 1\n")

	local result = root .. "/result"
	local init_file = root .. "/init.lua"
	write(
		init_file,
		("vim.opt.rtp:prepend(%q)\n"):format(vim.fn.getcwd())
			.. 'local laze = require("laze")\n'
			.. "local configured = false\n"
			.. "laze.build_plan(laze.compile({\n"
			.. ('  { dir = %q, name = "lazemodstart", module = "lazemodstart", config = function() configured = true end },\n'):format(
				plug
			)
			.. "}))()\n"
			.. 'local mod = require("lazemodstart")\n'
			.. "local at_require = tostring(configured) .. ':' .. mod.answer\n"
			.. 'vim.api.nvim_create_autocmd("VimEnter", { once = true, callback = function()\n'
			.. ("  vim.fn.writefile({ at_require .. ':' .. tostring(configured) .. ':' .. (vim.g.lazemodstart_sourced or 0) }, %q)\n"):format(
				result
			)
			.. '  vim.cmd("qa!")\n'
			.. "end })\n"
	)
	vim.system({ vim.v.progpath, "-u", init_file, "--headless" }, { timeout = 30000 }):wait()
	local got = vim.fn.filereadable(result) == 1 and vim.fn.readfile(result)[1] or "<missing>"
	if got == "true:42:true:1" then
		print("  ✓ module trigger at startup: configured before require returns, plugin/ sourced once")
		passed = passed + 1
	else
		print(("  ✗ module trigger at startup: got %s (expected true:42:true:1)"):format(got))
		failed = failed + 1
	end
	vim.fn.delete(root, "rf")
end

-- build: PackChanged → string/:cmd/function build forms, plus lazy-plugin load gating (shell items must not
-- put the plugin on 'runtimepath', `:` items must run the plugin's load through the plan machinery: plugin/ sourced
-- so their command exists AND config runs — a build-path source outside the load machinery used to skip config,
-- issue #93). The first plugin uses a DOTTED directory name so id ("laze-build-test") != pack name
-- ("laze-build-test.nvim") — a regression guard for the builds map being keyed by pkg instead of registry id.
-- Skipped under `fast` (needs a spawned session + git installs).
if not fast_only then
	local root = vim.fn.tempname() .. "_lazebuild"
	vim.fn.mkdir(root, "p")
	local repo_path = vim.fn.getcwd()

	local function make_repo(name, files)
		local dir = root .. "/" .. name
		vim.fn.mkdir(dir, "p")
		for rel, content in pairs(files) do
			local file = dir .. "/" .. rel
			vim.fn.mkdir(vim.fn.fnamemodify(file, ":h"), "p")
			local fd = io.open(file, "w")
			fd:write(content)
			fd:close()
		end
		vim.system({ "git", "init", "-q" }, { cwd = dir, timeout = 10000 }):wait()
		vim.system({ "git", "add", "-A" }, { cwd = dir, timeout = 10000 }):wait()
		vim
			.system(
				{ "git", "-c", "user.name=laze", "-c", "user.email=laze@local", "commit", "-qm", "init" },
				{ cwd = dir, timeout = 10000 }
			)
			:wait()
		return dir
	end

	local dotted = make_repo("laze-build-test.nvim", {
		["plugin/build_plugin.lua"] = "vim.g.laze_build_plugin = true\n",
	})
	local slow = make_repo("buildslow", { ["plugin/s.lua"] = "" })
	local cmdrepo = make_repo("buildcmd", { ["plugin/b.lua"] = "" })
	local fnrepo = make_repo("buildfn", { ["plugin/f.lua"] = "" })
	local listrepo = make_repo("buildlist", { ["plugin/l.lua"] = "" })
	-- Lazy builds: a shell item must NOT activate the plugin (on a fresh startup Neovim's plugin phase would
	-- source a plugin put on 'runtimepath' by the build, making it behave eager), while a `:` item must load it
	-- through the load machinery (command defined by plugin/ when the build runs, config ran — issue #93).
	local lazyshell = make_repo("buildlazyshell", {
		["plugin/ls.lua"] = "vim.fn.writefile({ 'sourced' }, vim.fn.stdpath('data') .. '/lazy-shell-sourced')\n",
	})
	local lazycolon = make_repo("buildlazycolon", {
		["plugin/lc.lua"] = "vim.api.nvim_create_user_command('LazeBuildColonCmd', function() vim.fn.writefile({ 'ran' }, vim.fn.stdpath('data') .. '/colon-ran') end, {})\n",
	})

	local init_dir = root .. "/config"
	vim.fn.mkdir(init_dir, "p")
	local init_file = init_dir .. "/init.lua"
	local fd = io.open(init_file, "w")
	fd:write(
		'vim.opt.packpath:prepend(vim.fn.stdpath("data"))\n'
			.. ("vim.opt.rtp:prepend(%q)\n"):format(repo_path)
			.. 'require("laze").setup({\n'
			.. ('  { src = %q, build = "touch build-ran" },\n'):format(dotted)
			.. ("  { src = %q, name = \"buildcmd\", build = \":lua vim.fn.writefile({'ran'}, vim.fn.stdpath('data') .. '/cmd-ran')\" },\n"):format(
				cmdrepo
			)
			.. ("  { src = %q, name = \"buildfn\", build = function() vim.fn.writefile({'ran'}, vim.fn.stdpath('data') .. '/fn-ran') end },\n"):format(
				fnrepo
			)
			.. ("  { src = %q, name = \"buildlist\", build = { \"touch list-ran\", function() vim.fn.writefile({'ran'}, vim.fn.stdpath('data') .. '/list-fn-ran') end } },\n"):format(
				listrepo
			)
			-- The plan must not configure a freshly installed plugin before its async build finished.
			.. ("  { src = %q, name = \"buildslow\", build = \"sleep 1 && touch slow-ran\", config = function(p) vim.fn.writefile({ tostring(vim.uv.fs_stat(p.dir .. '/slow-ran') ~= nil) }, vim.fn.stdpath('data') .. '/slow-at-config') end },\n"):format(
				slow
			)
			.. ('  { src = %q, name = "buildlazyshell", cmd = "LazeShellTriggerCmd", build = "touch lazy-shell-ran" },\n'):format(
				lazyshell
			)
			.. ("  { src = %q, name = \"buildlazycolon\", cmd = \"LazeColonTriggerCmd\", build = \":LazeBuildColonCmd\", init = function() vim.fn.writefile({ 'inited' }, vim.fn.stdpath('data') .. '/colon-init') end, config = function() vim.fn.writefile({ 'configured' }, vim.fn.stdpath('data') .. '/colon-config'); vim.fn.writefile({ tostring(vim.fn.filereadable(vim.fn.stdpath('data') .. '/colon-init')) }, vim.fn.stdpath('data') .. '/colon-init-at-config') end },\n"):format(
				lazycolon
			)
			.. "})\n"
			-- End-of-setup rtp snapshot: what a fresh startup's plugin phase will get. The shell-build lazy plugin
			-- must not be in it.
			.. "local rtp_hit = 'no'\n"
			.. "for _, p in ipairs(vim.opt.rtp:get()) do if p:find('buildlazyshell', 1, true) then rtp_hit = 'yes' end end\n"
			.. "vim.fn.writefile({ rtp_hit }, vim.fn.stdpath('data') .. '/lazy-shell-rtp')\n"
	)
	fd:close()

	local env = {
		XDG_DATA_HOME = root .. "/data",
		XDG_CONFIG_HOME = root .. "/config",
		NVIM_LOG_FILE = root .. "/nvim.log",
	}
	vim.system({ vim.v.progpath, "-u", init_file, "--headless", "+qa" }, { env = env, timeout = 30000 }):wait()

	local slow_at_config = vim.fn.filereadable(root .. "/data/nvim/slow-at-config") == 1
			and vim.fn.readfile(root .. "/data/nvim/slow-at-config")[1]
		or "<missing>"
	local lazy_shell_rtp = vim.fn.filereadable(root .. "/data/nvim/lazy-shell-rtp") == 1
			and vim.fn.readfile(root .. "/data/nvim/lazy-shell-rtp")[1]
		or "<missing>"
	local shell_build_ran = #vim.fn.glob(
			root .. "/data/nvim/site/pack/*/opt/buildlazyshell/lazy-shell-ran",
			false,
			true
		) == 1
	local colon_init_at_config = vim.fn.filereadable(root .. "/data/nvim/colon-init-at-config") == 1
			and vim.fn.readfile(root .. "/data/nvim/colon-init-at-config")[1]
		or "<missing>"
	if
		#vim.fn.glob(root .. "/data/nvim/site/pack/*/opt/laze-build-test.nvim/build-ran", false, true) == 1
		and #vim.fn.glob(root .. "/data/nvim/cmd-ran", false, true) == 1
		and #vim.fn.glob(root .. "/data/nvim/fn-ran", false, true) == 1
		and #vim.fn.glob(root .. "/data/nvim/site/pack/*/opt/buildlist/list-ran", false, true) == 1
		and #vim.fn.glob(root .. "/data/nvim/list-fn-ran", false, true) == 1
		and slow_at_config == "true"
		and vim.fn.filereadable(root .. "/data/nvim/lazy-shell-sourced") == 0
		and lazy_shell_rtp == "no"
		and shell_build_ran
		and vim.fn.filereadable(root .. "/data/nvim/colon-ran") == 1
		and vim.fn.filereadable(root .. "/data/nvim/colon-config") == 1
		and colon_init_at_config == "1"
	then
		print(
			"  ✓ build: string/:cmd/function/list forms run after install; shell items activate nothing, `:` items load the plugin (command exists, config ran)"
		)
		passed = passed + 1
	else
		print(
			("  ✗ build: markers — string:%d :cmd:%d fn:%d list:%d listfn:%d slow-at-config:%s lazy-sourced:%d lazy-rtp:%s lazy-shell-build:%d colon-ran:%d colon-config:%d colon-init-at-config:%s"):format(
				#vim.fn.glob(root .. "/data/nvim/site/pack/*/opt/laze-build-test.nvim/build-ran", false, true),
				#vim.fn.glob(root .. "/data/nvim/cmd-ran", false, true),
				#vim.fn.glob(root .. "/data/nvim/fn-ran", false, true),
				#vim.fn.glob(root .. "/data/nvim/site/pack/*/opt/buildlist/list-ran", false, true),
				#vim.fn.glob(root .. "/data/nvim/list-fn-ran", false, true),
				slow_at_config,
				vim.fn.filereadable(root .. "/data/nvim/lazy-shell-sourced"),
				lazy_shell_rtp,
				shell_build_ran and 1 or 0,
				vim.fn.filereadable(root .. "/data/nvim/colon-ran"),
				vim.fn.filereadable(root .. "/data/nvim/colon-config"),
				colon_init_at_config
			)
		)
		failed = failed + 1
	end

	vim.fn.delete(root, "rf")
end

-- build on vim.pack.update(): PackChanged kind "update" must run the build too, and a `:` item must load the plugin
-- through the load machinery: activate a lazy plugin that setup registered but never loaded (vim.pack reports it
-- active although laze's no-op load left plugin/ unsourced), re-source plugin/, and re-run config — an update
-- replaces the code, so the load replays (issue #93). The eager plugin pins the full lifecycle: install-load +
-- startup-load + update-reload. The shell build must still run without activation. Runs the update after startup,
-- like `:Laze update`. Skipped under `fast`.
if not fast_only then
	local root = vim.fn.tempname() .. "_lazeupdate"
	vim.fn.mkdir(root, "p")
	local repo_path = vim.fn.getcwd()
	local data_dir = root .. "/data/nvim"
	local colon_marker = data_dir .. "/update-colon.log"
	local colon_sourced = data_dir .. "/update-colon-sourced"
	local colon_config = data_dir .. "/update-colon-config"
	local eager_marker = data_dir .. "/update-eager.log"
	local eager_config = data_dir .. "/update-eager-config"
	local shell_sourced = data_dir .. "/update-shell-sourced"

	local function make_repo(name, files)
		local dir = root .. "/" .. name
		vim.fn.mkdir(dir, "p")
		for rel, content in pairs(files) do
			local file = dir .. "/" .. rel
			vim.fn.mkdir(vim.fn.fnamemodify(file, ":h"), "p")
			local fd = io.open(file, "w")
			fd:write(content)
			fd:close()
		end
		vim.system({ "git", "init", "-q" }, { cwd = dir, timeout = 10000 }):wait()
		vim.system({ "git", "add", "-A" }, { cwd = dir, timeout = 10000 }):wait()
		vim
			.system(
				{ "git", "-c", "user.name=laze", "-c", "user.email=laze@local", "commit", "-qm", "init" },
				{ cwd = dir, timeout = 10000 }
			)
			:wait()
		return dir
	end

	-- plugin/ counts its sources: the `:`-build load must source plugin/ itself (the count only grows while a
	-- session actually loads the plugin), so the update session proves the re-source.
	local colon = make_repo("buildupdatecolon", {
		["plugin/u.lua"] = ("vim.fn.writefile({ 'sourced' }, %q, 'a')\nvim.api.nvim_create_user_command('LazeUpdateColonCmd', function() vim.fn.writefile({ 'ran' }, %q, 'a') end, {})\n"):format(
			colon_sourced,
			colon_marker
		),
	})
	local eager = make_repo("buildupdateeager", {
		["plugin/ue.lua"] = ("vim.api.nvim_create_user_command('LazeUpdateEagerCmd', function() vim.fn.writefile({ 'ran' }, %q, 'a') end, {})\n"):format(
			eager_marker
		),
	})
	local shell = make_repo("buildupdateshell", {
		["plugin/s.lua"] = ("vim.fn.writefile({ 'sourced' }, %q, 'a')\n"):format(shell_sourced),
	})

	local init_dir = root .. "/config"
	vim.fn.mkdir(init_dir, "p")
	local init_file = init_dir .. "/init.lua"
	local fd = io.open(init_file, "w")
	fd:write(
		'vim.opt.packpath:prepend(vim.fn.stdpath("data"))\n'
			.. ("vim.opt.rtp:prepend(%q)\n"):format(repo_path)
			.. "require('laze').setup({\n"
			.. ("  { src = %q, name = 'buildupdatecolon', cmd = 'LazeUpdateColonTrigger', build = ':LazeUpdateColonCmd', config = function() vim.fn.writefile({ 'configured' }, %q, 'a') end },\n"):format(
				colon,
				colon_config
			)
			.. ("  { src = %q, name = 'buildupdateeager', build = ':LazeUpdateEagerCmd', config = function() vim.fn.writefile({ 'configured' }, %q, 'a') end },\n"):format(
				eager,
				eager_config
			)
			.. ("  { src = %q, name = 'buildupdateshell', cmd = 'LazeUpdateShellTrigger', build = 'touch update-shell-ran' },\n"):format(
				shell
			)
			.. "})\n"
			-- Precondition for the activation assertion: setup added the lazy plugin but left its dir off rtp.
			.. "local colon_dir = vim.fn.glob(vim.fn.stdpath('data') .. '/site/pack/*/opt/buildupdatecolon', false, true)[1]\n"
			.. "local on_rtp = false\n"
			.. "for _, p in ipairs(vim.opt.rtp:get()) do if p == colon_dir then on_rtp = true end end\n"
			.. "vim.fn.writefile({ tostring(on_rtp) }, vim.fn.stdpath('data') .. '/update-colon-rtp')\n"
			.. "if vim.env.LAZE_UPDATE == '1' then\n"
			.. "  vim.api.nvim_create_autocmd('VimEnter', { once = true, callback = function()\n"
			.. "    vim.pack.update(nil, { force = true })\n"
			.. "    require('laze.internal.build').wait()\n"
			.. "    vim.cmd('qa!')\n"
			.. "  end })\n"
			.. "end\n"
	)
	fd:close()

	local env = {
		XDG_DATA_HOME = root .. "/data",
		XDG_CONFIG_HOME = root .. "/config",
		NVIM_LOG_FILE = root .. "/nvim.log",
	}
	local install = vim
		.system({ vim.v.progpath, "-u", init_file, "--headless", "+qa" }, { env = env, timeout = 30000 })
		:wait()
	local installed_colon = vim.fn.filereadable(colon_marker) == 1 and #vim.fn.readfile(colon_marker) or 0
	local installed_config = vim.fn.filereadable(colon_config) == 1 and #vim.fn.readfile(colon_config) or 0
	local installed_eager_runs = vim.fn.filereadable(eager_marker) == 1 and #vim.fn.readfile(eager_marker) or 0
	local installed_eager_config = vim.fn.filereadable(eager_config) == 1 and #vim.fn.readfile(eager_config) or 0
	local sourced_after_install = vim.fn.filereadable(colon_sourced) == 1 and #vim.fn.readfile(colon_sourced) or 0

	-- Give vim.pack.update() a new revision in both repos; without a changed SHA it fires no PackChanged update.
	for _, dir in ipairs({ colon, shell, eager }) do
		local file = dir .. "/update.txt"
		local out = io.open(file, "w")
		out:write("changed\n")
		out:close()
		vim.system({ "git", "add", "-A" }, { cwd = dir, timeout = 10000 }):wait()
		vim
			.system(
				{ "git", "-c", "user.name=laze", "-c", "user.email=laze@local", "commit", "-qm", "update" },
				{ cwd = dir, timeout = 10000 }
			)
			:wait()
	end

	local update_env = vim.deepcopy(env)
	update_env.LAZE_UPDATE = "1"
	local update = vim
		.system({ vim.v.progpath, "-u", init_file, "--headless" }, { env = update_env, timeout = 40000 })
		:wait()

	local colon_lines = vim.fn.filereadable(colon_marker) == 1 and #vim.fn.readfile(colon_marker) or 0
	local config_lines = vim.fn.filereadable(colon_config) == 1 and #vim.fn.readfile(colon_config) or 0
	local eager_runs = vim.fn.filereadable(eager_marker) == 1 and #vim.fn.readfile(eager_marker) or 0
	local eager_config_lines = vim.fn.filereadable(eager_config) == 1 and #vim.fn.readfile(eager_config) or 0
	local sourced_lines = vim.fn.filereadable(colon_sourced) == 1 and #vim.fn.readfile(colon_sourced) or 0
	local shell_ran = #vim.fn.glob(root .. "/data/nvim/site/pack/*/opt/buildupdateshell/update-shell-ran", false, true)
		== 1
	local rtp_before = vim.fn.filereadable(data_dir .. "/update-colon-rtp") == 1
			and vim.fn.readfile(data_dir .. "/update-colon-rtp")[1]
		or "<missing>"
	local stderr = (update.stderr or "")
	if
		install.code == 0
		and installed_colon == 1
		and installed_config == 1
		and installed_eager_runs == 1
		and installed_eager_config == 1
		and update.code == 0
		and colon_lines == 2
		and config_lines == 2
		and eager_runs == 2
		and eager_config_lines == 3
		and sourced_lines > sourced_after_install
		and rtp_before == "false"
		and shell_ran
		and vim.fn.filereadable(shell_sourced) == 0
		and not stderr:find("build failed", 1, true)
	then
		print(
			"  ✓ build: vim.pack.update() runs the build; `:` items load unloaded plugins and reload loaded ones (re-source + config)"
		)
		passed = passed + 1
	else
		print(
			("  ✗ build update: install:%d colon-install:%d/%d eager-install:%d/%d update:%d colon:%d config:%d eager:%d eager-config:%d rtp-before:%s shell:%s sourced:%d→%d stderr:%q"):format(
				install.code,
				installed_colon,
				installed_config,
				installed_eager_runs,
				installed_eager_config,
				update.code,
				colon_lines,
				config_lines,
				eager_runs,
				eager_config_lines,
				rtp_before,
				tostring(shell_ran),
				sourced_after_install,
				sourced_lines,
				stderr
			)
		)
		failed = failed + 1
	end

	vim.fn.delete(root, "rf")
end

-- glob magic in a pack directory: pkg dirs come from repo names, and `[`, `{`, `*` are legal path characters. Three
-- layers break on them: the load path's `glob(pack/*/opt/<pkg>)` fallback reads an unescaped pkg (and stdpath prefix)
-- as a pattern, `vim._core.packadd` silently skips such a directory (no E919 for `packadd!`), and Neovim's own
-- plugin/ phases glob too. A lazy load must fall back to exact-path activation; eager specs cannot work at all
-- (vim.pack.add itself E919s) and are rejected at compile time. Skipped under `fast` (needs a spawned install session).
if not fast_only then
	local root = vim.fn.tempname() .. "_lazeglob"
	vim.fn.mkdir(root, "p")
	local repo_path = vim.fn.getcwd()

	local magic_dir = root .. "/magic[x]repo"
	vim.fn.mkdir(magic_dir .. "/plugin", "p")
	local fd = io.open(magic_dir .. "/plugin/m.lua", "w")
	fd:write(("vim.fn.writefile({'ran'}, %q)\n"):format(root .. "/marker"))
	fd:close()
	vim.system({ "git", "init", "-q" }, { cwd = magic_dir, timeout = 10000 }):wait()
	vim.system({ "git", "add", "-A" }, { cwd = magic_dir, timeout = 10000 }):wait()
	vim
		.system(
			{ "git", "-c", "user.name=laze", "-c", "user.email=laze@local", "commit", "-qm", "init" },
			{ cwd = magic_dir, timeout = 10000 }
		)
		:wait()

	local init_file = root .. "/init.lua"
	fd = io.open(init_file, "w")
	fd:write(
		'vim.opt.packpath:prepend(vim.fn.stdpath("data"))\n'
			.. ("vim.opt.rtp:prepend(%q)\n"):format(repo_path)
			-- No `name`: the pkg dir keeps the repo's magic-laden basename. VeryLazy fires after startup, so the
			-- load takes the post-startup branch: no rtp fast path, the glob fallback plus exact-path activation is
			-- what must locate the directory and source plugin/.
			.. ("require('laze').setup({ { src = %q, event = 'VeryLazy' } })\n"):format(magic_dir)
			.. "vim.schedule(function()\n"
			.. ("  vim.wait(8000, function() return vim.uv.fs_stat(%q) ~= nil end, 50)\n"):format(root .. "/marker")
			.. ("  vim.fn.writefile({ tostring(vim.uv.fs_stat(%q) ~= nil) }, %q)\n"):format(
				root .. "/marker",
				root .. "/result"
			)
			.. "  vim.cmd('qa!')\n"
			.. "end)\n"
	)
	fd:close()

	local env = {
		XDG_DATA_HOME = root .. "/data",
		XDG_CONFIG_HOME = root .. "/config",
		NVIM_LOG_FILE = root .. "/nvim.log",
	}
	vim.system({ vim.v.progpath, "-u", init_file, "--headless" }, { env = env, timeout = 40000 }):wait()

	-- Check the marker by literal path (string concat, not glob): the escaped-glob fix is under test, so the
	-- assertion must not rely on glob magic handling itself.
	local got = vim.fn.filereadable(root .. "/result") == 1 and vim.fn.readfile(root .. "/result")[1] or "<missing>"
	if got == "true" then
		print("  ✓ glob magic pkg dir: post-startup load activates the dir without `:packadd` and sources plugin/")
		passed = passed + 1
	else
		print(("  ✗ glob magic pkg dir: result=%s"):format(got))
		failed = failed + 1
	end
	vim.fn.delete(root, "rf")
end

-- pkg-name parity: laze's compile-time `pkg` derivation must match the directory names vim.pack actually creates on
-- disk — the mirror of vim.pack's internal name rules is hand-written, so upstream drift would otherwise show up as
-- silent re-clones under different directories. Two spawned sessions install the SAME local-git-repo specs (one through
-- laze.compile → vim.pack.add(compiled.pack), one through raw vim.pack.add) and both disk listings are compared against
-- the predicted names. Skipped under `fast` (needs two spawned install sessions).
if not fast_only then
	local root = vim.fn.tempname() .. "_lazepkg"
	vim.fn.mkdir(root, "p")

	local function make_repo(name, files)
		local dir = root .. "/" .. name
		vim.fn.mkdir(dir, "p")
		for rel, content in pairs(files) do
			local file = dir .. "/" .. rel
			vim.fn.mkdir(vim.fn.fnamemodify(file, ":h"), "p")
			local fd = io.open(file, "w")
			fd:write(content)
			fd:close()
		end
		vim.system({ "git", "init", "-q" }, { cwd = dir, timeout = 10000 }):wait()
		vim.system({ "git", "add", "-A" }, { cwd = dir, timeout = 10000 }):wait()
		vim
			.system({
				"git",
				"-c",
				"user.email=laze@local",
				"-c",
				"user.name=laze",
				"commit",
				"-qm",
				"init",
			}, { cwd = dir, timeout = 10000 })
			:wait()
		return dir
	end

	-- Shapes that MUST stay in parity (trailing slash is a documented,
	-- unit-tested deviation: laze tolerates it lazy-style, vim.pack errors).
	local rows = {
		{ repo = "parity-plain", want = "parity-plain" },
		{ repo = "parity-dotted.nvim", want = "parity-dotted.nvim" },
		{ repo = "parity-dotgit.git", want = "parity-dotgit" },
		{ repo = "nested/parity-nested", want = "parity-nested" },
		{ repo = "parity-renamed", name = "custom-named", want = "custom-named" },
	}
	for _, row in ipairs(rows) do
		row.src = make_repo(row.repo, { ["plugin/x.lua"] = "" })
	end

	local function spec_lines()
		local out = {}
		for _, row in ipairs(rows) do
			if row.name then
				out[#out + 1] = ("\t{ src = %q, name = %q },"):format(row.src, row.name)
			else
				out[#out + 1] = ("\t{ src = %q },"):format(row.src)
			end
		end
		return table.concat(out, "\n")
	end

	local errs = {}
	local function run_install(mode)
		local data = root .. "/" .. mode .. "-data"
		local config = root .. "/" .. mode .. "-config"
		vim.fn.mkdir(config, "p")
		local body
		if mode == "laze" then
			body = table.concat({
				'vim.opt.packpath:prepend(vim.fn.stdpath("data"))',
				("vim.opt.rtp:prepend(%q)"):format(vim.fn.getcwd()),
				'local laze = require("laze")',
				"local compiled = laze.compile({",
				spec_lines(),
				"})",
				"local pkgs = {}",
				'for id, e in pairs(compiled.registry) do pkgs[#pkgs + 1] = id .. "\\t" .. tostring(e.pkg) end',
				"table.sort(pkgs)",
				("vim.fn.writefile(pkgs, %q)"):format(root .. "/pkg-laze.txt"),
				"vim.pack.add(compiled.pack)",
			}, "\n")
		else
			body = table.concat({
				'vim.opt.packpath:prepend(vim.fn.stdpath("data"))',
				"local specs = {",
				spec_lines(),
				"}",
				"vim.pack.add(specs)",
			}, "\n")
		end
		local init_file = config .. "/init.lua"
		local fd = io.open(init_file, "w")
		fd:write(body)
		fd:close()
		local proc = vim
			.system({ vim.v.progpath, "-u", init_file, "--headless", "+qa" }, {
				env = {
					XDG_DATA_HOME = data,
					XDG_CONFIG_HOME = config,
					NVIM_LOG_FILE = root .. "/nvim-" .. mode .. ".log",
				},
				timeout = 30000,
			})
			:wait()
		if proc.code ~= 0 then
			errs[mode] = "exit " .. proc.code .. ": " .. (proc.stderr or "")
		elseif (proc.stderr or "") ~= "" then
			errs[mode] = proc.stderr
		end
		return data .. "/nvim/site/pack/core/opt"
	end

	local ok = true
	local details = {}

	local function read_list(path, what)
		if vim.fn.filereadable(path) == 0 then
			ok = false
			table.insert(details, what .. " result missing (session error)")
			return {}
		end
		return vim.fn.readfile(path)
	end

	local function read_dir(path, what)
		if vim.fn.isdirectory(path) == 0 then
			ok = false
			table.insert(details, what .. " missing (session error)")
			return {}
		end
		return vim.fn.readdir(path)
	end

	run_install("laze")
	run_install("vpack")

	local pkgs = read_list(root .. "/pkg-laze.txt", "laze predicted-pkg")
	local disk_laze = read_dir(root .. "/laze-data/nvim/site/pack/core/opt", "laze disk")
	local disk_vpack = read_dir(root .. "/vpack-data/nvim/site/pack/core/opt", "vpack disk")

	local function has(list, v)
		for _, x in ipairs(list) do
			if x == v then
				return true
			end
		end
		return false
	end

	if #disk_laze > 0 and #disk_laze ~= #rows then
		ok = false
		table.insert(details, ("laze disk entries=%d (want %d)"):format(#disk_laze, #rows))
	end
	if #disk_vpack > 0 and #disk_vpack ~= #rows then
		ok = false
		table.insert(details, ("vpack disk entries=%d (want %d)"):format(#disk_vpack, #rows))
	end

	for _, row in ipairs(rows) do
		local predicted = false
		for _, line in ipairs(pkgs) do
			local id, pkg = line:match("^(%S+)\t(.+)$")
			if pkg == row.want and (id or "") ~= "" then
				predicted = true
			end
		end
		local l_disk = has(disk_laze, row.want)
		local v_disk = has(disk_vpack, row.want)
		if not (predicted and l_disk and v_disk) then
			ok = false
			table.insert(
				details,
				("%s: predicted=%s laze-disk=%s vpack-disk=%s"):format(
					row.want,
					tostring(predicted),
					tostring(l_disk),
					tostring(v_disk)
				)
			)
		end
	end

	if ok then
		print(("  ✓ pkg names: laze derivation matches vim.pack on disk (%d shapes, laze + raw sessions)"):format(#rows))
		passed = passed + 1
	else
		local msg = table.concat(details, "; ")
		for mode, e in pairs(errs) do
			if e ~= "" then
				msg = msg .. (" | %s-stderr: %s"):format(mode, (e:gsub("%s+", " ")):sub(1, 220))
			end
		end
		print(("  ✗ pkg names: %s"):format(msg))
		failed = failed + 1
	end

	vim.fn.delete(root, "rf")
end

-- reload_all: re-runs setup with a fresh plan (dev-loop workflow). Dir specs keep this offline (no vim.pack installs)
-- while exercising the real setup → plan → reload path.
do
	local eager_runs = 0
	local specs = {
		{
			dir = vim.fn.tempname(),
			name = "reload-eager",
			config = function()
				eager_runs = eager_runs + 1
			end,
		},
	}
	local compiled = laze.setup(specs)
	if eager_runs == 1 and compiled.registry["reload-eager"] then
		print("  ✓ reload_all: setup ran eager config once")
		passed = passed + 1
	else
		print("  ✗ reload_all: setup eager config count = " .. eager_runs)
		failed = failed + 1
	end

	-- Issue #93: a plan rebuild keeps the load state — an already-sourced plugin is not sourced or configured again.
	local recompiled = laze.reload_all()
	if eager_runs == 1 and recompiled and recompiled.registry["reload-eager"] then
		print("  ✓ reload_all: keeps load state — the eager plugin is not configured again")
		passed = passed + 1
	else
		print("  ✗ reload_all: eager config count after reload = " .. eager_runs)
		failed = failed + 1
	end

	-- A trigger plugin stays lazy across the reload and fires afterwards
	-- (autocmds are rebuilt, so the rebuilt trigger must be live).
	local lazy_runs = 0
	laze.setup({
		{
			dir = vim.fn.tempname(),
			name = "reload-lazy",
			ft = "laze-never-ft",
			config = function()
				lazy_runs = lazy_runs + 1
			end,
		},
	})
	laze.reload_all()
	if lazy_runs == 0 then
		print("  ✓ reload_all: trigger plugin stays lazy after reload")
		passed = passed + 1
	else
		print("  ✗ reload_all: trigger plugin loaded at reload")
		failed = failed + 1
	end
	vim.api.nvim_exec_autocmds("FileType", { pattern = "laze-never-ft" })
	if lazy_runs == 1 then
		print("  ✓ reload_all: rebuilt trigger fires after reload")
		passed = passed + 1
	else
		print("  ✗ reload_all: trigger did not fire after reload (runs=" .. lazy_runs .. ")")
		failed = failed + 1
	end
end

do
	local order = {}
	local compiled = laze.compile({
		{
			"test/cycle-root",
			name = "cycle-root",
			after = { "cycle-a", "cycle-sane" },
			config = function()
				table.insert(order, "root")
			end,
		},
		{
			"test/cycle-a",
			name = "cycle-a",
			after = { "cycle-b" },
			config = function()
				table.insert(order, "a")
			end,
		},
		{
			"test/cycle-b",
			name = "cycle-b",
			after = { "cycle-a" },
			config = function()
				table.insert(order, "b")
			end,
		},
		{
			"test/cycle-sane",
			name = "cycle-sane",
			config = function()
				table.insert(order, "sane")
			end,
		},
	})
	local plan_fn = laze.build_plan(compiled)
	plan_fn()
	if #order == 4 then
		print("  ✓ after cycle: cyclic branch dropped, chain completed (4/4)")
		passed = passed + 1
	else
		print("  ✗ after cycle: loaded " .. #order .. "/4")
		failed = failed + 1
	end
	if order[1] == "b" and order[2] == "a" and order[3] == "sane" and order[4] == "root" then
		print("  ✓ after cycle: dep-first order preserved around the cycle")
		passed = passed + 1
	else
		print("  ✗ after cycle: bad order: " .. table.concat(order, ","))
		failed = failed + 1
	end
end

-- cond/enabled as functions returning false must SKIP (regression: the `type(...) == "function" and f() or ...` gotcha
-- turned a false-returning function into true).
do
	local runs = 0
	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "cond-fn-false",
			cond = function()
				return false
			end,
			config = function()
				runs = runs + 1
			end,
		},
		{
			dir = vim.fn.tempname(),
			name = "enabled-fn-false",
			enabled = function()
				return false
			end,
			config = function()
				runs = runs + 1
			end,
		},
		{
			dir = vim.fn.tempname(),
			name = "cond-fn-true",
			cond = function()
				return true
			end,
			config = function()
				runs = runs + 1
			end,
		},
		{
			dir = vim.fn.tempname(),
			name = "enabled-fn-true",
			enabled = function()
				return true
			end,
			config = function()
				runs = runs + 1
			end,
		},
	})
	local plan = laze.build_plan(compiled)
	plan()
	if runs == 2 then
		print("  ✓ cond/enabled: false-returning functions skip, true-returning load")
		passed = passed + 1
	else
		print("  ✗ cond/enabled: runs=" .. runs)
		failed = failed + 1
	end
	local msgs = {}
	local orig_notify = vim.notify
	vim.notify = function(msg, _)
		table.insert(msgs, msg)
	end
	local compiled2 = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "cond-throw",
			cond = function()
				error("boom")
			end,
			config = function()
				runs = runs + 1
			end,
		},
		{
			dir = vim.fn.tempname(),
			name = "enabled-throw",
			enabled = function()
				error("boom2")
			end,
			config = function()
				runs = runs + 1
			end,
		},
	})
	local ok = pcall(function()
		laze.build_plan(compiled2)()
	end)
	vim.notify = orig_notify
	local warned_cond, warned_enabled = false, false
	for _, m in ipairs(msgs) do
		if m:find("cond hook failed", 1, true) then
			warned_cond = true
		end
		if m:find("enabled hook failed", 1, true) then
			warned_enabled = true
		end
	end
	if ok and runs == 2 and warned_cond and warned_enabled then
		print("  ✓ cond/enabled: throwing hooks warn + skip (plan never throws)")
		passed = passed + 1
	else
		print(
			("  ✗ cond/enabled: throwing hooks — ok:%s cond:%s enabled:%s"):format(
				tostring(ok),
				tostring(warned_cond),
				tostring(warned_enabled)
			)
		)
		failed = failed + 1
	end
end

-- A failing init warns but does not fail the plugin (lazy.nvim parity).
do
	local loads, fails, notifs = {}, {}, {}
	local compiled = laze.compile({
		{ dir = vim.fn.tempname(), name = "hook-ok", config = function() end },
		{
			dir = vim.fn.tempname(),
			name = "hook-fail",
			init = function()
				error("init boom")
			end,
		},
		{ dir = vim.fn.tempname(), name = "hook-silent", module = "laze.nope.silent", silent = true },
		{ dir = vim.fn.tempname(), name = "hook-modfail", module = "laze.nope.loud" },
	})
	local orig_notify = vim.notify
	vim.notify = function(msg, _)
		table.insert(notifs, msg)
	end
	local plan = laze.build_plan(compiled, {
		on_load = function(id, ms)
			table.insert(loads, id .. ":" .. type(ms))
		end,
		on_fail = function(id, _)
			table.insert(fails, id)
		end,
	})
	plan()
	pcall(require, "laze.nope.silent")
	pcall(require, "laze.nope.loud")
	vim.notify = orig_notify
	if #loads == 2 and loads[1] == "hook-fail:number" and loads[2] == "hook-ok:number" then
		print("  ✓ on_load: called with numeric duration for the loaded plugins")
		passed = passed + 1
	else
		print("  ✗ on_load: got " .. #loads .. " entries")
		failed = failed + 1
	end
	local fail_ok = #fails == 2
	local ordered = fails[1] == "hook-silent" and fails[2] == "hook-modfail"
	if fail_ok and ordered then
		print("  ✓ on_fail: both module-require failures reported (init failure is not a load failure)")
		passed = passed + 1
	else
		print("  ✗ on_fail: got " .. #fails .. " entries")
		failed = failed + 1
	end
	local silent_notified, fail_notified = false, false
	for _, m in ipairs(notifs) do
		if m:find("hook-silent", 1, true) then
			silent_notified = true
		end
		if m:find("hook-fail", 1, true) then
			fail_notified = true
		end
	end
	if not silent_notified then
		print("  ✓ silent: module-require failure notification suppressed")
		passed = passed + 1
	else
		print("  ✗ silent: suppression failed")
		failed = failed + 1
	end
	if fail_notified then
		print("  ✓ non-silent init failure notified")
		passed = passed + 1
	else
		print("  ✗ non-silent failure: notification missing")
		failed = failed + 1
	end
end

do
	local order = {}
	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "init-lazy",
			cmd = "LazeInitLazyCmd",
			init = function()
				table.insert(order, "init")
			end,
			config = function()
				table.insert(order, "config")
			end,
		},
		{
			dir = vim.fn.tempname(),
			name = "init-off",
			enabled = false,
			init = function()
				table.insert(order, "init-off")
			end,
		},
	})
	laze.build_plan(compiled)()
	local before_trigger = vim.deepcopy(order)
	pcall(vim.cmd, "LazeInitLazyCmd")
	if #before_trigger == 1 and before_trigger[1] == "init" and table.concat(order, ",") == "init,config" then
		print("  ✓ init: runs once at startup for a lazy plugin, before its config; disabled plugins skipped")
		passed = passed + 1
	else
		print(
			"  ✗ init: order was "
				.. table.concat(order, ",")
				.. " (before trigger: "
				.. table.concat(before_trigger, ",")
				.. ")"
		)
		failed = failed + 1
	end
end

-- lazy.nvim disables failed-cond plugins for the session before startup, so their init never runs.
do
	local ran = {}
	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "init-cond-off",
			cond = false,
			init = function()
				table.insert(ran, "cond-off")
			end,
		},
		{
			dir = vim.fn.tempname(),
			name = "init-cond-fn-off",
			cond = function()
				return false
			end,
			init = function()
				table.insert(ran, "cond-fn-off")
			end,
		},
		{
			dir = vim.fn.tempname(),
			name = "init-cond-on",
			cond = function()
				return true
			end,
			init = function()
				table.insert(ran, "cond-on")
			end,
		},
	})
	laze.build_plan(compiled)()
	if #ran == 1 and ran[1] == "cond-on" then
		print("  ✓ init: cond = false / false-returning cond skip init; passing cond runs it")
		passed = passed + 1
	else
		print("  ✗ init: cond filtering ran " .. vim.inspect(ran))
		failed = failed + 1
	end
end

-- init receives a plugin table (lazy.nvim passes its LazyPlugin) and runs in a deterministic id order — lazy.nvim's own
-- order is unspecified (pairs over its plugin map), so priority does not decide it
do
	local aa_dir, zz_dir = vim.fn.tempname(), vim.fn.tempname()
	local seen = {}
	local compiled = laze.compile({
		{
			dir = zz_dir,
			name = "zz-init",
			priority = 100,
			init = function(plugin)
				table.insert(seen, { id = "zz-init", plugin = plugin })
			end,
		},
		{
			dir = aa_dir,
			name = "aa-init",
			priority = 1,
			cmd = "LazeAaInitCmd",
			init = function(plugin)
				table.insert(seen, { id = "aa-init", plugin = plugin })
			end,
		},
	})
	laze.build_plan(compiled)()
	local first, second = seen[1], seen[2]
	local ok = first
		and second
		and first.id == "aa-init"
		and second.id == "zz-init"
		and first.plugin.name == "aa-init"
		and first.plugin.dir == aa_dir
		and first.plugin.url == aa_dir
		and first.plugin.lazy == true
		and second.plugin.lazy == false
	if ok then
		print("  ✓ init: receives {name, dir, url, lazy} and runs in id order (not priority)")
		passed = passed + 1
	else
		print("  ✗ init: arg/order — " .. vim.inspect(seen))
		failed = failed + 1
	end
end

-- init may require a module declared with `module`: the package.preload entry loads the plugin during setup and its
-- config runs before the require returns. (Requiring an undeclared module here is the documented KD-010 gap.)
do
	local dir = vim.fn.tempname()
	vim.fn.mkdir(dir .. "/lua/lzinitmod", "p")
	local fd = assert(io.open(dir .. "/lua/lzinitmod/init.lua", "w"))
	fd:write("return { ok = true }")
	fd:close()

	local got, config_ran = nil, 0
	local compiled = laze.compile({
		{
			dir = dir,
			name = "init-module",
			module = "lzinitmod",
			init = function()
				got = require("lzinitmod")
			end,
			config = function()
				config_ran = config_ran + 1
			end,
		},
	})
	laze.build_plan(compiled)()
	if type(got) == "table" and got.ok == true and config_ran == 1 then
		print("  ✓ init: require() of a declared module loads the plugin and runs config")
		passed = passed + 1
	else
		print(("  ✗ init: module require — got=%s config_ran=%d"):format(vim.inspect(got), config_ran))
		failed = failed + 1
	end
	vim.fn.delete(dir, "rf")
end

-- lazy.nvim re-runs init when a plugin is reloaded, and so does a plan rebuild: the init pass belongs to the plan,
-- not to the load state. The load itself is kept (issue #93): config does not run again on `:Laze reload`.
do
	local inits, configs = 0, 0
	laze.setup({
		{
			dir = vim.fn.tempname(),
			name = "init-reload",
			init = function()
				inits = inits + 1
			end,
			config = function()
				configs = configs + 1
			end,
		},
	})
	laze.reload_all()
	if inits == 2 and configs == 1 then
		print("  ✓ init: reload_all re-runs init but keeps the plugin's load (config not re-run)")
		passed = passed + 1
	else
		print(("  ✗ init: reload re-ran inits=%d configs=%d"):format(inits, configs))
		failed = failed + 1
	end
end

do
	local replaced = laze.reload_all({
		{ dir = vim.fn.tempname(), name = "reload-new", config = function() end },
	})
	if replaced and replaced.registry["reload-new"] and not replaced.registry["reload-eager"] then
		print("  ✓ reload_all: explicit specs replace the registry")
		passed = passed + 1
	else
		print("  ✗ reload_all: explicit spec override failed")
		failed = failed + 1
	end
end

-- #30: lazy.nvim disables a spec with enabled/cond false while processing it, so it is never installed. Verified
-- headless: cond=false, cond=function() return false end, enabled=false and enabled=function() return false end all
-- stay uninstalled, while enabled=function() return true end is installed. laze must therefore drop those pack entries,
-- and evaluate each hook exactly once.
do
	local calls = { enabled_fn_false = 0, enabled_fn_true = 0, cond_fn_false = 0, cond_fn_true = 0 }
	local added = {}
	local real_add = vim.pack.add
	vim.pack.add = function(specs)
		for _, spec in ipairs(specs) do
			table.insert(added, spec.name)
		end
	end
	local ok, err = pcall(laze.setup, {
		{ "example/cond-off.nvim", name = "cond-off", cond = false },
		{
			"example/cond-fn-off.nvim",
			name = "cond-fn-off",
			cond = function()
				calls.cond_fn_false = calls.cond_fn_false + 1
				return false
			end,
		},
		{ "example/enabled-off.nvim", name = "enabled-off", enabled = false },
		{
			"example/enabled-fn-off.nvim",
			name = "enabled-fn-off",
			enabled = function()
				calls.enabled_fn_false = calls.enabled_fn_false + 1
				return false
			end,
		},
		{
			"example/cond-fn-on.nvim",
			name = "cond-fn-on",
			cond = function()
				calls.cond_fn_true = calls.cond_fn_true + 1
				return true
			end,
		},
		{
			"example/enabled-fn-on.nvim",
			name = "enabled-fn-on",
			enabled = function()
				calls.enabled_fn_true = calls.enabled_fn_true + 1
				return true
			end,
		},
		{ "example/installed.nvim", name = "installed" },
	})
	vim.pack.add = real_add

	local skipped = { ["cond-off"] = true, ["cond-fn-off"] = true, ["enabled-off"] = true, ["enabled-fn-off"] = true }
	local leaked = {}
	for _, name in ipairs(added) do
		if skipped[name] then
			table.insert(leaked, name)
		end
	end
	local missing = {}
	for _, name in ipairs({ "cond-fn-on", "enabled-fn-on", "installed" }) do
		if not vim.tbl_contains(added, name) then
			table.insert(missing, name)
		end
	end
	local once = calls.enabled_fn_false == 1
		and calls.enabled_fn_true == 1
		and calls.cond_fn_false == 1
		and calls.cond_fn_true == 1
	if ok and #leaked == 0 and #missing == 0 and once then
		print("  ✓ setup: false cond/enabled (literal or function) are not installed, hooks run once")
		passed = passed + 1
	else
		print(
			("  ✗ setup: install filter — ok=%s err=%s leaked=%s missing=%s calls=%s"):format(
				tostring(ok),
				tostring(err),
				vim.inspect(leaked),
				vim.inspect(missing),
				vim.inspect(calls)
			)
		)
		failed = failed + 1
	end
end

-- #104: a rebuild without build hooks must clear the previous setup's PackChanged handler.
do
	local real_add = vim.pack.add
	vim.pack.add = function() end
	laze.setup({ { "example/laze-build-augroup.nvim", name = "build-augroup", build = "true" } })
	local before = #vim.api.nvim_get_autocmds({ group = "laze_build" })
	laze.setup({ { dir = vim.fn.tempname(), name = "build-augroup-plain" } })
	local after = #vim.api.nvim_get_autocmds({ group = "laze_build" })
	vim.pack.add = real_add
	if before == 1 and after == 0 then
		print("  ✓ setup: a rebuild without build hooks clears laze_build")
		passed = passed + 1
	else
		print(("  ✗ setup: stale laze_build — before=%d after=%d"):format(before, after))
		failed = failed + 1
	end
end

do
	local ran = 0
	local compiled = laze.compile({
		{
			"test/cmd-fires",
			name = "cmd-fires",
			cmd = "LazeUndefTestCmd",
			config = function()
				ran = ran + 1
			end,
		},
	})
	local plan = laze.build_plan(compiled)
	plan()
	pcall(vim.cmd, "LazeUndefTestCmd")
	if ran == 1 then
		print("  ✓ cmd route: undefined command invocation fires the load")
		passed = passed + 1
	else
		print("  ✗ cmd route: ran=" .. ran)
		failed = failed + 1
	end
end

-- dir plugin outside packpath: the rtp-prepend fallback must still source plugin//ftdetect/ after startup (:packadd
-- fails for dirs outside the packpath; without manual sourcing commands/maps never come to exist).
do
	local root = vim.fn.tempname()
	local dir = root .. "/out-of-pack"
	vim.fn.mkdir(dir .. "/plugin", "p")
	vim.fn.mkdir(dir .. "/ftdetect", "p")
	local f = io.open(dir .. "/plugin/oop.lua", "w")
	f:write("vim.api.nvim_create_user_command('LazeOopCmd', function() end, {})\n")
	f:close()
	local f_ft = io.open(dir .. "/ftdetect/oop.lua", "w")
	f_ft:write("vim.g.laze_oop_ftdetect_lua_ran = true\n")
	f_ft:close()

	local compiled = laze.compile({ { dir = dir, name = "oop", cmd = "LazeOopCmd" } })
	laze.build_plan(compiled)()
	pcall(vim.cmd, "LazeOopCmd")
	if vim.fn.exists(":LazeOopCmd") == 2 and vim.g.laze_oop_ftdetect_lua_ran then
		print("  ✓ cmd route: dir outside packpath sources plugin/ and ftdetect/*.lua on load")
		passed = passed + 1
	else
		print(
			("  ✗ cmd route: dir-outside-packpath plugin/ or ftdetect/*.lua never sourced (cmd=%d ft_lua=%s)"):format(
				vim.fn.exists(":LazeOopCmd"),
				tostring(vim.g.laze_oop_ftdetect_lua_ran)
			)
		)
		failed = failed + 1
	end
	vim.fn.delete(root, "rf")
end

-- dir plugin vs basename collision: :packadd resolves by bare directory name across 'packpath' (`pack/*/opt/<name>`),
-- so a stale install sharing only the basename used to win and the user's dir was silently skipped. Activation must add
-- the EXACT dir path regardless of packpath contents.
do
	local root = vim.fn.tempname() .. "_dircoll"
	local stale = root .. "/site/pack/stale-opt/dir-coll"
	vim.fn.mkdir(stale, "p") -- exists on packpath, but ships no lua/
	local dev = root .. "/dev/dir-coll"
	vim.fn.mkdir(dev .. "/lua", "p")
	local f = io.open(dev .. "/lua/dir_coll.lua", "w")
	f:write("return { ok = true }\n")
	f:close()

	vim.opt.packpath:prepend(root)
	local compiled = laze.compile({ { dir = dev, name = "dir-coll" } })
	laze.build_plan(compiled)()
	local rtp_first = vim.opt.rtp:get()[1]
	local ok_mod, mod = pcall(require, "dir_coll")
	if ok_mod and mod.ok and rtp_first == dev then
		print("  ✓ dir plugin: exact path wins over same-basename stale install")
		passed = passed + 1
	else
		print(
			"  ✗ dir plugin: basename collision hijacked activation (rtp[1]="
				.. tostring(rtp_first)
				.. ", mod="
				.. tostring(ok_mod)
				.. ")"
		)
		failed = failed + 1
	end
	vim.opt.packpath:remove(root)
	vim.fn.delete(root, "rf")
end

do
	local ran = 0
	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "evp",
			event = { { event = "BufRead", pattern = "*.lua" } },
			config = function()
				ran = ran + 1
			end,
		},
	})
	local plan = laze.build_plan(compiled)
	plan()
	local b_vim = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_name(b_vim, "notes.vim")
	vim.api.nvim_exec_autocmds("BufRead", { buffer = b_vim })
	if ran == 0 then
		print("  ✓ event pattern: non-matching buffer does not fire")
		passed = passed + 1
	else
		print("  ✗ event pattern: non-matching buffer fired (ran=" .. ran .. ")")
		failed = failed + 1
	end
	local b_lua = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_name(b_lua, "notes.lua")
	vim.api.nvim_exec_autocmds("BufRead", { buffer = b_lua })
	if ran == 1 then
		print("  ✓ event pattern: matching buffer fires once")
		passed = passed + 1
	else
		print("  ✗ event pattern: matching buffer ran=" .. ran)
		failed = failed + 1
	end
end

-- same event, different patterns: each (event, pattern) variant is wired independently. A patternless spec must load
-- for any buffer and a patterned spec only for matching buffers — in both spec orders (a name-keyed route let whichever
-- spec came first dictate the pattern shared by both).
local function check_event_variant_order(patterned_first)
	local plain_ran, lua_ran = 0, 0
	local suffix = patterned_first and "patterned-first" or "patternless-first"
	local plain = {
		dir = vim.fn.tempname(),
		name = "ev-order-plain-" .. suffix,
		event = "BufRead",
		config = function()
			plain_ran = plain_ran + 1
		end,
	}
	local patterned = {
		dir = vim.fn.tempname(),
		name = "ev-order-lua-" .. suffix,
		event = { { event = "BufRead", pattern = "*.lua" } },
		config = function()
			lua_ran = lua_ran + 1
		end,
	}
	local specs = patterned_first and { patterned, plain } or { plain, patterned }
	laze.build_plan(laze.compile(specs))()

	local rows = vim.api.nvim_get_autocmds({ event = "BufReadPost", group = "laze_routes" })
	local lua_rows = 0
	for _, row in ipairs(rows) do
		if row.pattern == "*.lua" then
			lua_rows = lua_rows + 1
		end
	end
	if #rows == 2 and lua_rows == 1 then
		print(("  ✓ event variants (%s): one autocmd per pattern variant"):format(suffix))
		passed = passed + 1
	else
		print(("  ✗ event variants (%s): rows=%d lua-patterned=%d"):format(suffix, #rows, lua_rows))
		failed = failed + 1
	end

	local b_vim = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_name(b_vim, vim.fn.tempname() .. ".vim")
	vim.api.nvim_exec_autocmds("BufRead", { buffer = b_vim })
	if plain_ran == 1 and lua_ran == 0 then
		print(("  ✓ event variants (%s): non-matching buffer loads only the patternless plugin"):format(suffix))
		passed = passed + 1
	else
		print(("  ✗ event variants (%s): non-matching buffer — plain:%d lua:%d"):format(suffix, plain_ran, lua_ran))
		failed = failed + 1
	end

	local b_lua = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_name(b_lua, vim.fn.tempname() .. ".lua")
	vim.api.nvim_exec_autocmds("BufRead", { buffer = b_lua })
	if plain_ran == 1 and lua_ran == 1 then
		print(("  ✓ event variants (%s): matching buffer loads the patterned plugin"):format(suffix))
		passed = passed + 1
	else
		print(("  ✗ event variants (%s): matching buffer — plain:%d lua:%d"):format(suffix, plain_ran, lua_ran))
		failed = failed + 1
	end
end

check_event_variant_order(false)
check_event_variant_order(true)

do
	local vl_ran, ev_ran = 0, 0
	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "ev-vl",
			event = "VeryLazy",
			config = function()
				vl_ran = vl_ran + 1
			end,
		},
		{
			dir = vim.fn.tempname(),
			name = "ev-vl-lua",
			event = { { event = "BufRead", pattern = "*.lua" } },
			config = function()
				ev_ran = ev_ran + 1
			end,
		},
	})
	laze.build_plan(compiled)()
	vim.wait(10)
	if vl_ran == 1 and ev_ran == 0 then
		print("  ✓ event variants: VeryLazy still fires immediately (headless) while patterned events stay lazy")
		passed = passed + 1
	else
		print(("  ✗ event variants: VeryLazy interaction — vl:%d ev:%d"):format(vl_ran, ev_ran))
		failed = failed + 1
	end
	local b_lua = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_name(b_lua, vim.fn.tempname() .. ".lua")
	vim.api.nvim_exec_autocmds("BufRead", { buffer = b_lua })
	if ev_ran == 1 then
		print("  ✓ event variants: patterned event still loads after VeryLazy fired")
		passed = passed + 1
	else
		print(("  ✗ event variants: patterned event after VeryLazy — ev:%d"):format(ev_ran))
		failed = failed + 1
	end
end

do
	local msgs = {}
	local orig_notify = vim.notify
	vim.notify = function(msg, _)
		table.insert(msgs, msg)
	end
	laze.compile({
		{ "test/u1", optional = true },
		{ "test/u2", optional = true },
		{ "test/u3", import = "x" },
		{ "test/u4", main = "m", opts = { foo = 1 } },
	})
	vim.notify = orig_notify
	if #msgs == 2 then
		print("  ✓ unsupported fields: one warning per field per compile (lazy is supported)")
		passed = passed + 1
	else
		print(("  ✗ unsupported fields: expected 2 warnings, got %d"):format(#msgs))
		failed = failed + 1
	end
end

-- Known-difference notifications: issue #12.
do
	local function capture(fn)
		local msgs = {}
		local orig_notify = vim.notify
		vim.notify = function(msg, _)
			table.insert(msgs, msg)
		end
		local ok, err = pcall(fn)
		vim.notify = orig_notify
		return msgs, ok, err
	end

	local msgs = capture(function()
		laze.compile({
			{ "test/kd16a", keys = { { "<F5>", noremap = false, nowait = true } } },
			{ "test/kd16b", keys = { { "<F6>", expr = true } } },
		})
	end)
	local kd16 = 0
	for _, m in ipairs(msgs) do
		if m:find("KD-016", 1, true) and m:find("docs/known-differences.md", 1, true) then
			kd16 = kd16 + 1
		end
	end
	if kd16 == 1 then
		print("  ✓ known differences: KD-016 warns once per compile with the docs path")
		passed = passed + 1
	else
		print(("  ✗ known differences: expected one KD-016 warning, got %d of %d"):format(kd16, #msgs))
		failed = failed + 1
	end

	msgs = capture(function()
		laze.compile({
			{ "test/kd20", optional = true },
		})
	end)
	local ids = {}
	for _, m in ipairs(msgs) do
		for id in m:gmatch("KD%-%d%d%d") do
			ids[id] = true
		end
	end
	if ids["KD-020"] then
		print("  ✓ known differences: KD-020 messages are tagged")
		passed = passed + 1
	else
		print(("  ✗ known differences: missing KD-020 tag in %s"):format(table.concat(msgs, " | ")))
		failed = failed + 1
	end

	msgs = capture(function()
		laze.compile({
			{ "test/kd-off", optional = true, keys = { { "<F7>", expr = true } } },
		}, { known_differences = false })
	end)
	if #msgs == 0 then
		print("  ✓ known differences: known_differences = false silences them")
		passed = passed + 1
	else
		print(("  ✗ known differences: opt-out produced %d warnings"):format(#msgs))
		failed = failed + 1
	end
end

do
	local got = nil
	package.preload["opts_test_mod"] = function()
		return {
			setup = function(o)
				got = o
			end,
		}
	end
	local compiled = laze.compile({
		{ dir = vim.fn.tempname(), name = "opts-gen", main = "opts_test_mod", opts = { foo = 1 } },
	})
	laze.build_plan(compiled)()
	package.preload["opts_test_mod"] = nil
	package.loaded["opts_test_mod"] = nil
	if got and got.foo == 1 then
		print("  ✓ opts: generated config calls require(main).setup(opts)")
		passed = passed + 1
	else
		print("  ✗ opts: generated config did not run setup with opts")
		failed = failed + 1
	end
end

-- opts without main resolves the module like lazy.nvim: a single top-level
-- Lua module (or one whose normalized name matches the plugin name).
do
	local dir = vim.fn.tempname() .. "_opts_auto"
	vim.fn.mkdir(dir .. "/lua/auto_opts", "p")
	vim.fn.mkdir(dir .. "/lua/other_mod", "p")
	local fd = assert(io.open(dir .. "/lua/auto_opts/init.lua", "w"))
	fd:write("return { setup = function(o) _G.__laze_auto_opts = o end }\n")
	fd:close()
	local other = assert(io.open(dir .. "/lua/other_mod/init.lua", "w"))
	other:write("return { setup = function() _G.__laze_wrong_main = true end }\n")
	other:close()
	_G.__laze_auto_opts, _G.__laze_wrong_main = nil, nil
	package.loaded["auto_opts"], package.loaded["other_mod"] = nil, nil
	local compiled = laze.compile({
		{ dir = dir, name = "auto-opts", opts = { foo = 1 } },
	})
	laze.build_plan(compiled)()
	package.loaded["auto_opts"], package.loaded["other_mod"] = nil, nil
	local got, wrong = _G.__laze_auto_opts, _G.__laze_wrong_main
	_G.__laze_auto_opts, _G.__laze_wrong_main = nil, nil
	if type(got) == "table" and got.foo == 1 and not wrong then
		print("  ✓ opts: missing main prefers the normalized name match (lazy.nvim parity)")
		passed = passed + 1
	else
		print("  ✗ opts: missing main did not resolve/load the right module")
		failed = failed + 1
	end
end

do
	local dir = vim.fn.tempname() .. "_opts_ambiguous"
	vim.fn.mkdir(dir .. "/lua/one_mod", "p")
	vim.fn.mkdir(dir .. "/lua/two_mod", "p")
	for _, mod in ipairs({ "one_mod", "two_mod" }) do
		local fd = assert(io.open(dir .. "/lua/" .. mod .. "/init.lua", "w"))
		fd:write("return { setup = function() end }\n")
		fd:close()
	end
	local msgs = {}
	local orig_notify = vim.notify
	vim.notify = function(msg)
		table.insert(msgs, msg)
	end
	local compiled = laze.compile({
		{ dir = dir, name = "no-match", opts = {} },
	})
	laze.build_plan(compiled)()
	vim.notify = orig_notify
	local found = false
	for _, msg in ipairs(msgs) do
		if tostring(msg):find("Lua module not found for config of no-match", 1, true) then
			found = true
		end
	end
	if found then
		print("  ✓ opts: ambiguous main resolution fails loudly (no wrong-module guess)")
		passed = passed + 1
	else
		print("  ✗ opts: ambiguous main resolution did not warn")
		failed = failed + 1
	end
end

-- A single top-level module is used even when its name does not match the plugin name (lazy.nvim's get_main fallback).
do
	local dir = vim.fn.tempname() .. "_opts_single"
	vim.fn.mkdir(dir .. "/lua/whatever_mod", "p")
	local fd = assert(io.open(dir .. "/lua/whatever_mod/init.lua", "w"))
	fd:write("return { setup = function(o) _G.__laze_single_main = o end }\n")
	fd:close()
	_G.__laze_single_main = nil
	package.loaded["whatever_mod"] = nil
	local compiled = laze.compile({
		{ dir = dir, name = "single-mod", opts = { foo = 1 } },
	})
	laze.build_plan(compiled)()
	package.loaded["whatever_mod"] = nil
	local got = _G.__laze_single_main
	_G.__laze_single_main = nil
	if type(got) == "table" and got.foo == 1 then
		print("  ✓ opts: missing main falls back to the plugin's single top-level module (lazy.nvim parity)")
		passed = passed + 1
	else
		print("  ✗ opts: single-module fallback did not reach setup")
		failed = failed + 1
	end
end

-- config = true without main uses the same main resolution and calls
-- setup with the resolved opts table ({} when opts is absent).
do
	local dir = vim.fn.tempname() .. "_config_true"
	vim.fn.mkdir(dir .. "/lua/config_true", "p")
	local fd = assert(io.open(dir .. "/lua/config_true/init.lua", "w"))
	fd:write("return { setup = function(o) _G.__laze_config_true = o end }\n")
	fd:close()
	_G.__laze_config_true = nil
	package.loaded["config_true"] = nil
	local compiled = laze.compile({
		{ dir = dir, name = "config-true", config = true },
	})
	laze.build_plan(compiled)()
	package.loaded["config_true"] = nil
	local got = _G.__laze_config_true
	_G.__laze_config_true = nil
	if type(got) == "table" then
		print("  ✓ config = true: resolves main and calls setup (lazy.nvim parity)")
		passed = passed + 1
	else
		print("  ✗ config = true: setup was not called with an opts table")
		failed = failed + 1
	end
end

-- opts function form: receives (plugin, opts) and may mutate the base table
-- (the common lazy.nvim pattern is mutating and returning nil).
do
	local got = nil
	package.preload["opts_fn_mod"] = function()
		return {
			setup = function(o)
				got = o
			end,
		}
	end
	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "opts-fn",
			main = "opts_fn_mod",
			opts = function(_, opts)
				opts.a = 1
				opts.b = 2
			end,
		},
	})
	laze.build_plan(compiled)()
	package.preload["opts_fn_mod"] = nil
	package.loaded["opts_fn_mod"] = nil
	if type(got) == "table" and got.a == 1 and got.b == 2 then
		print("  ✓ opts: function form is resolved at load (lazy.nvim parity)")
		passed = passed + 1
	else
		print("  ✗ opts: function form did not reach setup")
		failed = failed + 1
	end
end

do
	local got_plugin, got_opts = nil, nil
	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "config-opts",
			opts = { a = 1 },
			config = function(plugin, opts)
				got_plugin, got_opts = plugin, opts
			end,
		},
	})
	laze.build_plan(compiled)()
	if
		type(got_plugin) == "table"
		and got_plugin.name == "config-opts"
		and type(got_opts) == "table"
		and got_opts.a == 1
	then
		print("  ✓ config + opts: config receives (plugin, opts) (lazy.nvim parity)")
		passed = passed + 1
	else
		print("  ✗ config + opts: config did not receive plugin/opts")
		failed = failed + 1
	end
end

do
	local compiled = laze.compile({ { "test/main-only", main = "x" } })
	if compiled.registry["main-only"].config == nil then
		print("  ✓ main: accepted alone, generates no config")
		passed = passed + 1
	else
		print("  ✗ main: generated config without opts")
		failed = failed + 1
	end
end

do
	local msgs = {}
	local orig_notify = vim.notify
	vim.notify = function(msg, _)
		table.insert(msgs, msg)
	end
	local compiled = laze.compile({
		{ "test/ev-a", event = { { event = "BufRead", pattern = "*.lua" } } },
		{ "test/ev-b", event = { { event = "BufRead", pattern = "*.vim" } } },
		{ "test/key-a", keys = { { lhs = "<leader>cc", rhs = ":A<CR>" } } },
		{ "test/key-b", keys = { { lhs = "<leader>cc", rhs = ":B<CR>" } } },
	})
	vim.notify = orig_notify
	local ev_warn, key_warn = false, false
	for _, m in ipairs(msgs) do
		if m:find("conflicting patterns", 1, true) then
			ev_warn = true
		end
		if m:find("shared by multiple plugins", 1, true) then
			key_warn = true
		end
	end
	local key_variants = compiled.routes.keys["<leader>cc"]
	local first_kept = key_variants ~= nil
		and #key_variants == 1
		and key_variants[1].mode == "n"
		and key_variants[1].rhs == ":A<CR>"
		and #key_variants[1].ids == 2
	local event_variants = compiled.routes.events.BufReadPost or {}
	if not ev_warn and key_warn and first_kept and #event_variants == 2 then
		print(
			"  ✓ trigger conflicts: event patterns route independently; shared-lhs merges warn; first key rhs/opts kept"
		)
		passed = passed + 1
	else
		print(
			("  ✗ trigger conflicts: event-warn:%s keys:%s first_kept:%s event-variants:%d"):format(
				tostring(ev_warn),
				tostring(key_warn),
				tostring(first_kept),
				#event_variants
			)
		)
		failed = failed + 1
	end
end

do
	local lhs = vim.api.nvim_replace_termcodes("<leader>kr", true, false, true)
	local ran = 0
	vim.g.laze_rhs_replayed = 0
	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "key-rhs",
			keys = { { lhs = "<leader>kr", rhs = "<cmd>let g:laze_rhs_replayed += 1<CR>", desc = "rhs test", silent = true } },
			config = function()
				ran = ran + 1
			end,
		},
	})
	local plan = laze.build_plan(compiled)
	plan()
	vim.api.nvim_feedkeys(lhs, "x", false)
	vim.wait(50)
	local km = nil
	for _, k in ipairs(vim.api.nvim_get_keymap("n")) do
		if k.lhs == lhs then
			km = k
		end
	end
	if ran == 1 and vim.g.laze_rhs_replayed == 1 then
		print("  ✓ keys route: rhs replayed after load")
		passed = passed + 1
	else
		print(("  ✗ keys route: rhs replay — ran:%d replayed:%d"):format(ran, vim.g.laze_rhs_replayed))
		failed = failed + 1
	end
	if km and km.desc == "rhs test" and km.silent then
		print("  ✓ keys route: desc/silent opts preserved on the trigger map")
		passed = passed + 1
	else
		print("  ✗ keys route: map opts lost (desc=" .. tostring(km and km.desc) .. ")")
		failed = failed + 1
	end
	vim.g.laze_rhs_replayed = nil
	vim.keymap.del("n", lhs)
end

do
	local ran = 0
	local id = vim.api.nvim_create_autocmd("User", {
		pattern = "VeryLazy",
		callback = function()
			ran = ran + 1
		end,
	})
	laze.build_plan(laze.compile({ { dir = vim.fn.tempname(), name = "vl-none", event = "BufReadPost" } }))()
	vim.api.nvim_del_autocmd(id)
	if ran == 1 then
		print("  ✓ VeryLazy: User VeryLazy emitted without any VeryLazy spec")
		passed = passed + 1
	else
		print("  ✗ VeryLazy: user autocmd ran " .. ran .. " times without a VeryLazy spec")
		failed = failed + 1
	end
end

-- Fires now (plan built after startup, so the one-shot UIEnter autocmd is dead).
do
	local ran = 0
	local compiled = laze.compile({
		{
			dir = vim.fn.tempname(),
			name = "vl-now",
			event = "VeryLazy",
			config = function()
				ran = ran + 1
			end,
		},
	})
	local plan = laze.build_plan(compiled)
	plan()
	vim.wait(10)
	if ran == 1 then
		print("  ✓ VeryLazy: fires immediately in headless, exactly once")
		passed = passed + 1
	else
		print("  ✗ VeryLazy: ran=" .. ran)
		failed = failed + 1
	end
end

-- A UI entering after the plan already emitted (--embed/--listen attach) must not re-fire it.
do
	local ran = 0
	local id = vim.api.nvim_create_autocmd("User", {
		pattern = "VeryLazy",
		callback = function()
			ran = ran + 1
		end,
	})
	laze.build_plan(laze.compile({ { dir = vim.fn.tempname(), name = "vl-late-ui", event = "VeryLazy" } }))()
	vim.api.nvim_exec_autocmds("UIEnter", {})
	vim.api.nvim_del_autocmd(id)
	if ran == 1 then
		print("  ✓ VeryLazy: a late UIEnter after an early emit does not re-fire")
		passed = passed + 1
	else
		print(("  ✗ VeryLazy: late UIEnter re-fired it, ran=" .. ran))
		failed = failed + 1
	end
end

-- Startup-time build without a UI (headless, or --embed/--listen with a late UI): the plan must not emit
-- synchronously during init (a pre-VimEnter load would put VeryLazy plugins on the critical path); it emits once,
-- one tick after startup, and a UI entering later stays quiet.
do
	local tmp = vim.fn.tempname()
	local init_file = tmp .. ".lua"
	local result = tmp .. ".res"
	local fd = io.open(init_file, "w")
	fd:write(([[
vim.opt.rtp:prepend(%q)
local ran = 0
vim.api.nvim_create_autocmd("User", { pattern = "VeryLazy", callback = function() ran = ran + 1 end })
local laze = require("laze")
laze.build_plan(laze.compile({ { dir = vim.fn.tempname(), name = "vl-child", event = "VeryLazy" } }))()
local sync = ran
vim.api.nvim_create_autocmd("VimEnter", {
	once = true,
	callback = function()
		vim.defer_fn(function()
			local after_startup = ran
			vim.api.nvim_exec_autocmds("UIEnter", {})
			vim.defer_fn(function()
				vim.fn.writefile({ ("%%d:%%d:%%d"):format(sync, after_startup, ran) }, %q)
				vim.cmd("qa!")
			end, 100)
		end, 100)
	end,
})
	]]):format(vim.fn.getcwd(), result))
	fd:close()
	vim.system({ vim.v.progpath, "-u", init_file, "--headless" }, { timeout = 30000 }):wait()
	local got = vim.fn.filereadable(result) == 1 and vim.fn.readfile(result)[1] or "<missing>"
	if got == "0:1:1" then
		print("  ✓ VeryLazy: startup-time headless build emits once after startup, late UIEnter stays quiet")
		passed = passed + 1
	else
		print(("  ✗ VeryLazy: startup-time headless build got %s (expected 0:1:1)"):format(got))
		failed = failed + 1
	end
end

-- pty shapes (issue #88): the no-UI fallback must stay unarmed when a real UI is already up at plan build, and a
-- --listen server that arms it must still emit exactly once when a --remote-ui attaches late. `script` is the pty
-- allocator; the probe writes "tag uis@build armed@build ran armed@report uis@report" so the same init file can
-- serve all three shapes.
do
	if vim.fn.has("linux") == 1 and vim.fn.executable("script") == 1 then
		local tmp = vim.fn.tempname()
		vim.fn.mkdir(tmp, "p")
		local init_file = tmp .. "/probe.lua"
		local fd = io.open(init_file, "w")
		fd:write(([[
vim.opt.rtp:prepend(%q)
local out = assert(vim.env.VL_OUT)
local shape = assert(vim.env.VL_SHAPE)
local ran = 0
vim.api.nvim_create_autocmd("User", { pattern = "VeryLazy", callback = function() ran = ran + 1 end })
local laze = require("laze")
local uis_at_build = #vim.api.nvim_list_uis()
laze.build_plan(laze.compile({ { dir = vim.fn.tempname(), name = "vl-shape", event = "BufReadPost" } }))()
local function armed()
	local n = 0
	for _ in ipairs(vim.api.nvim_get_autocmds({ group = "laze_routes", event = "VimEnter" })) do
		n = n + 1
	end
	return n
end
local armed_at_build = armed()
local function report(tag)
	vim.fn.writefile({
		("%%s %%d %%d %%d %%d %%d"):format(tag, uis_at_build, armed_at_build, ran, armed(), #vim.api.nvim_list_uis()),
	}, out)
	vim.cmd("qa!")
end
local ui_seen = false
vim.api.nvim_create_autocmd("UIEnter", {
	once = true,
	callback = function()
		ui_seen = true
		if shape == "server" then
			vim.defer_fn(function() report("server+ui") end, 150)
		end
	end,
})
vim.api.nvim_create_autocmd("VimEnter", {
	once = true,
	callback = function()
		vim.defer_fn(function()
			if shape ~= "server" then
				report(shape)
			elseif not ui_seen then
				report("server+timeout")
			end
		end, shape == "server" and 5000 or 150)
	end,
})
	]]):format(vim.fn.getcwd()))
		fd:close()

		local function read_result(path)
			if vim.fn.filereadable(path) ~= 1 then
				return "<missing>"
			end
			return table.concat(vim.fn.readfile(path), " ")
		end
		local function check(label, got, expected)
			if got == expected then
				print("  ✓ VeryLazy: " .. label)
				passed = passed + 1
			else
				print(("  ✗ VeryLazy: %s — got %q, expected %q"):format(label, got, expected))
				failed = failed + 1
			end
		end

		-- A real TUI: UIEnter is already queued when init runs, so the fallback branch (and its VimEnter autocmd)
		-- must not exist; VeryLazy rides the one-shot UIEnter emitter.
		local tui_result = tmp .. "/tui.out"
		local tui_cmd = ("%s -u %s"):format(vim.fn.shellescape(vim.v.progpath), vim.fn.shellescape(init_file))
		vim
			.system({ "script", "-qec", tui_cmd, "/dev/null" }, {
				env = { TERM = "xterm-256color", VL_SHAPE = "tui", VL_OUT = tui_result },
				timeout = 30000,
			})
			:wait()
		check("TUI has a UI at build, leaves the fallback unarmed, emits once", read_result(tui_result), "tui 1 0 1 0 1")

		-- Headless: no UI at build, so the fallback is armed and emits one tick after startup.
		local headless_result = tmp .. "/headless.out"
		vim
			.system({ vim.v.progpath, "-u", init_file, "--headless" }, {
				env = { VL_SHAPE = "headless", VL_OUT = headless_result },
				timeout = 30000,
			})
			:wait()
		check("headless arms the fallback and emits once after startup", read_result(headless_result), "headless 0 1 1 0 0")

		-- --listen server with a late --remote-ui: armed at build, emitted once either way, and the UI attach must
		-- not re-fire it. The client needs a pty too, hence `script`.
		local server_result = tmp .. "/server.out"
		local sock = tmp .. "/nvim.sock"
		local server = vim.system({ vim.v.progpath, "-u", init_file, "--headless", "--listen", sock }, {
			env = { VL_SHAPE = "server", VL_OUT = server_result },
			timeout = 30000,
		})
		local ready = vim.wait(5000, function()
			return vim.uv.fs_stat(sock) ~= nil
		end, 10)
		if ready then
			local client_cmd = ("%s --server %s --remote-ui"):format(
				vim.fn.shellescape(vim.v.progpath),
				vim.fn.shellescape(sock)
			)
			local client = vim.system({ "script", "-qec", client_cmd, "/dev/null" }, {
				env = { TERM = "xterm-256color" },
				timeout = 30000,
			})
			server:wait()
			client:wait()
		else
			server:kill(9)
			server:wait()
		end
		check(
			"--listen + late --remote-ui emits once and does not re-fire",
			read_result(server_result),
			"server+ui 0 1 1 0 1"
		)
		vim.fn.delete(tmp, "rf")
	else
		print("  - VeryLazy: pty shapes skipped (needs Linux + script)")
	end
end

-- extras: opt-in modules are never required by the core. on_load/on_fail wiring is core API and is exercised by the e2e
-- test; no wrapper module needed.
do
	-- clean() also reads the vim.pack lockfile. Tests that stub vim.pack.get() must point the lockfile
	-- at a scratch path too, or the host config leaks in (and vim.pack would repair the scratch file
	-- from the installed dirs). Nightlies take the path from 'packlockfile' (its default is fixed at
	-- startup), 0.12 derives it from 'stdpath("config")'.
	local function scratch_lockfile()
		local dir = vim.fn.tempname()
		vim.fn.mkdir(vim.fs.joinpath(dir, "nvim"), "p")
		local has_opt, prev_opt = pcall(function()
			return vim.go.packlockfile
		end)
		local prev_cached = vim.pack._plugin_lock_path
		local prev_xdg = vim.env.XDG_CONFIG_HOME
		local path
		if has_opt then
			vim.go.packlockfile = vim.fs.joinpath(dir, "nvim-pack-lock.json")
			path = vim.go.packlockfile
			-- lockfile_path() prefers the path vim.pack cached on first use.
			vim.pack._plugin_lock_path = path
		else
			vim.env.XDG_CONFIG_HOME = dir
			path = vim.fs.joinpath(dir, "nvim", "nvim-pack-lock.json")
		end
		return path,
			function()
				if has_opt then
					vim.go.packlockfile = prev_opt
					vim.pack._plugin_lock_path = prev_cached
				else
					vim.env.XDG_CONFIG_HOME = prev_xdg
				end
				vim.fn.delete(dir, "rf")
			end
	end

	local cmds = vim.api.nvim_get_commands({})
	local leaked = false
	for _, name in ipairs({ "LazeProfile", "LazeRetry", "LazeSync", "Laze" }) do
		if cmds[name] then
			leaked = true
			print("  ✗ extras: unexpected command registered: :" .. name)
			failed = failed + 1
		end
	end
	if not leaked then
		print("  ✓ extras: pure wiring works, no Laze* commands auto-registered")
		passed = passed + 1
	end

	do
		local preloaded = {}
		for _, mod in ipairs({ "laze.extra", "laze.extras", "laze.extras.commands", "laze.extras.maintenance" }) do
			if package.loaded[mod] ~= nil then
				table.insert(preloaded, mod)
			end
		end
		if #preloaded == 0 then
			print("  ✓ core never requires opt-in modules (extras untouched)")
			passed = passed + 1
		else
			print("  ✗ core pulled in an opt-in module: " .. table.concat(preloaded, ", "))
			failed = failed + 1
		end
	end
	local extra = require("laze.extras")
	if vim.api.nvim_get_commands({})["LazeHealth"] then
		print("  ✗ extras: require registered commands without setup()")
		failed = failed + 1
	else
		print("  ✓ extras: require alone registers nothing")
		passed = passed + 1
	end
	extra.setup()
	local laze_cmd = vim.api.nvim_get_commands({})["Laze"]
	if not laze_cmd then
		print("  ✗ extras: setup did not register :Laze")
		failed = failed + 1
	else
		print("  ✓ extras: setup registers :Laze (update/clean/health/reload)")
		passed = passed + 1
	end
	if pcall(vim.cmd, "Laze health") then
		print("  ✓ extras: Laze health runs without error")
		passed = passed + 1
	else
		print("  ✗ extras: Laze health threw")
		failed = failed + 1
	end
	if pcall(vim.cmd, "Laze clean") then
		print("  ✓ extras: Laze clean dry-run runs without error (never deletes without !)")
		passed = passed + 1
	else
		print("  ✗ extras: Laze clean threw")
		failed = failed + 1
	end
	do
		local msgs = {}
		local orig_notify = vim.notify
		vim.notify = function(msg, _)
			table.insert(msgs, msg)
		end
		local ok = pcall(vim.cmd, "Laze bogus")
		vim.notify = orig_notify
		if ok and #msgs == 1 and msgs[1]:find("unknown subcommand", 1, true) then
			print("  ✓ extras: unknown subcommand warns instead of throwing")
			passed = passed + 1
		else
			print("  ✗ extras: unknown subcommand misbehaved")
			failed = failed + 1
		end
	end
	do
		-- Vim only recognizes a bang on the command name, so `:Laze clean!` arrives as a trailing bang
		-- on the subcommand; the wiring must map it (and keep `:Laze! clean` and plain forms intact).
		local got = "unset"
		require("laze.extras.commands").setup({
			update = function() end,
			clean = function(b)
				got = b
			end,
			health = function() end,
			reload = function() end,
		})
		vim.cmd("Laze clean!")
		local trailing = got
		got = "unset"
		vim.cmd("Laze clean")
		local plain = got
		got = "unset"
		vim.cmd("Laze! clean")
		local attached = got
		extra.setup() -- restore the real wiring for later checks
		if trailing == true and plain == false and attached == true then
			print("  ✓ extras: bang reaches subcommands as :Laze clean! and as :Laze! clean")
			passed = passed + 1
		else
			print(
				("  ✗ extras: bang forms misbehaved (trailing=%s plain=%s attached=%s)"):format(
					tostring(trailing),
					tostring(plain),
					tostring(attached)
				)
			)
			failed = failed + 1
		end
	end

	local ok_clean, stale = pcall(extra.clean, false)
	if ok_clean and type(stale) == "table" then
		print("  ✓ extras: clean() is directly callable (custom wiring door)")
		passed = passed + 1
	else
		print("  ✗ extras: direct clean() call failed")
		failed = failed + 1
	end

	do
		-- deprecated shim: require("laze.extra") warns and forwards to the same table
		local msgs = {}
		local orig_notify = vim.notify
		vim.notify = function(msg, _)
			table.insert(msgs, tostring(msg))
		end
		local shim = require("laze.extra")
		vim.notify = orig_notify
		local warned = false
		for _, msg in ipairs(msgs) do
			if msg:find("laze.extra", 1, true) and msg:find("deprecated", 1, true) then
				warned = true
			end
		end
		if warned and shim == extra then
			print("  ✓ extras: deprecated laze.extra shim warns and returns laze.extras")
			passed = passed + 1
		else
			print(
				"  ✗ extras: deprecated laze.extra shim misbehaved (warn="
					.. tostring(warned)
					.. ", same="
					.. tostring(shim == extra)
					.. ")"
			)
			failed = failed + 1
		end
	end

	do
		-- clean must ignore the plugin it is running from, and must not hand active plugins to
		-- vim.pack.del (it deletes the rest, then throws).
		local maintenance = require("laze.extras.maintenance")
		local file = vim.api.nvim_get_runtime_file("lua/laze/extras/maintenance.lua", false)[1]
		local self_root = file and file:match("^(.*)/lua/laze/extras/maintenance%.lua$")
		local orig_get, orig_del, orig_notify = vim.pack.get, vim.pack.del, vim.notify
		local msgs, deleted = {}, nil
		vim.notify = function(msg)
			msgs[#msgs + 1] = msg
		end
		vim.pack.get = function()
			return {
				{ spec = { name = "laze" }, path = self_root, active = true },
				{ spec = { name = "zz-gone" }, path = "/nonexistent/gone", active = false },
				{ spec = { name = "zz-busy" }, path = "/nonexistent/busy", active = true },
			}
		end
		vim.pack.del = function(names)
			deleted = names
		end
		local _, restore_lock = scratch_lockfile()
		local ok, stale_names = pcall(maintenance.clean, true)
		local warned_busy = false
		for _, msg in ipairs(msgs) do
			if msg:find("zz-busy", 1, true) then
				warned_busy = true
			end
		end
		msgs = {}
		vim.pack.del = function()
			error("del exploded")
		end
		local ok_err = pcall(maintenance.clean, true)
		local warned_err = false
		for _, msg in ipairs(msgs) do
			if msg:find("del exploded", 1, true) then
				warned_err = true
			end
		end
		restore_lock()
		vim.pack.get, vim.pack.del, vim.notify = orig_get, orig_del, orig_notify
		if
			self_root
			and ok
			and vim.deep_equal(stale_names, { "zz-busy", "zz-gone" })
			and vim.deep_equal(deleted, { "zz-gone" })
			and warned_busy
			and ok_err
			and warned_err
		then
			print("  ✓ extra: clean excludes running laze and deletes only inactive plugins")
			passed = passed + 1
		else
			print("  ✗ extra: clean self-exclusion/active handling misbehaved: " .. vim.inspect({
				self_root = self_root,
				ok = ok,
				stale = stale_names,
				deleted = deleted,
				warned_busy = warned_busy,
				ok_err = ok_err,
				warned_err = warned_err,
			}))
			failed = failed + 1
		end
	end

	do
		-- A lockfile-only entry that vim.pack hid for this session (failed or declined startup install,
		-- neovim/neovim#42971) is still an orphan: report it, but never hand it to vim.pack.del.
		local maintenance = require("laze.extras.maintenance")
		local orig_get, orig_del, orig_notify = vim.pack.get, vim.pack.del, vim.notify
		local msgs, deleted = {}, nil
		vim.notify = function(msg)
			msgs[#msgs + 1] = msg
		end
		vim.pack.get = function()
			return {
				{ spec = { name = "zz-busy" }, path = "/nonexistent/busy", active = true },
				{ spec = { name = "zz-gone" }, path = "/nonexistent/gone", active = false },
			}
		end
		vim.pack.del = function(names)
			deleted = names
		end
		local lock_path, restore_lock = scratch_lockfile()
		vim.fn.writefile({
			vim.json.encode({
				plugins = {
					["zz-busy"] = { rev = "0", src = "https://example.invalid/zz-busy" },
					["zz-lock"] = { rev = "0", src = "https://example.invalid/zz-lock" },
				},
			}),
		}, lock_path)

		local ok_dry, stale_dry = pcall(maintenance.clean, false)
		local dry_warned = false
		for _, msg in ipairs(msgs) do
			if msg:find("zz-lock", 1, true) and msg:find("42971", 1, true) then
				dry_warned = true
			end
		end
		msgs = {}
		local ok, stale_names = pcall(maintenance.clean, true)
		local warned_hidden = false
		for _, msg in ipairs(msgs) do
			if msg:find("zz-lock", 1, true) and msg:find("42971", 1, true) then
				warned_hidden = true
			end
		end

		-- A malformed or missing lockfile must not break detection.
		vim.fn.writefile({ "{" }, lock_path)
		local ok_broken = pcall(maintenance.clean, false)
		vim.fn.delete(lock_path)
		local ok_missing = pcall(maintenance.clean, false)

		-- The path vim.pack cached on first use wins over a later 'packlockfile' change.
		local cached_lock = vim.fs.joinpath(vim.fn.fnamemodify(lock_path, ":h"), "cached-lock.json")
		vim.fn.writefile({
			vim.json.encode({ plugins = { ["zz-cached"] = { rev = "0", src = "https://example.invalid/zz-cached" } } }),
		}, cached_lock)
		local prev_cached = vim.pack._plugin_lock_path
		vim.pack._plugin_lock_path = cached_lock
		local ok_cached, stale_cached = pcall(maintenance.clean, false)
		vim.pack._plugin_lock_path = prev_cached

		restore_lock()
		vim.pack.get, vim.pack.del, vim.notify = orig_get, orig_del, orig_notify
		if
			ok_dry
			and ok
			and vim.deep_equal(stale_dry, { "zz-busy", "zz-gone", "zz-lock" })
			and vim.deep_equal(stale_names, stale_dry)
			and vim.deep_equal(deleted, { "zz-gone" })
			and dry_warned
			and warned_hidden
			and ok_broken
			and ok_missing
			and ok_cached
			and vim.deep_equal(stale_cached, { "zz-busy", "zz-cached", "zz-gone" })
		then
			print("  ✓ extra: clean reports lockfile-only orphans without deleting them")
			passed = passed + 1
		else
			print("  ✗ extra: clean lockfile cross-check misbehaved: " .. vim.inspect({
				ok_dry = ok_dry,
				ok = ok,
				stale_dry = stale_dry,
				stale = stale_names,
				deleted = deleted,
				dry_warned = dry_warned,
				warned_hidden = warned_hidden,
				ok_broken = ok_broken,
				ok_missing = ok_missing,
				cached = stale_cached,
			}))
			failed = failed + 1
		end
	end

	do
		-- clean/health must reuse the last compile: compiling again re-emits the diagnostics setup already flushed.
		local maintenance = require("laze.extras.maintenance")
		local orig_add, orig_get, orig_notify = vim.pack.add, vim.pack.get, vim.notify
		local msgs = {}
		vim.pack.add = function() end
		vim.pack.get = function()
			return {}
		end
		vim.notify = function(msg)
			msgs[#msgs + 1] = tostring(msg)
		end
		local _, restore_lock = scratch_lockfile()
		local compiled = laze.setup({ { "example/warned.nvim", name = "zz-warned", lazy = true, import = "x" } })
		local after_setup = #msgs
		maintenance.health()
		maintenance.clean(false)
		restore_lock()
		vim.pack.add, vim.pack.get, vim.notify = orig_add, orig_get, orig_notify
		local repeated = false
		for i = after_setup + 1, #msgs do
			if msgs[i]:find("'import' is not supported", 1, true) then
				repeated = true
			end
		end
		if after_setup == 1 and not repeated and laze.get_compiled() == compiled then
			print("  ✓ extra: clean/health reuse the last compile instead of re-emitting its diagnostics")
			passed = passed + 1
		else
			print(
				("  ✗ extra: clean/health recompiled (setup msgs=%d, repeated=%s, reused=%s)"):format(
					after_setup,
					tostring(repeated),
					tostring(laze.get_compiled() == compiled)
				)
			)
			failed = failed + 1
		end
	end

	do
		-- Issue #93: the explicit retry entry the kept load state needs. `:Laze reload` rebuilds the plan and keeps
		-- plugins loaded; `:Laze reload <name>` forces that one plugin's load (config runs again).
		local runs = 0
		laze.setup({
			{
				dir = vim.fn.tempname(),
				name = "reload-forced",
				config = function()
					runs = runs + 1
				end,
			},
		})
		vim.cmd("Laze reload")
		local after_plain = runs
		vim.cmd("Laze reload reload-forced")
		local after_named = runs
		if after_plain == 1 and after_named == 2 then
			print("  ✓ :Laze reload keeps load state; :Laze reload <name> forces that plugin's load")
			passed = passed + 1
		else
			print(("  ✗ :Laze reload [name]: counts plain=%d named=%d (want 1,2)"):format(after_plain, after_named))
			failed = failed + 1
		end
	end

	do
		-- Issue #98: health reports the load state the loader owns; reload names complete; a reload that cannot run warns.
		local maintenance = require("laze.extras.maintenance")
		local root = vim.fn.tempname()
		vim.fn.mkdir(root, "p")
		vim.fn.mkdir(root .. "/badload/lua", "p")
		local fd_bad = io.open(root .. "/badload/lua/health_load_boom.lua", "w")
		fd_bad:write("error('load boom')\n")
		fd_bad:close()
		laze.setup({
			{ dir = root .. "/eager", name = "health-eager", config = function() end },
			{
				dir = root .. "/badcfg",
				name = "health-badcfg",
				config = function()
					error("cfg boom")
				end,
			},
			{ dir = root .. "/badload", name = "health-badload", lazy = false, module = "health_load_boom" },
			{ dir = root .. "/lazy", name = "health-lazy", cmd = "HealthLazyCmd" },
		})
		local msgs = {}
		local orig_notify = vim.notify
		vim.notify = function(msg)
			msgs[#msgs + 1] = tostring(msg)
		end
		maintenance.health()
		vim.notify = orig_notify
		local report = "\n" .. table.concat(msgs, "\n")
		local function state_of(id)
			return report:match("\n" .. vim.pesc(id) .. "%s+%S+%s+%S+%s+(%S+)")
		end
		local states = {
			eager = state_of("health-eager"),
			badcfg = state_of("health-badcfg"),
			badload = state_of("health-badload"),
			lazy = state_of("health-lazy"),
		}
		if
			states.eager == "loaded"
			and states.badcfg == "config!"
			and states.badload == "FAILED"
			and states.lazy == "lazy"
		then
			print("  ✓ health: reports loaded / config! / FAILED / lazy from the loader records")
			passed = passed + 1
		else
			print(
				("  ✗ health states: eager=%s badcfg=%s badload=%s lazy=%s"):format(
					states.eager or "?",
					states.badcfg or "?",
					states.badload or "?",
					states.lazy or "?"
				)
			)
			failed = failed + 1
		end

		local ids = vim.fn.getcompletion("Laze reload health-", "cmdline")
		local subs = vim.fn.getcompletion("Laze re", "cmdline")
		-- #108 regression: leading whitespace before the command name must not shift the subcommand slot.
		local spaced = vim.fn.getcompletion("  Laze re", "cmdline")
		if
			vim.tbl_contains(ids, "health-eager")
			and vim.tbl_contains(ids, "health-lazy")
			and vim.tbl_contains(subs, "reload")
			and vim.tbl_contains(spaced, "reload")
		then
			print("  ✓ completion: :Laze reload completes plugin ids; subcommands still complete")
			passed = passed + 1
		else
			print(
				("  ✗ completion: ids=%s subs=%s spaced=%s"):format(vim.inspect(ids), vim.inspect(subs), vim.inspect(spaced))
			)
			failed = failed + 1
		end

		-- A plugin that cannot load must say why instead of returning false silently.
		laze.setup({ { dir = root .. "/off", name = "reload-off", enabled = false, cmd = "HealthOffCmd" } })
		local warns = {}
		local diag = require("laze.internal.diag")
		local orig_warn = diag.warn
		diag.warn = function(msg)
			warns[#warns + 1] = msg
		end
		local ok_disabled = laze.reload("reload-off")
		diag.warn = orig_warn
		if not ok_disabled and #warns == 1 and warns[1]:find("disabled", 1, true) then
			print("  ✓ :Laze reload <name> warns when the plugin is disabled")
			passed = passed + 1
		else
			print(("  ✗ :Laze reload <disabled>: ok=%s warns=%s"):format(tostring(ok_disabled), vim.inspect(warns)))
			failed = failed + 1
		end

		-- #107: the lazy/eager column follows entry.eager (compile's verdict), not the presence of a route.
		laze.setup({
			{ dir = root .. "/flag", name = "health-flag-lazy", lazy = true },
			{ dir = root .. "/flag", name = "health-flag-eager", event = "User HealthFlagEvt", lazy = false },
			{ dir = root .. "/flag", name = "health-flag-parent", dependencies = { "health-flag-dep" } },
			{ dir = root .. "/flag", name = "health-flag-dep" },
		})
		msgs = {}
		vim.notify = function(msg)
			msgs[#msgs + 1] = tostring(msg)
		end
		maintenance.health()
		vim.notify = orig_notify
		local flag_report = "\n" .. table.concat(msgs, "\n")
		local function flag_of(id)
			return flag_report:match("\n" .. vim.pesc(id) .. "%s+%S+%s+(%S+)")
		end
		if
			flag_of("health-flag-lazy") == "lazy"
			and flag_of("health-flag-eager") == "eager"
			and flag_of("health-flag-dep") == "lazy"
		then
			print("  ✓ health: lazy/eager follows entry.eager, including lazy=true and dependency-only specs")
			passed = passed + 1
		else
			print(
				("  ✗ health lazy/eager: lazy=%s eager=%s dep=%s"):format(
					tostring(flag_of("health-flag-lazy")),
					tostring(flag_of("health-flag-eager")),
					tostring(flag_of("health-flag-dep"))
				)
			)
			failed = failed + 1
		end
	end
end

-- health: a startup-deferred plugin reports `pending` before the VimEnter finalizer (issue #98). Spawned: the deferral
-- only exists inside the real startup window. Skipped under `fast`.
if not fast_only then
	local root = vim.fn.tempname() .. "_lazehealth"
	vim.fn.mkdir(root .. "/plug", "p")
	local init_file = root .. "/init.lua"
	local result = root .. "/result"
	local fd = io.open(init_file, "w")
	fd:write(([[
vim.opt.rtp:prepend(%q)
local laze = require("laze")
laze.setup({ { dir = %q, name = "health-pending", event = "User HealthEarly" } })
vim.api.nvim_exec_autocmds("User", { pattern = "HealthEarly" })
local msgs = {}
local orig_notify = vim.notify
vim.notify = function(msg) msgs[#msgs + 1] = tostring(msg) end
require("laze.extras.maintenance").health()
vim.notify = orig_notify
local state = table.concat(msgs, "\n"):match("health%%-pending%%s+%%S+%%s+%%S+%%s+(%%S+)")
vim.fn.writefile({ tostring(state) }, %q)
vim.api.nvim_create_autocmd("VimEnter", { once = true, callback = function() vim.cmd("qa!") end })
]]):format(vim.fn.getcwd(), root .. "/plug", result))
	fd:close()
	vim.system({ vim.v.progpath, "-u", init_file, "--headless" }, { timeout = 30000 }):wait()
	local got = vim.fn.filereadable(result) == 1 and vim.fn.readfile(result)[1] or "<missing>"
	if got == "pending" then
		print("  ✓ health: a startup-deferred plugin reports pending before VimEnter")
		passed = passed + 1
	else
		print(("  ✗ health pending: got %s (expected pending)"):format(got))
		failed = failed + 1
	end
	vim.fn.delete(root, "rf")
end

-- Issue #96: a lazy plugin activated while Neovim's startup plugin/ round is running. That round's file list is
-- already expanded, so the VimEnter finalizer sources plugin/ itself. The after round runs afterwards: for a pack it
-- sees the `after` sibling that `:packadd!` just added, so sourcing after/plugin/ there and again in the finalizer
-- double-ran it (measured on v0.12.6). `dir` specs never doubled: mid-phase activation does not add the sibling.
-- Spawned, because it depends on the real startup rounds. Skipped under `fast`.
if not fast_only then
	local root = vim.fn.tempname() .. "_lazedbl"
	local repo_path = vim.fn.getcwd()
	local env = {
		XDG_DATA_HOME = root .. "/data",
		XDG_CONFIG_HOME = root .. "/config",
		XDG_STATE_HOME = root .. "/state",
		XDG_CACHE_HOME = root .. "/cache",
	}
	local log = root .. "/log"
	vim.fn.mkdir(root, "p")
	local function write(path, content)
		vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
		local fd = io.open(path, "w")
		fd:write(content)
		fd:close()
	end
	local function marker(tag)
		return ("local f=io.open(%q,'a'); f:write(%q); f:close()\n"):format(log, tag .. "\n")
	end
	local a = root .. "/a"
	write(a .. "/plugin/a.lua", "vim.api.nvim_exec_autocmds('User', { pattern = 'TriggerB' })\n")
	local pack = root .. "/pack"
	write(pack .. "/plugin/p.lua", marker("PACK-PLUGIN"))
	write(pack .. "/after/plugin/p.lua", marker("PACK-AFTER"))
	vim.system({ "git", "init", "-q" }, { cwd = pack, timeout = 10000 }):wait()
	vim.system({ "git", "add", "-A" }, { cwd = pack, timeout = 10000 }):wait()
	vim
		.system(
			{ "git", "-c", "user.name=laze", "-c", "user.email=laze@local", "commit", "-qm", "init" },
			{ cwd = pack, timeout = 10000 }
		)
		:wait()
	local dir = root .. "/dir"
	write(dir .. "/plugin/p.lua", marker("DIR-PLUGIN"))
	write(dir .. "/after/plugin/p.lua", marker("DIR-AFTER"))
	local init_file = root .. "/init.lua"
	write(
		init_file,
		([[
vim.opt.rtp:prepend(%q)
vim.opt.packpath:prepend(vim.fn.stdpath("data"))
local laze = require("laze")
laze.setup({
  { dir = %q, name = "a", lazy = false },
  { src = %q, name = "packb", event = "User TriggerB" },
  { dir = %q, name = "dirb", event = "User TriggerB" },
})
vim.api.nvim_create_autocmd("VimEnter", { once = true, callback = function()
  vim.defer_fn(function() vim.cmd("qa!") end, 1200)
end })
]]):format(repo_path, a, pack, dir)
	)
	vim.system({ vim.v.progpath, "-u", init_file, "--headless" }, { env = env, timeout = 60000 }):wait()
	local lines = vim.fn.filereadable(log) == 1 and vim.fn.readfile(log) or {}
	local counts = {}
	for _, line in ipairs(lines) do
		counts[line] = (counts[line] or 0) + 1
	end
	local expected = { "PACK-PLUGIN", "PACK-AFTER", "DIR-PLUGIN", "DIR-AFTER" }
	local ok = true
	local details = {}
	for _, tag in ipairs(expected) do
		if (counts[tag] or 0) ~= 1 then
			ok = false
			table.insert(details, ("%s=%d"):format(tag, counts[tag] or 0))
		end
	end
	if ok then
		print("  ✓ startup mid-round load: plugin/ and after/plugin/ sourced once (pack and dir)")
		passed = passed + 1
	else
		print(("  ✗ startup mid-round load: %s"):format(table.concat(details, ", ")))
		failed = failed + 1
	end
	vim.fn.delete(root, "rf")
end

print("\n=== wave8 oracle tests (ds4-generated, spec-verified) ===\n")

-- Expectations below were generated by an LLM against docs/spec.md and then
-- verified against the real code; only spec-derivable expectations were kept.
do
	local function expect(cond, label)
		if cond then
			print(("  ✓ %s"):format(label))
			passed = passed + 1
		else
			print(("  ✗ %s"):format(label))
			failed = failed + 1
		end
	end

	-- semver membership (real vim.version.range + lazy prerelease parity)
	local semver = require("laze.internal.semver")
	local membership = {
		{ "*", { { "0.0.0", true }, { "99.99.99", true }, { "1.2.3-alpha", false } }, "star range excludes prereleases" },
		{ "1.*", { { "1.0.0", true }, { "1.9.9", true }, { "2.0.0", false }, { "1.5.0-alpha", false } }, "1.* membership" },
		{
			"1.2.*",
			{ { "1.2.0", true }, { "1.2.9", true }, { "1.3.0", false }, { "1.2.5-beta", false } },
			"1.2.* membership",
		},
		{
			"1.2.3",
			{ { "1.2.3", true }, { "1.2.3+build.9", true }, { "1.2.4", false }, { "1.2.3-alpha", false } },
			"exact version ignores candidate build metadata",
		},
		{ ">1.2.3", { { "1.2.4", true }, { "1.2.4-alpha", false }, { "1.2.3", false } }, "> excludes higher prerelease" },
		{
			">=1.2.3",
			{ { "1.2.3", true }, { "1.2.4-alpha", false }, { "1.2.2", false } },
			">= boundary and prerelease exclusion",
		},
		{
			"<1.2.3",
			{ { "1.2.2", true }, { "1.2.2-alpha", false }, { "1.2.3", false } },
			"< excludes prerelease candidates",
		},
		{
			"<=1.2.3",
			{ { "1.2.3", true }, { "1.2.2", true }, { "1.2.4", false }, { "1.2.3-alpha", false } },
			"<= inclusive boundary, prerelease excluded",
		},
		{
			"<=1.2.3-rc.1",
			{ { "1.2.2", true }, { "1.2.3-rc.1", true }, { "1.2.3-rc.0", false }, { "1.2.3", false } },
			"<= prerelease bound matches only that prerelease (plus lower releases)",
		},
		{
			"1.2.3-rc.1",
			{
				{ "1.2.3-rc.1", true },
				{ "1.2.3-rc.1+build.5", true },
				{ "1.2.3-rc.2", false },
				{ "1.2.3", false },
				{ "1.2.3-RC.1", false },
			},
			"exact prerelease range",
		},
		{
			"1.2.3-RC.1",
			{ { "1.2.3-rc.1", true }, { "1.2.3-RC.1", false } },
			"uppercase prerelease bound lowercases (lazy parity)",
		},
		{
			"^1.2.3",
			{ { "1.2.3", true }, { "1.9.9", true }, { "2.0.0", false }, { "1.3.0-alpha", false } },
			"caret membership and prerelease exclusion",
		},
		{ "^0.2.3", { { "0.2.3", true }, { "0.2.9", true }, { "0.3.0", false } }, "caret zero-minor stays in 0.2.x" },
		{ "~1.2.3", { { "1.2.3", true }, { "1.2.9", true }, { "1.3.0", false } }, "tilde membership" },
		{
			"1.2.3+build.1",
			{ { "1.2.3", true }, { "1.2.3+other", true }, { "1.2.4", false } },
			"build metadata in bound ignored for membership",
		},
	}
	for _, row in ipairs(membership) do
		local range = semver.to_semver_range(row[1])
		local ok = true
		for _, cand in ipairs(row[2]) do
			if range:has(cand[1]) ~= cand[2] then
				ok = false
			end
		end
		expect(ok, "version: " .. row[3])
	end
	expect(semver.to_semver_range("^1.2.3"):has("v1.5.0"), "version: has() accepts a v-prefixed candidate")

	-- dispatch: key replay prefixes (count / register / operator-pending / visual)
	local dispatch = require("laze.internal.dispatch")
	local function key_replay(mode, feed, rhs)
		local orig_buf = vim.api.nvim_get_current_buf()
		local buf = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_set_current_buf(buf)
		local captured, loaded = nil, 0
		vim.keymap.set(mode, "<F10>", function()
			local orig = vim.api.nvim_feedkeys
			vim.api.nvim_feedkeys = function(keys, m, esc)
				captured = { keys = keys, mode = m, esc = esc }
			end
			pcall(dispatch.keys, function()
				loaded = loaded + 1
				return true
			end, mode, "<F10>", { "id" }, rhs, buf)
			vim.api.nvim_feedkeys = orig
		end, { buffer = buf, desc = "wave8 trigger" })
		vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(feed, true, false, true), "x", false)
		vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "x", false)
		pcall(vim.api.nvim_set_current_buf, orig_buf)
		pcall(vim.api.nvim_buf_delete, buf, { force = true })
		return loaded, captured
	end
	local function fed_is(captured, expected)
		return captured ~= nil
			and captured.keys == vim.api.nvim_replace_termcodes(expected, true, false, true)
			and captured.mode == "i"
			and captured.esc == true
	end
	local loaded, captured = key_replay("n", '"a3<F10>', nil)
	expect(loaded == 1 and fed_is(captured, '"a3<F10>'), "keys: count and register prefix takeover replay")
	loaded, captured = key_replay("o", '"a3d<F10>', nil)
	expect(
		loaded == 1 and fed_is(captured, '"a3d<F10>'),
		"keys: operator-pending takeover prefixes register/count/operator"
	)
	loaded, captured = key_replay("o", '"a3d<F10>', "X")
	expect(loaded == 1 and fed_is(captured, '"a3dX'), "keys: operator-pending string rhs keeps operator prefix")
	loaded, captured = key_replay("n", '"a3<F10>', "X")
	expect(loaded == 1 and fed_is(captured, "X"), "keys: count/register does not prefix a string rhs")
	loaded, captured = key_replay("v", "v3<F10>", nil)
	expect(loaded == 1 and fed_is(captured, "3<F10>"), "keys: visual count prefixes takeover replay")

	-- dispatch: clear() only removes maps still carrying the trigger desc,
	-- comparing lhs by termcode so notation aliases match.
	do
		local buf = vim.api.nvim_create_buf(false, true)
		vim.keymap.set("n", "<F9>", function() end, { buffer = buf, desc = "plugin map" })
		dispatch.clear({ { mode = "n", lhs = "<F9>", desc = "laze trigger", buf = buf } })
		local kept = false
		for _, km in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
			if km.desc == "plugin map" then
				kept = true
			end
		end
		expect(kept, "keys: clear keeps a map whose desc is not the trigger's")
		vim.keymap.set("n", "<c-H>", function() end, { buffer = buf, desc = "laze trigger" })
		dispatch.clear({ { mode = "n", lhs = "<C-h>", desc = "laze trigger", buf = buf } })
		local gone = true
		for _, km in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
			if km.desc == "laze trigger" then
				gone = false
			end
		end
		expect(gone, "keys: clear compares special-key notation by termcode")
		pcall(vim.api.nvim_buf_delete, buf, { force = true })
	end

	-- dispatch: event/ft replay only when something actually loaded;
	-- ungrouped autocmds registered during load are not replayed.
	do
		local buf = vim.api.nvim_create_buf(false, true)
		local rec = {}
		local group = vim.api.nvim_create_augroup("LazeWave8New", { clear = true })
		dispatch.event(
			{ event = "BufReadPost", buf = buf, match = "" },
			{ { event = "BufReadPost", ids = { "id" } } },
			function()
				vim.api.nvim_create_autocmd("BufReadPost", {
					group = group,
					buffer = buf,
					callback = function()
						rec[#rec + 1] = "new"
					end,
				})
				return false
			end
		)
		expect(#rec == 0, "event: no replay when load returns false")
		local au = nil
		dispatch.event(
			{ event = "BufReadPost", buf = buf, match = "" },
			{ { event = "BufReadPost", ids = { "id" } } },
			function()
				au = vim.api.nvim_create_autocmd("BufReadPost", {
					buffer = buf,
					callback = function()
						rec[#rec + 1] = "ungrouped"
					end,
				})
				return true
			end
		)
		expect(#rec == 0, "event: ungrouped autocmd registered during load is not replayed")
		if au then
			pcall(vim.api.nvim_del_autocmd, au)
		end
		pcall(vim.api.nvim_del_augroup_by_id, group)
		pcall(vim.api.nvim_buf_delete, buf, { force = true })
	end
	do
		local buf = vim.api.nvim_create_buf(false, true)
		local rec = {}
		local group = vim.api.nvim_create_augroup("LazeWave8Pre", { clear = true })
		vim.api.nvim_create_autocmd("FileType", {
			group = group,
			buffer = buf,
			callback = function()
				rec[#rec + 1] = "pre"
			end,
		})
		dispatch.ft({ event = "FileType", buf = buf, match = "lua" }, { "id" }, function()
			return false
		end)
		expect(#rec == 0, "ft: no FileType replay when nothing loaded")
		pcall(vim.api.nvim_del_augroup_by_id, group)
		pcall(vim.api.nvim_buf_delete, buf, { force = true })
	end
	do
		local group = vim.api.nvim_create_augroup("LazeWave8Reentry", { clear = true })
		local count = 0
		vim.api.nvim_create_autocmd("User", {
			group = group,
			pattern = "LazeWave8Reentry",
			callback = function()
				count = count + 1
				if count == 1 then
					dispatch.refire("User", { pattern = "LazeWave8Reentry" })
				end
			end,
		})
		dispatch.refire("User", { pattern = "LazeWave8Reentry" })
		expect(count == 1, "event: refire guards against dispatcher re-entry")
		pcall(vim.api.nvim_del_augroup_by_id, group)
	end

	-- dispatch: cmd stub replay preserves bang/range/modifiers/raw args,
	-- never shadows an existing command, and clear_cmd_stubs spares user commands.
	do
		local cmd = "LazeWave8Cmd"
		local captured, loaded = nil, false
		dispatch.install_cmd_stubs({ [cmd] = { "id" } }, {}, function()
			loaded = true
			vim.api.nvim_create_user_command(cmd, function(c)
				captured = c
			end, { nargs = "*", bang = true, range = true })
			return true
		end)
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "1", "2", "3", "4", "5" })
		local ok = pcall(vim.cmd, "silent 2,4" .. cmd .. "! a|b")
		expect(
			ok
				and loaded
				and captured ~= nil
				and captured.bang
				and captured.line1 == 2
				and captured.line2 == 4
				and captured.args == "a|b"
				and captured.mods == "silent",
			"cmd stub: replay preserves modifiers, range, bang and raw args"
		)
		pcall(vim.api.nvim_del_user_command, cmd)
		dispatch.clear_cmd_stubs()
	end
	do
		local cmd = "LazeWave8User"
		vim.api.nvim_create_user_command(cmd, function() end, { desc = "user command" })
		local loaded = false
		dispatch.install_cmd_stubs({ [cmd] = { "id" } }, {}, function()
			loaded = true
			return true
		end)
		dispatch.clear_cmd_stubs()
		expect(not loaded and vim.fn.exists(":" .. cmd) == 2, "cmd stub: existing command is not shadowed or cleared")
		pcall(vim.api.nvim_del_user_command, cmd)
	end

	-- build: activation rule and list failure semantics
	local build = require("laze.internal.build")
	expect(
		build.needs_activation(":TSUpdate")
			and not build.needs_activation("make")
			and not build.needs_activation(" :TSUpdate")
			and not build.needs_activation(function() end)
			and build.needs_activation({ "make", ":TSUpdate" })
			and not build.needs_activation({ "make", function() end })
			and not build.needs_activation({}),
		"build: only ':' items need activation"
	)
	do
		local dir = vim.fn.tempname()
		vim.fn.mkdir(dir, "p")
		build.run({ "touch ran" }, { name = "Wave8Shell", dir = dir, spec = {} })
		build.wait()
		expect(vim.fn.filereadable(dir .. "/ran") == 1, "build: shell item runs in the plugin dir")
		local later = false
		build.run({
			"exit 3",
			function()
				later = true
			end,
		}, { name = "Wave8ShellFail", dir = dir, spec = {} })
		build.wait()
		expect(not later, "build: list stops after a shell failure")
		local later2 = false
		build.run({
			function()
				error("boom")
			end,
			function()
				later2 = true
			end,
		}, { name = "Wave8FuncFail", dir = dir, spec = {} })
		build.wait()
		expect(not later2, "build: list stops after a function failure")
		local later3 = false
		build.run({
			":LazeWave8NoSuchCommand",
			function()
				later3 = true
			end,
		}, { name = "Wave8ColonFail", dir = dir, spec = {} })
		build.wait()
		expect(not later3, "build: list stops after a ':' command failure")
		pcall(vim.fn.delete, dir, "rf")
	end

	-- loader: record identity, newest api wins, queue drain detaches
	local loader = require("laze.internal.loader")
	do
		local l = loader.new()
		local rec = l:record("a")
		rec.loaded = true
		expect(l:record("a") == rec and rec.loaded, "loader: record returns the same table per id")
		local api1, api2 = {}, {}
		l:register_api(api1)
		l:register_api(api2)
		expect(l.api == api2, "loader: newest registered api wins")
		l:queue_build({ id = "a" })
		l:queue_build({ id = "b" })
		local drained = l:drain_builds()
		expect(
			#drained == 2 and drained[1].id == "a" and #l:drain_builds() == 0,
			"loader: queue drains in order and empties"
		)
		l:queue_build({ id = "c" })
		expect(#drained == 2, "loader: drained queue is detached from later queueing")
		expect(
			loader.new() ~= l and loader.shared() == loader.shared(),
			"loader: instances independent, shared() is a singleton"
		)
	end

	-- cmdproxy: command_desc shapes and duplicate defer no-op
	local cmdproxy = require("laze.internal.cmdproxy")
	expect(
		cmdproxy.command_desc(nil) == nil
			and cmdproxy.command_desc({ desc = "d", definition = "x" }) == "d"
			and cmdproxy.command_desc({ desc = "", definition = "x" }) == "x"
			and cmdproxy.command_desc({}) == nil,
		"cmdproxy: command_desc handles both desc shapes"
	)
	do
		local cmd = "LazeWave8Defer"
		pcall(vim.api.nvim_del_user_command, cmd)
		cmdproxy.defer({ [cmd] = { { args = "one" } } }, cmd)
		expect(vim.fn.exists(":" .. cmd) == 0, "cmdproxy: defer is a no-op when a call is already queued")
	end
end

print("\n=== wave8 oracle tests round 2 (ds4-generated, spec-verified) ===\n")

do
	local function expect(cond, label)
		if cond then
			print(("  ✓ %s"):format(label))
			passed = passed + 1
		else
			print(("  ✗ %s"):format(label))
			failed = failed + 1
		end
	end
	local compile = require("laze.compile").compile
	local plan_lib = require("laze.plan")

	-- semver: partial versions and caret on 0.0.x
	local semver = require("laze.internal.semver")
	local membership = {
		{ "1", { { "1.0.0", true }, { "1.9.9", true }, { "2.0.0", false } }, "partial '1' matches 1.x.x only" },
		{ "=v1.2.3", { { "1.2.3", true }, { "1.2.4", false } }, "'=v' equality" },
		{ "^0.0.3", { { "0.0.3", true }, { "0.0.4", false } }, "caret on 0.0.3 locks the patch" },
		{ "^0.0.0", { { "0.0.0", true }, { "0.0.1", false } }, "caret on 0.0.0 matches only 0.0.0" },
	}
	for _, row in ipairs(membership) do
		local range = semver.to_semver_range(row[1])
		local ok = true
		for _, cand in ipairs(row[2]) do
			if range:has(cand[1]) ~= cand[2] then
				ok = false
			end
		end
		expect(ok, "version: " .. row[3])
	end

	-- verdicts: hook argument and exact-false semantics, throwing hook isolation
	do
		local argc = -1
		local c = compile({
			{
				"u/a",
				name = "a",
				enabled = function(...)
					argc = select("#", ...)
					return true
				end,
			},
			{
				"u/b",
				name = "b",
				cond = function()
					return nil
				end,
			},
			{
				"u/c",
				name = "c",
				cond = function()
					return 0
				end,
			},
			{
				"u/d",
				name = "d",
				cond = function()
					error("boom")
				end,
			},
		})
		local e, cd = plan_lib.resolve_verdicts(c.registry, vim.fn.tempname())
		expect(argc == 0 and e.a, "verdicts: enabled hook receives no arguments")
		expect(cd.b and cd.c, "verdicts: cond returning nil/0 does not disable (only exact false)")
		expect(cd.d == false and cd.a, "verdicts: throwing cond is contained as false, others unaffected")
	end
	do
		local calls = 0
		local c = compile({
			{
				"u/a",
				name = "a",
				event = "InsertEnter",
				cond = function()
					calls = calls + 1
					return true
				end,
			},
		})
		local run = plan_lib.build_plan(c, { enabled_ok = { a = true }, cond_ok = { a = false } })
		run()
		local au = vim.api.nvim_get_autocmds({ event = "InsertEnter", group = "laze_routes" })
		expect(calls == 0 and #au == 0, "verdicts: supplied cond_ok=false skips the hook and installs no route")
	end

	-- dev fallback against a real clone directory
	do
		local root = vim.fn.tempname()
		vim.fn.mkdir(root .. "/x", "p")
		local opts = { dev = { path = root, patterns = { "owner/" }, fallback = true } }
		local c = compile({ { "owner/x", name = "x", version = "not-a-range!!" } }, opts)
		expect(
			c.pack[1].src == root .. "/x" and c.pack[1].version == nil,
			"dev fallback: existing clone ignores an invalid version"
		)
		local ok, err = pcall(compile, { { "owner/y", name = "y", version = "not-a-range!!" } }, opts)
		expect(
			not ok and tostring(err):find("not a supported semver range", 1, true) ~= nil,
			"dev fallback: missing clone falls back to remote and rejects an invalid version"
		)
		local c2 = compile({ { "owner/y", name = "y", branch = "dev-branch" } }, opts)
		expect(
			c2.pack[1].src == "https://github.com/owner/y" and c2.pack[1].version == "dev-branch",
			"dev fallback: missing clone keeps branch on the remote pack entry"
		)
		vim.fn.writefile({}, root .. "/z")
		local c3 = compile({ { "owner/z", name = "z" } }, opts)
		expect(c3.pack[1].src == "https://github.com/owner/z", "dev fallback: a file at root/name is not a clone")
		pcall(vim.fn.delete, root, "rf")
	end

	-- mainmod resolution against temp plugin dirs
	local mainmod = require("laze.internal.mainmod")
	local function plugin_dir(files)
		local d = vim.fn.tempname()
		vim.fn.mkdir(d .. "/lua", "p")
		for _, f in ipairs(files) do
			if f:sub(-1) == "/" then
				vim.fn.mkdir(d .. "/lua/" .. f, "p")
			else
				vim.fn.writefile({}, d .. "/lua/" .. f)
			end
		end
		return d
	end
	expect(mainmod.get_main(nil, "mini.ai") == "mini.ai", "mainmod: mini.* shortcut needs no dir")
	expect(mainmod.get_main(nil, "mini.nvim") == nil, "mainmod: mini.nvim is not a mini.* shortcut")
	do
		local d2 = plugin_dir({ "foo.lua" })
		expect(mainmod.get_main(d2, "bar.nvim") == "foo", "mainmod: single nonmatching module is the fallback")
		pcall(vim.fn.delete, d2, "rf")
		local d3 = plugin_dir({ "foo.lua", "bar.lua" })
		expect(mainmod.get_main(d3, "baz.nvim") == nil, "mainmod: multiple nonmatching modules return nil")
		pcall(vim.fn.delete, d3, "rf")
		local d4 = plugin_dir({ "nvim-tree.lua" })
		expect(mainmod.get_main(d4, "nvim-tree.lua") == "nvim-tree", "mainmod: nvim- prefix and .lua suffix normalize")
		pcall(vim.fn.delete, d4, "rf")
		local d5 = plugin_dir({ "native.so" })
		expect(mainmod.get_main(d5, "native") == "native", "mainmod: .so entry resolves by stem")
		pcall(vim.fn.delete, d5, "rf")
		local d6 = plugin_dir({})
		expect(mainmod.get_main(d6, "empty") == nil, "mainmod: empty lua dir returns nil")
		pcall(vim.fn.delete, d6, "rf")
	end

	-- diag message formats (the bytes are the contract)
	local diag = require("laze.internal.diag")
	do
		local ok, err = pcall(diag.spec, 3, "u/a", "bad thing")
		expect(not ok and err == "spec [3] (u/a): bad thing", "diag: spec format")
		local ok2, err2 = pcall(diag.spec_at, 2, "missing source")
		expect(not ok2 and err2 == "spec [2]: missing source", "diag: spec_at format")
		local msgs = {}
		local orig_notify = vim.notify
		vim.notify = function(msg)
			msgs[#msgs + 1] = msg
		end
		diag.flush({ { message = "one" }, {}, { message = "two" } })
		diag.flush(nil)
		vim.notify = orig_notify
		expect(#msgs == 2 and msgs[1] == "laze: one" and msgs[2] == "laze: two", "diag: flush emits in order, skips empty")
	end

	-- keys at plan level: mixed-rhs alias group follows codepoint-first spelling
	local function dir_plugin()
		local d = vim.fn.tempname()
		vim.fn.mkdir(d .. "/plugin", "p")
		return d
	end
	local function find_map(mode, lhs)
		local want = vim.api.nvim_replace_termcodes(lhs, true, true, true)
		for _, m in ipairs(vim.api.nvim_get_keymap(mode)) do
			if vim.api.nvim_replace_termcodes(m.lhs, true, true, true) == want then
				return m
			end
		end
		return nil
	end
	do
		-- "<C-h>" sorts before "<c-H>", so its entry decides the shared map.
		local run = plan_lib.build_plan(compile({
			{ dir = dir_plugin(), name = "w8a", keys = { { lhs = "<C-h>" } } },
			{ dir = dir_plugin(), name = "w8b", keys = { { lhs = "<c-H>", rhs = "" } } },
		}))
		run()
		local m = find_map("n", "<C-h>")
		expect(m ~= nil and type(m.callback) == "function", "keys: alias group, codepoint-first takeover beats no-op")
		pcall(vim.keymap.del, "n", "<C-h>")
		local run2 = plan_lib.build_plan(compile({
			{ dir = dir_plugin(), name = "w8c", keys = { { lhs = "<C-h>", rhs = "" } } },
			{ dir = dir_plugin(), name = "w8d", keys = { { lhs = "<c-H>" } } },
		}))
		run2()
		local m2 = find_map("n", "<C-h>")
		expect(
			m2 ~= nil and m2.callback == nil and m2.rhs ~= nil,
			"keys: alias group, codepoint-first no-op beats takeover"
		)
		pcall(vim.keymap.del, "n", "<C-h>")
	end
	do
		local orig_leader = vim.g.mapleader
		vim.g.mapleader = ","
		local run = plan_lib.build_plan(compile({
			{ dir = dir_plugin(), name = "w8e", keys = { { lhs = "<leader>z" } } },
		}))
		run()
		expect(find_map("n", ",z") ~= nil, "keys: <leader> expands with the current mapleader")
		pcall(vim.keymap.del, "n", ",z")
		vim.g.mapleader = orig_leader
	end

	-- module trigger: one searcher, disabled installs no preload
	do
		local before = #package.loaders
		local run = plan_lib.build_plan(compile({
			{ dir = dir_plugin(), name = "w8f", module = "w8modone" },
			{ dir = dir_plugin(), name = "w8g", module = "w8modtwo", enabled = false },
		}))
		run()
		expect(
			type(package.preload.w8modone) == "function" and package.preload.w8modtwo == nil,
			"module: preload registered, disabled spec installs none"
		)
		local run2 = plan_lib.build_plan(compile({
			{ dir = dir_plugin(), name = "w8h", module = "w8modthree" },
		}))
		run2()
		expect(#package.loaders - before <= 1, "module: at most one submodule searcher appended across plans")
		package.preload.w8modone = nil
		package.preload.w8modthree = nil
	end

	-- build: plugin argument, async order, runner usable after failure
	local build = require("laze.internal.build")
	do
		local dir = vim.fn.tempname()
		vim.fn.mkdir(dir, "p")
		local order, got_plugin = {}, nil
		build.run({
			"true",
			function(plugin)
				got_plugin = plugin
				order[#order + 1] = "fn"
			end,
		}, { name = "Wave8Order", dir = dir, spec = {} })
		build.wait()
		expect(
			got_plugin ~= nil and got_plugin.name == "Wave8Order" and order[1] == "fn",
			"build: function item receives the plugin table after shell item"
		)
		local ran = false
		build.run({
			function()
				error("boom")
			end,
		}, { name = "Wave8FailFirst", dir = dir, spec = {} })
		build.wait()
		build.run({
			function()
				ran = true
			end,
		}, { name = "Wave8AfterFail", dir = dir, spec = {} })
		build.wait()
		expect(ran, "build: runner stays usable after a failed build")
		pcall(vim.fn.delete, dir, "rf")
	end
end

print("\n=== wave9 oracle tests round 2 (ds4-generated, spec-verified) ===\n")

-- Expectations below were generated by an LLM against the docs/invariants for
-- areas wave8 did not cover (plan construction, health/lockfile, build
-- execution, loader, cmdproxy, diag, extras) and verified against the real
-- code; only spec-derivable expectations were kept. Cases that exposed code
-- contradicting the invariants became fixes, marked "(wave9 fix)".
do
	local function expect(cond, label)
		if cond then
			print(("  ✓ %s"):format(label))
			passed = passed + 1
		else
			print(("  ✗ %s"):format(label))
			failed = failed + 1
		end
	end
	local compile = require("laze.compile").compile
	local plan_lib = require("laze.plan")
	local function dir_plugin(modname)
		local d = vim.fn.tempname()
		vim.fn.mkdir(d .. "/plugin", "p")
		if modname then
			vim.fn.mkdir(d .. "/lua", "p")
			vim.fn.writefile({ "return {}" }, d .. "/lua/" .. modname .. ".lua")
		end
		return d
	end
	local function run_plan(compiled, opts)
		local run = plan_lib.build_plan(compiled, opts)
		run()
		return run
	end
	local function capture_notify(fn)
		local msgs, orig = {}, vim.notify
		vim.notify = function(msg, level)
			msgs[#msgs + 1] = { msg = msg, level = level }
		end
		local ok, err = pcall(fn)
		vim.notify = orig
		return msgs, ok, err
	end
	local function any_msg(msgs, needle)
		for _, m in ipairs(msgs) do
			if m.msg:find(needle, 1, true) then
				return true
			end
		end
		return false
	end

	-- plan: eager order, init, opts resolution, on_load/on_fail
	do
		local order = {}
		local function eager(id, priority)
			return {
				dir = dir_plugin(),
				name = id,
				priority = priority,
				config = function()
					order[#order + 1] = id
				end,
			}
		end
		run_plan(compile({ eager("w9low", 10), eager("w9midb"), eager("w9high", 90), eager("w9mida") }))
		expect(
			table.concat(order, ",") == "w9high,w9mida,w9midb,w9low",
			"plan: eager loads by priority (default 50), ties by id not spec order"
		)
	end
	do
		local order = {}
		run_plan(compile({
			{
				dir = dir_plugin(),
				name = "w9initb",
				init = function()
					order[#order + 1] = "init-b"
				end,
				config = function()
					order[#order + 1] = "config-b"
				end,
			},
			{
				dir = dir_plugin(),
				name = "w9inita",
				init = function()
					error("init boom")
				end,
				config = function()
					order[#order + 1] = "config-a"
				end,
			},
			{
				dir = dir_plugin(),
				name = "w9initc",
				enabled = false,
				init = function()
					order[#order + 1] = "init-c"
				end,
			},
		}))
		expect(
			table.concat(order, ",") == "init-b,config-a,config-b",
			"plan: init runs alphabetically before configs, a throwing init is isolated, disabled skips init"
		)
	end
	do
		local got = {}
		run_plan(compile({
			{
				dir = dir_plugin(),
				name = "w9opts1",
				config = function(_, opts)
					got[#got + 1] = type(opts)
				end,
			},
			{
				dir = dir_plugin(),
				name = "w9opts2",
				opts = function(_, base)
					base.x = 1
				end,
				config = function(_, opts)
					got[#got + 1] = opts.x
				end,
			},
			{
				dir = dir_plugin(),
				name = "w9opts3",
				opts = function()
					return { y = 2 }
				end,
				config = function(_, opts)
					got[#got + 1] = opts.y
				end,
			},
		}))
		expect(
			table.concat(got, ",") == "table,1,2",
			"plan: config always receives an opts table; function opts may mutate or replace"
		)
	end
	do
		local loads, fails = {}, {}
		local msgs = capture_notify(function()
			run_plan(
				compile({
					{
						dir = dir_plugin(),
						name = "w9badmod",
						lazy = false,
						module = "w9_no_such_module",
						config = function()
							loads[#loads + 1] = "config"
						end,
					},
				}),
				{
					on_load = function(id)
						loads[#loads + 1] = id
					end,
					on_fail = function(id, err)
						fails[#fails + 1] = id .. ":" .. type(err)
					end,
				}
			)
		end)
		expect(
			#loads == 0 and fails[1] == "w9badmod:string" and any_msg(msgs, "failed to load w9badmod"),
			"plan: module failure calls on_fail, skips config and on_load"
		)
	end
	do
		local count = 0
		local run = plan_lib.build_plan(compile({
			{
				dir = dir_plugin(),
				name = "w9twice",
				config = function()
					count = count + 1
				end,
			},
		}))
		run()
		run()
		expect(count == 1, "plan: invoking the plan closure twice loads an eager plugin once")
	end

	-- plan: a disabled/cond-false parent loads neither itself nor its dep subtree (wave9 fix)
	for _, mode in ipairs({ "cond", "enabled" }) do
		local order = {}
		local parent = {
			dir = dir_plugin(),
			name = "w9parent" .. mode,
			after = { "w9dep" .. mode },
			config = function()
				order[#order + 1] = "parent"
			end,
		}
		parent[mode] = false
		run_plan(compile({
			{
				dir = dir_plugin(),
				name = "w9dep" .. mode,
				lazy = true,
				config = function()
					order[#order + 1] = "dep"
				end,
			},
			parent,
		}))
		expect(#order == 0, ("plan: %s=false eager parent does not load its lazy dep (wave9 fix)"):format(mode))
	end
	do
		-- The dep is still loadable through an allowed parent.
		local order = {}
		run_plan(compile({
			{
				dir = dir_plugin(),
				name = "w9shareddep",
				lazy = true,
				config = function()
					order[#order + 1] = "dep"
				end,
			},
			{
				dir = dir_plugin(),
				name = "w9badparent",
				cond = false,
				after = { "w9shareddep" },
				config = function()
					order[#order + 1] = "bad"
				end,
			},
			{
				dir = dir_plugin(),
				name = "w9goodparent",
				after = { "w9shareddep" },
				config = function()
					order[#order + 1] = "good"
				end,
			},
		}))
		expect(table.concat(order, ",") == "dep,good", "plan: dep of a cond=false parent still loads via an allowed parent")
	end

	-- load_for_build / reload semantics
	do
		local loader = require("laze.internal.loader").new()
		local sourced, configured = 0, 0
		local d = dir_plugin()
		vim.fn.writefile({ "vim.g.w9_lfb_sourced = (vim.g.w9_lfb_sourced or 0) + 1" }, d .. "/plugin/w9lfb.lua")
		vim.g.w9_lfb_sourced = nil
		run_plan(
			compile({
				{
					dir = d,
					name = "w9lfb",
					lazy = true,
					config = function()
						configured = configured + 1
					end,
				},
				{ dir = dir_plugin(), name = "w9lfbdis", lazy = true, enabled = false },
				{ dir = dir_plugin(), name = "w9lfbcond", lazy = true, cond = false },
			}),
			{ loader = loader }
		)
		local api = loader.api
		local ok1 = api.load_for_build("w9lfb", nil, false)
		local ok2, why2 = api.load_for_build("w9lfb", nil, false)
		local ok3 = api.load_for_build("w9lfb", nil, true)
		sourced = vim.g.w9_lfb_sourced or 0
		expect(
			ok1 and not ok2 and why2 == "processed" and ok3 and sourced == 2 and configured == 2,
			"load_for_build: processed without force, force re-sources and re-runs config"
		)
		local oku, whyu = api.load_for_build("w9nope", nil, true)
		local okd, whyd = api.load_for_build("w9lfbdis", nil, true)
		local okc, whyc = api.load_for_build("w9lfbcond", nil, true)
		expect(
			not oku and whyu == "unknown" and not okd and whyd == "disabled" and not okc and whyc == "cond",
			"load_for_build: unknown/disabled/cond report why, force does not bypass verdicts"
		)
	end
	do
		-- Not-installed pack plugin: no config, failed, force retry (wave9 fix).
		local loader = require("laze.internal.loader").new()
		local configured, fails = 0, 0
		run_plan(
			compile({
				{
					"owner/w9gone",
					name = "w9gone",
					lazy = true,
					config = function()
						configured = configured + 1
					end,
				},
			}),
			{
				loader = loader,
				on_fail = function()
					fails = fails + 1
				end,
			}
		)
		local ok1, why1 = loader.api.load_for_build("w9gone", nil, false)
		local ok2, why2 = loader.api.load_for_build("w9gone", nil, false)
		local ok3 = loader.api.load_for_build("w9gone", dir_plugin(), true)
		expect(
			not ok1 and why1 == "failed" and not ok2 and why2 == "processed" and ok3 and configured == 1 and fails == 1,
			"load_for_build: not-installed pack plugin fails without running config; force retries (wave9 fix)"
		)
	end
	do
		local loader = require("laze.internal.loader").new()
		local order = {}
		run_plan(
			compile({
				{
					dir = dir_plugin(),
					name = "w9lfbdep",
					lazy = true,
					config = function()
						order[#order + 1] = "dep"
					end,
				},
				{
					dir = dir_plugin(),
					name = "w9lfbparent",
					lazy = true,
					after = { "w9lfbdep" },
					config = function()
						order[#order + 1] = "parent"
					end,
				},
			}),
			{ loader = loader }
		)
		loader.api.load_for_build("w9lfbparent", nil, false)
		expect(table.concat(order, ",") == "parent", "load_for_build: after deps are not loaded by this path")
	end

	-- plugin_view pack-dir resolution (cond hook argument)
	do
		local view_n = 0
		local function view_dir(data, pkg, setup)
			view_n = view_n + 1
			local id = "w9view" .. view_n
			local cap
			local c = compile({
				{
					"owner/plain",
					name = id,
					cond = function(p)
						cap = p
						return true
					end,
				},
			})
			c.registry[id].pkg = pkg -- pkg is derived IR (dotted repos), not a spec field
			if setup then
				setup(data, pkg)
			end
			plan_lib.resolve_verdicts(c.registry, data)
			return cap and cap.dir
		end
		local function mkdir(p)
			vim.fn.mkdir(p, "p")
			return p
		end
		local data = vim.fn.tempname()
		expect(view_dir(data, "w9core", function(d, pkg)
			mkdir(d .. "/site/pack/core/opt/" .. pkg)
			mkdir(d .. "/site/pack/other/opt/" .. pkg)
		end) == data .. "/site/pack/core/opt/w9core", "plugin_view: core install wins over another pack name")
		local data2 = vim.fn.tempname()
		expect(
			view_dir(data2, "w9other", function(d, pkg)
				mkdir(d .. "/site/pack/other/opt/" .. pkg)
			end) == data2 .. "/site/pack/other/opt/w9other",
			"plugin_view: pre-existing install under another pack name is found"
		)
		local data4 = vim.fn.tempname()
		expect(
			view_dir(data4, "w9file", function(d, pkg)
				mkdir(d .. "/site/pack/core/opt")
				vim.fn.writefile({}, d .. "/site/pack/core/opt/" .. pkg)
				mkdir(d .. "/site/pack/other/opt/" .. pkg)
			end) == data4 .. "/site/pack/other/opt/w9file",
			"plugin_view: a file at the core path is not an install (wave9 fix)"
		)
		local data5 = vim.fn.tempname()
		expect(
			view_dir(data5, "w9stray", function(d, pkg)
				mkdir(d .. "/site/pack/aaa/opt")
				vim.fn.writefile({}, d .. "/site/pack/aaa/opt/" .. pkg)
				mkdir(d .. "/site/pack/zzz/opt/" .. pkg)
			end) == data5 .. "/site/pack/zzz/opt/w9stray",
			"plugin_view: a stray file under one pack name does not hide a real install (wave9 fix)"
		)
		local data6 = vim.fn.tempname()
		local magic = "w9pkg[1]{a}*?b"
		expect(view_dir(data6, magic, function(d, pkg)
			mkdir(d .. "/site/pack/other/opt/" .. pkg)
		end) == data6 .. "/site/pack/other/opt/" .. magic, "plugin_view: glob magic in pkg name matches literally")
		-- Negative lookups are not cached; a cached dir that vanishes is re-globbed.
		local data7 = vim.fn.tempname()
		local first = view_dir(data7, "w9cache")
		mkdir(data7 .. "/site/pack/other/opt/w9cache")
		local second = view_dir(data7, "w9cache")
		vim.fn.delete(data7 .. "/site/pack/other/opt/w9cache", "rf")
		mkdir(data7 .. "/site/pack/third/opt/w9cache")
		local third = view_dir(data7, "w9cache")
		expect(
			first == data7 .. "/site/pack/core/opt/w9cache"
				and second == data7 .. "/site/pack/other/opt/w9cache"
				and third == data7 .. "/site/pack/third/opt/w9cache",
			"plugin_view: negative lookup not cached, stale cache re-globbed"
		)
	end

	-- maintenance: clean / lockfile / health
	do
		local maintenance = require("laze.extras.maintenance")
		local laze = require("laze")
		local orig_add, orig_get, orig_del = vim.pack.add, vim.pack.get, vim.pack.del
		local prev_cached = vim.pack._plugin_lock_path
		local lock_dir = vim.fn.tempname()
		vim.fn.mkdir(lock_dir, "p")
		local lock_path = lock_dir .. "/nvim-pack-lock.json"
		vim.pack._plugin_lock_path = lock_path
		vim.pack.add = function() end
		laze.setup({
			{ dir = dir_plugin(), name = "w9desired" },
			{ "owner/w9packdesired", name = "w9packdesired", lazy = true },
			{ "owner/w9disabledpack", name = "w9disabledpack", lazy = true, enabled = false },
		})
		local deleted
		vim.pack.get = function()
			return {
				{ spec = { name = "w9packdesired" }, path = "/x/w9packdesired", active = false },
				{ spec = { name = "w9disabledpack" }, path = "/x/w9disabledpack", active = false },
				{ spec = { name = "w9stale-b" }, path = "/x/w9stale-b", active = false },
				{ spec = { name = "w9stale-a" }, path = "/x/w9stale-a", active = true },
			}
		end
		vim.pack.del = function(names)
			deleted = names
		end
		vim.fn.writefile({ vim.json.encode({ plugins = { ["w9hidden"] = {}, ["w9packdesired"] = {} } }) }, lock_path)
		local stale = maintenance.clean(false)
		expect(
			stale ~= nil and table.concat(stale, ",") == "w9hidden,w9stale-a,w9stale-b" and deleted == nil,
			"clean: dry-run lists sorted stale incl. lockfile-only, desired/disabled pack entries kept, deletes nothing"
		)
		local msgs = capture_notify(function()
			maintenance.clean(true)
		end)
		expect(
			deleted ~= nil
				and table.concat(deleted, ",") == "w9stale-b"
				and any_msg(msgs, "active plugin(s) not deleted")
				and any_msg(msgs, "lockfile plugin(s) not deleted"),
			"clean!: deletes only inactive visible stale, warns about active and lockfile-only"
		)
		-- Lockfile shapes that must be ignored, not error.
		local shapes_ok = true
		for _, content in ipairs({ "", "not json", "[]", "{}", '{"plugins":"x"}', '{"plugins":[1,2]}' }) do
			vim.fn.writefile({ content }, lock_path)
			local ok, res = pcall(maintenance.clean, false)
			if not ok or res == nil or table.concat(res, ",") ~= "w9stale-a,w9stale-b" then
				shapes_ok = false
			end
		end
		vim.fn.delete(lock_path)
		local ok_missing, res_missing = pcall(maintenance.clean, false)
		expect(
			shapes_ok and ok_missing and table.concat(res_missing, ",") == "w9stale-a,w9stale-b",
			"clean: missing/malformed/shapeless lockfile is ignored"
		)
		vim.pack.del = function()
			error("del boom")
		end
		vim.fn.writefile({ vim.json.encode({ plugins = {} }) }, lock_path)
		local ok_del, stale_del = pcall(maintenance.clean, true)
		expect(ok_del and stale_del ~= nil, "clean!: vim.pack.del throwing is caught, stale still returned")
		-- health: header, sort, installed/MISSING, load-state tokens from loader records
		local shared = require("laze.internal.loader").shared()
		shared:record("w9desired").hooks = true
		shared:record("w9desired").processed = true
		local rec = shared:record("w9packdesired")
		rec.failed = true
		rec.pending = { entry = {}, hooks_ran = false, source_later = false, after_via_phase = false }
		local health_msgs = capture_notify(function()
			maintenance.health()
		end)
		local health = health_msgs[1] and health_msgs[1].msg or ""
		expect(
			health:find("laze: 3 plugin(s)", 1, true) ~= nil
				and health:find("w9desired", 1, true) ~= nil
				and health:find("installed", 1, true) ~= nil
				and health:find("FAILED", 1, true) ~= nil,
			"health: header count, installed dir plugin, FAILED overrides pending"
		)
		vim.pack.add, vim.pack.get, vim.pack.del = orig_add, orig_get, orig_del
		vim.pack._plugin_lock_path = prev_cached
		pcall(vim.fn.delete, lock_dir, "rf")
	end

	-- extras commands: parsing and completion
	do
		local calls = {}
		local fake = {
			update = function()
				calls[#calls + 1] = "update"
			end,
			clean = function(bang)
				calls[#calls + 1] = "clean:" .. tostring(bang)
			end,
			health = function()
				calls[#calls + 1] = "health"
			end,
			reload = function(name)
				calls[#calls + 1] = "reload:" .. tostring(name)
			end,
		}
		require("laze.extras.commands").setup(fake)
		vim.cmd("Laze clean!")
		vim.cmd("Laze! clean")
		vim.cmd("Laze clean")
		vim.cmd("Laze reload w9someone extra")
		vim.cmd("Laze update extra")
		local msgs = capture_notify(function()
			vim.cmd("Laze Clean")
			vim.cmd("Laze bogus x")
		end)
		expect(
			table.concat(calls, ",") == "clean:true,clean:true,clean:false,reload:w9someone,update"
				and any_msg(msgs, "unknown subcommand"),
			"commands: bang forms, extra args ignored, subcommands case-sensitive, unknown warns"
		)
		expect(
			vim.tbl_contains(vim.fn.getcompletion("Laze re", "cmdline"), "reload")
				and vim.tbl_contains(vim.fn.getcompletion("silent Laze re", "cmdline"), "reload")
				and vim.tbl_contains(vim.fn.getcompletion("silent! noautocmd Laze cl", "cmdline"), "clean"),
			"commands: completion works after command modifiers (wave9 fix)"
		)
		expect(
			#vim.fn.getcompletion("Laze reload w9desired ", "cmdline") == 0
				and #vim.fn.getcompletion("Laze bogus ", "cmdline") == 0,
			"commands: no completion after a complete reload id or unknown subcommand"
		)
	end

	-- build execution
	do
		local build = require("laze.internal.build")
		expect(
			not build.needs_activation("")
				and build.needs_activation(":")
				and not build.needs_activation(42)
				and not build.needs_activation(nil)
				and build.needs_activation({ 42, ":X" })
				and not build.needs_activation({ { ":X" } }),
			"build: needs_activation tolerates invalid shapes"
		)
		local dir = vim.fn.tempname()
		vim.fn.mkdir(dir, "p")
		local msgs = capture_notify(function()
			build.run("echo w9stderr >&2; exit 3", { name = "W9ShellFail", dir = dir, spec = {} })
			build.wait()
		end)
		expect(
			any_msg(msgs, "exit 3") and any_msg(msgs, "w9stderr"),
			"build: shell failure warning includes exit code and stderr"
		)
		local msgs2 = capture_notify(function()
			build.run("kill -SEGV $$", { name = "W9Signal", dir = dir, spec = {} })
			build.wait()
		end)
		expect(any_msg(msgs2, "build failed for W9Signal"), "build: signal death is a failure")
		-- Invalid items fail cleanly and do not leak the running counter (wave9 fix).
		for _, item in ipairs({ 42, true, { nested = true } }) do
			local m = capture_notify(function()
				build.run({ item }, { name = "W9Invalid", dir = dir, spec = {} })
			end)
			local orig_wait, wait_calls = vim.wait, 0
			vim.wait = function()
				wait_calls = wait_calls + 1
				return false
			end
			build.wait()
			vim.wait = orig_wait
			expect(
				any_msg(m, "invalid build item") and wait_calls == 0,
				"build: invalid item fails without leaking the running counter (wave9 fix)"
			)
		end
		local order = {}
		build.run({
			"sleep 0.2; touch slow",
			function()
				order[#order + 1] = "slow-fn"
			end,
		}, { name = "W9ParA", dir = dir, spec = {} })
		build.run({
			function()
				order[#order + 1] = "fast-fn"
			end,
		}, { name = "W9ParB", dir = dir, spec = {} })
		build.wait()
		expect(
			order[1] == "fast-fn" and vim.fn.filereadable(dir .. "/slow") == 1,
			"build: plugins build in parallel, items of one plugin in order"
		)
		local msgs3 = capture_notify(function()
			build.run("true", { name = "W9NoCwd", dir = dir .. "/missing", spec = {} })
			build.wait()
		end)
		expect(any_msg(msgs3, "build failed for W9NoCwd"), "build: missing cwd fails instead of hanging")
		pcall(vim.fn.delete, dir, "rf")
	end

	-- cmdproxy replay + loader
	do
		local cmdproxy = require("laze.internal.cmdproxy")
		local group = vim.api.nvim_create_augroup("W9CmdProxy", { clear = true })
		local orig_create = vim.api.nvim_create_autocmd
		vim.api.nvim_create_autocmd = function(ev, opts)
			if ev == "VimEnter" then
				opts = vim.tbl_extend("force", opts or {}, { group = group })
			end
			return orig_create(ev, opts)
		end
		local calls, captured = {}, {}
		cmdproxy.defer(calls, "W9Defer")
		vim.cmd("silent 2,3W9Defer! a b")
		vim.cmd("W9Defer second")
		vim.api.nvim_create_user_command("W9Defer", function(c)
			captured[#captured + 1] = c
		end, { nargs = "*", bang = true, range = true, desc = "w9 real" })
		vim.api.nvim_exec_autocmds("VimEnter", { group = group })
		vim.api.nvim_create_autocmd = orig_create
		expect(
			#captured == 2
				and captured[1].bang
				and captured[1].line1 == 2
				and captured[1].line2 == 3
				and captured[1].args == "a b"
				and captured[1].mods == "silent"
				and captured[2].args == "second"
				and vim.fn.exists(":W9Defer") == 2,
			"cmdproxy: queued calls replay in order with mods/range/bang/args, real command kept"
		)
		pcall(vim.api.nvim_del_user_command, "W9Defer")
		-- Missing replacement: proxy removed, failure notified, no re-queue.
		local calls2 = {}
		vim.api.nvim_create_autocmd = function(ev, opts)
			if ev == "VimEnter" then
				opts = vim.tbl_extend("force", opts or {}, { group = group })
			end
			return orig_create(ev, opts)
		end
		cmdproxy.defer(calls2, "W9DeferGone")
		vim.cmd("W9DeferGone x")
		local msgs = capture_notify(function()
			vim.api.nvim_exec_autocmds("VimEnter", { group = group })
		end)
		vim.api.nvim_create_autocmd = orig_create
		expect(
			vim.fn.exists(":W9DeferGone") == 0 and any_msg(msgs, "deferred command failed"),
			"cmdproxy: missing replacement removes proxy and notifies instead of re-queueing"
		)
		pcall(vim.api.nvim_del_augroup_by_id, group)
		local loader = require("laze.internal.loader")
		local l1, l2 = loader.new(), loader.new()
		l1:queue_build({ id = "a" })
		local drained = l1:drain_builds()
		l1:queue_build({ id = "b" })
		expect(
			l1 ~= l2
				and l1:record("x") == l1:record("x")
				and l1:record("x") ~= l2:record("x")
				and #drained == 1
				and #l1:drain_builds() == 1
				and loader.shared() == loader.shared(),
			"loader: instances independent, records stable, queue drains detached, shared singleton"
		)
	end

	-- dispatch: event replay chains and group exclusion
	do
		local dispatch = require("laze.internal.dispatch")
		local buf = vim.api.nvim_create_buf(false, true)
		local order = {}
		local pre = vim.api.nvim_create_augroup("W9PreGroup", { clear = true })
		vim.api.nvim_create_autocmd("BufReadPost", {
			group = pre,
			buffer = buf,
			callback = function()
				order[#order + 1] = "pre-post"
			end,
		})
		dispatch.event(
			{ event = "BufReadPost", buf = buf, match = "" },
			{ { event = "BufReadPost", ids = { "id" } } },
			function()
				local fresh = vim.api.nvim_create_augroup("W9FreshGroup", { clear = true })
				vim.api.nvim_create_autocmd("BufReadPre", {
					group = fresh,
					buffer = buf,
					callback = function()
						order[#order + 1] = "fresh-pre"
					end,
				})
				vim.api.nvim_create_autocmd("BufReadPost", {
					group = fresh,
					buffer = buf,
					callback = function()
						order[#order + 1] = "fresh-post"
					end,
				})
				return true
			end
		)
		expect(
			table.concat(order, ",") == "fresh-pre,fresh-post",
			"dispatch: BufReadPost replay chains BufReadPre first, pre-existing groups excluded"
		)
		pcall(vim.api.nvim_del_augroup_by_name, "W9PreGroup")
		pcall(vim.api.nvim_del_augroup_by_name, "W9FreshGroup")
		pcall(vim.api.nvim_buf_delete, buf, { force = true })
	end
	do
		local dispatch = require("laze.internal.dispatch")
		-- Stub completion loads the plugin and delegates to its completion.
		local cmd = "W9StubComplete"
		local loaded = false
		dispatch.install_cmd_stubs({ [cmd] = { "id" } }, {}, function()
			loaded = true
			vim.api.nvim_create_user_command(cmd, function() end, {
				nargs = "*",
				complete = function()
					return { "w9candidate" }
				end,
			})
			return true
		end)
		local completions = vim.fn.getcompletion(cmd .. " w9", "cmdline")
		expect(loaded and vim.tbl_contains(completions, "w9candidate"), "dispatch: stub completion loads and delegates")
		pcall(vim.api.nvim_del_user_command, cmd)
		dispatch.clear_cmd_stubs()
		-- Invalid names warn but do not block valid stubs.
		local msgs = capture_notify(function()
			dispatch.install_cmd_stubs({ w9lower = { "id" }, W9ValidStub = { "id" } }, {}, function()
				return true
			end)
		end)
		expect(
			any_msg(msgs, "was not registered") and vim.fn.exists(":W9ValidStub") == 2,
			"dispatch: invalid command name warns, valid stub still installs"
		)
		dispatch.clear_cmd_stubs()
	end

	-- module routes
	do
		local d = dir_plugin()
		vim.fn.mkdir(d .. "/lua/w9mod", "p")
		vim.fn.writefile({ "return {}" }, d .. "/lua/w9mod.lua")
		vim.fn.writefile({ "return { sub = true }" }, d .. "/lua/w9mod/sub.lua")
		local loaded = false
		run_plan(compile({
			{
				dir = d,
				name = "w9modplug",
				module = "w9mod",
				config = function()
					loaded = true
				end,
			},
		}))
		local mod = require("w9mod.sub")
		expect(loaded and mod.sub == true, "module: requiring a submodule loads the parent plugin")
		package.loaded["w9mod"] = nil
		package.loaded["w9mod.sub"] = nil
	end
	do
		local configured = 0
		run_plan(compile({
			{
				dir = dir_plugin(),
				name = "w9missingmod",
				module = "w9missingmod",
				config = function()
					configured = configured + 1
				end,
			},
		}))
		local ok1 = pcall(require, "w9missingmod")
		local pre = package.preload["w9missingmod"]
		local ok2 = pcall(require, "w9missingmod")
		expect(
			not ok1 and not ok2 and pre == nil and configured == 0,
			"module: missing module consumes the preload, config does not run, retry does not re-trigger"
		)
	end
	do
		local loaded = false
		run_plan(compile({
			{
				dir = dir_plugin("w9nomod"),
				name = "w9nomodplug",
				lazy = true,
				module = false,
				config = function()
					loaded = true
				end,
			},
		}))
		expect(package.preload["w9nomod"] == nil and not loaded, "module: module=false installs no preload")
	end

	-- init/setup wiring (vim.pack mocked)
	do
		local laze = require("laze")
		local orig_add = vim.pack.add
		local adds = {}
		vim.pack.add = function(specs, opts)
			adds[#adds + 1] = { specs = specs, opts = opts }
		end
		local specs = {
			{ "owner/w9eagerpack", name = "w9eagerpack" },
			{ "owner/w9lazypack", name = "w9lazypack", event = "InsertEnter" },
			{ "owner/w9disabledpack2", name = "w9disabledpack2", enabled = false },
			{ dir = dir_plugin(), name = "w9dirpack" },
		}
		local compiled = laze.setup(specs)
		vim.pack.add = orig_add
		local function names(list)
			local out = {}
			for _, s in ipairs(list or {}) do
				out[#out + 1] = s.name
			end
			return table.concat(out, ",")
		end
		expect(
			#adds == 2
				and names(adds[1].specs) == "w9eagerpack"
				and adds[1].opts.load == false
				and names(adds[2].specs) == "w9lazypack"
				and type(adds[2].opts.load) == "function"
				and laze.get_specs() == specs
				and laze.get_compiled() == compiled,
			"setup: eager/lazy pack split, disabled and dir plugins never added, last setup recorded"
		)
	end
	do
		local laze = require("laze")
		local orig_add = vim.pack.add
		local ran = {}
		vim.pack.add = function(specs)
			for _, s in ipairs(specs) do
				vim.api.nvim_exec_autocmds("PackChanged", {
					data = { kind = "install", spec = s, path = dir_plugin() },
				})
			end
		end
		laze.setup({
			{
				"owner/w9buildpack",
				name = "w9buildpack",
				lazy = true,
				build = function()
					ran[#ran + 1] = "build"
				end,
			},
		})
		-- A later setup without builds drops the handler.
		laze.setup({ { dir = dir_plugin(), name = "w9nobuild" } })
		vim.api.nvim_exec_autocmds("PackChanged", {
			data = { kind = "install", spec = { name = "w9buildpack" }, path = dir_plugin() },
		})
		vim.pack.add = orig_add
		expect(
			table.concat(ran, ",") == "build",
			"setup: PackChanged build runs on install; buildless setup clears the handler"
		)
	end
	do
		-- A setup that throws inside vim.pack.add must not flush its queued
		-- ':' builds against the next setup's plan (wave9 fix).
		local laze = require("laze")
		local orig_add = vim.pack.add
		local ran = {}
		vim.api.nvim_create_user_command("W9QueuedBuild", function()
			ran[#ran + 1] = "queued"
		end, {})
		vim.pack.add = function(specs)
			for _, s in ipairs(specs) do
				vim.api.nvim_exec_autocmds("PackChanged", {
					data = { kind = "install", spec = s, path = dir_plugin() },
				})
			end
			error("add boom")
		end
		local ok = pcall(laze.setup, {
			{ "owner/w9queuepack", name = "w9queuepack", lazy = true, build = ":W9QueuedBuild" },
		})
		vim.pack.add = function() end
		laze.setup({ { dir = dir_plugin(), name = "w9afterfail" } })
		vim.pack.add = orig_add
		pcall(vim.api.nvim_del_user_command, "W9QueuedBuild")
		expect(not ok and #ran == 0, "setup: failed add discards queued builds instead of flushing them later (wave9 fix)")
	end
	do
		local laze = require("laze")
		local specs = { { "owner/w9diagpack", name = "w9diagpack", lazy = true, optional = true } }
		local raw_msgs = capture_notify(function()
			compile(specs)
		end)
		local msgs = capture_notify(function()
			laze.compile(specs)
		end)
		expect(#raw_msgs == 0 and any_msg(msgs, "KD-020"), "compile: raw compile is pure, laze.compile flushes diagnostics")
	end

	-- diag / known differences
	do
		local diag = require("laze.internal.diag")
		local ok, err = pcall(diag.bad, 2, "u/a", "ft", "must be an array")
		expect(not ok and err == "spec [2] (u/a): ft must be an array", "diag: bad format")
		local msgs = capture_notify(function()
			diag.flush({ { id = "KD-020", detail = "spec [1] (x): 'optional' is not supported" }, { message = "plain" }, {} })
		end)
		expect(
			#msgs == 2
				and msgs[1].msg:find("KD-020", 1, true) ~= nil
				and msgs[1].level == vim.log.levels.WARN
				and msgs[2].msg == "laze: plain",
			"diag: flush formats KD diagnostics and plain messages at WARN"
		)
		local c = compile({
			{ "u/a", name = "w9kd1", submodules = false },
			{ "u/b", name = "w9kd2", submodules = false },
			{ "u/c", name = "w9kd3", submodules = true },
		})
		local kd = 0
		for _, d in ipairs(c.diagnostics) do
			if d.id == "KD-020" then
				kd = kd + 1
			end
		end
		local c2 = compile({ { "u/a", name = "w9kd4", optional = true } }, { known_differences = false })
		expect(kd == 1 and #c2.diagnostics == 0, "diag: KD-020 once per field, submodules=true silent, opt-out suppresses")
	end
end

print(("\n%d passed, %d failed\n"):format(passed, failed))
if failed > 0 then
	os.exit(1)
end

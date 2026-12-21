---@class LazeKeySpecBase
---@field mode? string|string[]
---@field desc? string
---@field silent? boolean
---@field ft? string|string[] Buffer-local map on matching filetypes

---@class LazeKeySpec: LazeKeySpecBase
---@field [1] string lhs
---@field [2]? string|fun()|false

---@class LazeNamedKeySpec: LazeKeySpecBase
---@field lhs string
---@field rhs? string|fun()|false

---@class LazeSpec
---@field [1]? string
---@field src? string
---@field name? string
---@field dir? string
---@field url? string
---@field event? string|string[]
---@field ft? string|string[]
---@field cmd? string|string[]
---@field keys? string|(string|LazeKeySpec|LazeNamedKeySpec)[]
---@field dependencies? (string|LazeSpec)[]
---@field lazy? boolean
---@field dev? boolean|string
---@field dev_path? string
---@field version? string|false Semver range; git refs use branch/tag/commit. Ignored for dir/dev sources.
---@field data? any
---@field branch? string
---@field tag? string
---@field commit? string
---@field pin? boolean
---@field build? string|fun(plugin: table)|false|(string|fun(plugin: table))[]
---@field module? string|string[]|false
---@field main? string Module used by opts/config = true; resolved at load when omitted
---@field opts? table|fun(plugin: table, opts: table):table?
---@field init? fun(plugin: table)
---@field config? fun(plugin: table, opts: table)|true
---@field cond? fun(): boolean|boolean
---@field enabled? fun(): boolean|boolean
---@field silent? boolean
---@field priority? number
---@field after? string[]

---@class LazeCompiled
---@field pack vim.pack.Spec[]
---@field registry table<string, LazeEntry>
---@field routes LazeRoutes
---@field diagnostics LazeDiagnostic[]

---@class LazeDiagnostic
---@field message? string Plain warning, formatted by the shell
---@field id? string Known-difference id (e.g. "KD-016")
---@field detail? string Known-difference detail

---@class LazeEntry
---@field id string
---@field src string
---@field dir? string Local dir plugin path (excluded from pack; loaded via :packadd)
---@field module? string|string[]
---@field main? string Explicit module for opts/config = true; nil means resolve at load
---@field opts? table|fun(plugin: table, opts: table):table?
---@field init? fun(plugin: table)
---@field config? fun(plugin: table, opts: table)
---@field cond? fun(plugin: table): boolean|boolean Resolved once at setup/plan build
---@field enabled fun(plugin: table): boolean|boolean Resolved once at setup/plan build
---@field silent boolean
---@field after? string[]
---@field dev_path? string
---@field build? string|fun(plugin: table)|(string|fun(plugin: table))[]
---@field priority? number
---@field lazy? boolean Explicit lazy.nvim override (nil = infer from triggers/deps)
---@field has_route boolean Plugin has at least one lazy-load trigger
---@field is_dep boolean Plugin is referenced as an `after` dependency (never eager)
---@field eager boolean Plugin is loaded at startup (compile's shared eager decision)
---@field pkg? string Directory name under pack/<pkg>/opt/ (matches vim.pack; may differ from id for dotted repos)

---@class LazeKeyRoute One trigger map for a single (lhs, mode) variant
---@field mode string Normalized single mode (mode arrays are expanded at compile time)
---@field ids string[]
---@field rhs? string|fun()|false `false` disables the mapping (no trigger, no load)
---@field desc? string
---@field silent? boolean
---@field ft? string[] Buffer-local trigger installed on matching FileType

---@class LazeRoutes
---@field events table<string, {ids: string[], pattern?: string}[]> One pattern variant per distinct (event, pattern) pair
---@field fts table<string, string[]>
---@field cmds table<string, string[]>
---@field keys table<string, LazeKeyRoute[]> Keyed by lhs; one entry per mode variant
---@field modules table<string, string[]>

---@alias LazePlan fun(): nil

local _compile = require("laze.compile")
local plan = require("laze.plan")

local M = {}

---@class LazeLastSetup
---@field specs LazeSpec[]
---@field opts table

-- Documented module-level state: the one exception to the closure-local rule.
-- Only remembers what reload_all() must re-run; the plan stays closure-local.
---@type LazeLastSetup?
local last_setup = nil

---@param specs LazeSpec[]
---@param opts? { dev_root?: string, known_differences?: boolean, dev?: { path?: string, patterns?: string[], fallback?: boolean } }
---@return LazeCompiled
function M.compile(specs, opts)
	local compiled = _compile.compile(specs, opts)
	if #compiled.diagnostics > 0 then
		require("laze.internal.diag").flush(compiled.diagnostics)
	end
	return compiled
end

---@param compiled LazeCompiled
---@param opts? { on_load?: fun(id: string, time_ms: number), on_fail?: fun(id: string, err: string), loader?: LazeLoader }
---@return LazePlan
function M.build_plan(compiled, opts)
	-- opts.loader (default: a fresh instance) owns this plan's load state; setup() passes the shared one.
	return plan.build_plan(compiled, opts)
end

---@param specs LazeSpec[]
---@param opts? { dev_root?: string, known_differences?: boolean, dev?: { path?: string, patterns?: string[], fallback?: boolean }, on_load?: fun(id: string, time_ms: number), on_fail?: fun(id: string, err: string) }
---@return LazeCompiled
function M.setup(specs, opts)
	opts = opts or {}
	local compiled = _compile.compile(specs, opts)
	if #compiled.diagnostics > 0 then
		require("laze.internal.diag").flush(compiled.diagnostics)
	end

	-- vim.pack has no build concept: run the spec's `build` on PackChanged. This augroup MUST be registered before
	-- vim.pack.add: PackChanged fires synchronously inside add() for a fresh install, so a late subscription would skip
	-- every first build.
	local builds = {}
	for _, entry in pairs(compiled.registry) do
		if entry.build and entry.pkg then
			-- PackChanged delivers data.spec.name (the pack name), which differs from the registry id for dotted repos
			-- ("which-key" vs "which-key.nvim").
			builds[entry.pkg] = entry.build
		end
	end
	-- Pack specs carry the directory name (`pkg`), which can differ from the registry id; PackChanged delivers it.
	local pkg_to_id = {}
	for id, entry in pairs(compiled.registry) do
		if entry.pkg then
			pkg_to_id[entry.pkg] = id
		end
	end
	-- One load-state owner per process (issue #93): the plan registers its load entry points on it, and the
	-- PackChanged handler reaches them through it, so `:`-builds load through the plan machinery instead of
	-- sourcing beside it.
	local loader = require("laze.internal.loader").shared()
	local adding = false
	local add_started_builds = false
	-- Cleared unconditionally: a rebuild whose specs have no build hooks must drop the previous plan's handler.
	local build_group = vim.api.nvim_create_augroup("laze_build", { clear = true })
	if next(builds) then
		vim.api.nvim_create_autocmd("PackChanged", {
			group = build_group,
			callback = function(ev)
				local data = ev.data
				if data.kind ~= "install" and data.kind ~= "update" then
					return
				end
				local build = builds[data.spec.name]
				if not build then
					return
				end
				local ctx = { name = data.spec.name, dir = data.path, spec = data.spec }
				local impl = require("laze.internal.build")
				-- Only `:` items need the plugin loaded (their commands are defined by plugin/); the load runs through
				-- the plan (activate + source + config — issue #93). Shell and function items run without activation:
				-- putting a lazy plugin on 'runtimepath' during a fresh startup would let Neovim's plugin phase source
				-- it, behaving eager on first run. An update re-runs the load of an already-loaded plugin: the code
				-- changed, so sourcing and config replay.
				if not impl.needs_activation(build) then
					add_started_builds = add_started_builds or adding
					impl.run(build, ctx)
					return
				end
				local id = pkg_to_id[data.spec.name]
				if adding then
					-- Inside setup()'s vim.pack.add: no plan exists yet to run the load, so queue; setup flushes once
					-- the new plan has registered its api. Firing the `:` items during the add would also require their
					-- commands, which the queued load defines only after it.
					add_started_builds = true
					loader:queue_build({ id = id, dir = data.path, build = build, ctx = ctx })
					return
				end
				if id and loader.api then
					loader.api.load_for_build(id, data.path, data.kind == "update")
				end
				impl.run(build, ctx)
			end,
		})
	end

	-- Eager plugins get the runtimepath entry at setup (`load = false`, i.e. `:packadd!`) so the startup plugin phases
	-- source their files; their init/config still run via the plan. Lazy plugins get a no-op `load` so they stay off the
	-- runtimepath until a trigger fires — a plain add() would `:packadd` everything and defeat lazy loading.
	-- Resolve verdicts before touching vim.pack: a disabled plugin is never
	-- installed. The plan reuses these instead of re-evaluating the hooks.
	local data_dir = vim.fn.stdpath("data")
	local enabled_ok, cond_ok = plan.resolve_verdicts(compiled.registry, data_dir)
	local eager_pack = {}
	local lazy_pack = {}
	for _, spec in ipairs(compiled.pack) do
		local id = pkg_to_id[spec.name]
		local entry = compiled.registry[id]
		if enabled_ok[id] and cond_ok[id] then
			if entry.eager then
				table.insert(eager_pack, spec)
			else
				table.insert(lazy_pack, spec)
			end
		end
	end
	adding = true
	local ok, err = pcall(function()
		if #eager_pack > 0 then
			vim.pack.add(eager_pack, { load = false })
		end
		if #lazy_pack > 0 then
			vim.pack.add(lazy_pack, { load = function() end })
		end
	end)
	adding = false
	if not ok then
		-- The failed setup must not leak into the next one: queued ':'
		-- builds carry this setup's specs/ctx and would flush against a
		-- later plan, and the build handler names this setup's plugins.
		loader:drain_builds()
		vim.api.nvim_create_augroup("laze_build", { clear = true })
		error(err)
	end
	-- Plugins installed by these adds must not load before their build has produced its artifacts.
	if add_started_builds then
		require("laze.internal.build").wait()
	end

	-- Two steps: building the plan registers its load entry points on the loader, which releases the `:`-builds the
	-- adds above queued. Flushing before running the plan keeps "the build ran before anything loads" — and its
	-- shell items still finish before the plan loads plugins (same wait as for inline-started builds).
	local plan_opts = vim.tbl_extend("force", opts, { enabled_ok = enabled_ok, cond_ok = cond_ok, loader = loader })
	local plan_fn = plan.build_plan(compiled, plan_opts)
	local queued_builds = loader:drain_builds()
	for _, ev in ipairs(queued_builds) do
		if ev.id then
			loader.api.load_for_build(ev.id, ev.dir, false)
		end
		require("laze.internal.build").run(ev.build, ev.ctx)
	end
	if #queued_builds > 0 then
		require("laze.internal.build").wait()
	end
	plan_fn()
	last_setup = { specs = specs, opts = opts, compiled = compiled }
	return compiled
end

--- Specs from the last setup() call (for opt-in extras). Do not mutate.
---@return LazeSpec[]?
function M.get_specs()
	return last_setup and last_setup.specs
end

--- Compiled output of the last setup() call (for opt-in extras). Do not mutate.
--- Extras read this instead of recompiling: a second compile re-emits the compile diagnostics setup already flushed.
---@return LazeCompiled?
function M.get_compiled()
	return last_setup and last_setup.compiled
end

--- Re-run the last setup(): recompile, re-add to vim.pack (idempotent for
--- existing installs), rebuild all triggers, run a fresh plan. Load state persists (issue #93): plugins that
--- already sourced are not sourced or configured again — this is a plan rebuild, not a plugin-stack restart.
--- Use `M.reload(name)` to force one plugin's load (re-source, config runs again). For dev loops.
---@param new_specs? LazeSpec[] Optional override; defaults to the last setup() specs. The last setup's opts
---(dev path, hooks, ...) always carry over — the override replaces specs, not configuration.
---@return LazeCompiled?
function M.reload_all(new_specs)
	if new_specs then
		return M.setup(new_specs, last_setup and last_setup.opts)
	end
	if not last_setup then
		require("laze.internal.diag").warn("reload_all: no setup has run yet")
		return nil
	end
	return M.setup(last_setup.specs, last_setup.opts)
end

--- Force one plugin's load: re-source its plugin/, ftdetect/ and after/plugin files and run its config again —
--- the explicit entry for a config that failed (warn-only) or a sourced file that changed (issue #93). The id is
--- the spec name; a plugin that never loaded is simply loaded. No-op without a preceding setup().
---@param name string
---@return boolean ok
function M.reload(name)
	local compiled = last_setup and last_setup.compiled
	if not compiled then
		require("laze.internal.diag").warn("reload: no setup has run yet")
		return false
	end
	if not compiled.registry[name] then
		require("laze.internal.diag").warn(("reload: unknown plugin %s"):format(name))
		return false
	end
	local ok, why = require("laze.internal.loader").shared().api.load_for_build(name, nil, true)
	if ok then
		return true
	end
	local reason = ({
		disabled = "the plugin is disabled",
		cond = "its cond returned false",
		failed = "the load failed (see :messages)",
		["no-hooks"] = "the load did not complete",
	})[why]
	if reason then
		require("laze.internal.diag").warn(("reload: %s: %s"):format(name, reason))
	end
	return false
end

return M

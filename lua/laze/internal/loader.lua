--- Load-state owner: the single record of what this process has activated and sourced. Load state is never
--- inferred from 'runtimepath' membership (issue #93): rtp is writable by anyone, and `:packadd` re-sources a
--- dir that is already in it. Plans keep their per-plugin records and their VimEnter-deferral queue here (the
--- former plan-closure locals); the PackChanged build path and `:Laze reload <name>` enter the load machinery
--- through the plan's registered api. setup() uses the shared instance, so load state survives a
--- `:Laze reload` plan rebuild; callers that build a plan directly get a fresh instance per plan.
--- See docs/internal/startup-lazy-activation.md.
---@class LazeLoadPending
---@field entry LazeEntry
---@field dir? string
---@field start? number
---@field hooks_ran boolean
---@field source_later boolean
---@field after_via_phase boolean -- the startup after/plugin round will source after/ (skip it in the finalizer)

---@class LazeLoadRecord
---@field processed? boolean -- a load ran or is running for this id (the former `loaded` truthiness gate)
---@field activated? boolean -- the plugin dir is on 'runtimepath'
---@field sourced? boolean -- plugin/, ftdetect/ and after/plugin sourced (or Neovim's startup phase will source)
---@field hooks? boolean -- init/config ran; a config failure still counts as run (warn-only parity)
---@field config_failed? boolean -- the last config run threw (warn-only, so hooks still count); cleared by a forced reload
---@field failed? boolean -- a require/load error terminated the load (terminal until a forced reload)
---@field pending? LazeLoadPending -- startup deferral: sourcing and hooks wait for the VimEnter finalizer

---@class LazeLoaderApi
---@field load_for_build fun(id: string, dir?: string, force?: boolean): boolean

---@class LazeLoaderBuildEvent
---@field id? string
---@field dir string
---@field build any
---@field ctx { name: string, dir: string, spec: table }

---@class LazeLoader
---@field by_id table<string, LazeLoadRecord>
---@field pending_order string[] -- startup-finalizer queue; lives here so a plan rebuild cannot lose it
---@field finalizer_installed boolean
---@field api? LazeLoaderApi -- newest plan's load entry points; nil before the first plan is built
---@field queue LazeLoaderBuildEvent[]
local M = {}

local Loader = {}
Loader.__index = Loader

---@return LazeLoader
function M.new()
	return setmetatable({ by_id = {}, pending_order = {}, finalizer_installed = false, api = nil, queue = {} }, Loader)
end

---@param id string
---@return LazeLoadRecord
function Loader:record(id)
	local r = self.by_id[id]
	if not r then
		r = {}
		self.by_id[id] = r
	end
	return r
end

--- A plan (re)registers its entry points: the loader always dispatches to the newest plan, its records outlive it.
---@param api LazeLoaderApi
function Loader:register_api(api)
	self.api = api
end

--- Queue a `:`-build PackChanged that fired inside a `vim.pack.add()` of setup(): no plan exists yet to run
--- `load_for_build`, so setup flushes the queue once the new plan has registered its api.
---@param ev LazeLoaderBuildEvent
function Loader:queue_build(ev)
	table.insert(self.queue, ev)
end

---@return LazeLoaderBuildEvent[]
function Loader:drain_builds()
	local q = self.queue
	self.queue = {}
	return q
end

local shared ---@type LazeLoader?

--- The loader setup() wires into its plans and its build handler: one owner of load state per process, not one
--- per plan. That is what makes `:Laze reload` keep plugins loaded instead of re-running their sourcing.
---@return LazeLoader
function M.shared()
	if not shared then
		shared = M.new()
	end
	return shared
end

return M

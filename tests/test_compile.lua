--- test_compile.lua — Standalone compile tests for laze
--- Run: nvim --clean -l tests/test_compile.lua

package.path = string.format("./lua/?.lua;%s", package.path)

-- Stub the vim module: the compile core must work with exactly this surface.
-- Override fields rather than replacing the global vim table so this file
-- also runs under `nvim -l`, whose own require machinery breaks on a
-- clobbered vim.
vim = vim or {}
vim.log = { levels = { WARN = "WARN" } }
vim.notify = function() end
vim.fn = vim.fn or {}
vim.fn.expand = function(s)
	return s:gsub("^~", os.getenv("HOME") or "")
end
vim.version = {
	range = function(v)
		return "RANGE:" .. v
	end,
}
vim.inspect = function(v)
	if type(v) == "string" then
		return string.format("%q", v)
	end
	if type(v) == "nil" then
		return "nil"
	end
	if type(v) == "table" then
		local parts = {}
		for k, val in pairs(v) do
			table.insert(parts, string.format("%s = %s", vim.inspect(k), vim.inspect(val)))
		end
		return "{" .. table.concat(parts, ", ") .. "}"
	end
	return tostring(v)
end

local compile = require("laze.compile").compile
local derive_name = require("laze.compile").derive_name
local pkg_name = require("laze.compile").pkg_name
local resolve_src = require("laze.compile").resolve_src
local normalize_keys = require("laze.compile").normalize_keys
local normalize_events = require("laze.compile").normalize_events
local resolve_version = require("laze.compile").resolve_version
local FN = require("tests.fixtures._sentinel").FN

--- Compile returns diagnostics as data; flatten them to the messages the shell would emit.
local function diagnostics_messages(c)
	local out = {}
	for _, d in ipairs(c.diagnostics or {}) do
		out[#out + 1] = d.message or require("laze.internal.known_differences").format(d.id, d.detail)
	end
	return out
end

local passed = 0
local failed = 0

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
			("  %s: type mismatch \226\128\148 expected %s, got %s (%s)"):format(
				path,
				type(expected),
				type(got),
				vim.inspect(got)
			)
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
		return nil, ("could not load fixture \226\128\148 %s"):format(fixture)
	end
	local ok3, compiled = pcall(compile, fixture.specs, fixture.opts)
	if not ok3 then
		return nil, ("compile failed \226\128\148 %s"):format(compiled)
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
	"keys_variants",
	"cond_enabled",
	"dev_version",
	"lazy_flag",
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
	check_compile_fixture(name)
end

print("\n=== derive_name tests ===\n")

local derive_cases = {
	{ "https://github.com/folke/which-key.nvim", "which-key", "GitHub URL" },
	{ "git@github.com:user/repo.nvim", "repo", "SSH URL" },
	{ "/home/user/projects/my-plugin", "my-plugin", "Local dir" },
	{ "~/dev/myplugin", "myplugin", "Tilde path" },
	{ "./local/plugin.lua", "plugin", "Relative path (.lua stripped)" },
	{ "https://github.com/user/plugin", "plugin", "URL without .nvim" },
	{ "git@github.com:user/plugin", "plugin", "SSH without .nvim" },
	{ "https://github.com/user/repo.git", "repo", ".git suffix stripped (lazy.nvim parity)" },
	{ "https://github.com/user/repo.nvim.git", "repo", ".git then .nvim stripped" },
	{ "https://github.com/user/plugin/", "plugin", "trailing slash tolerated" },
	{ "https://github.com/user/plugin.git/", "plugin", "trailing slash after .git" },
	{
		"https://github.com/user/repo//",
		"https://github.com/user/repo/",
		"double trailing slash: pattern fails, raw fallback (match parity)",
	},
	{ "///", "//", "all-separator input falls back raw" },
	{ ":", ":", "lone colon falls back raw" },
	{ "a:b/c", "c", "colon and slash both segment separators" },
	{ "x.lua.nvim", "x", ".nvim then .lua stripped sequentially" },
	{ "x.nvim.lua", "x.nvim", "only trailing .lua stripped in one pass" },
	{ ".git", "", "whole-string .git strip empties the name" },
	{ "", "", "empty src yields empty name" },
	{ ".nvim", "", "whole-string .nvim strip empties the name" },
	{ "repo.nvim/", "repo", "trailing slash then suffix strip" },
	{ "a/b/.git", "a/b/", ".git strip leaves trailing slash: raw fallback (match parity)" },
	{ "A/B.NVIM", "B.NVIM", "suffix match is case-sensitive" },
}

for _, case in ipairs(derive_cases) do
	local src, expected, label = case[1], case[2], case[3]
	local result = derive_name(src)
	if result == expected then
		print(("  ✓ %s"):format(label))
		passed = passed + 1
	else
		print(("  ✗ %s: expected %q, got %q"):format(label, expected, result))
		failed = failed + 1
	end
end

local function check(got, expected, label)
	local ok, err = pcall(deep_compare, got, expected)
	if ok then
		passed = passed + 1
		print(("  ✓ %s"):format(label))
	else
		failed = failed + 1
		print(("  ✗ %s: %s"):format(label, err))
	end
end

local function expect(cond, label)
	if cond then
		passed = passed + 1
		print(("  ✓ %s"):format(label))
	else
		failed = failed + 1
		print(("  ✗ %s"):format(label))
	end
end

print("\n=== pkg_name tests ===\n")

local pkg_cases = {
	{ "folke/which-key.nvim", nil, "which-key.nvim", "dotted repo keeps .nvim (vim.pack derivation)" },
	{ "user/repo.git", nil, "repo", ".git stripped" },
	{ "https://github.com/user/plugin", nil, "plugin", "https URL last segment" },
	{ "user/repo.lua", nil, "repo.lua", "vim.pack strips only .git (lua kept)" },
	{ "user/repo", nil, "repo", "plain short name" },
	{ "/abs/path/to/plugin", nil, "plugin", "absolute dir last segment" },
	{ "https://github.com/user/plugin.git", nil, "plugin", ".git stripped from https URL" },
	{ "https://github.com/user/plugin/", nil, "plugin", "trailing slash tolerated" },
	{ "https://github.com/user/plugin.git/", nil, "plugin", "slash then .git" },
	{ "https://github.com/", nil, "github.com", "host-only URL: host as name" },
	{ "user/repo", "custom", "custom", "explicit name wins" },
	{
		"https://github.com/user/repo//",
		nil,
		"https://github.com/user/repo/",
		"double trailing slash: raw fallback (match parity)",
	},
	{ "//:", nil, "//:", "all-separator input falls back raw" },
	{ "user/repo.git.git", nil, "repo.git", "only one .git stripped" },
	{ "a/b/.git", nil, "a/b/", ".git strip leaves trailing slash: raw fallback (match parity)" },
	{ "p%1", nil, "p%1", "percent byte is literal (no gsub replacement semantics)" },
}

for _, case in ipairs(pkg_cases) do
	check(pkg_name(case[1], case[2]), case[3], case[4])
end

print("\n=== name derivation fuzz (vs frozen pattern oracle) ===\n")

-- last_segment() replaced string.match/gsub for speed. The old pattern
-- implementations are kept here as a frozen reference oracle: any future
-- edit to derive_name/pkg_name must stay equivalent to them, checked over
-- deterministic pseudo-random inputs each run.
local function oracle_derive(src)
	local name = src
	if name:sub(-1) == "/" then
		name = name:sub(1, -2)
	end
	if name:sub(-4) == ".git" then
		name = name:sub(1, -5)
	end
	name = name:match("([^/:]+)$") or name
	name = name:gsub("%.nvim$", "")
	name = name:gsub("%.lua$", "")
	return name
end

local function oracle_pkg(src, spec_name)
	if spec_name then
		return spec_name
	end
	local name = src
	if name:sub(-1) == "/" then
		name = name:sub(1, -2)
	end
	name = name:gsub("%.git$", "")
	return name:match("([^/:]+)$") or name
end

local rng_state = 0
local function rng()
	rng_state = (1103515245 * rng_state + 12345) % 2147483648
	return rng_state / 2147483648
end

local fuzz_alphabet = { "/", ":", ".", "g", "i", "t", "n", "v", "m", "l", "u", "a", "@", "~", "-", "%", "\0" }
local function fuzz_input()
	local len = math.floor(rng() ^ 2 * 40) -- biased short, up to 40 bytes
	local chars = {}
	for i = 1, len do
		chars[i] = fuzz_alphabet[math.floor(rng() * #fuzz_alphabet) + 1]
	end
	return table.concat(chars)
end

local fuzz_bad, fuzz_n = 0, 0
for _, seed in ipairs({ 20260824, 1, 424242 }) do
	rng_state = seed
	for _ = 1, 10000 do
		local s = fuzz_input()
		fuzz_n = fuzz_n + 1
		if derive_name(s) ~= oracle_derive(s) then
			fuzz_bad = fuzz_bad + 1
			print(("  ✗ derive mismatch on %q"):format(s))
		end
		if pkg_name(s, nil) ~= oracle_pkg(s, nil) then
			fuzz_bad = fuzz_bad + 1
			print(("  ✗ pkg mismatch on %q"):format(s))
		end
	end
end
expect(fuzz_bad == 0, ("%d fuzz inputs x2 derivations match the pattern oracle"):format(fuzz_n))

print("\n=== resolve_src tests ===\n")

local resolve_cases = {
	{ { src = "folke/which-key.nvim" }, "https://github.com/folke/which-key.nvim", "short name expanded to GitHub URL" },
	{ { src = "https://example.com/plugin.git" }, "https://example.com/plugin.git", "https URL as-is" },
	{ { src = "git@github.com:user/repo.git" }, "git@github.com:user/repo.git", "SSH URL as-is" },
	{ { src = "~/dev/plugin" }, (os.getenv("HOME") or "") .. "/dev/plugin", "tilde expanded" },
	{ { src = "./local/plugin" }, "./local/plugin", "relative path as-is" },
	{ { src = "/abs/plugin" }, "/abs/plugin", "absolute path as-is" },
	{ { dir = "~/d", src = "folke/x" }, (os.getenv("HOME") or "") .. "/d", "dir wins over src" },
	{ { url = "https://custom.com/r.git", src = "folke/x" }, "https://custom.com/r.git", "url wins over src" },
	{ { dir = "~/d", url = "https://custom.com/r.git" }, (os.getenv("HOME") or "") .. "/d", "dir wins over url" },
}

for _, case in ipairs(resolve_cases) do
	local spec = case[1]
	check(resolve_src(spec.src, spec.dir, spec.url, "x"), case[2], case[3])
end

do
	local ok, _ = pcall(resolve_src, nil, nil, nil, "x")
	expect(not ok, "no source at all raises an error")
end

print("\n=== normalize_keys tests ===\n")

local keys_cases = {
	{ nil, {}, "nil → no keys" },
	{ "a", { { lhs = "a", mode = "n" } }, "plain string → normal mode" },
	{ { "a", "b" }, { { lhs = "a", mode = "n" }, { lhs = "b", mode = "n" } }, "string array" },
	{
		{ { lhs = "<leader>x", mode = "i", rhs = "<cmd>X<CR>", desc = "d", silent = true } },
		{ { lhs = "<leader>x", mode = "i", rhs = "<cmd>X<CR>", desc = "d", silent = true } },
		"table with key options kept",
	},
	{ { { "a", "<cmd>A<CR>" } }, { { lhs = "a", mode = "n", rhs = "<cmd>A<CR>" } }, "tuple form [lhs, rhs]" },
	{ { { "a", false } }, { { lhs = "a", mode = "n", rhs = false } }, "tuple false rhs kept (mapping disabled)" },
	{ { { lhs = "b", rhs = false } }, { { lhs = "b", mode = "n", rhs = false } }, "named false rhs kept" },
	{ { { "c", "" } }, { { lhs = "c", mode = "n", rhs = "" } }, "empty rhs kept (<nop> mapping)" },
	{ { { "d", "<nop>" } }, { { lhs = "d", mode = "n", rhs = "<nop>" } }, "<nop> rhs kept" },
	{ { { "<F6>", ft = "lua" } }, { { lhs = "<F6>", mode = "n", ft = "lua" } }, "ft kept on a key entry" },
	{ { { "<F6>", ft = { "lua", "vim" } } }, { { lhs = "<F6>", mode = "n", ft = { "lua", "vim" } } }, "ft array kept" },
	{ { { lhs = "b", mode = "v" } }, { { lhs = "b", mode = "v" } }, "explicit mode kept (default n)" },
	{ 42, {}, "non-table/string value dropped" },
}

for _, case in ipairs(keys_cases) do
	check(normalize_keys(case[1]), case[2], case[3])
end

print("\n=== normalize_events tests ===\n")

local events_cases = {
	{ nil, {}, "nil → no events" },
	{ "BufEnter", { { event = "BufEnter" } }, "plain string" },
	{ { "BufEnter", "InsertEnter" }, { { event = "BufEnter" }, { event = "InsertEnter" } }, "string array" },
	{
		{ { event = { "BufReadPre", "BufReadPost" }, pattern = "*.lua" } },
		{ { event = "BufReadPre", pattern = "*.lua" }, { event = "BufReadPost", pattern = "*.lua" } },
		"multi-event form with shared pattern expanded",
	},
	{
		{ { event = "BufEnter", pattern = "*.md" } },
		{ { event = "BufEnter", pattern = "*.md" } },
		"single event with pattern",
	},
	{
		{ event = "BufWritePost", pattern = "*.lua" },
		{ { event = "BufWritePost", pattern = "*.lua" } },
		"single { event, pattern } table (lazy.nvim LazyEventSpec)",
	},
	{
		{ event = { "BufRead", "BufWrite" }, pattern = "*.md" },
		{ { event = "BufReadPost", pattern = "*.md" }, { event = "BufWritePre", pattern = "*.md" } },
		"single table with event array + pattern, aliases normalized",
	},
	{ "BufRead", { { event = "BufReadPost" } }, "alias normalized to stored form" },
	{ "BufWrite", { { event = "BufWritePre" } }, "alias normalized to stored form" },
	{ "BufCreate", { { event = "BufAdd" } }, "alias normalized to stored form" },
	{ "User MyCustomEvent", { { event = "User", pattern = "MyCustomEvent" } }, "string event with pattern" },
	{
		"BufRead *.rs",
		{ { event = "BufReadPost", pattern = "*.rs" } },
		"string event with pattern and alias normalized",
	},
	{
		{ "User Foo", "User Bar" },
		{ { event = "User", pattern = "Foo" }, { event = "User", pattern = "Bar" } },
		"string array with patterns",
	},
}

for _, case in ipairs(events_cases) do
	check(normalize_events(case[1]), case[2], case[3])
end

print("\n=== event route variants tests ===\n")

-- Each distinct (event, pattern) pair is an independent route variant:
-- a patternless spec must never inherit another spec's pattern, and a
-- patterned spec must not fire unconditionally. Spec order only changes
-- variant order, never the grouping.
local function event_routes(specs)
	return compile(specs).routes.events
end

check(
	event_routes({
		{ "test/plain", event = "BufReadPre" },
		{ "test/lua", event = { { event = "BufReadPre", pattern = "*.lua" } } },
	}),
	{
		BufReadPre = {
			{ ids = { "plain" } },
			{ pattern = "*.lua", ids = { "lua" } },
		},
	},
	"same event, patternless first: separate variants"
)

check(
	event_routes({
		{ "test/lua", event = { { event = "BufReadPre", pattern = "*.lua" } } },
		{ "test/plain", event = "BufReadPre" },
	}),
	{
		BufReadPre = {
			{ pattern = "*.lua", ids = { "lua" } },
			{ ids = { "plain" } },
		},
	},
	"same event, patterned first: separate variants"
)

check(
	event_routes({
		{ "test/a", event = { { event = "BufReadPre", pattern = "*.lua" } } },
		{ "test/b", event = { { event = "BufReadPre", pattern = "*.lua" } } },
	}),
	{
		BufReadPre = {
			{ pattern = "*.lua", ids = { "a", "b" } },
		},
	},
	"same event + same pattern: deduped into one variant"
)

check(
	event_routes({
		{ "test/a", event = "BufReadPre" },
		{ "test/b", event = "BufReadPre" },
	}),
	{
		BufReadPre = {
			{ ids = { "a", "b" } },
		},
	},
	"same event + no pattern: deduped into one variant"
)

check(
	event_routes({
		{ "test/map", event = { event = "BufReadPre", pattern = "*.lua" } },
	}),
	{
		BufReadPre = {
			{ pattern = "*.lua", ids = { "map" } },
		},
	},
	"single { event, pattern } table compiles to a route variant"
)

local map_compiled = compile({
	{ "test/map-lazy", event = { event = "BufWritePost", pattern = "*.lua" } },
})
expect(map_compiled.registry["map-lazy"].has_route, "single { event, pattern } table marks the plugin lazy")

local ok_bad_pattern = pcall(compile, {
	{ "test/bad-pattern", event = { event = "BufReadPre", pattern = 42 } },
})
expect(not ok_bad_pattern, "single { event, pattern } table rejects a non-string pattern")

local ok_bad_event = pcall(compile, {
	{ "test/bad-event", event = { event = "", pattern = "*.lua" } },
})
expect(not ok_bad_event, "single { event, pattern } table rejects an empty event")

print("\n=== resolve_version tests ===\n")

local version_cases = {
	{ { version = false }, nil, "false → default branch (nil)" },
	{ { version = "*" }, "RANGE:*", "'*' → vim.version.range (latest tag)" },
	{ { version = "" }, "RANGE:", "empty string → all versions (lazy.nvim/vim.version.range)" },
	{ { version = "2.1.0" }, "RANGE:2.1.0", "explicit version string is a semver range" },
	{ { version = "v1.2.3" }, "RANGE:v1.2.3", "v-prefixed version stays a semver range" },
	{ { version = "V1.2.3" }, "RANGE:V1.2.3", "uppercase V-prefixed version stays a semver range" },
	{ { version = "1" }, "RANGE:1", "partial major version stays a semver range" },
	{ { version = "1.2" }, "RANGE:1.2", "partial minor version stays a semver range" },
	{ { version = "1.x" }, "RANGE:1.x", "wildcard minor version stays a semver range" },
	{ { version = "1.2.x" }, "RANGE:1.2.x", "wildcard patch version stays a semver range" },
	{ { version = "^1.2.3" }, "RANGE:^1.2.3", "caret range stays a semver range" },
	{ { version = "~1.2.3" }, "RANGE:~1.2.3", "tilde range stays a semver range" },
	{ { version = ">1.2.3" }, "RANGE:>1.2.3", "greater-than range stays a semver range" },
	{ { version = ">=2.0.0" }, "RANGE:>=2.0.0", "range operator stays a semver range" },
	{ { version = "<1.2.3" }, "RANGE:<1.2.3", "less-than range stays a semver range" },
	{ { version = "<=1.2.3" }, "RANGE:<=1.2.3", "less-than-or-equal range stays a semver range" },
	{ { version = "=1.2.3" }, "RANGE:=1.2.3", "explicit equality range stays a semver range" },
	{ { version = "1.2.3-rc.1" }, "RANGE:1.2.3-rc.1", "prerelease version stays a semver range" },
	{ { version = "1.2.3+build.2" }, "RANGE:1.2.3+build.2", "build metadata stays a semver range" },
	{
		{ version = "1.2.3-rc.1+build.2" },
		"RANGE:1.2.3-rc.1+build.2",
		"prerelease + build metadata stays a semver range",
	},
	{ { version = "1.2.3 - 2.3.4" }, "RANGE:1.2.3 - 2.3.4", "hyphen range stays a semver range" },
	{
		{ commit = "abc123", tag = "v1", version = "1.0.0", branch = "main" },
		"abc123",
		"commit > tag > version > branch",
	},
	{ { tag = "v1", version = "1.0.0", branch = "main" }, "v1", "tag > version > branch" },
	{ { version = "1.0.0", branch = "main" }, "RANGE:1.0.0", "version > branch" },
	{ { version = false, branch = "main" }, "main", "false skips version, uses branch" },
	{ { version = false, tag = "v1" }, "v1", "false skips version, uses tag" },
	{ { version = false, commit = "abc123" }, "abc123", "false skips version, uses commit" },
	{ { tag = "v1", version = "main" }, "v1", "tag wins before version is parsed" },
	{ { commit = "abc123", version = "main" }, "abc123", "commit wins before version is parsed" },
	{ { branch = "main" }, "main", "branch alone" },
	{ {}, nil, "nothing → default branch" },
}

for _, case in ipairs(version_cases) do
	check(resolve_version(case[1]), case[2], case[3])
end

-- These must fail before reaching vim.version.range; otherwise vim.version.range
-- would silently narrow or misparse them.
local invalid_versions = {
	"main",
	"abc123",
	"1.2 || 1.3",
	">=1.2.0 <2.0.0",
	">=1.2.0<2.0.0",
	">=1.2.0\t<2.0.0",
	">= 1.0.0",
	"1.2.3 - ",
	"1.2.3 - 2.3.4 - 3.4.5",
	"1.2.3 garbage",
	"1.2.3;2.0.0",
	"1.2.3 && 2.0.0",
	">>1.2",
	"==1.2",
	"~>1.2",
	"1.2.3.4",
	"1.2.3garbage",
	"1.x.3",
	"1.2.3-",
	"1.2.3+",
	"1.2.3-rc..1",
	" ",
	"1.2.3 ",
}
for _, v in ipairs(invalid_versions) do
	local ok, err = pcall(resolve_version, { version = v })
	expect(not ok and tostring(err):find("semver range") ~= nil, ("invalid version %q is rejected"):format(v))
end

do
	local old_range = vim.version.range
	local sentinel = {}
	local calls = 0
	vim.version.range = function()
		calls = calls + 1
		return sentinel
	end
	local ok, c = pcall(compile, { { "folke/versioned.nvim", name = "versioned", version = ">=1.0.0" } })
	vim.version.range = old_range
	expect(ok, "compile accepts a version-only range")
	if ok then
		expect(c.pack[1].version == sentinel, "compile lowers version to the vim.version.range object")
		expect(calls == 1, "compile parses each version range once")
	end
end

do
	local c = compile({ { "folke/false-branch.nvim", name = "false-branch", version = false, branch = "develop" } })
	expect(c.pack[1].version == "develop", "compile keeps branch when version=false")
end

do
	local c = compile({ { "folke/tag-wins.nvim", name = "tag-wins", tag = "v1", version = "main" } })
	expect(c.pack[1].version == "v1", "compile does not parse a version overridden by tag")
end

do
	local ok, c = pcall(compile, { { dir = "/tmp/laze-dir", name = "local", version = "main" } })
	expect(ok and #c.pack == 0, "dir plugin ignores an invalid version (lazy.nvim parity)")
	local ok2, c2 = pcall(compile, { { dir = "/tmp/laze-dir", name = "local", version = ">=1.0.0" } })
	expect(ok2 and #c2.pack == 0, "dir plugin with valid version compiles with no pack entry")
end

do
	-- An active dev path is a local checkout: lazy.nvim turns `dev` into a
	-- local `dir`, so version/branch/tag/commit are never applied to it.
	-- Lowering them would make vim.pack clone the dev path and check out the
	-- ref there instead of loading the working tree (issue #1).
	local function dev_pack(spec, dev_root)
		local ok, c = pcall(compile, { spec }, { dev_root = dev_root or "/home/user/dev" })
		expect(ok, "dev spec compiles: " .. (spec.name or "?"))
		return ok and c.pack[1] or nil
	end

	local ok_default, default_dev = pcall(compile, { { "user/default-dev.nvim", name = "default-dev", dev = true } })
	local home = os.getenv("HOME") or ""
	expect(
		ok_default and default_dev.pack[1].src == home .. "/projects/default-dev",
		"dev=true default root is ~/projects (lazy.nvim-compatible)"
	)

	local bool_dev = dev_pack({ "user/dev-bool.nvim", name = "dev-bool", dev = true, version = ">=1.0.0" })
	expect(bool_dev and bool_dev.src == "/home/user/dev/dev-bool", "dev=true + version: src is the dev path")
	expect(bool_dev and bool_dev.version == nil, "dev=true + version: no version on the pack entry")

	local path_dev = dev_pack({ "user/dev-path.nvim", name = "dev-path", dev = "/abs/dev-path", version = "^2.0.0" })
	expect(path_dev and path_dev.src == "/abs/dev-path", "dev=string + version: src is the dev path")
	expect(path_dev and path_dev.version == nil, "dev=string + version: no version on the pack entry")

	local fallback_dev = dev_pack({ "user/dev-fb.nvim", name = "dev-fb", dev_path = "/abs/dev-fb", version = "1.2.3" })
	expect(fallback_dev and fallback_dev.src == "/abs/dev-fb", "dev_path + version: src is the dev path")
	expect(fallback_dev and fallback_dev.version == nil, "dev_path + version: no version on the pack entry")

	-- Refs are version checkouts too: a dev source drops them for the same
	-- reason (lazy.nvim never checks out a local dir).
	for _, case in ipairs({
		{ field = "tag", value = "v1.0.0" },
		{ field = "commit", value = "abc123" },
		{ field = "branch", value = "develop" },
	}) do
		local spec = { "user/dev-ref.nvim", name = "dev-ref", dev = true }
		spec[case.field] = case.value
		local entry = dev_pack(spec)
		expect(entry and entry.version == nil, "dev=true + " .. case.field .. ": no version checkout")
	end

	local false_dev = dev_pack({ "user/dev-false.nvim", name = "dev-false", dev = true, version = false })
	expect(false_dev and false_dev.version == nil, "dev=true + version=false: no version")

	-- A dev source is a local checkout, so lazy.nvim ignores an
	-- unrepresentable version instead of rejecting the spec.
	local ok, c = pcall(compile, { { "user/dev-bad.nvim", name = "dev-bad", dev = true, version = "main" } })
	expect(ok and c.pack[1].version == nil, "dev spec ignores an invalid version (lazy.nvim parity)")

	-- Remote specs are untouched: version still lowers, refs keep precedence.
	local ok2, remote = pcall(compile, { { "user/remote.nvim", name = "remote", version = ">=1.0.0" } })
	expect(ok2 and remote.pack[1].version == "RANGE:>=1.0.0", "remote spec still lowers version")
	local ok3, remote_tag =
		pcall(compile, { { "user/remote-tag.nvim", name = "remote-tag", tag = "v1", version = ">=1.0.0" } })
	expect(ok3 and remote_tag.pack[1].version == "v1", "remote spec: tag still wins over version")
end

do
	-- Global dev patterns (lazy.nvim `dev = { path, patterns }`). Patterns
	-- are PLAIN substrings matched against the plugin URL, only when the
	-- spec leaves `dev` unset.
	local function dev_compile(specs, opts)
		local ok, c = pcall(compile, specs, opts)
		expect(ok, "dev-pattern spec compiles: " .. tostring(c))
		return ok and c or nil
	end

	local opts = { dev = { path = "/home/user/dev", patterns = { "user/" } } }
	local matched = dev_compile({ { "user/pat.nvim", name = "pat", version = ">=1.0.0" } }, opts)
	expect(matched and matched.pack[1].src == "/home/user/dev/pat", "dev.patterns match makes the spec dev")
	expect(matched and matched.pack[1].version == nil, "dev.patterns drops version like dev = true")

	local unmatched = dev_compile({ { "other/pat.nvim", name = "pat-other", version = ">=1.0.0" } }, opts)
	expect(unmatched and unmatched.pack[1].src == "https://github.com/other/pat.nvim", "non-matching URL stays remote")
	expect(unmatched and unmatched.pack[1].version == "RANGE:>=1.0.0", "non-matching URL keeps version")

	-- lazy.nvim uses `find(pattern, 1, true)`, so this is a literal match:
	-- a Lua pattern must not be interpreted as one.
	local literal = dev_compile({ { "user/lit.nvim", name = "lit" } }, { dev = { patterns = { "user%.lit" } } })
	expect(
		literal and literal.pack[1].src == "https://github.com/user/lit.nvim",
		"dev.patterns are plain substrings, not Lua patterns"
	)
	local explicit_url = dev_compile({ { url = "https://gitlab.com/user/url.nvim", name = "urlp" } }, opts)
	expect(explicit_url and explicit_url.pack[1].src == "/home/user/dev/urlp", "dev.patterns match the resolved url")

	-- Per-spec dev wins in either direction (lazy.nvim only consults
	-- patterns when `plugin.dev == nil`).
	local opted_out = dev_compile({ { "user/out.nvim", name = "out", dev = false } }, opts)
	expect(opted_out and opted_out.pack[1].src == "https://github.com/user/out.nvim", "dev = false overrides patterns")
	local opted_in = dev_compile({ { "other/in.nvim", name = "in", dev = true } }, opts)
	expect(opted_in and opted_in.pack[1].src == "/home/user/dev/in", "dev = true wins without a pattern")
	local explicit_path = dev_compile({ { "user/mine.nvim", name = "mine", dev_path = "/abs/mine" } }, opts)
	expect(explicit_path and explicit_path.pack[1].src == "/abs/mine", "dev_path overrides patterns")

	-- `dir` is already local.
	local dir_spec = dev_compile({ { dir = "/abs/dir", name = "dirpat" } }, opts)
	expect(dir_spec and dir_spec.registry["dirpat"].src == "/abs/dir", "dir is not affected by patterns")

	-- `dev.path` is lazy.nvim's spelling; `dev_root` stays as an alias.
	local legacy = dev_compile(
		{ { "user/legacy.nvim", name = "legacy" } },
		{ dev_root = "/legacy", dev = { patterns = { "user/" } } }
	)
	expect(legacy and legacy.pack[1].src == "/legacy/legacy", "dev_root still overrides the default root with patterns")
	local by_path = dev_compile(
		{ { "user/path.nvim", name = "pathp" } },
		{ dev_root = "/legacy", dev = { path = "/by-path", patterns = { "user/" } } }
	)
	expect(by_path and by_path.pack[1].src == "/by-path/pathp", "dev.path wins over dev_root")

	local ok_bad, err_bad = pcall(compile, { { "user/x.nvim", name = "x" } }, { dev = { patterns = "user/" } })
	expect(
		not ok_bad and err_bad:find("dev.patterns must be an array", 1, true) ~= nil,
		"non-array dev.patterns rejected"
	)
	local ok_item, err_item = pcall(compile, { { "user/x.nvim", name = "x" } }, { dev = { patterns = { 42 } } })
	expect(not ok_item and err_item:find("must be a non-empty string", 1, true) ~= nil, "non-string dev pattern rejected")
	local ok_tbl, err_tbl = pcall(compile, { { "user/x.nvim", name = "x" } }, { dev = "user/" })
	expect(not ok_tbl and err_tbl:find("opts.dev must be a table", 1, true) ~= nil, "non-table dev opts rejected")
end

do
	-- `dev.fallback` (lazy.nvim): a missing clone under the dev root falls
	-- back to the remote source. Explicit per-spec paths are not probed.
	local real_isdir = vim.fn.isdirectory
	vim.fn.isdirectory = function(path)
		return (path == "/dev/present" or path == "/dev/pat-present") and 1 or 0
	end
	local function dev_compile(specs, opts)
		local ok, c = pcall(compile, specs, opts)
		expect(ok, "dev.fallback spec compiles: " .. tostring(c))
		return ok and c or nil
	end

	local missing = dev_compile(
		{ { "user/missing.nvim", name = "missing", dev = true, version = ">=1.0.0" } },
		{ dev = { path = "/dev", fallback = true } }
	)
	expect(
		missing and missing.pack[1].src == "https://github.com/user/missing.nvim",
		"fallback: missing dev clone uses the remote"
	)
	expect(missing and missing.pack[1].version == "RANGE:>=1.0.0", "fallback: remote clone keeps the version")

	local present = dev_compile(
		{ { "user/present.nvim", name = "present", dev = true, version = ">=1.0.0" } },
		{ dev = { path = "/dev", fallback = true } }
	)
	expect(present and present.pack[1].src == "/dev/present", "fallback: an existing dev clone is used")
	expect(present and present.pack[1].version == nil, "fallback: an existing dev clone drops version")

	local by_pattern = dev_compile(
		{ { "user/pat.nvim", name = "pat-present" } },
		{ dev = { path = "/dev", patterns = { "user/" }, fallback = true } }
	)
	expect(by_pattern and by_pattern.pack[1].src == "/dev/pat-present", "fallback: an existing patterned clone is used")

	local no_fallback = dev_compile(
		{ { "user/missing.nvim", name = "missing", dev = true } },
		{ dev = { path = "/dev" } }
	)
	expect(
		no_fallback and no_fallback.pack[1].src == "/dev/missing",
		"fallback defaults to off (dev root wins even if missing)"
	)

	local explicit = dev_compile(
		{ { "user/exp.nvim", name = "exp", dev_path = "/abs/exp" } },
		{ dev = { path = "/dev", fallback = true } }
	)
	expect(explicit and explicit.pack[1].src == "/abs/exp", "fallback does not probe explicit dev_path")
	local explicit_string = dev_compile(
		{ { "user/exp2.nvim", name = "exp2", dev = "/abs/exp2" } },
		{ dev = { path = "/dev", fallback = true } }
	)
	expect(explicit_string and explicit_string.pack[1].src == "/abs/exp2", "fallback does not probe explicit dev strings")

	local ok_bad, err_bad = pcall(compile, { { "user/x.nvim", name = "x" } }, { dev = { fallback = "yes" } })
	expect(
		not ok_bad and err_bad:find("dev.fallback must be a boolean", 1, true) ~= nil,
		"non-boolean dev.fallback rejected"
	)

	vim.fn.isdirectory = real_isdir
end

print("\n=== compile detail tests ===\n")

do
	local c = compile({ { "folke/which-key.nvim" } })
	local e = c.registry["which-key"]
	expect(e.pkg == "which-key.nvim", "dotted repo: registry pkg keeps .nvim")
	expect(c.pack[1].name == "which-key.nvim", "dotted repo: pack entry name matches vim.pack derivation")
	expect(c.pack[1].src == "https://github.com/folke/which-key.nvim", "dotted repo: src expanded")
	expect(e.is_dep == false and e.has_route == false, "dotted repo: eager, not a dep")
end

do
	local c = compile({
		{ "folke/dep.nvim", name = "dep" },
		{ "folke/parent.nvim", name = "parent", dependencies = { "dep" } },
	})
	expect(#c.pack == 2, "dependencies: top-level spec referenced by name, not re-registered")
	expect(c.registry["parent"].after[1] == "dep", "dependencies: wired as after")
	expect(c.registry["dep"].is_dep == true, "dependencies: dep is never eager")
	expect(c.registry["parent"].is_dep == false, "dependencies: parent itself is not a dep")
end

do
	local c = compile({
		{ "folke/parent.nvim", name = "parent", dependencies = { { "folke/inline.nvim" } } },
	})
	expect(#c.pack == 2, "dependencies: inline full spec registered once")
	expect(c.registry["inline"].is_dep == true, "dependencies: inline dep is_dep")
	expect(c.registry["parent"].after[1] == "inline", "dependencies: inline dep wired as after")
end

do
	-- lazy.nvim resolves a dependency fragment by URL as well as by name, so
	-- a renamed top-level spec must not be registered a second time under its
	-- repo-derived id (tests/vendor/lazy.nvim/tests/core/plugin_spec.lua).
	local c = compile({
		{ "foo/baz", name = "bar" },
		{ "foo/fee", dependencies = { "foo/baz" } },
	})
	expect(c.registry["bar"] ~= nil and c.registry["baz"] == nil, "dependencies: renamed top-level spec not duplicated")
	expect(c.registry["fee"].after[1] == "bar", "dependencies: URL match wires the renamed id")
	expect(#c.pack == 2, "dependencies: renamed top-level spec has one pack entry")

	local by_name = compile({
		{ "foo/baz", name = "bar" },
		{ "foo/fee", dependencies = { "bar" } },
	})
	expect(by_name.registry["fee"].after[1] == "bar", "dependencies: name match still wires the renamed id")
	expect(#by_name.pack == 2, "dependencies: name match has one pack entry")

	local aliases = compile({
		{ "foo/baz", name = "bar" },
		{ "foo/fee", dependencies = { "foo/baz", "bar" } },
	})
	expect(#aliases.registry["fee"].after == 1, "dependencies: two aliases for one spec are wired once")
end

do
	-- KD-025: dependency source matching is verbatim. A top-level `.git` URL
	-- and a dependency short name resolve to different keys, so the renamed
	-- spec is registered a second time. lazy.nvim normalizes both through
	-- url_format. Workaround: use the same spelling or an explicit name.
	local c = compile({
		{ url = "https://github.com/foo/baz.git", name = "bar" },
		{ "foo/fee", dependencies = { "foo/baz" } },
	})
	expect(c.registry["bar"] ~= nil, "URL .git: renamed top-level spec registered")
	expect(c.registry["baz"] ~= nil, "URL .git: dependency short name registers a second spec (KD-025)")
	expect(#c.pack == 3, "URL .git: duplicate pack entry pinned (KD-025)")

	local explicit = compile({
		{ url = "https://github.com/foo/baz.git", name = "bar" },
		{ "foo/fee", dependencies = { "bar" } },
	})
	expect(explicit.registry["fee"].after[1] == "bar", "URL .git: explicit name is the workaround")
	expect(#explicit.pack == 2, "URL .git: explicit name avoids the duplicate")
end

do
	-- Registry ids and pack directories derive differently (id "which-key" strips `.lua`; the dir is the raw src's
	-- last segment, "which-key.lua"). Two ids sharing one pack directory would fight over the same install dir and
	-- resolve init.lua's pkg-keyed indexes nondeterministically, so compile must refuse.
	local ok = pcall(compile, {
		{ "user/which-key.lua" },
		{ "someone/else", name = "which-key.lua" },
	})
	expect(not ok, "shared pack directory: two ids resolving to one pkg dir are rejected")
end

do
	-- A pkg directory containing Vim glob magic (`[`, `{`, `*`, ...) is invisible to vim._core.packadd (it resolves
	-- `pack/*/opt/<pkg>` as a pattern). Lazy loads activate by exact path, but an eager load dies inside vim.pack.add
	-- with E919 mid-startup, so compile must refuse it and name the fix.
	local ok = pcall(compile, { { "user/repo[x]" } })
	expect(not ok, "glob magic pkg: eager spec rejected (vim.pack cannot :packadd it)")
	local lazy_ok = pcall(compile, { { "user/repo[x]", cmd = "RepoX" } })
	expect(lazy_ok, "glob magic pkg: lazy spec compiles (exact-path activation covers it)")
end

do
	-- Exact lazy.nvim dependency fixture: a bare string top-level spec and a
	-- short dependency name that resolves to it.
	local c = compile({
		{ "foo/bar", dependencies = { { "dep1" }, "foo/dep2" } },
		"foo/dep1",
	})
	expect(
		c.registry["bar"].after[1] == "dep1" and c.registry["bar"].after[2] == "dep2",
		"dependencies: bare string spec resolves"
	)
	expect(c.registry["dep1"].src == "https://github.com/foo/dep1", "dependencies: short name resolves to top-level src")
	expect(#c.pack == 3, "dependencies: exact lazy fixture has three pack entries")
end

do
	-- lazy.nvim ignores fragments from disabled/cond-false plugins, including
	-- their dependency fragments (tests/vendor/lazy.nvim/tests/core/plugin_spec.lua).
	local disabled = compile({ { "foo/disabled", enabled = false, dependencies = { "foo/bar" } } })
	expect(disabled.registry["disabled"] ~= nil and disabled.registry["bar"] == nil, "disabled spec deps not registered")
	expect(#disabled.pack == 1, "disabled spec dep has no pack entry")
	local conditional = compile({ { "foo/conditional", cond = false, dependencies = { "foo/bar" } } })
	expect(
		conditional.registry["conditional"] ~= nil and conditional.registry["bar"] == nil,
		"cond=false spec deps not registered"
	)
	expect(#conditional.pack == 1, "cond=false spec dep has no pack entry")
	local active = compile({ { "foo/active", dependencies = { "foo/bar" } } })
	expect(active.registry["bar"] ~= nil, "active spec deps still registered")
end

do
	local c = compile({ { dir = "/tmp/plugin", name = "localp" } })
	expect(#c.pack == 0, "dir plugin: no pack entry")
	expect(c.registry["localp"].pkg == nil, "dir plugin: no pkg")
	expect(c.registry["localp"].dir == "/tmp/plugin", "dir plugin: dir kept")
end

do
	local c = compile({ { "folke/x.nvim", name = "x", priority = 90 } })
	expect(c.registry["x"].priority == 90, "priority: explicit number kept")
	local d = compile({ { "folke/y.nvim", name = "y" } })
	expect(d.registry["y"].priority == 50, "priority: default 50")
end

do
	local c = compile({
		{ "folke/x.nvim", name = "x", module = { "x.mod", "x.other" } },
	})
	expect(c.registry["x"].has_route == true, "module trigger: has_route")
	expect(c.routes.modules["x.mod"][1] == "x", "module trigger: routed")
end

do
	local c = compile({
		{ "folke/x.nvim", name = "x", event = "InsertEnter" },
	})
	expect(c.registry["x"].has_route == true, "event trigger: has_route")
end

print("\n=== trigger validation tests ===\n")

local rejection_cases = {
	{
		{
			"folke/x.nvim",
			name = "x",
			keys = function()
				return {}
			end,
		},
		"function triggers are not supported",
		"keys function rejected (never silently eager)",
	},
	{ { "folke/x.nvim", name = "x", event = 42 }, "event must be a string or array", "numeric event rejected" },
	{
		{ "folke/x.nvim", name = "x", event = function() end },
		"function triggers are not supported",
		"event function rejected",
	},
	{ { "folke/x.nvim", name = "x", ft = { "lua", 42 } }, "ft[2] must be a string", "non-string inside ft rejected" },
	{ { "folke/x.nvim", name = "x", cmd = { {} } }, "cmd[1] must be a string", "table inside cmd rejected" },
	{ { "folke/x.nvim", name = "x", ft = false }, "ft must be a string or array", "boolean ft rejected" },
	{ { "folke/x.nvim", name = "x", keys = { {} } }, "non-empty lhs", "keys entry without lhs rejected" },
	{ { "folke/x.nvim", name = "x", keys = { { lhs = "" } } }, "non-empty lhs", "empty lhs rejected" },
	{
		{ "folke/x.nvim", name = "x", keys = { { lhs = "a", mode = 42 } } },
		"mode must be a string or string[]",
		"numeric mode rejected",
	},
	{
		{ "folke/x.nvim", name = "x", keys = { { lhs = "a", ft = 42 } } },
		"must be a string or string[]",
		"numeric keys ft rejected",
	},
	{ { "folke/x.nvim", name = "x", keys = { { lhs = "a", ft = "" } } }, "must not be empty", "empty keys ft rejected" },
	{
		{ "folke/x.nvim", name = "x", event = { { event = 42 } } },
		"must have event = string",
		"numeric event in table rejected",
	},
	{
		{ "folke/x.nvim", name = "x", event = { { event = { "A", 42 } } } },
		"must have event = string",
		"non-string in event array rejected",
	},
	{
		{ "folke/x.nvim", name = "x", event = { { event = "BufEnter", pattern = 42 } } },
		"pattern must be a string",
		"numeric pattern rejected",
	},
	{
		{ "folke/x.nvim", name = "x", event = { "ok", {} } },
		"event[2] must have event = string",
		"bare table in event rejected",
	},
	{
		{ "folke/x.nvim", name = "x", config = { foo = 1 } },
		"config = { ... } (lazy.nvim's deprecated opts alias) is not supported",
		"table config rejected (KD-024)",
	},
	{ { "folke/x.nvim", name = "x", config = 42 }, "config must be a function or true", "non-function config rejected" },
	{ { "folke/x.nvim", name = "x", init = 42 }, "init must be a function", "non-function init rejected" },
	{ { "folke/x.nvim", name = "x", cond = "yes" }, "cond must be a function or boolean", "string cond rejected" },
	{
		{ "folke/x.nvim", name = "x", enabled = "yes" },
		"enabled must be a function or boolean",
		"string enabled rejected",
	},
	{ { "folke/x.nvim", name = "x", lazy = "yes" }, "lazy must be a boolean", "string lazy rejected" },
	{ { "folke/x.nvim", name = "x", after = "dep" }, "after must be an array", "string after rejected" },
	{
		{ "folke/x.nvim", name = "x", after = { 42 } },
		"after[1] must be a non-empty plugin id",
		"numeric after element rejected",
	},
	{
		{ "folke/x.nvim", name = "x", after = { "" } },
		"after[1] must be a non-empty plugin id",
		"empty after element rejected",
	},
	{ { "folke/x.nvim", name = "x", build = 42 }, "build must be a string, function, false", "numeric build rejected" },
	{ { "folke/x.nvim", name = "x", build = true }, "build must be a string, function, false", "boolean build rejected" },
	{
		{ "folke/x.nvim", name = "x", build = { "make", 42 } },
		"build[2] must be a string or function",
		"invalid build list item rejected",
	},
	{
		{ "folke/x.nvim", name = "x", module = 42 },
		"module must be a string, array, or false",
		"numeric module rejected",
	},
	{
		{ "folke/x.nvim", name = "x", module = { "a", 42 } },
		"module[2] must be a non-empty string",
		"non-string module element rejected",
	},
	{ { "folke/x.nvim", name = "x", module = {} }, "module must not be an empty array", "empty module array rejected" },
	{ { "folke/x.nvim", name = "x", version = 42 }, "version must be a string", "numeric version rejected" },
	{ { "folke/x.nvim", name = "x", version = {} }, "version must be a string", "table version rejected" },
	{ { "folke/x.nvim", name = "x", version = "main" }, "not a supported semver range", "git ref in version rejected" },
	{
		{ "folke/x.nvim", name = "x", version = "abc123" },
		"not a supported semver range",
		"commit hash in version rejected",
	},
	{
		{ "folke/x.nvim", name = "x", version = "1.2 || 1.3" },
		"not a supported semver range",
		"multi-range version rejected",
	},
	{ { "folke/x.nvim", name = "x", branch = 42 }, "branch must be a non-empty string", "numeric branch rejected" },
	{ { "folke/x.nvim", name = "x", tag = "" }, "tag must be a non-empty string", "empty tag rejected" },
	{ { "folke/x.nvim", name = "x", commit = {} }, "commit must be a non-empty string", "table commit rejected" },
	{ { "folke/x.nvim", name = "x", priority = "high" }, "priority must be a number", "string priority rejected" },
	{ { "folke/x.nvim", name = "x", ft = "" }, "must not be empty", "empty ft rejected" },
	{ { "folke/x.nvim", name = "x", cmd = { "" } }, "must not be empty", "empty cmd element rejected" },
	{ { "folke/x.nvim", name = "x", event = "" }, "must not be empty", "empty event rejected" },
	{ { "folke/x.nvim", name = "x", keys = "" }, "must not be empty", "empty keys string rejected" },
	{ { "folke/x.nvim", name = "x", keys = { "" } }, "must not be empty", "empty keys element rejected" },
	-- Map-shaped / sparse arrays: ipairs would read these as empty and
	-- silently make the plugin eager (wave2 review).
	{ { "folke/x.nvim", name = "x", ft = { lua = true } }, "ft must be an array", "map-shaped ft rejected" },
	{ { "folke/x.nvim", name = "x", cmd = { [2] = "X" } }, "cmd must be an array", "sparse cmd rejected" },
	{
		{ "folke/x.nvim", name = "x", event = { pattern = "*.rs" } },
		"event must be an array",
		"event map without event rejected",
	},
	{ { "folke/x.nvim", name = "x", keys = { lhs = "<F9>" } }, "keys must be an array", "map-shaped keys rejected" },
	{ { "folke/x.nvim", name = "x", after = { y = true } }, "after must be an array", "map-shaped after rejected" },
	{
		{ "folke/x.nvim", name = "x", dependencies = { y = true } },
		"dependencies must be a string, name array, or spec array",
		"map-shaped dependencies rejected",
	},
	{
		{ "folke/x.nvim", name = "x", build = { make = true } },
		"build must be a string, function, false",
		"map-shaped build rejected",
	},
	{ { "folke/x.nvim", name = "x", module = "" }, "module must not be empty", "empty module rejected" },
	{
		{ "folke/x.nvim", name = "x", module = { [1] = "a", [3] = "b" } },
		"module must be an array",
		"sparse module rejected",
	},
	{ { "folke/x.nvim", name = "x", dev_path = "" }, "dev_path must be a non-empty string", "empty dev_path rejected" },
	{
		{ "folke/x.nvim", name = "x", dev_path = true },
		"dev_path must be a non-empty string",
		"boolean dev_path rejected",
	},
	{ { "folke/x.nvim", name = "x", dev = 42 }, "dev must be a boolean or a path string", "numeric dev rejected" },
	{
		{ "folke/x.nvim", name = "x", keys = { { lhs = "a", rhs = 42 } } },
		"keys[1].rhs must be a string, function, false",
		"numeric key rhs rejected",
	},
	{
		{ "folke/x.nvim", name = "x", keys = { { "a", true } } },
		"keys[1].rhs must be a string, function, false",
		"boolean key rhs rejected",
	},
	{
		{ "folke/x.nvim", name = "x", keys = { { "a", {} } } },
		"keys[1].rhs must be a string, function, false",
		"table key rhs rejected",
	},
	{
		{ "folke/x.nvim", name = "x", event = { { event = "" } } },
		"event must not be empty",
		"empty event in entry rejected",
	},
	{
		{ "folke/x.nvim", name = "x", event = { { event = { "A", "" } } } },
		"event must not be empty",
		"empty event in array rejected",
	},
	{ { "folke/x.nvim", name = "" }, "name must be a non-empty string", "empty name rejected" },
	{ { "folke/x.nvim", name = "x", dir = "" }, "dir must be a non-empty string", "empty dir rejected" },
	{ { "folke/x.nvim", name = "x", url = "" }, "url must be a non-empty string", "empty url rejected" },
	{ { "", name = "x" }, "[1]/src must be a non-empty string", "empty src rejected" },
	{ { 42, name = "x" }, "[1]/src must be a non-empty string", "numeric src rejected" },
	{ { "folke/x.nvim", name = "x", keys = { 42 } }, "keys[1] must be a string", "numeric keys element rejected" },
	{ { "folke/x.nvim", name = "x", keys = { { lhs = 42 } } }, "non-empty lhs", "numeric lhs rejected" },
}

for _, case in ipairs(rejection_cases) do
	local ok, err = pcall(compile, { case[1] })
	expect(not ok and err and err:find(case[2], 1, true) ~= nil, case[3])
end

do
	local c = compile({ { "folke/x.nvim", name = "x", keys = { { "<leader>x", "<cmd>X<CR>" } } } })
	expect(c.registry["x"].has_route == true, "tuple keys entry still accepted")
	expect(c.routes.keys["<leader>x"][1].rhs == "<cmd>X<CR>", "tuple keys rhs routed")
end

do
	-- Measured lazy.nvim behavior: Keys.resolve does
	-- `values[keys.id] = nil` for rhs = false / vim.NIL, so no handler is
	-- installed. plugin.keys is still the raw (truthy) spec table, so the
	-- plugin stays lazy and simply never loads from that key.
	local c = compile({ { "folke/x.nvim", name = "x", keys = { { "<leader>d", false } } } })
	expect(c.routes.keys["<leader>d"] == nil, "rhs = false drops the key route")
	expect(c.registry["x"].has_route == true, "rhs = false keys still make the plugin lazy (lazy.nvim parity)")
end

do
	local c = compile({ { "folke/x.nvim", name = "x", keys = { { lhs = "<leader>d", rhs = false } } } })
	expect(c.routes.keys["<leader>d"] == nil, "named rhs = false drops the key route")
	local d = compile({ { "folke/x.nvim", name = "x", keys = { { "<leader>d", "" } } } })
	expect(d.routes.keys["<leader>d"] ~= nil, "empty rhs is a no-op map, not a dropped entry")
end

do
	local c = compile({
		{ "folke/x.nvim", name = "x", keys = { { "<leader>e", "x" }, { "<leader>e", false } } },
	})
	expect(c.routes.keys["<leader>e"] == nil, "a later rhs = false cancels an earlier binding (resolve order)")
	local d = compile({
		{ "folke/x.nvim", name = "x", keys = { { "<leader>e", false }, { "<leader>e", "x" } } },
	})
	expect(
		d.routes.keys["<leader>e"] ~= nil and d.routes.keys["<leader>e"][1].rhs == "x",
		"a later binding re-adds after rhs = false"
	)
end

do
	local c = compile({
		{ "A/first.nvim", name = "first", keys = { { "<leader>s", "x" } } },
		{ "B/second.nvim", name = "second", keys = { { "<leader>s", false } } },
	})
	local variants = c.routes.keys["<leader>s"]
	expect(
		variants ~= nil and #variants == 1 and #variants[1].ids == 1 and variants[1].ids[1] == "first",
		"rhs = false only removes its own plugin from a shared route"
	)
end

do
	-- #9: pin the LazeSpec.keys surface. Every form in the LuaCATS
	-- annotation (LazeKeySpec / LazeNamedKeySpec / LazeKeySpecBase) must
	-- compile, and the annotation must not advertise a form the runtime
	-- rejects (except the documented function-shaped rejection).
	local c = compile({
		{
			"folke/surface.nvim",
			name = "surface",
			keys = {
				"a", -- bare lhs
				{ "b" }, -- tuple, rhs omitted
				{ "c", "<cmd>C<CR>" }, -- tuple rhs
				{ "d", function() end }, -- tuple function rhs
				{ "e", false }, -- tuple disabled rhs
				{ lhs = "f" }, -- named, rhs omitted
				{ lhs = "g", rhs = "<cmd>G<CR>", mode = "i" },
				{ lhs = "h", rhs = function() end, mode = { "n", "x" } },
				{ lhs = "i", rhs = "<nop>", desc = "d", silent = true },
				{ lhs = "j", rhs = "", ft = "lua" },
				{ lhs = "k", rhs = "<cmd>K<CR>", ft = { "lua", "vim" } },
			},
		},
	})
	local routes = c.routes.keys
	local expected = {
		["a"] = { "n" },
		["b"] = { "n" },
		["c"] = { "n" },
		["d"] = { "n" },
		["f"] = { "n" },
		["g"] = { "i" },
		["h"] = { "n", "x" },
		["i"] = { "n" },
		["j"] = { "n" },
		["k"] = { "n" },
	}
	for lhs, modes in pairs(expected) do
		local got = {}
		for _, v in ipairs(routes[lhs] or {}) do
			table.insert(got, v.mode)
		end
		table.sort(got)
		expect(
			#got == #modes and table.concat(got, ",") == table.concat(modes, ","),
			"keys surface: " .. lhs .. " routes " .. table.concat(modes, ",")
		)
	end
	expect(routes["e"] == nil, "keys surface: false rhs drops the route (lazy.nvim parity)")
	expect(routes["h"][2].mode == "x", "keys surface: mode array expands")
	expect(routes["j"][1].ft[1] == "lua", "keys surface: ft string normalized")
	expect(routes["k"][1].ft[2] == "vim", "keys surface: ft array preserved")
	expect(routes["i"][1].desc == "d" and routes["i"][1].silent == true, "keys surface: desc/silent preserved")
end

do
	-- ft is part of lazy.nvim's handler id: a buffer-local declaration and a
	-- global one for the same lhs/mode are separate variants, and a string ft
	-- is normalized to an array for the route.
	local c = compile({
		{ "foo/global", name = "g", keys = { { "<leader>f", mode = "n" } } },
		{ "foo/scoped", name = "s", keys = { { "<leader>f", mode = "n", ft = "lua" } } },
		{ "foo/scoped2", name = "s2", keys = { { "<leader>f", mode = "n", ft = { "lua" } } } },
	})
	local variants = c.routes.keys["<leader>f"]
	expect(#variants == 2, "ft variant and global variant coexist for one lhs/mode")
	local global, scoped
	for _, v in ipairs(variants) do
		if v.ft == nil then
			global = v
		else
			scoped = v
		end
	end
	local function same_list(a, b)
		if type(a) ~= "table" or #a ~= #b then
			return false
		end
		for i = 1, #b do
			if a[i] ~= b[i] then
				return false
			end
		end
		return true
	end
	expect(global and same_list(global.ids, { "g" }), "global variant keeps only the global plugin")
	expect(scoped and same_list(scoped.ft, { "lua" }), "string ft normalized to an array")
	expect(scoped and same_list(scoped.ids, { "s", "s2" }), "same ft set merges into one variant")
end

do
	-- KD-023 (resolved): compile keeps routes keyed by the raw lhs; the plan groups maps by the expanded key, so
	-- `<C-h>` and `<c-H>` share one trigger and both plugins load (tests/run.lua: notation aliases share one trigger).
	local c = compile({
		{ "foo/a", name = "a", keys = "<C-h>" },
		{ "foo/b", name = "b", keys = "<c-H>" },
	})
	expect(c.routes.keys["<C-h>"] ~= nil and c.routes.keys["<c-H>"] ~= nil, "compile keeps raw-lhs routes")
end

do
	local c = compile({ { "folke/x.nvim", name = "x", keys = { { lhs = "<leader>m", mode = { "n", "v" } } } } })
	local variants = c.routes.keys["<leader>m"]
	expect(
		#variants == 2 and variants[1].mode == "n" and variants[2].mode == "v",
		"multi-mode keys expand into one variant per mode"
	)
end

-- Empty mode values are lazy.nvim-compatible; {} keeps the plugin lazy, so it never loads.
do
	local c = compile({ { "folke/x.nvim", name = "x", keys = { { lhs = "a", mode = "" } } } })
	local variants = c.routes.keys["a"]
	expect(#variants == 1 and variants[1].mode == "", "empty mode string is passed through")
	expect(c.registry["x"].has_route == true, "empty mode string still marks the plugin lazy")
end

do
	local c = compile({ { "folke/x.nvim", name = "x", keys = { { lhs = "a", mode = {} } } } })
	expect(c.routes.keys["a"] == nil, "empty mode array creates no key route")
	expect(c.registry["x"].has_route == true, "empty mode array still marks the plugin lazy")
end

do
	local c = compile({ { "folke/x.nvim", name = "x", keys = { { lhs = "a", mode = { "n", "" } } } } })
	local variants = c.routes.keys["a"]
	expect(
		#variants == 2 and variants[1].mode == "n" and variants[2].mode == "",
		"empty mode inside an array is passed through"
	)
end

do
	local c = compile({
		{
			"folke/x.nvim",
			name = "x",
			keys = {
				{
					lhs = "<leader>ko",
					rhs = "<cmd>X<CR>",
					noremap = false,
					nowait = true,
					expr = true,
					buffer = 0,
				},
			},
		},
	})
	local route = c.routes.keys["<leader>ko"][1]
	expect(
		route ~= nil and route.noremap == nil and route.nowait == nil and route.expr == nil and route.buffer == nil,
		"keys: unsupported vim.keymap.set options are dropped"
	)
end

-- Key variants: one trigger per (lhs, mode), independent across specs.
do
	local c = compile({
		{ "A/first", name = "first", keys = "x" },
		{ "B/second", name = "second", keys = { { lhs = "x", mode = "v" } } },
	})
	local variants = c.routes.keys["x"]
	expect(#variants == 2, "same lhs across specs: one variant per mode")
	expect(variants[1].mode == "n" and variants[1].ids[1] == "first", "n variant keeps only the n declaration")
	expect(variants[2].mode == "v" and variants[2].ids[1] == "second", "v variant keeps only the v declaration")
end

do
	local c = compile({
		{ "folke/x.nvim", name = "eager-default" },
		{ "folke/y.nvim", name = "lazy-true", lazy = true },
		{ "folke/z.nvim", name = "eager-false", event = "BufRead", lazy = false },
		{ "folke/w.nvim", name = "lazy-trigger", event = "BufRead" },
	})
	expect(c.registry["eager-default"].eager == true, "lazy nil: no triggers -> eager")
	expect(c.registry["lazy-true"].eager == false, "lazy = true: no triggers -> not eager")
	expect(c.registry["eager-false"].eager == true, "lazy = false: triggers -> eager")
	expect(c.registry["lazy-trigger"].eager == false, "lazy nil: trigger -> not eager")
	local d = compile({
		{ "folke/p.nvim", name = "p", dependencies = { { "folke/d.nvim", name = "d", lazy = false } } },
	})
	expect(d.registry["d"].is_dep == true and d.registry["d"].eager == true, "lazy = false overrides dep status")
end

do
	local c = compile({
		{
			"user/both",
			name = "both",
			keys = {
				{ lhs = "x", mode = "n", rhs = "<cmd>N<CR>" },
				{ lhs = "x", mode = "v", rhs = "<cmd>V<CR>" },
			},
		},
	})
	local variants = c.routes.keys["x"]
	expect(#variants == 2, "same lhs within one spec: one variant per mode")
	expect(
		variants[1].mode == "n"
			and variants[1].rhs == "<cmd>N<CR>"
			and variants[2].mode == "v"
			and variants[2].rhs == "<cmd>V<CR>",
		"within-spec variants keep their own rhs"
	)
	expect(#variants[1].ids == 1 and #variants[2].ids == 1, "within-spec variants route the plugin once each")
end

do
	local c = compile({
		{
			"user/array",
			name = "array",
			keys = { { lhs = "x", mode = { "n", "n", "v", "x" }, rhs = "<cmd>X<CR>" } },
		},
	})
	local variants = c.routes.keys["x"]
	expect(#variants == 3, "duplicate modes in an array collapse into one variant")
	expect(variants[1].mode == "n" and variants[2].mode == "v" and variants[3].mode == "x", "mode-array order preserved")
end

-- Same lhs + same mode: shared trigger map, first declaration's rhs/opts
-- win; every declaring plugin still loads on the key.
do
	local c = compile({
		{ "A/first", name = "first", keys = { { lhs = "x", rhs = "<cmd>First<CR>", desc = "first" } } },
		{ "B/second", name = "second", keys = { { lhs = "x", rhs = "<cmd>Second<CR>" } } },
	})
	local msgs = diagnostics_messages(c)
	local variants = c.routes.keys["x"]
	expect(#variants == 1, "same lhs + same mode: single shared variant")
	expect(
		variants[1].rhs == "<cmd>First<CR>" and variants[1].desc == "first",
		"same lhs + same mode: first rhs/opts kept"
	)
	expect(
		#variants[1].ids == 2 and variants[1].ids[1] == "first" and variants[1].ids[2] == "second",
		"same-mode variant loads every declaring plugin"
	)
	local warned = false
	for _, m in ipairs(msgs) do
		if m:find("shared by multiple plugins", 1, true) then
			warned = true
		end
	end
	expect(warned, "same lhs + same mode with different rhs warns")
end

do
	local c = compile({
		{ "A/first", name = "first", keys = { { lhs = "x", mode = "v", rhs = "<cmd>X<CR>" } } },
		{ "B/second", name = "second", keys = { { lhs = "x", mode = "n", rhs = "<cmd>X<CR>" } } },
	})
	local msgs = diagnostics_messages(c)
	local variants = c.routes.keys["x"]
	expect(#variants == 2, "same lhs + different modes: both variants survive")
	local warned = false
	for _, m in ipairs(msgs) do
		if m:find("shared by multiple plugins", 1, true) then
			warned = true
		end
	end
	expect(not warned, "same lhs + different modes does not warn")
end

do
	local c = compile({
		{
			"user/dup",
			name = "dup",
			keys = {
				{ lhs = "x", mode = "n", rhs = "<cmd>A<CR>" },
				{ lhs = "x", mode = "n", rhs = "<cmd>A<CR>" },
			},
		},
	})
	local msgs = diagnostics_messages(c)
	local variant = c.routes.keys["x"][1]
	expect(#variant.ids == 1, "same plugin declaring the same variant twice routes it once")
	local warned = false
	for _, m in ipairs(msgs) do
		if m:find("shared by multiple plugins", 1, true) then
			warned = true
		end
	end
	expect(not warned, "identical duplicate variant does not warn")
end

-- Dependency expansion: purity, nested drop warning, shape validation
do
	local specs = {
		{ "folke/parent.nvim", name = "parent", dependencies = { "dep" } },
		{ "folke/dep.nvim", name = "dep" },
	}
	local c = compile(specs)
	expect(specs[1].after == nil, "compile does not mutate input specs (no after injection)")
	expect(c.registry["parent"].after[1] == "dep", "dependency-derived after wired")
	expect(c.registry["parent"].is_dep == false and c.registry["dep"].is_dep == true, "dep marked is_dep")
	local c2 = compile(specs)
	expect(c2.registry["parent"].after[1] == "dep" and specs[1].after == nil, "re-compile deterministic and still pure")
	local same, same_err = pcall(deep_compare, c2, c)
	expect(same, "re-compile produces a structurally identical IR — " .. tostring(same_err))
end

do
	local specs = {
		{
			"folke/merge.nvim",
			name = "merge",
			dependencies = { "dep" },
			after = { "explicit", "dep" }, -- same dep named both ways: deduped
		},
		{ "folke/dep.nvim", name = "dep" },
		{ "folke/explicit.nvim", name = "explicit" },
	}
	local c = compile(specs)
	local after = c.registry["merge"].after
	expect(
		after[1] == "explicit" and after[2] == "dep" and #after == 2,
		"explicit after first, dependency-derived merged and deduped"
	)
end

do
	local c = compile({
		{
			"folke/parent.nvim",
			name = "nested-parent",
			dependencies = {
				{
					"folke/child.nvim",
					name = "nested-child",
					dependencies = {
						{
							"folke/grand.nvim",
							name = "nested-grand",
							dependencies = { "nested-great" },
						},
					},
				},
			},
		},
		{
			"folke/parent2.nvim",
			name = "nested-parent2",
			dependencies = { "nested-child" },
		},
	})
	expect(#c.diagnostics == 0, "nested dependencies expand without warnings")
	expect(c.registry["nested-parent"].after[1] == "nested-child", "nested parent -> child after edge")
	expect(c.registry["nested-child"].after[1] == "nested-grand", "nested child -> grand after edge")
	expect(c.registry["nested-grand"].after[1] == "nested-great", "nested grand -> great after edge")
	expect(
		c.registry["nested-child"].is_dep and c.registry["nested-grand"].is_dep and c.registry["nested-great"].is_dep,
		"all nested levels are marked as deps"
	)
	expect(
		c.registry["nested-parent2"].after[1] == "nested-child" and #c.pack == 5,
		"shared nested dependency is registered once and referenced"
	)
end

do
	local cases = {
		{
			{ "folke/x.nvim", name = "x", dependencies = 42 },
			"dependencies must be a string",
			"numeric dependencies rejected",
		},
		{
			{ "folke/x.nvim", name = "x", dependencies = { "a", 42 } },
			"dependencies[2] must be a string",
			"non-string element in dependencies rejected",
		},
	}
	for _, case in ipairs(cases) do
		local ok, err = pcall(compile, { case[1] })
		expect(not ok and err and err:find(case[2], 1, true) ~= nil, case[3])
	end
end

do
	local c = compile({ { "folke/x.nvim", name = "x", build = false } })
	expect(c.registry["x"].build == nil, "build = false accepted as no-build (lazy.nvim semantics)")
	expect(c.pack[1].build == nil, "build = false is absent from the pack spec")
	local c2 = compile({ { "folke/x.nvim", name = "x", build = { "make", "make test" } } })
	expect(type(c2.registry["x"].build) == "table" and #c2.registry["x"].build == 2, "build list accepted")
	expect(rawequal(c2.pack[1].build, c2.registry["x"].build), "build list passthrough is the normalized value")
	local c3 = compile({ { "folke/x.nvim", name = "x", build = {} } })
	expect(c3.registry["x"].build == nil, "empty build list is a no-op")
	-- issue #50: `build = {}` normalized to nil in the registry but the raw
	-- empty table leaked into the pack spec (off-type for vim.pack.Spec).
	-- Both sides must agree; measured against lazy.nvim 306a055, where the
	-- build task iterates the builder list so `false` and `{}` run nothing.
	expect(c3.pack[1].build == nil, "empty build list is absent from the pack spec")
	local c4 = compile({ { "folke/x.nvim", name = "x", build = "make" } })
	expect(c4.registry["x"].build == "make" and c4.pack[1].build == "make", "string build agrees in registry and pack")
end

do
	local c = compile({ { "folke/x.nvim", name = "x", config = true } })
	expect(type(c.registry["x"].config) == "function", "config = true accepted")
	local c2 = compile({ { "folke/x.nvim", name = "x", config = true, opts = { a = 1 } } })
	expect(type(c2.registry["x"].config) == "function", "config = true + opts accepted")
	local c3 = compile({ { "folke/x.nvim", name = "x", opts = { a = 1 } } })
	expect(type(c3.registry["x"].config) == "function", "opts without main accepted (resolved at load)")
	local c4 = compile({ { "folke/x.nvim", name = "x", main = "m", opts = function() end } })
	expect(type(c4.registry["x"].opts) == "function", "opts function accepted")
	local c5 = compile({ { "folke/x.nvim", name = "x", main = "m", opts = { a = 1 }, config = function() end } })
	expect(type(c5.registry["x"].config) == "function", "config + opts accepted")
end

do
	-- lazy.nvim merges fragments for the same plugin (see the vendored
	-- tests/core/plugin_spec.lua "plugin opts" cases); laze rejects instead
	-- (KD-022) rather than guessing the merged config/opts/trigger shape.
	local ok, err = pcall(compile, {
		{ "folke/a.nvim", name = "dup-id" },
		{ "folke/b.nvim", name = "dup-id" },
	})
	expect(
		not ok and err and err:find("duplicate name", 1, true) ~= nil,
		"duplicate id rejected (was a silent overwrite)"
	)
	local ok2, err2 = pcall(compile, {})
	expect(not ok2 and err2 and err2:find("non-empty array", 1, true) ~= nil, "empty spec array rejected")
	local ok3, err3 = pcall(compile)
	expect(not ok3 and err3 and err3:find("non-empty array", 1, true) ~= nil, "nil specs rejected")
	local s1 = { "folke/a.nvim", name = "sparse-a" }
	local sparse = { [1] = s1, [3] = { "folke/b.nvim", name = "sparse-b" } }
	local ok4, err4 = pcall(compile, sparse)
	expect(
		not ok4 and err4 and err4:find("must not be sparse", 1, true) ~= nil,
		"sparse spec array rejected (ipairs would drop [3])"
	)
	local ok5, err5 = pcall(compile, { 42 })
	expect(not ok5 and err5 and err5:find("must be a spec table or string", 1, true) ~= nil, "non-table element rejected")
	local ok6, err6 = pcall(compile, { { "folke/a.nvim", name = "dup-name", build = 42 } })
	expect(
		not ok6 and err6 and err6:find("build must be a string", 1, true) ~= nil,
		"invalid build still caught before duplicate check"
	)
end

do
	-- lazy.nvim's Spec:normalize accepts bare source strings and nested spec
	-- lists. laze mirrors that shape (see tests/vendor/lazy.nvim/tests/core/plugin_spec.lua).
	local c1 = compile({ "folke/a.nvim" })
	expect(c1.registry["a"] ~= nil, "bare string spec accepted")
	local c2 = compile({ { "folke/a.nvim" } })
	expect(c2.registry["a"] ~= nil, "single nested list accepted")
	local c3 = compile({ { { "folke/a.nvim" } } })
	expect(c3.registry["a"] ~= nil, "deeply nested list accepted")
	local c4 = compile({ "folke/a.nvim", "folke/b.nvim" })
	expect(c4.registry["a"] ~= nil and c4.registry["b"] ~= nil, "bare string list expands")
	local c5 = compile({ "folke/a.nvim", name = "single" })
	expect(c5.registry["single"] ~= nil, "single spec table accepted")
	local c6 = compile({ { "folke/a.nvim", dependencies = { "folke/b.nvim" } } })
	expect(c6.registry["a"].after[1] == "b", "nested list with dependencies accepted")
	local ok, err = pcall(compile, { { [1] = { "folke/a.nvim" }, [3] = { "folke/b.nvim" } } })
	expect(not ok and err and err:find("must not be sparse", 1, true) ~= nil, "sparse nested list rejected")
	local ok2, err2 = pcall(compile, { "folke/a.nvim", [3] = "folke/b.nvim" })
	expect(not ok2 and err2 and err2:find("must not be sparse", 1, true) ~= nil, "sparse bare list rejected")
end

do
	local c = compile({
		{
			"folke/x.nvim",
			name = "x-unsup",
			main = "m",
			opts = { a = 1 },
			submodules = false,
			optional = true,
			import = "lua/plugins",
			specs = {},
		},
	})
	local msgs = diagnostics_messages(c)
	for _, field in ipairs({ "submodules", "optional", "import", "specs" }) do
		local found = false
		for _, m in ipairs(msgs) do
			if m:find("'" .. field .. "'", 1, true) then
				found = true
			end
		end
		expect(found, "unsupported field '" .. field .. "' warns")
	end
	for _, field in ipairs({ "main", "opts", "lazy" }) do
		local found = false
		for _, m in ipairs(msgs) do
			if m:find("'" .. field .. "'", 1, true) then
				found = true
			end
		end
		expect(not found, "supported field '" .. field .. "' does not warn")
	end
	expect(#msgs == 4, "exactly one warning per unsupported field (got " .. #msgs .. ")")
end

do
	local sub_true = compile({ { "folke/sub-true.nvim", name = "sub-true", submodules = true } })
	expect(#sub_true.diagnostics == 0, "submodules = true matches vim.pack and does not warn")
	local msgs = diagnostics_messages(compile({ { "folke/sub-false.nvim", name = "sub-false", submodules = false } }))
	local found = false
	for _, m in ipairs(msgs) do
		if m:find("submodules", 1, true) then
			found = true
		end
	end
	expect(found, "submodules = false warns (vim.pack cannot opt out)")
	local ok, err = pcall(compile, { { "folke/sub-bad.nvim", name = "sub-bad", submodules = "yes" } })
	expect(
		not ok and tostring(err):find("submodules must be a boolean", 1, true) ~= nil,
		"non-boolean submodules rejected"
	)
end

do
	local c = compile({ { "folke/x.nvim", name = "devp", dev_path = "~/custom/devp" } })
	expect(not c.registry["devp"].src:find("^~", 1, true) and c.registry["devp"].src ~= "", "dev_path with ~ is expanded")
	local c2 = compile({ { "folke/x.nvim", name = "devp2", dev_path = "/abs/devp2" } })
	expect(c2.registry["devp2"].src == "/abs/devp2", "dev_path absolute stays verbatim")
	local c3 = compile({ { "folke/x.nvim", name = "dev3", dev = "/abs/dev3" } })
	expect(c3.registry["dev3"].src == "/abs/dev3", "dev = '/abs' string redirects src (was inert)")
	local c4 = compile({ { "folke/x.nvim", name = "dev4", dev = "rel/dev4" } })
	expect(c4.registry["dev4"].src == "rel/dev4", "dev = 'rel' string redirects src")
	local c5 = compile({ { "folke/x.nvim", name = "dev5", dev = "~/dev5" } })
	expect(not c5.registry["dev5"].src:find("^~", 1, true), "dev = '~/...' string expands")
end

do
	local c = compile({
		{
			"folke/p.nvim",
			name = "p-dir",
			dependencies = { { dir = "/tmp/depdir" } },
		},
	})
	expect(
		c.registry["depdir"] ~= nil and c.registry["p-dir"].after[1] == "depdir",
		"inline dir-only dep resolves by dir name"
	)
	local c2 = compile({
		{ "folke/p2.nvim", name = "p-dup", dependencies = { "d1", "d1" } },
		{ "folke/d1.nvim", name = "d1" },
	})
	expect(#c2.registry["p-dup"].after == 1, "same dep listed twice in one array wired once")
end

print("\n=== wave8 oracle tests (ds4-generated, spec-verified) ===\n")

-- Expectations below were generated by an LLM against docs/spec.md and then
-- verified against the real code; only spec-derivable expectations were kept.

do -- spec normalization combinations
	local ok, err = pcall(compile, { { "u/a", dependencies = 42 } })
	expect(not ok and tostring(err):find("dependencies must be", 1, true) ~= nil, "numeric dependencies rejected")
	local ok2, err2 = pcall(compile, { { "u/a", dependencies = { 42 } } })
	expect(
		not ok2 and tostring(err2):find("dependencies[1] must be a string or spec table", 1, true) ~= nil,
		"non-string/table dependency element rejected"
	)
	local c = compile({ { "u/a", name = "a", after = { "b" }, dependencies = { "u/b" } }, { "u/b", name = "b" } })
	check(c.registry.a.after, { "b" }, "explicit after deduped with dependency-derived after")
	local fn = function() end
	local c2 = compile({ { "u/a", name = "a", opts = { x = 1 }, config = fn } })
	expect(c2.registry.a.config == fn, "explicit config function wins over opts desugar")
	local c3 = compile({ { "u/a", name = "a", module = false } })
	expect(next(c3.routes.modules) == nil and c3.registry.a.eager, "module = false creates no route and stays eager")
	local c4 = compile({ { "u/a", name = "a", priority = -10 } })
	expect(c4.registry.a.priority == -10, "negative priority preserved")
	local c5 = compile({ { "u/a", name = "a", submodules = false }, { "u/b", name = "b", submodules = false } })
	expect(#c5.diagnostics == 1, "known-difference warning deduped across specs")
	local c6 = compile({ { "u/a", name = "a", lazy = false, module = "a" } })
	expect(c6.registry.a.eager and c6.registry.a.has_route, "lazy = false forces eager despite module trigger")
end

do -- dev opts validation
	local cases = {
		{
			{ dev = { patterns = "x" } },
			"opts.dev.patterns must be an array of strings",
			"dev.patterns non-table rejected",
		},
		{
			{ dev = { patterns = { "" } } },
			"opts.dev.patterns[1] must be a non-empty string",
			"dev.patterns empty string rejected",
		},
		{ { dev = { fallback = "yes" } }, "opts.dev.fallback must be a boolean", "dev.fallback non-boolean rejected" },
		{ { dev = { path = 42 } }, "opts.dev.path must be a string", "dev.path non-string rejected" },
	}
	for _, case in ipairs(cases) do
		local ok, err = pcall(compile, { { "u/a" } }, case[1])
		expect(not ok and tostring(err):find(case[2], 1, true) ~= nil, case[3])
	end
end

do -- trigger normalization
	check(
		normalize_events({ "BufCreate", "BufWrite", { event = "BufRead", pattern = "*.lua" } }),
		{ { event = "BufAdd" }, { event = "BufWritePre" }, { event = "BufReadPost", pattern = "*.lua" } },
		"event aliases normalized (BufCreate/BufWrite/BufRead with pattern)"
	)
	local c = compile({
		{
			"u/a",
			name = "a",
			event = { { event = "BufEnter", pattern = "*.lua" }, { event = "BufEnter", pattern = "*.md" } },
		},
	})
	expect(#c.routes.events.BufEnter == 2, "same event with two patterns routes as two variants")
	local c2 =
		compile({ { "u/a", name = "a", keys = { { "<F7>", "x" } } }, { "u/b", name = "b", keys = { { "<F7>", false } } } })
	check(c2.routes.keys["<F7>"][1].ids, { "a" }, "shared variant: rhs = false removes only that plugin's id")
	local c3 = compile({ { "u/a", name = "a", keys = { { "<F7>", mode = { "n", "v", "n" } } } } })
	expect(#c3.routes.keys["<F7>"] == 2, "mode array expands per mode and dedups repeats")
	local c4 = compile({ { "u/a", name = "a", keys = { { "<F7>", ft = "lua" }, { "<F7>" } } } })
	expect(#c4.routes.keys["<F7>"] == 2, "key-level ft and global same lhs are independent variants")
	local c5 =
		compile({ { "u/a", name = "a", keys = { { "<F7>", "x" } } }, { "u/b", name = "b", keys = { { "<F7>", "y" } } } })
	local msgs = diagnostics_messages(c5)
	expect(#msgs == 1 and c5.routes.keys["<F7>"][1].rhs == "x", "shared key with differing rhs warns and keeps the first")
	local c6 =
		compile({ { "u/a", name = "a", keys = { { "<F7>", "x" } } }, { "u/b", name = "b", keys = { { "<F7>", "x" } } } })
	expect(#diagnostics_messages(c6) == 0, "shared key with identical options does not warn")
	local c7 = compile({ { "u/a", name = "a", keys = { { "<C-h>", "x" }, { "<c-H>", "x" } } } })
	expect(c7.routes.keys["<C-h>"] ~= nil and c7.routes.keys["<c-H>"] ~= nil, "route table keeps raw lhs spellings")
	local c8 = compile({ { "u/a", name = "a", cmd = { "CmdA", "CmdB" }, ft = { "lua", "python" } } })
	expect(
		c8.routes.cmds.CmdA[1] == "a"
			and c8.routes.cmds.CmdB[1] == "a"
			and c8.routes.fts.lua[1] == "a"
			and c8.routes.fts.python[1] == "a",
		"cmd/ft arrays route every listed name"
	)
	local bad = {
		{ { { "u/a", event = "" } }, "event must not be empty", "empty event string rejected" },
		{ { { "u/a", keys = { { lhs = "" } } } }, "non-empty lhs", "key entry with empty lhs rejected" },
		{
			{ { "u/a", keys = { { "<F7>", 42 } } } },
			"rhs must be a string, function, false, or vim.NIL",
			"numeric rhs rejected",
		},
		{
			{ { "u/a", keys = { { "<F7>", ft = { "" } } } } },
			"must not contain empty filetypes",
			"key ft empty string rejected",
		},
		{ { { "u/a", ft = { "lua", "" } } }, "ft[2] must not be empty", "ft array empty element rejected" },
	}
	for _, case in ipairs(bad) do
		local ok, err = pcall(compile, case[1])
		expect(not ok and tostring(err):find(case[2], 1, true) ~= nil, case[3])
	end
end

do -- semver range rejection (membership lives in tests/run.lua: real vim.version.range)
	local bad_versions = {
		">=1.0.0 <2.0.0",
		" 1.2.3",
		"1.2.3 - 2.0.0 - 3.0.0",
		">=1.2.3 - 2.0.0",
		"1.2.3 - ",
		"==1.2.3",
		"1.2.",
		"1.2.3.4",
		"1.x.3",
		"1.x-alpha",
		"1.2.3-alpha..1",
		"1.2.3+",
		"1.2.3-alpha_1",
	}
	for _, v in ipairs(bad_versions) do
		local ok, err = pcall(compile, { { "u/a", version = v } })
		expect(
			not ok and tostring(err):find("not a supported semver range", 1, true) ~= nil,
			("unsupported version %q rejected"):format(v)
		)
	end
end

do -- name validation
	local bad_names = {
		{ { "u/a", name = "bad/name" }, "path separators", "explicit name with slash rejected" },
		{ { "u/a", name = "bad name" }, nil, "explicit name with space rejected" },
		{ { "u/a", name = "bad\127name" }, nil, "explicit name with DEL byte rejected" },
		{ { "u/a", name = ".." }, nil, "explicit name '..' rejected" },
		{ { "u/a", name = 42 }, "name must be a non-empty string", "numeric explicit name rejected" },
		{
			{ "https://example.com/bad name" },
			"derived name must not contain whitespace",
			"derived name with whitespace rejected",
		},
		{ { "u/." }, nil, "derived name '.' rejected" },
		{ { "/" }, nil, "root-only src derives empty name and is rejected" },
		{ { "u/foo//" }, nil, "double trailing slash leaves slash in derived name and is rejected" },
	}
	for _, case in ipairs(bad_names) do
		local ok, err = pcall(compile, { case[1] })
		expect(not ok and (case[2] == nil or tostring(err):find(case[2], 1, true) ~= nil), case[3])
	end
	local ok = pcall(compile, { { "u/foo[bar]", name = "clean" } })
	expect(ok, "explicit clean name rescues glob-magic src for an eager spec")
end

do -- dependency resolution and ordering
	local c = compile({ { { "u/a", name = "a" }, { { "u/b", name = "b" } } }, { "u/c", name = "c" } })
	local order = {}
	for _, e in ipairs(c.pack) do
		order[#order + 1] = e.name
	end
	check(order, { "a", "b", "c" }, "nested spec lists flatten depth-first in order")
	local c2 =
		compile({ { "u/a", name = "a", dependencies = { { "u/b", name = "renamed" } } }, { "u/other", name = "renamed" } })
	expect(#c2.pack == 2 and c2.registry.a.after[1] == "renamed", "inline dep matches top-level spec by explicit name")
	local c3 = compile({ { "u/a", name = "a", dependencies = { "u/x", "u/y" } } })
	check(c3.registry.a.after, { "x", "y" }, "dependency-derived after entries preserve listed order")
	local c4 = compile({ { "u/a", name = "a", after = { "ghost" } } })
	expect(
		#diagnostics_messages(c4) == 1 and c4.registry.ghost == nil and c4.registry.a.after[1] == "ghost",
		"missing after target warns without error or registry entry"
	)
	local c5 = compile({ { "u/a", name = "a", event = "InsertEnter", dependencies = { { "u/b", event = "BufRead" } } } })
	expect(not c5.registry.b.eager and c5.registry.b.is_dep, "dependency with its own trigger is still not eager")
	local c6 = compile({ { "u/a", name = "a", lazy = false, dependencies = { { "u/b", lazy = true } } } })
	expect(c6.registry.a.eager and not c6.registry.b.eager, "lazy = false parent does not make lazy = true dep eager")
	local c7 = compile({ { "u/a", name = "a", keys = { { "<F7>", false } }, dependencies = { "u/b" } } })
	expect(
		not c7.registry.a.eager and not c7.registry.b.eager and next(c7.routes.keys) == nil,
		"keys rhs = false still counts as a trigger: parent and dep stay lazy, no route"
	)
	-- Compile retains the disabled entry (enabled = false); init/plan filter it
	-- before vim.pack.add. Its dependencies, however, are never registered.
	local c8 = compile({
		{ "u/off", name = "off", enabled = false, dependencies = { { "u/child", dependencies = { "u/grand" } } } },
	})
	expect(
		c8.registry.off.enabled == false and c8.registry.child == nil and c8.registry.grand == nil,
		"disabled parent's nested deps are not registered"
	)
	local c9 = compile({
		{ "u/on", name = "on", dependencies = { "u/shared" } },
		{ "u/off", name = "off", enabled = false, dependencies = { "u/shared" } },
	})
	expect(
		c9.registry.shared ~= nil and c9.registry.shared.is_dep and not c9.registry.shared.eager,
		"disabled parent does not disturb a shared dep of an active parent"
	)
end

print("\n=== wave8 oracle tests round 2 (ds4-generated, spec-verified) ===\n")

do -- dev/dir precedence combinations and the patterns+version regression
	local c = compile({ { "u/a", name = "a", dir = "/tmp/dir-a", dev = true, url = "https://example.com/a" } })
	expect(c.registry.a.dir == "/tmp/dir-a" and #c.pack == 0, "dir beats dev, url and src together")
	local c2 = compile(
		{ { "owner/x", name = "x", branch = "dev-branch", tag = "v1", commit = "abc", version = ">=1.0.0" } },
		{ dev = { path = "/devroot", patterns = { "owner/" } } }
	)
	expect(
		c2.pack[1].src == "/devroot/x" and c2.pack[1].version == nil,
		"pattern-matched dev drops version/branch/tag/commit"
	)
	-- Regression: a patterns-matched dev spec ignores version entirely,
	-- including an invalid range (docs/spec.md dev section).
	local ok, c3 = pcall(compile, { { "owner/x", name = "x", version = "not-a-range!!" } }, {
		dev = { path = "/devroot", patterns = { "owner/" } },
	})
	expect(
		ok and c3.pack[1].src == "/devroot/x" and c3.pack[1].version == nil,
		"pattern-matched dev ignores an invalid version"
	)
	local c4 = compile({ { "u/a", name = "a", dev = false, dev_path = "/abs/dp" } })
	expect(c4.pack[1].src == "/abs/dp", "dev = false with dev_path still uses dev_path")
	local c5 = compile({ { "u/repo.nvim", name = "custom" } }, { dev = { path = "/devroot", patterns = { "u/" } } })
	expect(c5.pack[1].src == "/devroot/custom", "pattern-derived dev root uses the explicit name")
	local ok2, err2 = pcall(compile, { { "u/a", silent = "yes" } })
	expect(not ok2 and tostring(err2):find("silent must be a boolean", 1, true) ~= nil, "non-boolean silent rejected")
end

do -- dependency graph shapes
	local c = compile({
		{ "u/a", name = "a", dependencies = { { "u/b", dependencies = { "u/d" } }, { "u/c", dependencies = { "u/d" } } } },
	})
	local names = {}
	for _, e in ipairs(c.pack) do
		names[#names + 1] = e.name
	end
	check(names, { "d", "b", "c", "a" }, "diamond: shared dep registered once, deepest first")
	local c2 = compile({ { "u/a", name = "a", dependencies = { "u/a", "u/b" } } })
	check(c2.registry.a.after, { "b" }, "self-dependency ignored, real dep kept")
	local c3 =
		compile({ { "u/off", name = "off", enabled = false, dependencies = { { "u/dep", event = "InsertEnter" } } } })
	expect(
		c3.registry.dep == nil and next(c3.routes.events) == nil,
		"disabled parent suppresses triggered dep and its route"
	)
	local c4 =
		compile({ { "u/a", name = "a", dependencies = { { "u/dep", enabled = false, dependencies = { "u/grand" } } } } })
	expect(c4.registry.dep ~= nil and c4.registry.grand == nil, "inline disabled dep retained, its deps skipped")
end

do -- trigger combinations
	local c = compile({ { "u/a", name = "a", event = "InsertEnter", cmd = "CmdA", ft = "lua", keys = { { "<F7>" } } } })
	expect(
		c.routes.events.InsertEnter ~= nil
			and c.routes.cmds.CmdA ~= nil
			and c.routes.fts.lua ~= nil
			and c.routes.keys["<F7>"] ~= nil
			and not c.registry.a.eager,
		"all four trigger kinds on one spec"
	)
	local c2 = compile({
		{
			"u/a",
			name = "a",
			event = { "VeryLazy", { event = "User", pattern = "Foo" }, { event = "User", pattern = "Bar" } },
		},
	})
	expect(
		c2.routes.events.VeryLazy ~= nil and #c2.routes.events.User == 2,
		"VeryLazy plus two User patterns route separately"
	)
	local c3 = compile({ { "u/a", name = "a", event = { "BufRead", "BufReadPost" } } })
	expect(
		c3.routes.events.BufRead == nil and #c3.routes.events.BufReadPost == 1,
		"event aliases normalize to one variant"
	)
end

do -- adversarial shapes: clean spec errors, never raw Lua errors
	local bad = {
		{ { { "u/a", ft = { [2] = "lua" } } }, "ft must be an array", "sparse ft array rejected" },
		{ { { "u/a", after = { [2] = "b" } } }, "after must be an array", "sparse after array rejected" },
		{ { { "u/a", build = { make = true } } }, "build must be", "map-shaped build rejected" },
		{ { { "u/a", module = { [2] = "m" } } }, "module must be an array", "sparse module array rejected" },
		{ { { "u/a", event = { [2] = "BufEnter" } } }, nil, "sparse event array rejected" },
		{ { { "u/a", keys = { { "<F7>", mode = { [2] = "n" } } } } }, nil, "sparse keys mode rejected" },
		{ { { "u/a", opts = "x" } }, "opts must be a table or function", "string opts rejected" },
		{ { { "u/a", main = "" } }, "main must be a non-empty string", "empty main rejected" },
		{ { { "u/a", module = true } }, nil, "boolean module = true rejected" },
		{ { { "u/a", dev = 42 } }, "dev must be a boolean or a path string", "numeric dev rejected" },
		{ { { "u/a", dev_path = "" } }, "dev_path must be a non-empty string", "empty dev_path rejected" },
		{ { { "u/a", version = "=v" } }, "not a supported semver range", "'=v' with no digits rejected" },
		{ { { "u/a", version = "v=1.2.3" } }, "not a supported semver range", "'v' before '=' rejected" },
		{
			{ { "u/a", version = "1.2.3+build_1" } },
			"not a supported semver range",
			"underscore in build metadata rejected",
		},
	}
	for _, case in ipairs(bad) do
		local ok, err = pcall(compile, case[1])
		expect(not ok and type(err) == "string" and (case[2] == nil or err:find(case[2], 1, true) ~= nil), case[3])
	end
	local c = compile({ { "u/a", name = "a", version = "bogus!!", commit = "abc123" } })
	expect(c.pack[1].version == "abc123", "invalid version ignored when commit wins precedence")
	local c2 = compile({ { "u/a", name = "a", version = "bogus!!", tag = "v9" } })
	expect(c2.pack[1].version == "v9", "invalid version ignored when tag wins precedence")
	local c3 = compile({ { "u/a", name = "a", dev = "" } })
	expect(c3.pack[1].src == "https://github.com/u/a", "empty dev string ignored, remote source kept")
end

do -- purity: compile neither mutates inputs nor runs user hooks
	local spec = { "u/a", name = "a", event = "BufRead", keys = { { "<F7>", false } }, dependencies = { "u/b" } }
	local opts = { dev = { path = "/devroot", patterns = { "zzz/" } } }
	local spec_before, opts_before = vim.inspect(spec), vim.inspect(opts)
	compile({ spec }, opts)
	expect(vim.inspect(spec) == spec_before and vim.inspect(opts) == opts_before, "compile does not mutate spec or opts")
	local ran = 0
	compile({
		{
			"u/a",
			name = "a",
			enabled = function()
				ran = ran + 1
				return true
			end,
			config = function()
				ran = ran + 1
			end,
			build = function()
				ran = ran + 1
			end,
		},
	})
	expect(ran == 0, "compile does not evaluate enabled/config/build hooks")
	local c1 = compile({ { "u/a", name = "a" } })
	c1.registry.a.eager = "mutated"
	local c2 = compile({ { "u/a", name = "a" } })
	expect(c2.registry.a.eager == true, "mutating a prior compile result does not affect later compiles")
end

do -- name derivation edges
	check(derive_name("u/プラグイン.nvim"), "プラグイン", "unicode repo name: .nvim stripped for id")
	check(pkg_name("u/プラグイン.nvim"), "プラグイン.nvim", "unicode repo name: pkg keeps .nvim")
	check(derive_name("https://example.com/repo?x=1"), "repo?x=1", "query string remains in last segment")
	check(derive_name("u/repo.nvim.nvim"), "repo.nvim", "double .nvim strips one suffix")
	local ok = pcall(compile, { { "u/a", name = "プラグイン" } })
	expect(ok, "unicode explicit name accepted")
end

do -- mutation-gap fill: scheme URLs and cyclic spec lists (wave7 fixes)
	for _, src_url in ipairs({ "ssh://git@example.com/u/a.git", "git://example.com/u/a.git", "file:///tmp/a" }) do
		check(resolve_src(src_url), src_url, "scheme URL kept as-is: " .. src_url)
	end
	local cyclic = {}
	cyclic[1] = cyclic
	local ok, err = pcall(compile, cyclic)
	expect(
		not ok and tostring(err):find("contains a cyclic spec list", 1, true) ~= nil,
		"cyclic spec list rejected with a clean error"
	)
end

do -- wave9 oracle round 2: key ft set canonicalization (ds4-generated, spec-verified)
	-- { "lua", "python" } and { "python", "lua" } are the same handler set:
	-- one variant, both ids, so plan installs one buffer map loading both.
	local c = compile({
		{ "u/a", name = "w9fta", keys = { { "<F9>", ft = { "lua", "python" } } } },
		{ "u/b", name = "w9ftb", keys = { { "<F9>", ft = { "python", "lua", "lua" } } } },
	})
	local variants = c.routes.keys["<F9>"]
	expect(
		#variants == 1 and #variants[1].ids == 2 and #variants[1].ft == 2,
		"keys: ft order permutations merge into one variant (wave9 fix)"
	)
	-- rhs = false with a permuted ft set removes the same variant's id.
	local c2 = compile({
		{
			"u/a",
			name = "w9ftc",
			keys = { { "<F9>", ft = { "lua", "python" } }, { "<F9>", false, ft = { "python", "lua" } } },
		},
	})
	expect(c2.routes.keys["<F9>"] == nil, "keys: rhs=false with permuted ft removes the variant")
	-- Distinct ft sets stay distinct.
	local c3 = compile({
		{ "u/a", name = "w9ftd", keys = { { "<F9>", ft = { "lua" } } } },
		{ "u/b", name = "w9fte", keys = { { "<F9>", ft = { "lua", "python" } } } },
		{ "u/c", name = "w9ftf", keys = { "<F9>" } },
	})
	expect(#c3.routes.keys["<F9>"] == 3, "keys: distinct ft sets and global stay separate variants")
	-- Non-table opts is rejected at compile, not passed through to config.
	local ok, err = pcall(compile, { { "u/a", name = "w9opts", opts = "nope" } })
	expect(
		not ok and tostring(err):find("opts must be a table or function", 1, true) ~= nil,
		"opts: non-table opts rejected"
	)
end

print(("\n%d passed, %d failed\n"):format(passed, failed))
if failed > 0 then
	os.exit(1)
end

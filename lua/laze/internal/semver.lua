-- lazy.nvim's `version` is a semver range, not a git ref. vim.version.range is lenient enough to misparse refs
-- ("abc123" -> 123.0.0), keep only the first comparator of a compound range, and ignore trailing junk, so the whole
-- string is validated here: an unrepresentable range fails at compile time instead of silently narrowing. Refs belong
-- in branch/tag/commit.
local function is_digit(b)
	return b ~= nil and b >= 48 and b <= 57
end

local function is_wildcard(b)
	return b == 42 or b == 120 or b == 88 -- * x X
end

local function is_ident_byte(b)
	return b ~= nil and ((b >= 48 and b <= 57) or (b >= 65 and b <= 90) or (b >= 97 and b <= 122) or b == 45)
end

-- Scan one version token after an optional comparator: partial versions,
-- x/X/* wildcards, prerelease, build metadata. false on trailing bytes.
local function is_version_token(s, i)
	local n = #s
	local b = s:byte(i)
	if b == 118 or b == 86 then -- v / V
		i = i + 1
	end
	if not is_digit(s:byte(i)) then
		return false
	end

	local numeric = 0
	local components = 0
	local wildcard = false
	while i <= n do
		b = s:byte(i)
		if is_digit(b) then
			if wildcard then
				return false -- no numeric component after a wildcard
			end
			repeat
				i = i + 1
			until not is_digit(s:byte(i))
			numeric = numeric + 1
			components = components + 1
		elseif is_wildcard(b) then
			wildcard = true
			i = i + 1
			components = components + 1
		else
			break
		end
		if s:byte(i) == 46 then -- "."
			i = i + 1
			if i > n then
				return false
			end
		else
			break
		end
	end
	if numeric == 0 or components > 3 then
		return false
	end

	-- vim.version.range would strip a prerelease/build along with the wildcard, so reject instead of guessing.
	if wildcard and (s:byte(i) == 45 or s:byte(i) == 43) then
		return false
	end

	local function scan_identifiers(j, stop_at_plus)
		local start = j
		while j <= n do
			local bb = s:byte(j)
			if is_ident_byte(bb) then
				j = j + 1
			elseif bb == 46 then -- "."
				if j == start or s:byte(j - 1) == 46 then
					return false
				end
				j = j + 1
				if not is_ident_byte(s:byte(j)) then
					return false
				end
			elseif bb == 43 and stop_at_plus then -- "+"
				break
			else
				return false
			end
		end
		if j == start then
			return false
		end
		return j
	end

	if s:byte(i) == 45 then -- "-" prerelease
		i = scan_identifiers(i + 1, true)
		if i == false then
			return false
		end
	end
	if s:byte(i) == 43 then -- "+" build
		i = scan_identifiers(i + 1, false)
		if i == false then
			return false
		end
	end
	return i > n
end

local function is_range_operand(s, allow_comparator)
	local i = 1
	if allow_comparator then
		local b = s:byte(i)
		if b == 62 or b == 60 then -- > <
			if s:byte(i + 1) == 61 then -- >= <=
				i = i + 2
			else
				i = i + 1
			end
		elseif b == 94 or b == 126 or b == 61 then -- ^ ~ =
			i = i + 1
		end
	end
	return is_version_token(s, i)
end

local function looks_like_semver_range(v)
	local n = #v
	if n == 0 then
		return true -- lazy.nvim and vim.version.range treat "" as "*"
	end
	if n == 1 and v:byte(1) == 42 then -- "*"
		return true
	end

	-- Only a single " - " hyphen-range separator may contain whitespace;
	-- this rejects compound ranges that vim.version.range would truncate.
	local hyphen = v:find(" - ", 1, true)
	if hyphen then
		if v:find(" - ", hyphen + 3, true) then
			return false
		end
		local a = v:sub(1, hyphen - 1)
		local b = v:sub(hyphen + 3)
		return a ~= "" and b ~= "" and is_range_operand(a, false) and is_range_operand(b, false)
	end
	for i = 1, n do
		local b = v:byte(i)
		if b == 32 or b == 9 or b == 10 or b == 13 then
			return false
		end
	end
	return is_range_operand(v, true)
end

--- lazy.nvim's SemverRange:matches requires the candidate's prerelease to equal the lower bound's; vim.version.range
--- does not, so `>1.2.3` would otherwise include `1.2.4-alpha`. Wrap only `has`; the range check stays Neovim's.
---@param spec string
---@param range vim.VersionRange
---@return vim.VersionRange
local function with_lower_prerelease(spec, range)
	-- lazy/manage/semver.lua lowercases the whole bound before parsing (`spec:lower()`). vim.version.range keeps the
	-- prerelease case on newer Neovim (nightly), so normalize the parse here to keep parity independent of the version.
	local normalized_ok, normalized = pcall(vim.version.range, spec:lower())
	if normalized_ok and type(normalized) == "table" and type(normalized.has) == "function" then
		range = normalized
	end
	local lower = spec
	local hyphen = spec:find(" - ", 1, true)
	if hyphen then
		lower = spec:sub(1, hyphen - 1)
	end
	-- lazy.nvim lowercases the whole bound (`spec:lower()` in lazy/manage/semver.lua), so its prerelease tag is
	-- case-insensitive: `1.2.3-RC.1` accepts `1.2.3-rc.1` and rejects the uppercase spelling. Keep parity.
	-- "<"/"<=" has no lower-bound prerelease (lower bound is 0.0.0), but a "<=" boundary
	-- prerelease candidate itself must still match, so allow nil or the operand's prerelease.
	local version = lower:lower():match("^[%^=<>~]*(.*)$") or ""
	-- Strip wildcard components only from the numeric core; keep `.x` in prerelease/build identifiers.
	local core, suffix = version:match("^([^%-%+]*)(.*)$")
	core = core:gsub("%.[%*x]", "")
	local ok, parsed = pcall(vim.version.parse, core .. suffix)
	local operand_prerelease = ok and parsed and parsed.prerelease or nil
	local want = operand_prerelease
	local allow_nil = false
	if lower:byte(1) == 60 then -- "<"
		allow_nil = true
		if lower:byte(2) ~= 61 then -- strict "<": operand prerelease is the excluded bound, not an allowed tag
			want = nil
		end
	end

	local wrapper = { from = range.from, to = range.to }
	wrapper.has = function(_, candidate)
		local version_obj = candidate
		if type(candidate) == "string" then
			local parsed_ok, parsed_obj = pcall(vim.version.parse, (candidate:gsub("^v", "")))
			if not parsed_ok or not parsed_obj then
				return false
			end
			version_obj = parsed_obj
		end
		local candidate_prerelease = version_obj.prerelease or nil
		if candidate_prerelease ~= want and not (allow_nil and candidate_prerelease == nil) then
			return false
		end
		return range:has(version_obj)
	end
	return setmetatable(wrapper, {
		__index = range,
		__tostring = function()
			return tostring(range)
		end,
	})
end

---@param v string
---@param idx? integer
---@param spec_id? string
---@return vim.VersionRange
local function to_semver_range(v, idx, spec_id)
	local prefix = idx and ("spec [" .. idx .. "]" .. (spec_id and (" (" .. spec_id .. ")") or "") .. ": ") or ""
	if not looks_like_semver_range(v) then
		error(
			prefix
				.. ("version %q is not a supported semver range (single ranges only; multi-range/whitespace sets are rejected; git refs belong in branch/tag/commit)"):format(
					v
				),
			0
		)
	end
	local range_fn = vim.version and vim.version.range
	if type(range_fn) ~= "function" then
		error(prefix .. "vim.version.range is required to lower version ranges", 0)
	end
	local ok, range = pcall(range_fn, v)
	if not ok or range == nil then
		error(prefix .. ("version %q is not a valid semver range"):format(v), 0)
	end
	-- Non-Neovim test stub: keep the value opaque.
	if type(range) ~= "table" or type(range.has) ~= "function" then
		return range
	end
	return with_lower_prerelease(v, range)
end

return {
	to_semver_range = to_semver_range,
}

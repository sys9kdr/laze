--- VeryLazy no-UI fallback branch cost (issue #88). Compares the pre-#87 synchronous emit with the current
--- once-`VimEnter` autocmd + one scheduled emit. The branch runs once per no-UI startup, so the absolute number is
--- microseconds; this is an in-process N-loop because a fresh-process delta sits under the startup noise floor.
---
--- Run: make bench-verylazy   (or: nvim --clean -u NONE -l tests/benchmarks/verylazy_fallback.lua)
--- N and ROUNDS come from the environment; the reported value is the median of ROUNDS loops of N calls.
local N = tonumber(vim.env.N or "2000")
local ROUNDS = tonumber(vim.env.ROUNDS or "7")
local group = vim.api.nvim_create_augroup("bench_verylazy_fallback", { clear = true })

local function median(values)
	table.sort(values)
	return values[math.floor(#values / 2) + 1]
end

local function loop(fn)
	local start = vim.uv.hrtime()
	for _ = 1, N do
		fn()
	end
	return (vim.uv.hrtime() - start) / N
end

local function exec_verylazy()
	vim.api.nvim_exec_autocmds("User", { pattern = "VeryLazy" })
end

-- Old path with no user autocmd on User VeryLazy.
local exec_plain = {}
for _ = 1, ROUNDS do
	table.insert(exec_plain, loop(exec_verylazy))
end

-- Everything below runs with one listener, the realistic config where a user (or plugin) keys on VeryLazy.
local listener = vim.api.nvim_create_autocmd("User", { pattern = "VeryLazy", callback = function() end })
local exec_listener, create, schedule, emit = {}, {}, {}, {}
local scheduled = 0

for _ = 1, ROUNDS do
	-- Old path: emit directly at build time.
	table.insert(exec_listener, loop(exec_verylazy))

	-- New path: register one once-`VimEnter` autocmd (cleared outside the timed loop), schedule the emit, then run it
	-- one tick later. The emit body itself is timed, not the event-loop wait.
	table.insert(
		create,
		loop(function()
			vim.api.nvim_create_autocmd("VimEnter", {
				group = group,
				once = true,
				callback = function() end,
			})
		end)
	)
	vim.api.nvim_clear_autocmds({ group = group })

	table.insert(
		schedule,
		loop(function()
			vim.schedule(function()
				scheduled = scheduled + 1
			end)
		end)
	)

	table.insert(emit, loop(exec_verylazy))
end
vim.api.nvim_del_autocmd(listener)
vim.wait(20000, function()
	return scheduled >= N * ROUNDS
end, 10)

local us = 1000
local old_plain = median(exec_plain) / us
local old_listener = median(exec_listener) / us
local create_us = median(create) / us
local schedule_us = median(schedule) / us
local emit_us = median(emit) / us
local new = create_us + schedule_us + emit_us
print(
	("N=%d rounds=%d median us: old(no listener)=%.3f old(1 listener)=%.3f new(create=%.3f schedule=%.3f emit=%.3f)=%.3f | delta %+.3f / %+.3f"):format(
		N,
		ROUNDS,
		old_plain,
		old_listener,
		create_us,
		schedule_us,
		emit_us,
		new,
		new - old_plain,
		new - old_listener
	)
)

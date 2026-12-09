# Startup lazy activation

Status: implemented in `plan.lua` and `internal/loader.lua`; spawned-session tests in `tests/run.lua` pin it.
The activation invariant lives in [design.md](../design.md).

## Problem

`laze.setup()` may run while `vim.v.vim_did_enter == 0`.
A lazy plugin can then be requested by a `FileType` or `CmdUndefined` callback before VimEnter.
For example, opening a Markdown file from the command line can make an `ft = "markdown"` route load `vim-table-mode` before the startup plugin phase has scanned it.
`:packadd!` adds the opt package directory to `runtimepath` but does not source `plugin/table-mode.vim`; `:Tableize` is still undefined at VimEnter and fails with E492.
A command trigger invoked from a startup autocmd has the same gap: `CmdUndefined` can mark the package loaded, but the plugin command does not exist yet.

`vim_did_enter == 0` is not a sufficient proxy for "the startup plugin phase has not happened yet".
A lazy opt package added after the relevant scan but before VimEnter would rely on a later startup phase that never sources it.
This is distinct from eager plugins added by `vim.pack.add(..., { load = false })`: those are present when Neovim performs its normal startup handling.

## Contract

Eager plugins keep the established activation model:

| Context | Eager plugin activation |
| --- | --- |
| During startup | `:packadd!`; Neovim's startup phases source `plugin/` and `after/plugin/` exactly once. Local `dir` specs prepend `<dir>` and its `after` sibling, because the after round only visits `*/after` entries ([upstream constraints](#upstream-constraints-measured-2026-11)). |
| After startup | `:packadd`; laze manually sources that plugin's `after/plugin/` files. |

A plugin *requested lazily during startup* (`has_route` or `is_dep`) splits into two phases:

1. **Prepare immediately** — resolve dependencies, add the package directory with `:packadd!` (or the local-directory runtimepath fallback), and mark the entry `pending_startup`.
   Do not run module requires or `config`; `init` already ran during setup.
2. **Finalize once at VimEnter** — source the package's `plugin/**/*.{lua,vim}` and `ftdetect/*.vim`, source its `after/plugin/**/*.{lua,vim}` unless the startup after round will do it, then run explicit `module` requires and `config` with the ordinary post-startup error handling.
   Mark the entry loaded (or failed).

Exception: if a `module` trigger is `require()`d during startup, that plugin's declared module requires and `config` run immediately, before `require` returns.
Its `init` already ran; the entry stays `pending_startup` until VimEnter, where it is only marked loaded.
Plugins added before Neovim's own startup `plugin/` phase are sourced by that phase; the finalizer only sources plugins added after it began.
For a plugin added *during* the first round, the finalizer sources `plugin/` and `ftdetect/` itself (that round's file list is already expanded), but it skips `after/plugin/` when the package had already put its `after` sibling on `'runtimepath'` (`:packadd!` does; a bare prepend does not): the after round starts later and re-reads `'runtimepath'`, so it sources that sibling itself.
`pending.after_via_phase` records that decision; the plan observes the first round and the after round with `SourcePre`/`SourcePost` (`plugin_round_depth`, `startup_after_phase_started`).

The queue and the per-plugin load records live in `internal/loader.lua`, not in the plan closure (issue #93): a plan rebuild (`:Laze reload`) keeps them, so an already-sourced plugin is not sourced or configured again. `setup()` wires the shared loader instance; direct `build_plan()` callers get a fresh one per plan. Source-once and containment with `pcall` + `vim.notify(..., WARN)` remain.

## Load state ownership (issue #93)

Load state is never inferred from `'runtimepath'` membership: rtp is writable by any user autocmd, and `:packadd` re-sources a directory that is already in it. The loader keeps one record per plugin id — `processed` (a load ran or is running; the re-entry gate), `activated`, `sourced`, `hooks` (config ran; a config failure still counts, warn-only), `config_failed` (the last config threw; cleared by a forced reload), `failed`, `pending` (the VimEnter deferral above).

The `PackChanged` build path enters through the plan's registered `load_for_build(id, dir, force)` instead of sourcing beside the machinery: a `:` build performs the plugin's full load (activate by exact path — never `:packadd`, which resolves by basename and silently skips glob-magic dirs — source all three runtime dirs, run `config`), so the command exists *and* config runs. `force` (update, `:Laze reload <name>`) re-runs that load for an already-loaded plugin: re-source and re-run `config`, since the code changed. V1 scope: `load_for_build` sources the plugin's own three dirs; an `after`-dependency tree is not sourced dep-first on this path (trigger loads keep the full tree behavior).
During `setup()`'s own `vim.pack.add` no plan exists yet, so `:`-build events queue on the loader and setup flushes them once the rebuilt plan has registered its api — before the plan runs, so "build before load" holds. A fresh startup then sources `plugin/` once more in Neovim's plugin phase: double-source confined to the startup-install window, same as lazy.nvim's build-time `Loader.load`.

## Upstream constraints (measured 2026-11)

The mechanisms this file relies on are settled upstream; laze designs around them instead of waiting for a fix:

* `:packadd {name}` re-sources a package already on `'runtimepath'`
  ([neovim/neovim#43025](https://github.com/neovim/neovim/issues/43025), closed as working as intended: `plugin/` files are expected to be cheap and idempotent).
  laze therefore never infers load state from `'runtimepath'` or from a second `:packadd`; the [loader](loader.lua) records it.
* `:packadd` resolves `{name}` through a glob across `'packpath'` and silently skips a directory containing glob magic
  ([neovim/neovim#43026](https://github.com/neovim/neovim/issues/43026)).
  `dir` specs and the pkg fallback prepend the exact resolved path.
* The startup package-scan state is not exposed to Lua, and the `after/plugin` gap that `vim.pack.add()` hits during startup is
  inherited from Vim ([vim/vim#15584](https://github.com/vim/vim/issues/15584)); the reports asking for the state were closed as
  too broad or upstream-owned ([#43027](https://github.com/neovim/neovim/issues/43027), [#43032](https://github.com/neovim/neovim/issues/43032)).
  laze never uses `vim.pack`'s `load` to source files: startup loads defer to the VimEnter finalizer and laze sources on its own
  whenever the phase cannot ([command proxy](#command-proxy)).

One detail from `load_plugins()` (`runtime.c`) that follows from the above: the two startup rounds are `plugin/**/*` with
`DIP_NOAFTER`, then the same pattern with `DIP_AFTER`. `DIP_AFTER` visits only `'runtimepath'` entries that are themselves
`*/after` directories; `:packadd!` adds that sibling, a bare `runtimepath` prepend does not. A `dir` spec that only prepended
`<dir>` had its `plugin/` sourced by the first round and its `after/plugin/` never sourced at all (measured on v0.12.6, pinned
by the spawned startup test). Startup activation therefore prepends `<dir>/after` too while the phase can still see it; a
directory added after the phase started is sourced by the finalizer, except for `after/plugin/` when the mid-round activation
already put its sibling on `'runtimepath'` (`:packadd!`; the after round will source it).

Measured on v0.12.6: a pack loaded from another plugin's `plugin/` file during the first round had its `after/plugin/` sourced
twice — once by the after round, once by the finalizer — before `pending.after_via_phase` existed; a `dir` plugin loaded in
the same window sourced once, because mid-phase activation does not add the after sibling. The spawned mid-round test pins
`plugin/` and `after/plugin/` at exactly one source for both shapes.

Two limits are honored rather than worked around:

* With `'loadplugins'` off (`--noplugin`, or set before the startup phase), `load_plugins()` never runs, so nothing is sourced.
  laze still runs the plan and `config`; lazy.nvim at 306a055 skips its load as well. An opt-out debugging flag, not a state
  laze tries to compensate for.
* `setup()` after the startup phase but before VimEnter (for example from a `-c` command) falls between the two: the
  `'runtimepath'` entry is added, but the phases that would source it are over. Setup during `init.lua` is the supported
  timing ([design.md](../design.md#activation-contract)).

## Command proxy

For `cmd` triggers, `CmdUndefined` prepares the plugin and installs a temporary proxy that records range, bang, modifiers, and arguments.
Finalization sources the plugin command definition, then the proxy replays the recorded invocation.
The proxy is removed if the plugin did not define the advertised command, so the replay reports the actual missing-command error instead of re-queuing.
The interactive completion stub ([spec.md](../spec.md#cmd)) hands the same invocation to this proxy when `vim_did_enter == 0`, so a cmdline opened during startup (`nvim +"normal! :"`) keeps one replay path instead of running the command before `plugin/` is sourced.

Known limitation (measured 2026-09, Neovim core behavior, not laze's serialization): when the retried invocation carries quoted/space-containing arguments (`:Cmd "x y"`), the retry reaches the proxy with arguments already empty — the information is lost before laze sees it, so no replay encoding can recover it.
Escaped bars (`:Cmd a\|b`) round-trip fine, and post-startup invocations are unaffected.
If a startup autocmd must pass quoted args to a lazy command, wrap the call in your own `VimEnter` autocmd instead of relying on the proxy replay:

```lua
vim.api.nvim_create_autocmd("VimEnter", {
  once = true,
  callback = function() vim.cmd('Cmd "x y"') end,
})
```

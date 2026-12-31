# straps-exoskeleton

Open shared Org-format notebooks that you and the agent both edit, for questions, code changes and evidence. An extension for [Straps](https://github.com/ducharmemp/straps).

The Lua module, commands, health check and help file use the older names `straps_collab` and `straps-collab`; [Documentation](#documentation) lists every item that keeps it.

```org
#+TITLE: retry-policy

* Question
Should the HTTP client retry on 429 responses?

* Evidence
- transport.lua:88 retries only on connection errors.
- The API returns Retry-After on 429.

* Decision
Retry once, honoring Retry-After.
```

Use a notebook to keep a question, its evidence and the decision in one file outside the transcript; the file stays after the session ends, and several sessions can subscribe to it. A notebook is a plain Org file that opens in a split window beside the session. Org is the outline format of Emacs Org mode. The example above shows an edited notebook; `:StrapsCollab` creates new notebooks from its own template. The notebook has no required headings, and both of you can write specifications and code in it.

Starting or opening a notebook from a session subscribes that session to it. Each time you save changes to the notebook, every subscribed session receives a list of the changed headings and a diff (the lines added and removed since it last saw the notebook). Saving starts a run in each idle subscribed session, up to five times until you write to the session. `:help straps-org-notices` in straps-org describes the notices.

Straps sends the extension's tool definitions, tool results and prompt text to your session's provider. After you approve disclosure, `collab_goal_assess` and `collab_goal_challenge` send the title, scope, requirement and check to the configured reviewer in a separate request. An assessment adds the guarded command observation. A challenge adds your claim. **The reviewer can use a different provider from the session.** The verdict can quote command output back to the session's provider.

A goal run asks before each reviewer request, whether `:StrapsGoal`, `:StrapsGoalAttach` or the `collab_goal_start` tool started the goal. Inspect the project path, specification, revisions, final answer and any command observations for secrets. A permission classifier can see the notebook buffer number and final answer before you approve disclosure.

straps-org stores notebooks as files in the folder its `notebooks` option names, by default `stdpath('data')/straps/collab` in Neovim's data directory. Each diff a save delivers goes to the subscribed session's provider. Usage charges may apply to goal runs, reviews, assessments, challenges and each run a save starts. See `:help straps-collab-data`.

## Requirements

Neovim 0.12 or newer, Straps and [straps-org](https://github.com/ducharmemp/straps-org). straps-org holds the notebook files and tools.

**Remove [orgmode.nvim](https://github.com/nvim-orgmode/orgmode) first.** It and straps-org both act on Org files and both use keys below `<Leader>o`.

If you do not call `require('straps-org').setup()`, this extension calls it with the defaults when Neovim starts, which maps keys below `<Leader>o`. Call it yourself to choose the keys and files. Also call it if you start Neovim with `nvim +Straps` and do not set up Straps in your configuration, or if your plugin manager loads straps-org later than the first session. Without that call, the notebook commands refuse there. straps-org replaces no mapping of yours; `:checkhealth straps-org` lists the keys that it left out. Set `vim.g.straps_org_disabled = true` before plugins load to keep straps-org installed and unused. See `:help straps-collab-straps-org`.

## Install

Included in [straps-suite](https://github.com/ducharmemp/straps-suite) as `extensions.exoskeleton`.

Try it: `nix run github:ducharmemp/straps-exoskeleton#trynix`. `trynix` is a flake package that starts Neovim with Straps and this extension configured. Inside it, run `:StrapsLogin` to enter an Anthropic API key, then `:Straps` to open a session.

## Quick start

From a Straps session buffer, run:

```vim
:StrapsCollab my-proposal
```

A new notebook opens in a split and the session subscribes to its saves. Write in it and save; the agent receives the diff. Run `:StrapsCollabOpen` to pick an existing notebook and subscribe the current session to it.

## Run a goal

[Configure a reviewer model](#configuration) before starting a goal. Exoskeleton has no default reviewer model, and `:StrapsGoal`, `:StrapsGoalAttach` and `collab_goal_start` refuse to start without one.

**`:StrapsGoal` starts work when you create the notebook.** Use `:StrapsCollab` to open a notebook without starting a run. Saving changes can start a run. From an idle top-level session with no draft or queued messages, run:

```vim
:StrapsGoal Keep session history intact after cancellation
```

The command names the notebook after the outcome. Check the outcome and project in `goal-keep-session-history-intact-after-cancellation.org` (or its numbered variant). Review the agent’s requirements and checks. For example, pair `- R1: Late callbacks must leave history unchanged.` with `- R1: Deliver a callback after cancellation and compare history before and after.`

Read the review result after the agent’s answer. The reviewer must explain how fresh command output supports the outcome and each requirement and quote the evidence. Inspect the expanded command and timeout before approving each check. The reviewer can request up to two commands per attempt. Exoskeleton allows two further attempts by default. Use `:StrapsStop` to stop the run. Reopening the notebook does not resume review. See `:help :StrapsGoal` for session and Straps version requirements.

`:StrapsGoal` refuses an outcome over 512 bytes and one with a control, invisible or blank character other than the ASCII space.

To review work on a notebook that already exists, run `:StrapsGoalAttach` with its name from an idle session. The command reads the outcome from `#+TITLE:` and the project from `#+PROJECT:`, asks you to confirm both and starts a reviewed run. A notebook made by `:StrapsCollab` or the agent's `org_start` has no `#+PROJECT:` line, and the command prints the line to add. The command reads unsaved edits, so you can run it again without saving. The prompt says when the project is not Neovim's working directory.

When you ask the agent in chat to start a goal, it calls `collab_goal_start` with the outcome. You confirm the outcome and project in a prompt that no permission grant skips. The tool then creates the goal notebook and attaches the review to the run in progress. The review does not run if the turn that called the tool is stopped, ends with a run error, is refused or cut off, or reaches the turn or stall limit; run `:StrapsGoalAttach` with the notebook's name after the run ends. See `:help tool.collab_goal_start`.

## Check a specification by hand

Check `#+PROJECT:` before running a check. `:StrapsGoal` and `collab_goal_start` record the canonical path to Neovim’s global working directory. Checks start there even if you change directories. The command shows the project path to the session provider and, for an approved assessment, the reviewer.

To mark evidence stale when a file changes, add `- R1: tests/cancellation_spec.lua` under `* Sources`. Use one row per file relative to the project directory. Save each source before running status. See `:help :StrapsGoalStatus` for file limits and permissions.

Run `:StrapsGoalStatus` from the notebook before checking R1. Under Evidence references, add `- R1@<revision>: cancellation_spec.lua:83, run 42` using the reported revision and your run’s reference. Run status again and look for `matching`. Change a listed file, save it and run status again. Look for `stale` on R1. Agents can use `collab_goal_status` without changing save notifications. A match does not verify results or cover unlisted files. Exoskeleton starts no further work toward the goal on a match.

For independent review, ask the agent to call `collab_goal_review {name = 'goal', id = 'R1'}`. Replace `goal` with the notebook’s name without `.org`, including any numeric suffix. Check the JSON revision against `:StrapsGoalStatus`. The tool selects matching references for R1 and counts stale and unstamped references. It starts no reviewer. When authorized, give a fresh read-only reviewer the JSON and observed results. Require citations for `supported` or `contradicted`. Use `insufficient` when the results establish neither verdict.

To ask for a counterexample, use `collab_goal_challenge {name = 'goal', id = 'R1', claim = 'Late callbacks leave history unchanged.'}`. The reviewer proposes an `untested` scenario and an observation that would disprove the claim, or explains `no_candidate`. Neither result changes an assessment verdict. The challenge runs no command.

Have the agent choose an independent, authorized `collab_goal_check` for the same ID, revision and claim. Report a counterexample as reproduced only if the scenario falls within scope and `O1` shows both the scenario conditions and the observation that disproves the claim. See `:help tool.collab_goal_challenge`.

To collect output from an authorized command, use `collab_goal_check {name = 'goal', id = 'R1', command = 'busted tests/collab_spec.lua'}` in the Exoskeleton development shell. Use the actual notebook name and a command relevant to the requirement. This tool requires Straps with `pipeline.observe_command` and permission to run bash. Check the revision against status and inspect `observation` for the command, exit code and guarded output. The provider receives the output. Cite the test source when a passing summary omits the behavior under review. Copied results have no authenticity guarantee.

For an independent assessment, use `collab_goal_assess` with the same arguments instead of `collab_goal_check`. The tool runs the command before asking you to approve the reviewer request. Check the destination and inspect the request for secrets. Compare the returned revision and citations with the specification and command output before acting on the verdict. A failed review can still leave command effects. See `:help tool.collab_goal_assess` for requirements and limits.

Exoskeleton adds `follow_up` advice to the first `contradicted` or `insufficient` result across all goals in a Straps run. It asks the agent to investigate a discrepancy or gather better evidence. Later unresolved results ask for a blocker report. Captured results count even if the agent never reads them. The advice grants no permissions and starts no commands or new runs.

## Standalone install

lazy.nvim:

```lua
{
  'ducharmemp/straps-exoskeleton',
  lazy = false,
  dependencies = { 'ducharmemp/straps', 'ducharmemp/straps-org' },
  main = 'straps_collab',
  opts = {
    assessment = { anthropic = { model = 'session' }, openai = { model = 'session' }, llamacpp = { model = 'session' } },
  },
}
```

Keep your Straps spec with its `setup()` call; lazy.nvim runs it before this extension's setup.

vim.pack (requires Neovim 0.12):

```lua
vim.pack.add({
  'https://github.com/ducharmemp/straps',
  'https://github.com/ducharmemp/straps-org',
  'https://github.com/ducharmemp/straps-exoskeleton',
})
require('straps').setup()
require('straps_collab').setup({
  assessment = { anthropic = { model = 'session' }, openai = { model = 'session' }, llamacpp = { model = 'session' } },
})
```

Nixvim flake inputs:

```nix
{
  inputs.straps.url = "github:ducharmemp/straps";
  inputs.straps-exoskeleton.url = "github:ducharmemp/straps-exoskeleton";
}
```

Nixvim configuration:

```nix
{
  imports = [
    inputs.straps.nixvimModules.default
    inputs.straps-exoskeleton.nixvimModules.default
  ];
  plugins.straps.enable = true;
  plugins.straps-exoskeleton.enable = true;
  extraConfigLua = lib.mkAfter ''
    require('straps_collab').setup({
      assessment = { anthropic = { model = 'session' }, openai = { model = 'session' }, llamacpp = { model = 'session' } },
    })
  '';
}
```

The Nixvim module calls `require('straps_collab').register()` after Straps' setup. Notebooks work without the `setup()` call. Goals and assessments need it, because it sets the reviewer models.

## Upgrade from the `collab_*` notebook tools

The notebook tools moved to straps-org and are now `org_open`, `org_start`, `org_list`, `org_read`, `org_edit`, `org_patch`, `org_subscribe` and `org_unsubscribe`. The old names have no aliases. The `collab_goal_*` tools keep their names.

1. Remove orgmode.nvim.
2. Update straps, straps-org, straps-exoskeleton and straps-suite, in this order.
3. Restart every running Neovim.
4. Run `:checkhealth straps_collab`. It reports `goal tools registered` and `notebook tools registered`.

At the first start after the upgrade, Straps rewrites saved sessions that name the old tools and keeps a backup of each. `:help straps-collab-upgrade` lists the calls that keep their input.

### Changed behaviour

- **Notices.** A save notice lists the author of each saved step. It no longer starts with `[straps] collaboration saved:`, and the message of a started run begins with `straps-org:`. Change filters that match the old texts.
- **End of a subscription.** Deleting or unloading the notebook buffer does not end the notices. Use `org_unsubscribe`.
- **Unsaved text.** Text that was unsaved at `:StrapsCollabOpen` is in the next notice.
- **Runs.** Saves start up to five runs in a session until you write to it.
- **Hook.** No default `hook.collab_on_write` exists; `:help hook.collab_on_write` in straps-org describes the hook. A hook of yours that calls `straps_collab.collab.frame_diff` fails, because this function is gone. Return `args.text` instead.
- **Lua.** `straps_collab.collab` also lost `read`, `edit`, `patch`, `open`, `reopen`, `subscribe`, `unsubscribe`, `list`, `diff`, `rebase`, `present`, `describe`, `content`, `show` and `notebook_path`. `b:straps_collab_watch` and the `StrapsCollabDetach*` events are gone.
- **Errors.** Some goal errors have no file and line before them. A missing notebook gives `straps_collab: ENOENT…`.
- **Permissions.** A permission for `collab_edit` does not apply to `org_edit`. Permissions given in a prompt end with Neovim, so Straps asks again.

### Going back

After you go back to an older version, a session that names the new tools finds `org_open`, `org_start`, `org_list`, `org_subscribe` and `org_unsubscribe` missing. `:StrapsRestoreTranscripts` puts back the text from before the change of the names; later turns of the session are then only in its new backup. See `:help straps-collab-upgrade`.

## Configuration

`:StrapsGoal`, `:StrapsGoalAttach`, `collab_goal_start`, `collab_goal_assess` and `collab_goal_challenge` share the `assessment` settings. The reviewer follows the session provider by default. Set the provider's `model` to a model ID or `'session'` to use Straps' model selection for that provider. OpenAI defaults to low effort. Exoskeleton tries no other provider if the reviewer is unavailable.

To use llama.cpp for review in every session, configure `straps_collab` after Straps setup. Replace `my-local-model` with your server's model ID. Set `goal_continuations` to a nonnegative integer. Use `0` to keep the first review and disable further attempts.

```lua
require('straps_collab').setup({
  goal_continuations = 2,
  assessment = {
    provider = 'llamacpp',
    llamacpp = { model = 'my-local-model' },
  },
})
```

Set `assessment.openai.model`, `assessment.anthropic.model` or `assessment.llamacpp.model` to any model ID the provider supports for the request. Check the endpoint and model in the disclosure prompt. See `:help straps-collab-config` for per-provider settings and authentication.

## Documentation

`:help straps-exoskeleton` covers commands, tools, save notifications and the Nix package outputs. `:checkhealth straps_collab` checks registration and the reviewer model.

The Nix packages, the overlay attribute and the Nixvim module use the project name, straps-exoskeleton. These keep an older name: the Lua module `straps_collab`, `plugin/straps_collab.lua`, the commands `:StrapsCollab` and `:StrapsCollabOpen`, the `collab_goal_*` tools, `hook.collab_on_write`, `fn.system_prompt_layer.collab`, `:checkhealth straps_collab`, the `straps_collab:` message prefix, the variable `vim.g.loaded_straps_collab`, the default notebook folder `stdpath('data')/straps/collab`, the default notebook file name `collab-<date>-<time>.org`, the picker prompt `straps: open collab notebook`, the help file `straps-collab.txt` and its `straps-collab-*` tags.

## Development

See [CONTRIBUTING.md](CONTRIBUTING.md) for the test commands.

## License

MIT. See [LICENSE](LICENSE).

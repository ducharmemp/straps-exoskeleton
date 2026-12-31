# Contributing to straps-exoskeleton

## Run the tests

The development shell provides Neovim, busted and nlua, and sets `STRAPS_ROOT` and `STRAPS_ORG_ROOT` to its Straps and straps-org inputs.

1. Run one spec:

   ```sh
   nix develop --no-write-lock-file -c busted tests/collab_spec.lua
   ```

2. Run the full suite with a fresh Neovim per spec:

   ```sh
   nix develop --no-write-lock-file -c bash -c 'fail=0; for s in tests/*_spec.lua; do busted "$s" || fail=1; done; exit "$fail"'
   ```

   The command exits 0 when every spec passes.

The specs run the registered Lua source strings with the Straps and straps-org trees that the two variables name. Without them, most specs report a pending test. `tests/startup_spec.lua` starts child Neovims, one for each order of setup calls. `tests/renamed_spec.lua` rewrites transcripts that it makes in a temporary folder.

## Integration tests

`tests/integration_spec.lua` runs against the Straps tree that `STRAPS_ROOT` names. The development shell sets `STRAPS_ROOT` to the flake's Straps input, so the full-suite command above runs the integration spec too. To test another checkout, override the variable:

```sh
nix develop --no-write-lock-file -c env STRAPS_ROOT=/path/to/straps busted tests/integration_spec.lua
```

Set `COLLAB_REQUIRE_OBSERVE=1` alongside `STRAPS_ROOT` to require `pipeline.observe_command` and exercise a real command. Without the flag, the test checks the upgrade error when Straps lacks the function. In `tests/goal_lifecycle_spec.lua` the flag also requires `steering.goal_attachable` and `steering.attach_goal`; without the flag and without those functions, the `collab_goal_start` tests check only the upgrade error and the registry entry.

Outside the development shell, set `STRAPS_ROOT` and `STRAPS_ORG_ROOT` yourself. The former `STRAPS_TEST_RTP` variable remains a compatibility fallback for `STRAPS_ROOT`.

## Flake checks

`nix flake check --no-write-lock-file path:.` runs the packaged checks against the working directory, including integration against the flake's public Straps and straps-org inputs.

The `tests-nightly` check runs the same tests on the Neovim nightly that `flake.lock` pins, on every system except `x86_64-darwin`. A weekly CI run uses the newest nightly.

The `nixvim-module` check evaluates disabled, enabled, custom-package, alias and setup-order behavior with `lib.evalModules` and a minimal option schema. It tests the module contract; it does not evaluate a complete Nixvim configuration.

## Documentation

Behavior changes go in `doc/straps-collab.txt` in the same change. Change `README.md` only when the change alters the pitch, the requirements, the install steps, the quick start, the headline features or a data disclosure; the README holds no full option reference, limits or edge cases. `.gitignore` excludes the generated `doc/tags`. To read the help from a local checkout, regenerate it after editing the help file:

```sh
nvim --clean --headless -c 'helptags doc' -c q
```

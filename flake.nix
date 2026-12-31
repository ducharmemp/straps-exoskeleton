{
  description = "straps-exoskeleton — collaborative org-mode notebooks for straps.nvim";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
  inputs.neovim-nightly-overlay.url = "github:nix-community/neovim-nightly-overlay";

  inputs.straps = { url = "github:ducharmemp/straps"; flake = false; };
  inputs.straps-org = { url = "github:ducharmemp/straps-org"; flake = false; };

  outputs = { self, nixpkgs, straps, straps-org, ... }@inputs:
    let
      systems = [ "x86_64-linux" "aarch64-linux" "x86_64-darwin" "aarch64-darwin" ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
      nightlyPackages = system: inputs.neovim-nightly-overlay.inputs.nixpkgs.legacyPackages.${system}.extend (_: _: {
        neovim-unwrapped = inputs.neovim-nightly-overlay.packages.${system}.default;
      });

      mkOrg = pkgs: pkgs.vimUtils.buildVimPlugin {
        pname = "straps-org";
        version = straps-org.shortRev or "dev";
        src = straps-org;
        nvimSkipModules = [ "straps-org.search_process" "straps-org.pandoc_filter" ];
      };

      mkPlugin = pkgs: pkgs.vimUtils.buildVimPlugin {
        pname = "straps-exoskeleton";
        version = self.shortRev or self.dirtyShortRev or "dev";
        src = self;
        dependencies = [ (mkOrg pkgs) ];
        meta = {
          description = "Collaborative org-mode notebooks for straps.nvim";
          license = nixpkgs.lib.licenses.mit;
        };
      };

      strapsFlake = (import "${straps}/flake.nix").outputs { self = straps // strapsFlake; inherit nixpkgs; };

      mkTrynix = pkgs: pkgs.wrapNeovimUnstable pkgs.neovim-unwrapped {
        plugins = [ strapsFlake.packages.${pkgs.stdenv.hostPlatform.system}.default (mkPlugin pkgs) ];
        waylandSupport = false;
        luaRcContent = ''require("straps").setup({}) require("straps_collab").setup({ assessment = { anthropic = { model = "session" }, openai = { model = "session" }, llamacpp = { model = "session" } } })'';
        wrapperArgs = [ "--prefix" "PATH" ":" (nixpkgs.lib.makeBinPath [ pkgs.curl pkgs.ripgrep ]) ];
      };
    in
    {
      packages = forAllSystems (pkgs: rec {
        straps-exoskeleton = mkPlugin pkgs;
        trynix = mkTrynix pkgs;
        default = straps-exoskeleton;
      });

      overlays.default = final: prev: {
        vimPlugins = prev.vimPlugins // { straps-exoskeleton = mkPlugin final; };
      };

      nixvimModules = let
        collab = { lib, config, pkgs, ... }:
          let cfg = config.plugins."straps-exoskeleton";
          in {
            options.plugins."straps-exoskeleton" = {
              enable = lib.mkEnableOption "straps-exoskeleton shared org notebooks";
              package = lib.mkOption {
                type = lib.types.package;
                default = mkPlugin pkgs;
                defaultText = lib.literalExpression ''inputs.straps-exoskeleton.packages.''${system}.default'';
                description = "The straps-exoskeleton plugin package.";
              };
            };
            config = lib.mkIf cfg.enable {
              extraPlugins = [ cfg.package ];
              extraConfigLua = lib.mkAfter ''
                require('straps_collab').register()
              '';
            };
          };
      in {
        "straps-exoskeleton" = collab;
        default = collab;
      };

      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          STRAPS_ROOT = "${straps}";
          STRAPS_ORG_ROOT = "${straps-org}";
          packages = [
            pkgs.neovim
            pkgs.luajitPackages.busted pkgs.luajitPackages.nlua
          ];
        };
      });

      checks = nixpkgs.lib.genAttrs systems (system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          mkTests = pkgs: pkgs.stdenvNoCC.mkDerivation {
            name = "straps-exoskeleton-tests";
            src = self;
            nativeBuildInputs = [ pkgs.neovim pkgs.luajitPackages.busted pkgs.luajitPackages.nlua ];
            dontBuild = true;
            doCheck = true;
            checkPhase = ''
              export STRAPS_ROOT=${straps} STRAPS_ORG_ROOT=${straps-org}
              export HOME=$TMPDIR
              export XDG_DATA_HOME=$TMPDIR/data XDG_STATE_HOME=$TMPDIR/state XDG_CACHE_HOME=$TMPDIR/cache
              export XDG_RUNTIME_DIR=$TMPDIR/run
              mkdir -m 700 $XDG_RUNTIME_DIR
              fail=0
              for t in tests/*_spec.lua; do
                echo "== $t"
                busted "$t" || fail=1
              done
              [ "$fail" = 0 ]
            '';
            installPhase = "touch $out";
          };
        in
        {
          nixvim-module = (import ./tests/nixvim-module.nix {
            inherit pkgs;
            modules = self.nixvimModules;
            package = mkPlugin pkgs;
          }).check;
          tests = mkTests pkgs;
        }
        // nixpkgs.lib.optionalAttrs (inputs.neovim-nightly-overlay.packages ? ${system}) {
          tests-nightly = mkTests (nightlyPackages system);
        });
    };
}

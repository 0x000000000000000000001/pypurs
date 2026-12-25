{
  description = "pypurs, an autonomous PureScript to typed Python 3.12+ compiler backend";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixpkgs-unstable";

    flake-compat = {
      url = "github:edolstra/flake-compat";
      flake = false;
    };

    purescript-overlay = {
      url = "github:thomashoneyman/purescript-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    mkSpagoDerivation = {
      url = "github:jeslie0/mkSpagoDerivation";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.ps-overlay.follows = "purescript-overlay";
    };

    pbo = {
      url = "github:0x000000000000000000001/purescript-backend-optimizer/6ee70da21267e3ee10446e71b7c971bab62278dd";
      flake = false;
    };

    mu = {
      url = "github:0x000000000000000000001/mu/478463ad9b3d5702130b385620ed957a28073a28";
      flake = false;
    };
  };

  outputs = { self, nixpkgs, pbo, mu, ... }@inputs:
    let
      supportedSystems = [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" ];
      forAllSystems = nixpkgs.lib.genAttrs supportedSystems;
      nixpkgsFor = forAllSystems (system:
        import nixpkgs {
          inherit system;
          overlays = builtins.attrValues self.overlays;
        });
    in
    {
      overlays = {
        purescript = inputs.purescript-overlay.overlays.default;
        spago = inputs.mkSpagoDerivation.overlays.default;
      };

      packages = forAllSystems (system:
        let
          pkgs = nixpkgsFor.${system};
          version = "1.1.0";

          pypurs = pkgs.mkSpagoDerivation {
            pname = "pypurs";
            inherit version;
            src = ./.;
            spagoYaml = ./spago.yaml;
            spagoLock = ./spago.lock;

            preBuild = ''
              substituteInPlace spago.yaml spago.lock \
                --replace-fail '../../purescript-backend-optimizer-pypurs' '${pbo}' \
                --replace-fail '../../mu-pypurs' '${mu}'
            '';

            nativeBuildInputs = [
              pkgs.purs-bin.purs-0_15_16
              pkgs.spago-unstable
              pkgs.esbuild
              pkgs.makeWrapper
            ];

            buildPhase = ''
              spago build -p pypurs
              ${pkgs.esbuild}/bin/esbuild output/Main/index.js \
                --bundle --platform=node --format=cjs --outfile=pypurs-backend.cjs
            '';

            installPhase = ''
              mkdir -p $out/libexec/pypurs $out/bin
              cp pypurs-backend.cjs $out/libexec/pypurs/pypurs-backend.cjs
              cat > $out/libexec/pypurs/pypurs.js <<'EOF'
              #!/usr/bin/env node
              const crypto = require('node:crypto');
              const fs = require('node:fs');
              const path = require('node:path');
              const bundlePath = path.join(__dirname, 'pypurs-backend.cjs');
              const backend = crypto
                .createHash('sha256')
                .update(fs.readFileSync(bundlePath))
                .digest('hex');
              require(bundlePath).mainWithToolchain({
                pypursVersion: '${version}',
                pboVersion: 'nix-' + backend,
                backend,
                nodeVersion: process.versions.node,
                v8Version: process.versions.v8,
                platform: process.platform,
                arch: process.arch,
              })();
              EOF
              makeWrapper ${pkgs.nodejs-slim}/bin/node $out/bin/pypurs \
                --add-flags "--stack-size=4096" \
                --add-flags "$out/libexec/pypurs/pypurs.js"
            '';

            meta = {
              description = "Autonomous PureScript compiler backend targeting typed Python 3.12+";
              homepage = "https://github.com/0x000000000000000000001/pypurs";
              mainProgram = "pypurs";
            };
          };
        in
        {
          inherit pypurs;
          default = pypurs;
        });

      apps = forAllSystems (system:
        let
          app = {
            type = "app";
            program = "${self.packages.${system}.default}/bin/pypurs";
            meta.description = "Autonomous PureScript compiler backend targeting typed Python 3.12+";
          };
        in
        {
          pypurs = app;
          default = app;
        });

      checks = forAllSystems (system:
        let
          pkgs = nixpkgsFor.${system};
        in
        {
          build = self.packages.${system}.default;

          smoke = pkgs.runCommand "pypurs-smoke" { } ''
            ${self.packages.${system}.default}/bin/pypurs --version > version.log
            grep -q 'pypurs 1.1.0' version.log
            ${self.packages.${system}.default}/bin/pypurs --help > help.log
            grep -q 'Usage:' help.log
            if ${self.packages.${system}.default}/bin/pypurs --from-corefn --output missing-corefn 2> err.log; then
              echo "expected nonzero exit for missing typed CoreFn input" >&2
              exit 1
            fi
            touch $out
          '';
        });

      devShells = forAllSystems (system:
        let
          pkgs = nixpkgsFor.${system};
        in
        {
          default = pkgs.mkShell {
            name = "pypurs";
            packages = [
              pkgs.purs-bin.purs-0_15_16
              pkgs.spago-unstable
              pkgs.purs-tidy
              pkgs.purescript-language-server
              pkgs.esbuild
              pkgs.nodejs
              pkgs.python312
              pkgs.python313
              pkgs.ruff
              pkgs.uv
              pkgs.shellcheck
              pkgs.nixpkgs-fmt
            ];
          };
        });

      formatter = forAllSystems (system: nixpkgsFor.${system}.nixpkgs-fmt);
    };
}

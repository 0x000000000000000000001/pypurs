# Nix guide

`pypurs` ships both `flake.nix` (flakes) and `shell.nix` (legacy `nix-shell` via `flake-compat`).

## Run directly with Nix

```bash
nix run github:0x000000000000000000001/pypurs/v1.0.0 -- --version
```

## Build from a local checkout

```bash
nix build .#default
./result/bin/pypurs --version
```

## Run flake checks

```bash
nix flake check
```

## Development shell

Enter a reproducible development environment containing `purs` `0.15.16`, `spago`, `purs-tidy`, `purescript-language-server`, `esbuild`, `node`, `python312`, `python313`, `ruff`, `uv`, `shellcheck`, and `nixpkgs-fmt`:

```bash
nix develop
```

For legacy Nix without flakes enabled:

```bash
nix-shell
```

## Supported systems

`flake.nix` targets `x86_64-linux`, `aarch64-linux`, and `aarch64-darwin`.

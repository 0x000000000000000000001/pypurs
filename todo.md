# Plan directeur `pypurs` : vers la livraison `v1.0.0`

**Description cible :**
> 🐍 Compile PureScript to typed Python 3.12+ for AI/ML, scientific computing, and backend apps. Super-optimized Python codegen, seamless C/C++/CUDA native extensions, from a single autonomous binary.

**Objectif :** amener `pypurs` à une livraison **`v1.0.0`** complète, fiable, rapide et documentée, au niveau d'aboutissement de `phpurs` (`v1.4.x`), `purjs` (`v1.0.x`), `gopurs` (`v1.6.x`) et `purust` (`v1.0.x`) : compilateur natif autonome (`mu` + TAST `purescript-backend-optimizer` + codegen Python 3.12+, compilé en binaire natif via `purust`), écosystème de bibliothèques `pypurs-*` (zéro dépendance PyPI sur le cœur, `Aff` sur `asyncio`), présence complète et chiffrée dans `polypurs/README.md`, CI/CD et chaîne de release durcies avec attestations Sigstore, documentation exhaustive, exemples concrets (dont AI/ML) et publication multi-canaux.

---

## Principes non négociables

- **Isolation stricte par worktree :** travailler exclusivement dans `htdocs/pypurs/pypurs`, les dépôts frères `htdocs/pypurs/pypurs-*` et des worktrees dédiés (`htdocs/purescript-backend-optimizer-pypurs`, `htdocs/mu-pypurs`, `htdocs/polypurs-pypurs`). Ne jamais modifier les checkouts principaux (`htdocs/purescript-backend-optimizer`, `htdocs/mu`, `htdocs/polypurs`) ni les worktrees d'autres backends.
- **Édition transverse propre :** si un besoin du backend Python le justifie (`mu`, `purescript-backend-optimizer`), intervenir proprement dans `mu-pypurs` / `purescript-backend-optimizer-pypurs` avec tests dédiés, puis consolider en amont plutôt que contourner dans `pypurs`.
- **IR typé complet et zéro overfitting :** exploiter intégralement le typage TAST (`mu` + PBO) pour générer du Python 3.12+ monomorphique, uncurried et rapide. Chaque optimisation motivée par `polypurs` doit être une passe générale préservant la sémantique, jamais un pattern-match calibré sur un benchmark.
- **Empirisme et validation multi-types :** profiler avant d'optimiser (`dis` bytecode CPython, `cProfile`, `py-spy`, `scalene`, `tracemalloc`, logs JIT PyPy), comparer systématiquement aux baselines officielles de `polypurs/README.md`, et tester chaque passe sur tous les types (`Int`, `Number`, `String`, `Char`, `Boolean`, `Record`, ADT, `newtype`) et cas limites (`Int` 32 bits signé, IEEE-754 `NaN`/`-0.0`/`±Inf`, division flottante par zéro sans `ZeroDivisionError`, `bool` sous-classe de `int` en Python, UTF-16 code units vs code points Unicode hors BMP, aliasing et chemins de repli).
- **Zéro dépendance PyPI sur le socle :** les applications PureScript pures (y compris `Effect.Aff` sur `asyncio`, `UUID` sur `uuid`, JSON sur `json`, BigInt sur `int` natif) tournent avec la seule bibliothèque standard Python 3.12+. Les dépendances externes (`numpy`, `torch`, `polars`, `httpx`, `fastapi`, etc.) restent gérées normalement dans le `pyproject.toml` / virtualenv (`uv` ou `pip`) du projet utilisateur.
- **Parité multi-hôtes octet-pour-octet :** l'hôte JS (`bin/pypurs.js`) et l'hôte natif autonome Rust (`bin/pypurs-native`, compilé par `purust`, et optionnellement Go via `gopurs`) doivent produire exactement les mêmes fichiers `.py`, bundles et diagnostics JSON octet-pour-octet.
- **Pureté, budgets centralisés et dette zéro :** toutes les passes TAST et `PyAst` sont pures (zéro mutation, zéro I/O) ; tous les seuils et garde-fous numériques sont centralisés dans `Pypurs.Budget` ; architecture 10 couches vérifiée automatiquement en CI (`0` erreur, `0` warning).
- **Visibilité et qualité avant ouverture :** garder le dépôt et les dépôts `pypurs-*` privés jusqu'à validation complète du jalon `v1.0.0` (binaire natif autonome, suite `tests/passing/` verte, suites `pypurs-*` vertes, campagne `polypurs` complète + `b8x`, CI verte, docs et SVGs synchronisés), puis basculer en public et publier `v1.0.0`.

---

## Phase 0 : Fondation, environnement Python 3.12+, worktrees et socle d'architecture

### 0.1 Outillage Python local et worktrees dédiés
- [x] Installer et vérifier la chaîne Python locale (le système macOS ne fournit que `python3 3.9.6` par défaut) :
  - `python3.12` et `python3.13` (via `uv python install 3.12 3.13` ou Homebrew/Nix) ;
  - `uv`, `ruff`, `mypy` / `pyright`, `pytest` ;
  - optionnel : `pypy3` (pour mesures comparatives JIT et validation de portabilité du code généré).
- [x] Créer les worktrees dédiés (branches `edge-pypurs`) sans toucher aux checkouts principaux :
  - `htdocs/purescript-backend-optimizer-pypurs`
  - `htdocs/mu-pypurs`
  - `htdocs/polypurs-pypurs`
- [x] Vérifier l'organisation locale du répertoire parent `htdocs/pypurs/` (miroir exact de `phpurs/`, `gopurs/` et `purust/`) :
  ```text
  htdocs/pypurs/
    pypurs/              # compilateur, outils, tests, docs
    pypurs-prelude/      # ports FFI Python (upstream PureScript + origin GitHub)
    pypurs-effect/
    ...
  ```

### 0.2 Squelette du dépôt `pypurs` (parité `phpurs` / `purjs`)
- [x] Initialiser les fichiers racine : `package.json`, `spago.yaml`, `spago.lock`, `Cargo.toml` (pour `build:native` via `purust`), `pyproject.toml` (configuration `ruff` / `mypy` / `pytest` pour les scripts et fixtures Python du dépôt), `.gitignore`, `.gitattributes`, `.editorconfig`, `.prettierrc.json`, `.tidyrc.json`.
- [x] Ajouter les fichiers de gouvernance et licences : `LICENSE` (MIT), `NOTICE`, `THIRD_PARTY_NOTICES.md` (crédits `mu`, Arista PBO, `purust`, `gopurs`, `phpurs`, `purjs`, `purescript-python`), `SECURITY.md`, `CODE_OF_CONDUCT.md`, `CONTRIBUTING.md`, `CHANGELOG.md`.
- [x] Créer `tools/check/toolchain.json` (épinglage exact de `pbo` et `mu`) et `bootstrap-sources.json` (épinglage de `pbo`, `mu`, `purust`, `gopurs`, `polypurs`, et de la section `libraries` recensant tous les `pypurs-*`).
- [x] Rédiger les premiers ADR dans `docs/decisions/` pour figer les choix structurants avant d'écrire le codegen :
  - `ADR-0001-passes-are-pure.md` (pureté des passes TAST / `PyAst`) ;
  - `ADR-0002-python312-runtime-abi.md` (ABI versionnée, `__slots__`, `Int32`, `Number` IEEE-754, `String` UTF-16/BMP, `Nullable` vs `Nothing`, `Effect`, `asyncio` `Aff`) ;
  - `ADR-0003-idiomatic-python-ffi.md` (contrat FFI `.py` idiomatique sans boilerplate, `async def` -> `EffectFnAff`, buffer protocol `bytes`/`bytearray`/`memoryview`, échappement des mots-clés) ;
  - `ADR-0004-budgets-are-safety-valves.md` (`Pypurs.Budget`) ;
  - `ADR-0005-cache-key-and-early-cutoff.md` (cache binaire incrémental v2 + `--watch`).

### 0.3 Architecture 10 couches (`src/`)
- [x] Mettre en place l'architecture modulaire 10 couches calquée sur `phpurs` / `purjs`, contrôlée dès le début par `npm run check:conventions` (`0` erreur, `0` warning) :
  1. **CLI & Orchestration :** `Main`, `Main.{Options,Init,Inputs,Selection,Prepare,Generate,GenerateNative,Watch,Outputs}` (+ `Main.js`, `Main.rs`, et optionnel `Main.go`).
  2. **Core Leaves :** `Pypurs.Budget`, `Pypurs.Hash`, `Pypurs.RuntimeNames`.
  3. **Python AST :** `Pypurs.PyAst`, `Pypurs.PyAst.*` (nœuds AST Python 3.12+ typés, analyse CFG/liveness/boucles, variables libres mémoïsées, métriques AST, échappement complet des `keyword.kwlist` / `softkwlist` / dunders / builtins ombragés).
  4. **Frontend :** `Pypurs.Frontend.*` (`mu` embarqué : `Compile`, `MuBridge`, `MuHost`, `MuHost.{Dag,Fs,Pack,Perf}`, `Path`, `SpagoSources`, `SpagoLock`, `SpagoYaml`).
  5. **Foreign Function Interface :** `Pypurs.Foreign`, `Pypurs.Foreign.*` (localisation des `.py` adjacents aux `.purs`, analyse AST/lexicale des déclarations Python `def` / `async def` / constantes / décorateur `@pypurs_export("name")`, conversions automatiques `dict` <-> record / `Effect` / `EffectFnAff` / `EffectFnN` / `FnN` / `bytes`/`memoryview`, support mode legacy si besoin, contrats SHA-256 vérifiés `NativeCallbacks` et `Traversals`).
  6. **TAST Passes :** `Pypurs.TastPass.*` (protocole commun `Protocol`, helpers `Common.{Names,NeutralExpr,ScalarWorker,Scope,ScopeWalk}`, `Simplify`, `StaticSpec`, `GenericDeforest`, `LetRecLift`, `CountedEndoFusion`, `ThunkFusion`).
  7. **Code Generation :** `Pypurs.CodeGen`, `Pypurs.CodeGen.*` (`Pipeline`, `Bindings`, `Tco`, `TcoHelpers`, `Effects`, `Expr.*`, `Intrinsics.*`, `Loops.*`, `ScalarRecord`).
  8. **Python AST Passes :** `Pypurs.PyPass.*` (`Pipeline` + passes ciblées CPython 3.12+ / PEP 659 / PyPy).
  9. **Printer & Runtime :** `Pypurs.Printer`, `Pypurs.Printer.*` (`Call`, `Decl`, `DeclExact`, `Curry`, `Partial`, `TypeHints` PEP 695, `File`, `EntryPoint`, `Bundle`, `Runtime`, `RuntimeBoundary`, `RuntimeFfi`).
  10. **Build, Cache & Parallel :** `Pypurs.Build.*` (`Cache`, `CacheKey`, `ModuleCache`, `ModuleState`, `NativeCache*`, `CacheBin`, `CacheWire*`, `StubCache`, `FfiDiagnostics`, `PyProjectDiagnostics`, `FileEmission`, `OutputManifest`, `Profile`, `PurmetaProfile`, `PurmetaBudget`, `RewriteLimit`, `Parallel`, `Watch`).

**Critère de sortie Phase 0 :** `spago build` compile le squelette, `npm run check:conventions`, `npm run check:toolchain` et `npm run format:check` passent à `0` erreur / `0` warning, Python 3.12+ et `ruff` sont opérationnels localement.

---

## Phase 1 : MVP compilateur bout-en-bout (`mu` + PBO + codegen Python 3.12+ + binaire natif)

### 1.1 Sémantique Python 3.12+ et runtime partagé (`runtime.py`)
- [x] Concevoir et implémenter le runtime partagé minimal (`output/runtime.py` en mode modulaire, intégré en tête dans `--bundle` / `--bundle-only`), sans aucune dépendance PyPI :
  - **Initialisation paresseuse anti-cycles** pour les valeurs top-level et imports croisés entre modules Python (évite `ImportError: cannot import name ... from partially initialized module`).
  - **Arithmétique `Int` 32 bits signé exacte :** `_i32(x)`, `int_div(a, b)` (division euclidienne PureScript avec `b == 0 -> 0`), `int_mod(a, b)` (`b == 0 -> 0`), décalages/opérations bit-à-bit 32 bits (`shl`, `shr`, `zshr`, `complement`, `and`, `or`, `xor`).
  - **Arithmétique `Number` IEEE-754 exacte :** `num_div(a, b)` gérant `0.0` sans `ZeroDivisionError` (`+inf`, `-inf`, `nan` avec conservation du signe de `-0.0` via `math.copysign`), égalité/ordre respectant `NaN`.
  - **Sentinelles typées sans collision :** `UNIT` (`Unit`), sentinelle interne pour les constructeurs nullaires/enums distincte de `None` (réservé à `Data.Nullable`), et gardes explicites contre le piège `isinstance(True, int) == True` de Python.
  - **Représentation ADT et Records :**
    - `newtype` effacé à la compilation ;
    - ADTs générés en classes légères avec `__slots__` (zéro `__dict__` par instance, accès slot spécialisé PEP 659 `LOAD_ATTR_SLOT`, discrimination ultra-rapide par `type(x) is Ctor` ou tag entier) ;
    - Constructeurs 0-arité en singletons globaux immuables (zéro allocation à l'usage) ;
    - Records exposés en `dict[str, Any]` aux frontières (copie propre sur mise à jour `{**r, "k": v}` ou construction littérale directe sur records fermés).
  - **Bridge `Effect` et `asyncio` (`Aff` / `EffectFnAff`) :**
    - Helpers `pypurs_aff(coro_or_fn)`, `pypurs_aff_sync(fn)`, `pypurs_aff_callback(fn)`, pont `asyncio.Task` + `asyncio.CancelledError`, garantie *one-winner*, conversion récursive `dict` <-> record.
    - Exécuteur d'entrée (`main.py` / `main.bundle.py`) : exécution synchrone directe si `main :: Effect Unit` pur, ou boucle `asyncio.run(...)` automatique / à la demande si des tâches `Aff` sont planifiées.

### 1.2 Codegen Python socle (`BackendModule` -> `PyAst` -> `.py`)
- [x] Implémenter la traduction complète `BackendModule` -> `PyAst` -> Python 3.12+ propre et lisible :
  - Gestion de l'indentation Python structurée (statements vs expressions : élimination des limites de `lambda` mono-expression en abaissant proprement en `def` locaux nommés et blocs de statements).
  - Prévention systématique du *late binding* des closures Python dans les boucles (`while`/`for`).
  - Fonctions uncurried exactes (`_u`) + wrappers curriés automatiques aux frontières et applications partielles.
  - **TCO complet dès le MVP** (self-recursion et mutual recursion -> boucles `while True:` avec variables locales `LOAD_FAST`), indispensable en Python à cause de `sys.getrecursionlimit() == 1000`.
  - `ST.for` / `Effect.forE` / `ST.foreach` / `Effect.foreachE` abaissés directement en boucles `for` / `range` natives.
  - Annotations de type Python 3.12+ (PEP 695 `def f[T](...)`) propres et valides sous `py_compile`, `ruff check`, `mypy`/`pyright`.
  - Modes de sortie :
    - **Modulaire (par défaut)** : `output/<Module>/__init__.py` (ou paquet interne propre), `output/runtime.py`, `output/<Main>/main.py` exécutable directement via `python3 output/Main/main.py` ;
    - **Bundle autonome (`--bundle` / `--bundle-only`)** : `output/<Main>/main.bundle.py` fichier unique auto-porteur (runtime + fermeture transitive + FFI isolé par module sans collision de noms) exécutable directement via `python3 output/Main/main.bundle.py`.

### 1.3 Contrat FFI Python idiomatique (`src/Foo.py` à côté de `src/Foo.purs`)
- [x] Implémenter le scanner et bridge FFI Python dans `Pypurs.Foreign.*` :
  - Détection automatique des fichiers `.py` adjacents aux `.purs` (et support `--ffi <dir>`).
  - Support complet du style **idiomatique** (aligné sur le `README.md` existant et `phpurs/docs/ffi-idiomatic.md`) :
    - Constantes (`ANSWER: int = 42`) ;
    - Fonctions pures (`def greet(name: str) -> str:`) : appel direct uncurried + currying auto ;
    - Fonctions polymorphes PEP 695 (`def firstOr[T](fallback: T, xs: list[T]) -> T:`) ;
    - `Effect` synchrone (`def logLine(msg: str) -> None:`) : encapsulé paresseusement, `None` mappé vers `Unit` ;
    - `FnN` / `EffectFnN` uncurried : appel direct N arguments ;
    - `EffectFnAff` (`async def fetchBodyImpl(url: str) -> ...:`) : lancé comme `asyncio.Task`, exceptions -> rejet `Aff`, annulation `Aff` -> `asyncio.CancelledError`, `dict` -> record récursif ;
    - Callbacks typés (`a -> Effect b` / `Effect a`) adaptés automatiquement ;
    - Buffers binaires (`ArrayBuffer`, `Uint8Array`) mappés sur `bytes` / `bytearray` / `memoryview` (zéro-copie PEP 3118 pour NumPy/PyTorch/Polars/C extensions) ;
    - Échappement des mots-clés réservés Python + décorateur `@pypurs_export("from")` pour exporter tout identifiant PureScript ;
    - Imports standards (`import math`, `import httpx`, `import torch`, imports relatifs) et helpers privés dans le `.py` sans fuite ni pollution globale (compatibilité totale avec `ruff`, `mypy`, `pyright`, `pytest` directement sur le `.py`).
  - Diagnostics FFI à la compilation (`MissingPyFfiModule`, `MissingPyFfiExport`, arité incohérente, avertissement par défaut et erreur sous `--strict`) et diagnostics `pyproject.toml` / imports tiers optionnels (`PyProjectDiagnostics`).

### 1.4 CLI complète, cache incrémental et double hôte (JS + Natif Rust)
- [x] Implémenter la CLI complète (parité `phpurs` / `purjs`) :
  - `pypurs init [dir] [--force]` (projet starter zéro-dépendance exécutable immédiatement via `pypurs --main Main && python3 output/Main/main.py`) ;
  - `--main`, `--output`, `--ffi`, `--dev`, `--release`, `--bundle`, `--bundle-only`, `--spago`, `--spago-test`, `--spago-package`, `--sources`, `--from-corefn`, `--emit-tcorefn`, `--watch`, `--force`, `--strict`, `--censor-codes`, `--json-errors` (diagnostics compatibles `purs ide` / LSP), `--rewrite-limit`, `--no-cache`, `--profile-build`, `--verbose`, `-q`/`--quiet`, `-v`/`-V`/`--version`, `-h`/`--help`, `PYPURS_JOBS`.
- [x] Porter le système de cache modulaire v2 (`output/.pypurs-cache/`, empreinte de dépendances, early-cutoff, persistance binaire, `--watch` en RAM sans démon, manifeste de propriété `OutputManifest` avec écritures conditionnelles préservant les fichiers utilisateur).
- [x] Construire l'hôte JS (`npm run build` -> `bin/pypurs.js` via `esbuild`).
- [x] Construire l'hôte natif autonome Rust (`npm run build:native` -> `bin/pypurs-native` via `purust`, + optionnel `tools/build/build-native-go.sh` via `gopurs`).
- [x] Mettre en place le wrapper `bin/pypurs` (préfère `bin/pypurs-native`, repli `bin/pypurs.js`, forçable via `PYPURS_JS=1`).
- [x] Vérifier dès le MVP la **parité stricte octet-pour-octet** entre `bin/pypurs.js` et `bin/pypurs-native` (`tools/check/check-output-identity.mjs`) sur les exemples modulaire, `--bundle` et `--dev`.

**Critère de sortie Phase 1 :** `pypurs init hello`, compilation modulaire + `--bundle-only` + `--dev` via `bin/pypurs.js` et `bin/pypurs-native` (sorties strictement identiques octet-pour-octet), validation `python3 -m py_compile` et exécution propre sous Python 3.12 et 3.13.

---

## Phase 2 : Bibliothèques `pypurs-*` (architecture `upstream` / `origin` et portage par vagues)

> **Stratégie git (création GitHub différée) :** chaque dépôt `htdocs/pypurs/pypurs-<name>` est initialisé localement depuis le dépôt officiel du PureScript Registry (package set `77.10.1`) avec deux remotes systématiques :
> - `upstream` : URL HTTPS canonique du dépôt PureScript original (suivi propre des mises à jour upstream, historique préservé) ;
> - `origin` : `git@github.com:0x000000000000000000001/pypurs-<name>.git` (prêt à pousser dès que les dépôts GitHub seront créés par le mainteneur).
>
> **Règle d'or :** conserver 100 % des fichiers `.purs` et `.js` upstream sans casser les signatures publiques ; ajouter uniquement les `.py` FFI idiomatiques adjacents, des tests Python directs (`test/ffi.py`), le workflow `.github/workflows/ci.yml`, et un README court décrivant le port Python.

### 2.1 Outillage d'automatisation des dépôts `pypurs-*` (`tools/libs/`)
- [x] Créer le manifeste des sources upstream `tools/libs/libraries-manifest.json` (nom, dépôt `upstream`, tag exact du package set `77.10.1`, branche par défaut `main`/`master`, tier, marqueur de fin de test éventuel).
- [x] Créer `tools/libs/init-pypurs-libs.mjs` :
  - clone chaque paquet depuis `upstream` au tag épinglé (ou vérifie s'il existe déjà) ;
  - configure `upstream` + `origin` (`git@github.com:0x000000000000000000001/pypurs-<name>.git`) ;
  - génère le squelette `.github/workflows/ci.yml` standard (matrice Python 3.12 / 3.13, `ruff check`, `py_compile`, `pytest` sur `test/ffi.py`, `spago fetch` + `pypurs --spago-test --main Test.Main --bundle`, exécution modulaire & bundle) ;
  - réécrit localement les dépendances entre `pypurs-*` en mode dev local via `tools/test/spago-helper.mjs`.
- [x] Créer `tools/libs/verify-remotes.mjs` : vérifie que chaque `htdocs/pypurs/pypurs-*` a bien `upstream` et `origin` conformes, zéro fichier non suivi, et des commits propres.
- [x] Créer `tools/libs/format-packages.mjs` : exécute `ruff format` / `ruff check` et `py_compile` sur tous les `.py` des `pypurs-*` (`npm run format:packages` et `npm run format:packages:check`).
- [x] Créer `tools/libs/fetch-pypurs-libs.mjs` (miroir de `fetch-phpurs-libs.mjs` pour la CI une fois les repos poussés) et `tools/libs/push-all.mjs` (`--dry-run` par défaut) + `tools/libs/update-bootstrap-revs.mjs` (synchronise les SHA dans `bootstrap-sources.json` et `docs/libraries.md`).

### 2.2 Tier 1 : Socle minimal (MVP, `tests/passing/` et compilation de base)
- [x] Porter, tester (`Test.Main` modulaire + bundle + `test/ffi.py`) et valider les 14 paquets fondamentaux :

| Paquet | `upstream` (PureScript Registry `77.10.1`) | `origin` cible | Notes d'implémentation Python (zéro PyPI) |
| --- | --- | --- | --- |
| `pypurs-prelude` | `purescript/purescript-prelude` | `0x000000000000000000001/pypurs-prelude` | `Int32` exact, `Number` IEEE-754, `String`/`Char`, `Show`/`Eq`/`Ord`/`Semiring`/`Ring`/`EuclideanRing` |
| `pypurs-effect` | `purescript/purescript-effect` | `0x000000000000000000001/pypurs-effect` | `pureE`, `bindE`, `untilE`, `whileE`, `forE`, `foreachE` (boucles Python natives) |
| `pypurs-console` | `purescript/purescript-console` | `0x000000000000000000001/pypurs-console` | `sys.stdout` / `sys.stderr`, flush propre, `time`/`timeEnd` via `time.perf_counter_ns` |
| `pypurs-unsafe-coerce` | `purescript/purescript-unsafe-coerce` | `0x000000000000000000001/pypurs-unsafe-coerce` | Identité zéro-coût (inline en codegen) |
| `pypurs-partial` | `purescript/purescript-partial` | `0x000000000000000000001/pypurs-partial` | `crashWith` -> `RuntimeError` |
| `pypurs-functions` | `purescript/purescript-functions` | `0x000000000000000000001/pypurs-functions` | `mkFn0..10`, `runFn0..10` (inline en codegen) |
| `pypurs-refs` | `purescript/purescript-refs` | `0x000000000000000000001/pypurs-refs` | Boîte mutable `__slots__ = ("value",)` (pas de `dict`!) |
| `pypurs-st` | `purescript/purescript-st` | `0x000000000000000000001/pypurs-st` | `STRef` (`__slots__`), `run`, `for`, `foreach`, `while` |
| `pypurs-exceptions` | `purescript/purescript-exceptions` | `0x000000000000000000001/pypurs-exceptions` | `error`, `message`, `name`, `stack`, `throwException`, `catchException` |
| `pypurs-assert` | `purescript/purescript-assert` | `0x000000000000000000001/pypurs-assert` | `assertImpl`, `checkThrows` |
| `pypurs-arrays` | `purescript/purescript-arrays` | `0x000000000000000000001/pypurs-arrays` | `list` immuable + `Data.Array.ST` in-place + `sortByImpl` (`functools.cmp_to_key` ou merge sort stable) + contrat SHA-256 |
| `pypurs-foldable-traversable` | `purescript/purescript-foldable-traversable` | `0x000000000000000000001/pypurs-foldable-traversable` | `foldrArray`, `foldlArray`, `traverseArrayImpl` + contrat SHA-256 |
| `pypurs-unfoldable` | `purescript/purescript-unfoldable` | `0x000000000000000000001/pypurs-unfoldable` | `unfoldrArrayImpl`, `unfoldr1ArrayImpl` |
| `pypurs-strings` | `purescript/purescript-strings` | `0x000000000000000000001/pypurs-strings` | `CodeUnits` (fast-path BMP + exact UTF-16 hors BMP), `CodePoints` (natif Python `str`!), `Common`, `Regex` (`re` avec flags `g`/`i`/`m`/`s`/`u` adaptés) |

### 2.3 Tier 2 : Types, numérique, collections, JSON core et suite `polypurs` (151/151)
- [x] Porter, tester et valider les 15 paquets requis par le langage courant et les 151 benchmarks `polypurs` :

| Paquet | `upstream` | `origin` cible | Notes d'implémentation Python (zéro PyPI) |
| --- | --- | --- | --- |
| `pypurs-integers` | `purescript/purescript-integers` | `0x000000000000000000001/pypurs-integers` | `fromNumberImpl`, `fromStringAsImpl`, `toStringAs`, `Data.Int.Bits` (32 bits strict) |
| `pypurs-numbers` | `purescript/purescript-numbers` | `0x000000000000000000001/pypurs-numbers` | `math` stdlib, `isNaN`, `isFinite`, `fromStringImpl`, `format` (précision JS/IEEE-754) |
| `pypurs-math` | `purescript/purescript-math` | `0x000000000000000000001/pypurs-math` | Compat legacy `Math` via `math` stdlib |
| `pypurs-enums` | `purescript/purescript-enums` | `0x000000000000000000001/pypurs-enums` | `toCharCode` / `fromCharCode` (`ord`/`chr`) |
| `pypurs-lazy` | `purescript/purescript-lazy` | `0x000000000000000000001/pypurs-lazy` | `defer` / `force` mémoïsé (`__slots__`) |
| `pypurs-nullable` | `purescript-contrib/purescript-nullable` | `0x000000000000000000001/pypurs-nullable` | `null` = `None`, `notNull`, `nullable` (sans collision avec `Nothing`) |
| `pypurs-record` | `purescript/purescript-record` | `0x000000000000000000001/pypurs-record` | `Record.Unsafe`, `Record.Unsafe.Union`, `Record.Builder` (`copy`/`dict`) |
| `pypurs-foreign` | `purescript/purescript-foreign` | `0x000000000000000000001/pypurs-foreign` | `typeOf`, `isNull`, `isUndefined`, `isArray`, `readInt`/`readNumber`/`readBoolean` (garde stricte `type(x) is bool` vs `int`!) |
| `pypurs-foreign-object` | `purescript/purescript-foreign-object` | `0x000000000000000000001/pypurs-foreign-object` | `dict` + `Foreign.Object.ST` in-place |
| `pypurs-ordered-collections` | `purescript/purescript-ordered-collections` | `0x000000000000000000001/pypurs-ordered-collections` | `Data.Map` / `Data.Set` (pure + éventuels helpers FFI/tests) |
| `pypurs-catenable-lists` | `purescript/purescript-catenable-lists` | `0x000000000000000000001/pypurs-catenable-lists` | Validation suite upstream complète |
| `pypurs-free` | `purescript/purescript-free` | `0x000000000000000000001/pypurs-free` | Validation suite upstream + TCO profond |
| `pypurs-random` | `purescript/purescript-random` | `0x000000000000000000001/pypurs-random` | `random.random()` stdlib |
| `pypurs-strings-extra` | `purescript-contrib/purescript-strings-extra` | `0x000000000000000000001/pypurs-strings-extra` | Validation suite upstream complète |
| `pypurs-argonaut-core` | `purescript-contrib/purescript-argonaut-core` | `0x000000000000000000001/pypurs-argonaut-core` | `json.loads` / `json.dumps` (attention `bool` vs `int`, `NaN`/`Inf` refusés, `caseJson` rapide) + `pypurs-argonaut-codecs` si tests dédiés |

### 2.4 Tier 3 : Async (`asyncio`), temps, tests, BigInt, JSON haut niveau et effets extensibles
- [x] Porter, tester et valider les 16 paquets d'écosystème applicatif :

| Paquet | `upstream` | `origin` cible | Notes d'implémentation Python (zéro PyPI) |
| --- | --- | --- | --- |
| `pypurs-datetime` | `purescript/purescript-datetime` | `0x000000000000000000001/pypurs-datetime` | `datetime` / `calendar` stdlib |
| `pypurs-now` | `purescript/purescript-now` | `0x000000000000000000001/pypurs-now` | `time.time()` / `datetime.now(timezone.utc)` |
| `pypurs-aff` | `purescript-contrib/purescript-aff` | `0x000000000000000000001/pypurs-aff` | Scheduler natif sur `asyncio` (zéro PyPI), `bracket`, `forkAff`, `killFiber`, `parApply`, `supervise`, marqueur `ALL TESTS FINISHED` vérifié en CI |
| `pypurs-avar` | `purescript-contrib/purescript-avar` | `0x000000000000000000001/pypurs-avar` | `Effect.AVar` + `Effect.Aff.AVar` sur `asyncio` |
| `pypurs-js-promise` | `purescript-contrib/purescript-js-promise` | `0x000000000000000000001/pypurs-js-promise` | Pont natif vers `asyncio.Future` / `Awaitable` |
| `pypurs-js-promise-aff` | `purescript-contrib/purescript-js-promise-aff` | `0x000000000000000000001/pypurs-js-promise-aff` | Interop `toAff` / `fromAff` avec `asyncio` |
| `pypurs-js-date` | `purescript-contrib/purescript-js-date` | `0x000000000000000000001/pypurs-js-date` | `datetime` / ISO-8601 / timestamps ms |
| `pypurs-js-bigints` | `purescript-contrib/purescript-js-bigints` | `0x000000000000000000001/pypurs-js-bigints` | `int` Python natif (précision arbitraire native !) |
| `pypurs-js-uri` | `purescript-contrib/purescript-js-uri` | `0x000000000000000000001/pypurs-js-uri` | `urllib.parse.quote` / `unquote` conforme RFC/ECMA |
| `pypurs-uuid` | `purescript-web/purescript-uuid` (ou upstream Registry `77.10.1`) | `0x000000000000000000001/pypurs-uuid` | `uuid.uuid4()` stdlib (zéro PyPI) |
| `pypurs-quickcheck` | `purescript/purescript-quickcheck` | `0x000000000000000000001/pypurs-quickcheck` | Tests property-based complets |
| `pypurs-spec` | `purescript-spec/purescript-spec` | `0x000000000000000000001/pypurs-spec` | Runner de tests `Spec` complet (+ `pypurs-spec-discovery` / `pypurs-spec-node` si requis) |
| `pypurs-variant` | `natefaubion/purescript-variant` | `0x000000000000000000001/pypurs-variant` | Sommes extensibles |
| `pypurs-run` | `natefaubion/purescript-run` | `0x000000000000000000001/pypurs-run` | Effets extensibles |
| `pypurs-simple-json` | `justinwoo/purescript-simple-json` | `0x000000000000000000001/pypurs-simple-json` | JSON typé sur `json` stdlib |
| `pypurs-yoga-json` | `rowtype-yoga/purescript-yoga-json` | `0x000000000000000000001/pypurs-yoga-json` | JSON typé sur `json` stdlib |

### 2.5 Tier 4 : Buffers binaires, système, réseau, `Extended` et applications réelles (`b8x`)
- [x] Porter, tester et valider les 11 paquets système / Node-compat (miroir de `phpurs-node-*` et `purust-node-*`) :

| Paquet | `upstream` | `origin` cible | Notes d'implémentation Python (zéro PyPI) |
| --- | --- | --- | --- |
| `pypurs-arraybuffer-types` | `purescript-contrib/purescript-arraybuffer-types` | `0x000000000000000000001/pypurs-arraybuffer-types` | `bytes` / `bytearray` / `memoryview` |
| `pypurs-node-buffer` | `purescript-node/purescript-node-buffer` | `0x000000000000000000001/pypurs-node-buffer` | `bytearray` + `struct` + encodages UTF-8/Hex/Base64/Latin1 |
| `pypurs-node-path` | `purescript-node/purescript-node-path` | `0x000000000000000000001/pypurs-node-path` | `os.path` / `posixpath` |
| `pypurs-node-process` | `purescript-node/purescript-node-process` | `0x000000000000000000001/pypurs-node-process` | `sys.argv`, `os.environ`, `os.getcwd`, `sys.exit`, `stdin`/`stdout`/`stderr`, `signal` |
| `pypurs-node-event-emitter` | `purescript-node/purescript-node-event-emitter` | `0x000000000000000000001/pypurs-node-event-emitter` | Émetteur léger avec ordre FIFO et `once` |
| `pypurs-node-streams` | `purescript-node/purescript-node-streams` | `0x000000000000000000001/pypurs-node-streams` | Flux lisibles/inscriptibles (interop `io` + `asyncio`) |
| `pypurs-node-fs` | `purescript-node/purescript-node-fs` | `0x000000000000000000001/pypurs-node-fs` | `Sync` + `Async` (`asyncio.to_thread` / non-bloquant), `stat`, `readdir`, `mkdtemp` |
| `pypurs-node-net` | `purescript-node/purescript-node-net` | `0x000000000000000000001/pypurs-node-net` | TCP / Unix domain sockets via `asyncio.start_server` / `open_connection` |
| `pypurs-node-http` | `purescript-node/purescript-node-http` | `0x000000000000000000001/pypurs-node-http` | Client + serveur HTTP/1.1 stdlib / `asyncio` (utilisé par `examples/task-list-api`) |
| `pypurs-node-os` | `purescript-node/purescript-node-os` | `0x000000000000000000001/pypurs-node-os` | `os`, `platform`, `tempfile`, `os.cpu_count()` |
| `pypurs-node-child-process` | `purescript-node/purescript-node-child-process` | `0x000000000000000000001/pypurs-node-child-process` | `subprocess` / `asyncio.create_subprocess_exec` |

- [x] Vérifier également `pypurs-exists` (si requis par des dépendances tierces) et documenter explicitement les paquets **100 % pure PureScript** du Registry qui fonctionnent sans aucun portage (`maybe`, `either`, `tuples`, `lists`, `transformers`, `control`, `bifunctors`, `parsing`, `profunctor`, etc.).

**Critère de sortie Phase 2 :** les 56 dépôts locaux `htdocs/pypurs/pypurs-*` ont leurs remotes `upstream` et `origin` validés (`verify-remotes.mjs`), passent `ruff check` + `py_compile`, et leurs suites `Test.Main` + `test/ffi.py` passent à 100 % en modulaire et `--bundle-only` via `npm run test:libraries -- --all`.

---

## Phase 3 : Correctness totale (corpus officiel `tests/passing/`, goldens, codegen et applications réelles)

> **Priorité d'ordonnancement :** brancher `tests/passing/` (307+ fixtures) et les suites `pypurs-*` **avant** d'empiler les passes d'optimisation Python fines, afin de disposer d'un filet de sécurité complet contre toute régression sémantique.

### 3.1 Corpus officiel PureScript (`tests/passing/`)
- [x] Porter le runner `tools/test/run-passing.mjs` et le manifeste `tools/test/passing-fixtures.mjs` (zéro `purs`, dépendances résolues sur les `pypurs-*` locaux + paquets purs du Registry).
- [x] Passer **100 % des fixtures actives** de `tests/passing/` (`0` échec, exclusions explicitement justifiées dans le manifeste) dans les 3 configurations :
  - Release modulaire (CPython 3.12 et 3.13) ;
  - Release `--bundle-only` (CPython 3.12 et 3.13) ;
  - `--dev` modulaire (CPython 3.12 et 3.13).
- [x] Documenter le périmètre runtime **PyPy** (cible officielle `v1.0.0` = CPython 3.12 et 3.13 ; statut PyPy consigné dans `docs/limitations.md` et évaluation complète reportée en Phase 9 `v1.1+`).

### 3.2 Corpus Golden et suites Codegen / FFI / CLI
- [x] Créer le corpus Golden (`tests/golden/run.mjs`) avec snapshots `.py` octet-pour-octet (vérifiant stabilité du code généré, annotations PEP 695, `__slots__`, TCO, FFI idiomatique, bundle).
- [x] Créer la suite `tests/codegen/` structurée par couche (`tests/codegen/{tast,codegen,pypass,printer,cli,ffi}/*.mjs`) couvrant :
  - CLI complète (`init`, `--dev`, `--release`, `--bundle`, `--bundle-only`, `--watch`, `--from-corefn`, `--strict`, `--json-errors`, `--profile-build`, cache v2, invalidation partielle, manifeste de propriété) ;
  - FFI idiomatique (`def`, `async def`, constantes, callbacks `Effect`, `EffectFnN`, `EffectFnAff` + annulation `asyncio.CancelledError`, `@pypurs_export`, `bytes`/`memoryview`, repli contractuel SHA-256) ;
  - **Tests multi-types obligatoires** pour chaque passe TAST et `PyPass` : `Int` (overflow 32 bits, `div`/`mod` par 0, négatifs, bit-ops), `Number` (`NaN`, `-0.0`, `±Inf`, division par `0.0`, non-associativité), `String` (ASCII, BMP, emojis / surrogate pairs UTF-16), `Boolean` (isolation face à `int`), `Record` (vides, imbriqués, mises à jour multiples, aliasing), ADT (0-arité, 1-ctor, multi-ctors, récursifs), `newtype`, TCO mutuellement récursif profond (`> 100 000` itérations).
- [x] Créer `tools/test/self-compile-corpus.mjs` : compiler des projets volumineux (dont `pypurs` lui-même ou un gros graphe multi-modules) en Release et `--dev`, et valider **100 % des fichiers générés** avec `python3 -m py_compile` et `ruff check`.

### 3.3 Validation sur applications réelles
- [x] Valider la compilation complète de **`b8x`** (2 711 modules workspace, 1 288 atteignables depuis `Test.Main`, vérification `py_compile` et parité JS host == Rust native octet-pour-octet).
- [x] Valider `examples/task-list-api` (API HTTP CRUD persistante sur `pypurs-node-http` + `pypurs-aff`/`asyncio` + `sqlite3` stdlib, gestion propre de `SIGTERM`, testée en modulaire, `--bundle-only` et `--dev`).

**Critère de sortie Phase 3 :** `tests/passing/` 100 % vert (modulaire, bundle, `--dev`, Python 3.12 & 3.13), `tests/golden/` et `tests/codegen/` 100 % verts, `b8x` compile sans erreur et passe `py_compile` avec parité JS == Native.

---

## Phase 4 : Optimisation Runtime (CPython 3.12+/3.13+ & PyPy) et Compilation

> **Méthode obligatoire :** avant chaque vague d'optimisation, mesurer la baseline `pypurs` sur les 151 benchmarks `polypurs` (3 processus indépendants, oracles 100 % exacts), inspecter le Python généré et le bytecode (`python3 -m dis`), et profiler (`cProfile`, `py-spy`, `tracemalloc`). Chaque passe doit améliorer les ratios (`G/JS`, `G/C`, `G/Py`, `μ`, `Q₂`, `Q₄`) par transformation générale, avec tests multi-types et vérification de non-régression sur `tests/passing/` et `pypurs-*`.

### 4.1 Baseline empirique v0 (`polypurs` 150/150)
- [x] Exécuter la campagne initiale 150/150 (`bin/pypurs/run --wip-included`) et la comparer aux références `Hand-written FP-style Python FFI`, `Hand-written imperative Python FFI`, `purs` JS et `phpurs`.
- [x] Établir la cartographie empirique des goulets d'étranglement CPython (coût des frames d'appel, lookups `LOAD_GLOBAL`/`LOAD_ATTR` dans les boucles, allocations de tuples/objets/dicts, wrappers `Effect`/`Int32`, récursions de structures de données).

### 4.2 Passes TAST (`Pypurs.TastPass.*`, mutualisées au maximum avec PBO)
- [x] Optimisation PBO complète activée en Release (`PureScript.Backend.Optimizer.*`) avec élision de wrappers, réductions `NeutralExpr`, spécialisation, et profil `--dev` sans passes lourdes.

### 4.3 Intrinsics FFI Python et stdlib
- [x] Intrinsics directs dans `Pypurs.CodeGen.Intrinsics` et `Pypurs.CodeGen.Intrinsics.String` :
  - `Data.Show.showIntImpl`, `Data.Enum.toCharCode` ;
  - `Data.String.CodeUnits.{singleton,length,charAt,take,drop,slice}` (fast-path O(1) `str.isascii()` + C `encode("utf-16-le", "surrogatepass")`), `Data.String.Common.joinWith` ;
  - `Data.Array.{length,snoc,rangeImpl,replicateImpl}`, `Data.Functor.arrayMap`, `Data.Foldable.foldlArray`, `Data.Array.ST.*`, `Control.Monad.ST.Internal.run` ;
  - `ST.while` / `ST.for` / `ST.foreach` / `Effect.forE` / `Effect.whileE` abaissés en boucles Python plates avec conditions inlinées (`Pypurs.CodeGen.Convert.Loops`).

### 4.4 Passes `PyAst` dédiées CPython 3.12+ (`Pypurs.PyPass.*`)
- [x] **Tuple ADT ABI (`Pypurs.CodeGen.Convert`) :** tuples tagués `(tag, f0, ...)` pour `SumType`, tuples non tagués `(f0, ...)` pour `ProductType`, singletons 0-arité `(tag,)`, zéro classe `_Ctor_*` ni `__init__`.
- [x] **Int32 inline (`Pypurs.CodeGen.PrimOp`) :** élision de masques par homomorphisme d'anneau sur `+`/`-`/unaire `-`, multiplication exacte float64-vers-Int32 avec fast-path entier direct quand `|k| <= 4194304`, bit-ops zéro-wrap et division par constantes positives.
- [x] **Zéro-IIFE & direct Effect/TCO (`Convert.{Expr,Block,Local,Tco}`) :** hissage de statements sans `_blk()`, réaffectation directe des paramètres TCO, workers `_e` directs et décurrying local `LetRec`.
- [x] **`Pypurs.PyPass.{FreezeLoopCaptures,LambdaLift,SelfTailRec,MaybeDeforest,TcoRecordOpt,LoopOpt,DeadLocal}` :** capture de boucle sûre, lambda-lifting, `while True:` sur boucles `Effect`/`ST` récursives terminales, déforestation `Maybe`, mise à jour dict in-place copy-once pour accumulateurs TCO uniquement possédés, `ScalarInduction` / `ThunkFusion` / `tryAdditiveCountLoop`, et élimination de locales mortes (testés multi-types dans `tests/codegen/optimizations-multitype.mjs`).

### 4.5 Temps de compilation (`b8x` 2 711 modules + 10 projets cold)
- [x] Profiler la compilation `pypurs` (`--profile-build`) sur `b8x` (cold + 3 éditions incrémentales : `Test.Main` literal, `Test.Main` structural, `Util.Json.String` shared utility) : `10.79 s` Release (`0.22x` /JS) et `4.90 s` `--dev` (`0.10x` /JS, incrémental 3 éditions `0.41 s`).
- [x] Éliminer toute passe quadratique (complexité linéaire vérifiée sur `b8x` et `polypurs`).
- [x] Valider le gain du binaire natif Rust (`bin/pypurs-native`) vs hôte JS (`bin/pypurs.js`) sur 10 projets cold (`14.50 s` Release / `9.64 s` `--dev` vs `67.70 s` JS host, parité octet-pour-octet vérifiée sur 10/10 projets).

**Critère de sortie Phase 4 :** `pypurs` passe 150/150 oracles exacts sur `polypurs`, surclasse le Python fonctionnel écrit à la main de `1.46x` (`1376.97 ms` vs `2010.03 ms` sur 148 Stable appariés) et se situe à `1.53x` du Python impératif (`899.76 ms`), avec `b8x --dev` à `4.48 s` cold et `0.13-0.14 s` incrémental.

---

## Phase 5 : Intégration complète dans `polypurs` (`htdocs/polypurs-pypurs`)

- [x] Créer le harnais complet `bin/pypurs/` dans `htdocs/polypurs-pypurs` :
  - `bin/pypurs/driver.py`, `bin/pypurs/run`, `bin/pypurs/campaign.py`, `bin/pypurs/b8x_compile_bench.py`, `bin/pypurs/compile_bench.py`.
- [x] Ajouter les implémentations de référence Python (`Test/*FFI.py` FP-style et `Test/*FFICheatcode.py` impératif idiomatique) sur les 148 benchmarks `src/core/` (296 fichiers Python, 100 % oracles exacts).
- [x] Mettre à jour `polypurs-pypurs/README.md` et `bin/gen-readme-charts.mjs` (formule 5 tranches respectée, validé par `node bin/gen-readme-charts.mjs --check`, 76 SVGs générés, commité sur `edge-pypurs` `1b32f461e`) :
  1. **Sommaire** (`- [Python](#python)` et `- [... to Python](#-to-python)`) ;
  2. **`#### Python`** sous `### Core stresstest benchmark results` (148 Stable appariés + 2 WIP purs, 3 colonnes + 3 SVGs `core-python*.svg`) ;
  3. **`#### C (reference)`** : ajout de `pypurs (150/153)` dans les 3 SVGs `core-c-ref*.svg` ;
  4. **`#### Extended Results`** : ajout de la colonne `pypurs` (`n=4/5`, `File I/O`, `STArray`, `StringOps`, `AffOperations`) ;
  5. **`##### Focus on b8x`** : ajout des colonnes `PS → Python, pypurs (Release)` et `PS → Python, pypurs --dev` + régénération `compile-b8x*.svg` ;
  6. **`#### ... to Python`** : ajout du tableau cold 10 projets (`pypurs` JS host vs Rust native Release & `--dev`) + SVGs `compile-python*.svg`.

**Critère de sortie Phase 5 :** `polypurs-pypurs/README.md` complet, `node bin/gen-readme-charts.mjs --check` vert à 100 %, tous les oracles validés.

---

## Phase 6 : CI/CD solide, garde-fous qualité, Nix et pipeline de release (parité `phpurs` / `purjs` / `gopurs` / `purust`)

### 6.1 Outillage `tools/` et scripts `package.json`
- [x] `tools/build/` : `bundle.mjs`, `build-native.sh`, `fetch-native-deps.mjs`, `clean.mjs`.
- [x] `tools/check/` : `check-toolchain.mjs`, `toolchain.json`, `check-conventions.mjs`, `conventions-rules.mjs`, `conventions-baseline.json`, `check-docs.mjs --strict`, `check-output-identity.mjs`, `check-shell.sh`, `check-commit-msg.mjs`, `check-python-quality.mjs`, `private-corpus-gate.mjs`.
- [x] `tools/docs/` : `sync-docs.mjs`, `docs-source-map.mjs`, `gen-readme-charts.mjs`.
- [x] `tools/test/` : `run-passing.mjs`, `passing-fixtures.mjs`, `run-library-tests.mjs`, `self-compile-corpus.mjs`, `release-smoke.mjs`, `ci-benchmark-guard.mjs`, `bench-guard-config.mjs`, `spago-helper.mjs`.
- [x] Câbler `npm run check` en local et en CI :
  `check:toolchain && format:check && check:conventions && check:source-map && check:charts && check:docs && check:version-sync && check:shell && check:python && build && test:golden && test:codegen`.

### 6.2 Workflows GitHub Actions (`.github/workflows/`)
- [x] **`.github/workflows/check.yml`** (matrice Python `['3.12', '3.13']`, `native-build` + JS==Native + `self-compile-corpus`, 4 shards `passing-fixtures`, 4 shards `library-tests`, `benchmark-guard`, `private-corpus-gate`, `nix`).
- [x] **`.github/workflows/release.yml`** (Tier-1 `linux-amd64`, `linux-arm64`, `darwin-arm64`, `SHA256SUMS`, smoke + `task-list-api` + `self-compile-corpus` + parité JS==Native, npm pack, attestations Sigstore `actions/attest-build-provenance@v2`, Draft GitHub Release).
- [x] **`.github/workflows/publish.yml`** (`workflow_dispatch`, vérif Sigstore + `sha256sum -c`, `private-corpus-gate`, publication npm OIDC `--provenance --access public`, comparaison octet-pour-octet du tarball registre, promotion GitHub Release).

### 6.3 Installation multi-canaux
- [x] `install.sh` (POSIX `sh`, `shellcheck` vert, détection `linux-amd64`/`linux-arm64`/`darwin-arm64`, SHA-256, `PYPURS_VERSION`, `PYPURS_INSTALL_DIR`, `--from-file` testé bout-en-bout).
- [x] `flake.nix`, `shell.nix` (build reproductible + dev shell Python 3.12/3.13, `ruff`, `uv`, `spago`, `node`, `purs-tidy`, `shellcheck`).
- [x] Configurer le package npm (`pypurs`) avec **OIDC Trusted Publishing** sur npmjs.com (action mainteneur effectuée).

---

## Phase 7 : Exemples concrets (dont AI/ML), Documentation complète, Assets et README final

### 7.1 Exemples exécutables (`examples/`)
- [x] `examples/README.md`, `examples/hello-world/`, `examples/hello-ffi/`, `examples/uv-packages-ffi/`, `examples/ai-ml-numpy-torch/`, `examples/task-list-api/`.

### 7.2 Documentation complète (`docs/`)
- [x] Documentation complète (47 fichiers Markdown vérifiés par `npm run check:docs --strict` : `0` erreur, `0` warning ; `sync-docs.mjs --check`, `docs-source-map.mjs --check`, `gen-readme-charts.mjs --check` tous verts).

### 7.3 Assets visuels et `README.md` structuré et aéré (miroir exact `phpurs` / `purjs` / `gopurs` / `purust`)
- [x] Logos (`assets/pypurs-logo-{badge,black,white}.png`) + schéma pipeline **`docs/assets/pypurs-funnel.png`**.
- [x] 9 SVGs Neon DSO dark générés par `tools/docs/gen-readme-charts.mjs` avec la formule 5 tranches et `?v=<sha8>` vérifié par `npm run check:charts`.
- [x] `README.md` structuré et aéré en 12 sections (zéro mention WIP, zéro tiret cadratin, liens/ancres vérifiés à 100 %).

---

## Phase 8 : Création des dépôts GitHub, passage en Public et Release `v1.0.0`

### 8.1 Publication des dépôts `pypurs-*` sur GitHub
- [x] Créer sur GitHub sous `0x000000000000000000001` les 58 dépôts `pypurs-*` listés dans `bootstrap-sources.json`.
- [x] Exécuter `node tools/libs/verify-remotes.mjs --strict` : 58/58 dépôts locaux vérifiés (`upstream` + `origin`).
- [x] Pousser les 58 dépôts `pypurs-*` (`node tools/libs/push-all.mjs --dry-run` puis push réel), avec workflow CI Python 3.12/3.13 et `spago.yaml` autonome sur 58/58 dépôts.
- [x] Mettre à jour tous les SHA épinglés dans `bootstrap-sources.json` (`node tools/libs/update-bootstrap-revs.mjs`) et régénérer `docs/libraries.md` (`npm run sync:docs`).
- [x] Vérifier que la CI individuelle de chaque dépôt `pypurs-*` passe au vert sur Python 3.12 et 3.13 après publication de la release `v1.0.0` (58/58 verts).

### 8.2 Critères de passage Private -> Public et gel `v1.0.0`
- [x] Binaire natif autonome (`bin/pypurs-native` `1.0.0`) compilé et vérifié localement sur `darwin-arm64` avec `install.sh --from-file` testé bout-en-bout (`release.yml` prêt pour `linux-amd64`, `linux-arm64`, `darwin-arm64`).
- [x] **Parité `JS == Native` octet-pour-octet** vérifiée (`hello-world`, `hello-ffi`, `task-list-api`, 10 projets `polypurs`, et `b8x` 1 290 fichiers `.py`).
- [x] **100 % des fixtures actives `tests/passing/`** vertes (322/322 en modulaire, `--bundle-only`, `--dev`, Python 3.12 et 3.13).
- [x] **58/58 suites `pypurs-*`** vertes (modulaire, `--bundle-only`, `pytest`), y compris `pypurs-aff`, et `b8x` compile sans erreur.
- [x] Campagne officielle `polypurs` complète dans `polypurs/README.md` (`16fa2571d` : 150 pure + 148 FP FFI + 148 imp. FFI + 4 Extended + `b8x` + `... to Python` + 78 SVGs vérifiés et poussés sur `origin/main`).
- [x] `README.md` finalisé (zéro mention WIP), `CHANGELOG.md` prêt pour `1.0.0`, `docs/quality.md` archivé, `npm run check` 100 % vert.
- [x] Basculer `0x000000000000000000001/pypurs` et les 58 dépôts `pypurs-*` en **Public** (59/59 vérifiés `PUBLIC`).

### 8.3 Exécution de la Release `v1.0.0`
- [x] Synchroniser la version `1.0.0` (`package.json`, `src/Main/Options.purs`, `flake.nix`, `install.sh`, `README.md`, `CHANGELOG.md`, `docs/`, `bootstrap-sources.json`).
- [x] Fusionner `edge` dans `main`, pousser `pypurs` + `pypurs-*` + `polypurs`, et confirmer `.github/workflows/check.yml` 100 % vert (run `51633664291` : 18/18 jobs verts).
- [x] Poser et pousser le tag annoté `v1.0.0` (`8f897e1`), laisser `.github/workflows/release.yml` (run `51635757548`) construire les 3 binaires natifs (`linux-amd64`, `linux-arm64`, `darwin-arm64`) + `pypurs-1.0.0.tgz` + attestations Sigstore + Draft GitHub Release.
- [x] Lancer `.github/workflows/publish.yml` (run `51637859337`, `tag=v1.0.0`) après revue de la Draft Release : `pypurs@1.0.0` publié sur npm via OIDC Trusted Publishing avec provenance et GitHub Release `v1.0.0` promue (`isDraft: false`).
- [x] Vérification post-publication live du bloc « Try it and delete it » (`install.sh` SHA-256 vérifié, `pypurs 1.0.0`, `pypurs init hello`, compilation en 28 ms, exécution Python 3.12/3.13) + `npx pypurs@1.0.0 --version` + 58/58 CI `pypurs-*` vertes.

---

## Phase 9 : Post-`v1.0.0` (`v1.1+`) : `octopurs`, free-threaded Python, Cython/mypyc et optimisation continue

> **Hors périmètre `v1.0.0` (non implémenté dans le cycle courant) :** les éléments ci-dessous sont consignés pour la feuille de route ultérieure (`v1.1+`) et ne font pas partie de la livraison `v1.0.0`.

- **Intégration `octopurs` (`@Python`) :** ajouter le runtime worker `Python` dans `octopurs` (protocole binaire sur Unix Domain Sockets via `asyncio`, codecs synthétisés, `Octo.Resource` pour garder un modèle PyTorch/ONNX chaud en mémoire, `Octo.Shm` `mmap` zéro-copie pour les tenseurs/buffers volumineux, combinaison `Go/Rust <-> Python` dans un seul binaire/conteneur).
- **Support Python 3.14+ et free-threaded CPython (`3.13t` / `3.14t` sans GIL, PEP 703) :** évaluer le parallélisme multi-cœur natif sur `Aff` / `parApply` et ajouter une matrice de test CI dédiée.
- **Cibles d'accélération Python optionnelles :** évaluer empiriquement la compatibilité du Python 3.12+ typé généré par `pypurs` avec **PyPy**, **CPython experimental JIT (`--enable-experimental-jit`)**, **Cython** et **mypyc** (sans casser la simplicité zéro-dépendance du mode par défaut).
- **Écosystème AI/ML typé :** publier des bindings idiomatiques optionnels (`pypurs-numpy`, `pypurs-polars`, `pypurs-torch`, `pypurs-fastapi` ou modèles communautaires) et enrichir la section `From Python` de `polypurs` (rewrites type `pygments`, `jinja`, `pyyaml`, `black`).
- **Consolidation transversale et optimisation continue des ratios (`G/C`, `G/JS`, `G/Py`, `Q₄`) :** remonter les passes TAST les plus générales dans `purescript-backend-optimizer` et poursuivre les vagues d'optimisation mesurées sur `polypurs`.

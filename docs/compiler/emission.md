# File emission and `.pyc` invalidation

`Pypurs.Build.FileEmission` (with identical `.js` and `.rs` host implementations) writes emitted Python files safely and incrementally:

- **Skip-if-unchanged writes:** compares new bytes against existing file bytes on disk before writing so file `mtime` values stay untouched for unmodified modules.
- **Targeted `.pyc` invalidation:** whenever a `.py` file's contents actually change on disk, `FileEmission` removes matching `__pycache__/<stem>.*.pyc` bytecode files in the same directory. This eliminates CPython's same-second, same-size `.pyc` staleness bug during fast incremental rebuilds (`--watch` and tests) without needing `python3 -B`.
- **Host identity:** both the Node.js and native Rust file emitters produce byte-for-byte identical output trees.

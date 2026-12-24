# ai-ml-numpy-torch

Demonstrates strongly typed PureScript orchestration over zero-copy numeric buffers (`array.array('d')` / `memoryview`) and optional `numpy` / `torch` acceleration.

- PureScript defines the domain model, pipeline stages, and invariants (`normalize`, `cosineSimilarity`, `topK`).
- Python executes dense vector math via NumPy or PyTorch when installed, or falls back transparently to Python 3.12+ stdlib `array` + `math` (zero PyPI required to run).

```bash
pypurs --spago --main Main --bundle
python3 output/Main/main.py
python3 output/Main/main.bundle.py
```

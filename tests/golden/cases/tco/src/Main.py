def addInt(a: int, b: int) -> int:
    return ((a + b + 0x80000000) & 0xFFFFFFFF) - 0x80000000


def subInt(a: int, b: int) -> int:
    return ((a - b + 0x80000000) & 0xFFFFFFFF) - 0x80000000


def lteInt(a: int, b: int) -> bool:
    return a <= b

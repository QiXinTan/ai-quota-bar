"""Generate the original two-bar app icon using only the Python standard library."""
from pathlib import Path
from struct import pack
from zlib import compress, crc32

destination = Path(__file__).resolve().parents[1] / "src-tauri" / "icons"
destination.mkdir(exist_ok=True)


def chunk(kind, data):
    return pack(">I", len(data)) + kind + data + pack(">I", crc32(kind + data))


def pixel(x, y):
    radius = 23
    dx = max(0, radius - x, x - (127 - radius))
    dy = max(0, radius - y, y - (127 - radius))
    if dx * dx + dy * dy > radius * radius:
        return b"\0\0\0\0"
    for top, length, color in [(37, 49, (176, 211, 255)), (71, 34, (124, 238, 206))]:
        if top <= y < top + 20 and 23 <= x < 105:
            return bytes((*((color) if x < 23 + length else (70, 88, 124)), 255))
    return bytes((29, 43, 72, 255))


pixels = b"".join(b"\0" + b"".join(pixel(x, y) for x in range(128)) for y in range(128))
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", pack(">IIBBBBB", 128, 128, 8, 6, 0, 0, 0))
png += chunk(b"IDAT", compress(pixels)) + chunk(b"IEND", b"")
(destination / "icon.png").write_bytes(png)
(destination / "icon.ico").write_bytes(pack("<HHHBBBBHHII", 0, 1, 1, 128, 128, 0, 0, 1, 32, len(png), 22) + png)

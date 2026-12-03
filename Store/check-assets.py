"""Validate App Store image dimensions and the complete Mac app icon set."""
import json
from pathlib import Path
import struct

ROOT = Path(__file__).resolve().parents[1]


def png(path):
    with path.open('rb') as file:
        header = file.read(26)
    if header[:16] != b'\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR':
        raise ValueError(f'Not a PNG: {path}')
    return struct.unpack('>IIBB', header[16:])


icons = ROOT / 'Store/Assets.xcassets/AppIcon.appiconset'
slots = set()
for image in json.loads((icons / 'Contents.json').read_text())['images']:
    if image['idiom'] != 'mac':
        continue
    size, height = map(int, image['size'].split('x'))
    scale = int(image['scale'].removesuffix('x'))
    pixels = size * scale
    if size != height or png(icons / image['filename'])[:2] != (pixels, pixels):
        raise ValueError(f'Wrong dimensions for {image}')
    slots.add((size, scale))
if slots != {(size, scale) for size in [16, 32, 128, 256, 512] for scale in [1, 2]}:
    raise ValueError('Incomplete Mac icon set')

screens = sorted((ROOT / 'fastlane/screenshots/en-US').glob('*.png'))
if not 1 <= len(screens) <= 10:
    raise ValueError('Provide 1–10 English Mac screenshots')
for path in screens:
    w, h, depth, color = png(path)
    if (w, h) not in {(1280, 800), (1440, 900), (2560, 1600), (2880, 1800)} or (depth, color) != (8, 2):
        raise ValueError(f'{path}: expected an 8-bit RGB Mac screenshot at an accepted resolution')
print(f'{len(slots)} icon slots and {len(screens)} Mac screenshot(s) verified.')

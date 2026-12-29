"""金印泥: the pictures of cinnabar paste, turned to gold. Each keeps the light and shade it was
rendered with, on gold's own scale; only what is red is touched, so the stone stays jade.

    python design/seal/gild.py

Writes Seals/paste-gold.png and Seals/stone-side-gold.png. The app does the same to the pictures
of the seals' faces as it draws them (`SealPaste.gilded` in Seal.swift): keep the two in step.
"""
from pathlib import Path

import numpy as np
from PIL import Image

SEALS = Path(__file__).resolve().parents[2] / "apps/ios/Hanmo/Seals"
AT = [0, 0.3, 0.55, 0.8, 1]
GOLD = np.array([(96, 58, 12), (166, 112, 32), (214, 165, 66), (244, 211, 124), (255, 243, 205)], np.float32)


def gild(name, all_of_it):
    a = np.asarray(Image.open(SEALS / f"{name}.png").convert("RGBA")).astype(np.float32)
    rgb = a[..., :3]
    light = np.clip((rgb @ np.array([0.5, 0.3, 0.2], np.float32) - 45) / 125, 0, 1)
    gold = np.stack([np.interp(light, AT, GOLD[:, i]) for i in range(3)], -1)
    red = np.ones_like(light) if all_of_it else np.clip((rgb[..., 0] - np.maximum(rgb[..., 1], rgb[..., 2])) / 15, 0, 1)
    if not all_of_it:
        # The paste is at its face, on the left; a rusty vein further along is the stone's own.
        red[:, round(a.shape[1] * 0.1):] = 0
    a[..., :3] = rgb + (gold - rgb) * red[..., None]
    Image.fromarray(a.round().astype(np.uint8), "RGBA").save(SEALS / f"{name}-gold.png", optimize=True)


gild("paste", True)
gild("stone-side", False)

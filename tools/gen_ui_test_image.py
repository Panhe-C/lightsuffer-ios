#!/usr/bin/env python3
"""Generate the deterministic sRGB JPEG bundled for XCUITest launches.

This is an application smoke-test source, not a numerical engine fixture.
Requires Pillow; running the script overwrites App/Resources/UITestImage.jpg.
"""

from pathlib import Path

from PIL import Image, ImageCms, ImageDraw

WIDTH = 160
HEIGHT = 120
MAX_BYTES = 200 * 1024
ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "App" / "Resources" / "UITestImage.jpg"


def main() -> None:
    image = Image.new("RGB", (WIDTH, HEIGHT))
    pixels = image.load()
    for y in range(HEIGHT):
        for x in range(WIDTH):
            # Smooth colour and luminance variation exposes obvious decoder,
            # rendering, zoom and compare failures without a large source.
            pixels[x, y] = (
                (35 + 2 * x + y // 3) % 256,
                (45 + x // 2 + 3 * y) % 256,
                (90 + 3 * x - y) % 256,
            )

    draw = ImageDraw.Draw(image)
    draw.rectangle((10, 12, 65, 67), fill=(238, 182, 48), outline=(35, 35, 35), width=2)
    draw.ellipse((83, 15, 145, 77), fill=(42, 155, 190), outline=(240, 240, 240), width=2)
    draw.polygon(((20, 105), (74, 70), (112, 108)), fill=(165, 55, 75))
    draw.rectangle((0, 109, WIDTH - 1, HEIGHT - 1), fill=(28, 30, 34))

    profile = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()
    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    image.save(
        OUTPUT,
        format="JPEG",
        quality=88,
        optimize=True,
        progressive=False,
        subsampling=2,
        icc_profile=profile,
    )

    byte_count = OUTPUT.stat().st_size
    if byte_count > MAX_BYTES:
        raise RuntimeError(f"UI test JPEG is too large: {byte_count} bytes")
    with Image.open(OUTPUT) as check:
        check.load()
        if check.mode != "RGB" or check.size != (WIDTH, HEIGHT):
            raise RuntimeError("UI test JPEG did not decode to the expected RGB dimensions")
        if not check.info.get("icc_profile"):
            raise RuntimeError("UI test JPEG has no embedded sRGB profile")
    print(f"Generated {OUTPUT.relative_to(ROOT)} ({byte_count} bytes, {WIDTH}x{HEIGHT}, sRGB)")


if __name__ == "__main__":
    main()

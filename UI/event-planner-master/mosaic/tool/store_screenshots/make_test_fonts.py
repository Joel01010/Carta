"""Make the fonts the store screenshot generator renders with.

Flutter's test renderer has no system font fallback, so characters missing from
Outfit (the rupee sign) would show as boxes. On a phone Android draws them with
its system font (Roboto). This copies Roboto's rupee glyph into each bundled
Outfit weight so the screenshots match the phone.

Run from the `mosaic` folder (needs `pip install fonttools`):

    python3 tool/store_screenshots/make_test_fonts.py /path/to/flutter

Output: tool/store_screenshots/fonts/Outfit-*.ttf (test-only, not shipped in the app).
"""
import sys
from pathlib import Path

from fontTools.pens.recordingPen import DecomposingRecordingPen
from fontTools.pens.transformPen import TransformPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.ttLib import TTFont

RUPEE = 0x20B9
WEIGHTS = {
    "Regular": "Roboto-Regular.ttf",
    "Medium": "Roboto-Medium.ttf",
    "SemiBold": "Roboto-Medium.ttf",
    "Bold": "Roboto-Bold.ttf",
    "ExtraBold": "Roboto-Bold.ttf",
}


def main(flutter_root: str) -> None:
    here = Path(__file__).resolve().parent
    src_dir = here.parent.parent / "assets" / "google_fonts"
    roboto_dir = Path(flutter_root) / "bin" / "cache" / "artifacts" / "material_fonts"
    out_dir = here / "fonts"
    out_dir.mkdir(exist_ok=True)

    for weight, roboto_file in WEIGHTS.items():
        outfit = TTFont(src_dir / f"Outfit-{weight}.ttf")
        roboto = TTFont(roboto_dir / roboto_file)
        r_name = roboto.getBestCmap()[RUPEE]
        scale = outfit["head"].unitsPerEm / roboto["head"].unitsPerEm

        rec = DecomposingRecordingPen(roboto.getGlyphSet())
        roboto.getGlyphSet()[r_name].draw(rec)
        pen = TTGlyphPen(None)
        rec.replay(TransformPen(pen, (scale, 0, 0, scale, 0, 0)))
        glyph = pen.glyph()

        name = "uni20B9"
        order = outfit.getGlyphOrder() + [name]
        outfit.setGlyphOrder(order)
        outfit["glyf"][name] = glyph
        glyph.recalcBounds(outfit["glyf"])
        adv, _ = roboto["hmtx"][r_name]
        outfit["hmtx"][name] = (round(adv * scale), glyph.xMin if hasattr(glyph, "xMin") else 0)
        for table in outfit["cmap"].tables:
            if table.isUnicode():
                table.cmap[RUPEE] = name
        outfit["maxp"].numGlyphs = len(order)
        outfit.save(out_dir / f"Outfit-{weight}.ttf")
        print("wrote", out_dir / f"Outfit-{weight}.ttf")


if __name__ == "__main__":
    main(sys.argv[1])

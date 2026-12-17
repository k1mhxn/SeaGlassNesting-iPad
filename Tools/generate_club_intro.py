"""Generate the bundled club intro from the original Illustrator artwork.

Design rules:
* solid white background from the first frame to the last frame
* the exact sixteen source vector components are used as the artwork
* motion is geometric assembly only: directional reveal, translation, rotation,
  and a restrained mechanical lock
* no fades, sparkles, particles, glow, specular sweep, or shine wipe
* the closing hold is the untouched source geometry in the official source blue

Usage:
    python generate_club_intro.py source.ai output.mp4 preview.png
"""

from __future__ import annotations

import io
import math
import pathlib
import sys

import imageio_ffmpeg
import numpy as np
import pymupdf
from PIL import Image


# Native 12.9-inch iPad Pro landscape raster. The earlier 1280x720 export was
# enlarged by AVPlayerLayer on a 2732x2048 display, softening the logo's many
# one-to-three-pixel diagonals. A 4:3 source also avoids aspect-fill cropping.
WIDTH = 2732
HEIGHT = 2048
FPS = 30
DURATION = 4.9
BACKGROUND = (255, 255, 255, 255)
OFFICIAL_BLUE = (29, 41, 116)
SOURCE_SCALE = 8.0
FINAL_SIZE = 1400


def clamp(value: float, low: float = 0.0, high: float = 1.0) -> float:
    return max(low, min(high, value))


def ease_out_quart(value: float) -> float:
    value = clamp(value)
    return 1.0 - (1.0 - value) ** 4


def ease_in_out_cubic(value: float) -> float:
    value = clamp(value)
    if value < 0.5:
        return 4.0 * value**3
    return 1.0 - ((-2.0 * value + 2.0) ** 3) / 2.0


def smoothstep(value: float) -> float:
    value = clamp(value)
    return value * value * (3.0 - 2.0 * value)


def draw_source_component(page: pymupdf.Page, drawing: dict) -> None:
    """Recreate one PDF drawing using its original Bézier path commands."""
    shape = page.new_shape()
    for item in drawing["items"]:
        if item[0] == "l":
            shape.draw_line(item[1], item[2])
        elif item[0] == "c":
            shape.draw_bezier(item[1], item[2], item[3], item[4])
        elif item[0] == "re":
            shape.draw_rect(item[1])
        elif item[0] == "qu":
            shape.draw_quad(item[1])
        else:
            raise RuntimeError(f"Unsupported source path command: {item[0]}")
    finish_options = {
        "color": drawing["color"],
        "fill": drawing["fill"],
        "closePath": drawing["closePath"],
        "even_odd": drawing["even_odd"],
        "stroke_opacity": drawing["stroke_opacity"] if drawing["stroke_opacity"] is not None else 1.0,
        "fill_opacity": drawing["fill_opacity"] if drawing["fill_opacity"] is not None else 1.0,
    }
    if drawing["width"] is not None:
        finish_options["width"] = drawing["width"]
    if drawing["lineCap"] is not None:
        finish_options["lineCap"] = max(drawing["lineCap"])
    if drawing["lineJoin"] is not None:
        finish_options["lineJoin"] = drawing["lineJoin"]
    if drawing["dashes"] is not None:
        finish_options["dashes"] = drawing["dashes"]
    shape.finish(**finish_options)
    shape.commit()


def render_source_layers(path: pathlib.Path) -> tuple[list[Image.Image], Image.Image]:
    """Return the sixteen exact vector layers and a normalized final composite."""
    source_document = pymupdf.open(path)
    source_page = source_document[0]
    source_drawings = source_page.get_drawings()
    if len(source_drawings) != 16:
        raise RuntimeError(
            f"Expected the official sixteen-part logo, found {len(source_drawings)} parts."
        )

    source_bounds = pymupdf.Rect()
    for drawing in source_drawings:
        source_bounds |= drawing["rect"]
    source_bounds = source_bounds + (-8, -8, 8, 8)

    matrix = pymupdf.Matrix(SOURCE_SCALE, SOURCE_SCALE)
    final_pixmap = source_page.get_pixmap(
        matrix=matrix,
        clip=source_bounds,
        alpha=True,
    )
    final_source = Image.open(
        io.BytesIO(final_pixmap.tobytes("png"))
    ).convert("RGBA")
    final_source_alpha = final_source.getchannel("A")
    final_source = Image.new("RGBA", final_source.size, (*OFFICIAL_BLUE, 255))
    final_source.putalpha(final_source_alpha)

    rendered: list[Image.Image] = []
    for drawing in source_drawings:
        layer_document = pymupdf.open()
        layer_page = layer_document.new_page(
            width=source_page.rect.width,
            height=source_page.rect.height,
        )
        draw_source_component(layer_page, drawing)
        pixmap = layer_page.get_pixmap(matrix=matrix, clip=source_bounds, alpha=True)
        layer = Image.open(io.BytesIO(pixmap.tobytes("png"))).convert("RGBA")
        # Preserve the source antialiasing alpha, while pinning every visible
        # source pixel to the Illustrator document's exact official blue.
        alpha = layer.getchannel("A")
        exact_color = Image.new("RGBA", layer.size, (*OFFICIAL_BLUE, 255))
        exact_color.putalpha(alpha)
        rendered.append(exact_color)
        layer_document.close()

    source_document.close()

    max_side = max(rendered[0].size)
    scale = FINAL_SIZE / max_side
    final_size = (
        max(1, round(rendered[0].width * scale)),
        max(1, round(rendered[0].height * scale)),
    )
    layers = [
        layer.resize(final_size, Image.Resampling.LANCZOS)
        for layer in rendered
    ]
    # The held logo is rendered directly from the untouched Illustrator page,
    # rather than reconstructed from the animated layers. This is the precise
    # original silhouette, including every join and antialiased edge.
    final_logo = final_source.resize(final_size, Image.Resampling.LANCZOS)
    return layers, final_logo


def reveal_layer(layer: Image.Image, progress: float, direction: int) -> Image.Image:
    """Reveal a layer with a hard directional vector-style clipping edge."""
    progress = smoothstep(progress)
    width, height = layer.size
    alpha = np.asarray(layer.getchannel("A"), dtype=np.uint8)
    yy, xx = np.mgrid[0:height, 0:width]

    # Four orthogonal directions avoid the shredded diagonal-strip look of the
    # previous intro. The edge follows the component's architectural axis.
    if direction == 0:  # left to right
        threshold = progress * (width + 8) - 4
        visible = xx <= threshold
    elif direction == 1:  # top to bottom
        threshold = progress * (height + 8) - 4
        visible = yy <= threshold
    elif direction == 2:  # right to left
        threshold = width - (progress * (width + 8) - 4)
        visible = xx >= threshold
    else:  # bottom to top
        threshold = height - (progress * (height + 8) - 4)
        visible = yy >= threshold

    clipped_alpha = np.where(visible, alpha, 0).astype(np.uint8)
    result = Image.new("RGBA", layer.size, (*OFFICIAL_BLUE, 0))
    result.putalpha(Image.fromarray(clipped_alpha, mode="L"))
    return result


def transform_layer(
    layer: Image.Image,
    offset_x: float,
    offset_y: float,
    angle: float,
) -> tuple[Image.Image, tuple[int, int]]:
    """Rotate around the layer center and return its top-left correction."""
    if abs(angle) <= 0.01:
        return layer, (round(offset_x), round(offset_y))
    rotated = layer.rotate(
        angle,
        resample=Image.Resampling.BICUBIC,
        expand=True,
    )
    correction_x = (layer.width - rotated.width) // 2
    correction_y = (layer.height - rotated.height) // 2
    return rotated, (
        round(offset_x) + correction_x,
        round(offset_y) + correction_y,
    )


# The source components are deliberately ordered by visual hierarchy rather
# than by Illustrator object order: outer frame first, then the internal links.
ASSEMBLY_ORDER = [4, 2, 8, 0, 1, 3, 9, 12, 6, 7, 10, 11, 13, 14, 5, 15]
OFFSETS = [
    (-26, 10), (18, -21), (23, 12), (-17, -19),
    (0, -25), (19, 8), (-20, 14), (22, -10),
    (-18, 10), (16, 15), (19, -8), (-13, -18),
    (-17, 0), (15, 0), (-9, 13), (10, -12),
]
ANGLES = [-3.1, 2.6, -2.4, 2.2, -1.8, 2.0, -1.6, 1.7,
          -1.5, 1.4, -1.3, 1.2, -1.0, 0.9, -0.8, 0.7]
DIRECTIONS = [0, 2, 3, 1, 0, 3, 2, 1, 0, 2, 3, 1, 0, 2, 1, 3]


def compose_frame(
    layers: list[Image.Image],
    final_logo: Image.Image,
    frame_index: int,
) -> Image.Image:
    time = frame_index / FPS
    frame = Image.new("RGBA", (WIDTH, HEIGHT), BACKGROUND)
    logo_x = (WIDTH - final_logo.width) // 2
    logo_y = (HEIGHT - final_logo.height) // 2

    # By this point every moving part is replaced with the untouched source
    # composite. This guarantees a seamless, exact closing mark and long hold.
    if time >= 2.82:
        frame.alpha_composite(final_logo, (logo_x, logo_y))
        return frame.convert("RGB")

    for sequence_index, source_index in enumerate(ASSEMBLY_ORDER):
        # Outer structure assembles in measured beats; the inner network then
        # accelerates slightly, like a precision mechanism locking together.
        if sequence_index < 6:
            start = 0.18 + sequence_index * 0.145
            duration = 0.82
        else:
            start = 0.88 + (sequence_index - 6) * 0.095
            duration = 0.68

        raw_progress = clamp((time - start) / duration)
        if raw_progress <= 0:
            continue

        reveal_progress = clamp(raw_progress / 0.78)
        motion_progress = ease_out_quart(raw_progress)
        component = reveal_layer(
            layers[source_index],
            reveal_progress,
            DIRECTIONS[sequence_index],
        )
        dx, dy = OFFSETS[sequence_index]
        angle = ANGLES[sequence_index] * (1.0 - motion_progress)
        moved, correction = transform_layer(
            component,
            dx * (1.0 - motion_progress),
            dy * (1.0 - motion_progress),
            angle,
        )
        frame.alpha_composite(
            moved,
            (logo_x + correction[0], logo_y + correction[1]),
        )

    # A two-frame mechanical lock replaces every transformed layer with the
    # exact final composite. There is no flash, glow, wipe, or opacity effect.
    if 2.66 <= time < 2.82:
        lock = ease_in_out_cubic((time - 2.66) / 0.16)
        scale = 1.006 - 0.006 * lock
        locked_size = (
            round(final_logo.width * scale),
            round(final_logo.height * scale),
        )
        locked = final_logo.resize(locked_size, Image.Resampling.LANCZOS)
        frame = Image.new("RGBA", (WIDTH, HEIGHT), BACKGROUND)
        frame.alpha_composite(
            locked,
            ((WIDTH - locked.width) // 2, (HEIGHT - locked.height) // 2),
        )

    return frame.convert("RGB")


def write_video(
    layers: list[Image.Image],
    final_logo: Image.Image,
    output: pathlib.Path,
    preview: pathlib.Path,
) -> None:
    frame_count = round(DURATION * FPS)
    writer = imageio_ffmpeg.write_frames(
        str(output),
        (WIDTH, HEIGHT),
        fps=FPS,
        codec="libx264",
        # 2732 is divisible by four (and valid for H.264) but not by the
        # conservative imageio default of sixteen. Keep the native iPad width
        # instead of silently resampling it to 2736 pixels.
        macro_block_size=4,
        pix_fmt_in="rgb24",
        pix_fmt_out="yuv420p",
        output_params=[
            "-preset", "slow",
            "-tune", "animation",
            "-crf", "8",
            "-profile:v", "high",
            "-level", "5.1",
            "-maxrate", "24M",
            "-bufsize", "48M",
            "-movflags", "+faststart",
            "-color_range", "tv",
            "-colorspace", "bt709",
            "-color_primaries", "bt709",
            "-color_trc", "bt709",
        ],
    )
    writer.send(None)

    preview_indices = [0, 18, 35, 53, 78, frame_count - 1]
    preview_frames: list[Image.Image] = []
    for index in range(frame_count):
        frame = compose_frame(layers, final_logo, index)
        writer.send(np.asarray(frame, dtype=np.uint8).tobytes())
        if index in preview_indices:
            thumb = frame.copy()
            thumb.thumbnail((426, 240), Image.Resampling.LANCZOS)
            preview_frames.append(thumb)
    writer.close()

    sheet = Image.new("RGB", (426 * 3, 240 * 2), (255, 255, 255))
    for index, frame in enumerate(preview_frames):
        sheet.paste(frame, ((index % 3) * 426, (index // 3) * 240))
    sheet.save(preview, quality=96)


def main() -> None:
    if len(sys.argv) != 4:
        raise SystemExit("Expected source.ai, output.mp4, preview.png")
    source = pathlib.Path(sys.argv[1]).resolve()
    output = pathlib.Path(sys.argv[2]).resolve()
    preview = pathlib.Path(sys.argv[3]).resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    preview.parent.mkdir(parents=True, exist_ok=True)

    layers, final_logo = render_source_layers(source)
    write_video(layers, final_logo, output, preview)
    print(f"Generated {output}")
    print(f"Generated {preview}")


if __name__ == "__main__":
    main()

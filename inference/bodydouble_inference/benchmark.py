from __future__ import annotations

import asyncio
import argparse
from io import BytesIO
import json
import resource
import time
from pathlib import Path

from .runtime import load_runtime


def synthetic_image_bytes() -> bytes:
    from PIL import Image, ImageDraw  # type: ignore

    image = Image.new("RGB", (640, 360), color=(238, 242, 247))
    draw = ImageDraw.Draw(image)
    draw.rectangle((36, 32, 604, 328), fill=(255, 255, 255), outline=(74, 94, 118), width=3)
    draw.rectangle((36, 32, 604, 76), fill=(36, 55, 76))
    draw.text((56, 47), "Synthetic writing workspace", fill=(255, 255, 255))
    draw.text((70, 116), "Methods", fill=(30, 44, 60))
    draw.text((70, 158), "Draft the local-only monitoring methodology.", fill=(50, 64, 80))
    draw.text((70, 202), "No real screen content is used in this benchmark.", fill=(50, 64, 80))
    output = BytesIO()
    image.save(output, format="PNG")
    return output.getvalue()


async def main() -> None:
    parser = argparse.ArgumentParser(description="Benchmark the configured local BodyDouble inference runtime.")
    images = parser.add_mutually_exclusive_group()
    images.add_argument("--image", help="Optional local synthetic/test image used for the vision benchmark.")
    images.add_argument(
        "--synthetic-image",
        action="store_true",
        help="Generate a synthetic writing-workspace image in memory; no image file is read or written.",
    )
    args = parser.parse_args()

    cold_started = time.perf_counter()
    vision, text, status = load_runtime()
    cold_load_latency = time.perf_counter() - cold_started

    warm_screenshot_latency = None
    vision_schema_valid = None
    image_bytes = synthetic_image_bytes() if args.synthetic_image else Path(args.image).read_bytes() if args.image else None
    if image_bytes is not None:
        started = time.perf_counter()
        result = await vision.classify_screenshot(
            image_bytes,
            {"app_name": "Synthetic benchmark", "window_title": "Benchmark"},
            {"primary_goal": "Write the Methods section"},
        )
        warm_screenshot_latency = time.perf_counter() - started
        vision_schema_valid = 0 <= result.confidence <= 1 and 0 <= result.goal_relevance <= 1

    started = time.perf_counter()
    intervention = await text.generate_intervention(
        {"detected_activity": "Example Game", "primary_goal": "Write the Methods section"}
    )
    text_latency = time.perf_counter() - started

    print(json.dumps(
        {
            "runtime": status.backend,
            "status": status.to_dict(),
            "cold_load_latency": cold_load_latency,
            "warm_screenshot_latency": warm_screenshot_latency,
            "text_generation_latency": text_latency,
            "vision_schema_valid": vision_schema_valid,
            "vision_input": "synthetic_memory" if args.synthetic_image else "file" if args.image else None,
            "text_schema_valid": bool(intervention.title and intervention.message),
            "peak_rss_bytes": resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
            "offline_ready": status.health == "healthy",
        },
        indent=2,
        sort_keys=True,
    ))


if __name__ == "__main__":
    asyncio.run(main())

#!/usr/bin/env python3
"""Generate compact upstream references for the Mallett--Yuksel 2019 port.

The fixture contains the aligned sRGB basis, direct ``rgb_to_raw_mallett2019``
responses for three films in linear ProPhoto RGB and linear/encoded sRGB, and
all taps of two complete upstream ``SimulationPipeline`` looks.  It reuses the
original generator's deterministic images, digested-parameter setup and JSON
format; no existing hanatos2025 fixture is regenerated or changed.

Usage:
    /workspace/venv-sf/bin/python tools/gen_mallett_fixtures.py
    /workspace/venv-sf/bin/python tools/gen_mallett_fixtures.py --out Fixtures

The output is deliberately limited to 300,000 bytes.
"""

from __future__ import annotations

import argparse
import hashlib
import os

import numpy as np

import gen_fixtures as common
from spektrafilm.profiles.io import load_profile
from spektrafilm.utils.spectral_upsampling import (
    MALLETT2019_BASIS,
    rgb_to_raw_mallett2019,
)

FIXTURE_NAME = "mallett2019.json"
MAX_FIXTURE_BYTES = 300_000
FILMS = ("kodak_portra_400", "fujifilm_c200", "kodak_vision3_200t")

# Neutral patches, saturated primaries/secondaries, a very dark value and
# values outside the usual unit RGB cube.  The same numbers are supplied as
# linear ProPhoto RGB, linear sRGB and CCTF-encoded sRGB; each raw case stores
# its colour-space and decoding flag explicitly.
RGB_SAMPLES = np.asarray(
    [
        [0.0, 0.0, 0.0],
        [0.000001, 0.000002, 0.000003],
        [0.184, 0.184, 0.184],
        [0.5, 0.5, 0.5],
        [1.0, 1.0, 1.0],
        [1.0, 0.0, 0.0],
        [0.0, 1.0, 0.0],
        [0.0, 0.0, 1.0],
        [1.0, 1.0, 0.0],
        [0.0, 1.0, 1.0],
        [1.4, -0.2, 0.3],
        [-0.1, 1.2, 0.4],
        [0.9, 0.9, 1.3],
    ],
    dtype=np.float64,
)

PIPELINE_CASES = (
    {
        "name": "portra400_prophoto",
        "title": "Portra 400 / Portra Endura, linear ProPhoto RGB",
        "film_profile": "kodak_portra_400",
        "print_profile": "kodak_portra_endura",
        "input_color_space": "ProPhoto RGB",
        "apply_cctf_decoding": False,
        "camera_ev": 0.0,
        "input": "linear_prophoto",
    },
    {
        "name": "fuji_c200_srgb_ev",
        "title": "Fuji C200 / Ultra Endura, encoded sRGB and +0.35 EV",
        "film_profile": "fujifilm_c200",
        "print_profile": "kodak_ultra_endura",
        "input_color_space": "sRGB",
        "apply_cctf_decoding": True,
        "camera_ev": 0.35,
        "input": "srgb_encoded",
    },
)


def packed_basis_sha256() -> tuple[str, np.ndarray]:
    """Verify the checked-in resource, rather than silently replacing it."""
    path = os.path.join(
        common.REPO_ROOT,
        "Sources",
        "FilmPhysics",
        "Resources",
        "spectral",
        "mallett2019_basis_srgb.f64",
    )
    upstream = np.ascontiguousarray(np.asarray(MALLETT2019_BASIS[:], dtype="<f8"))
    with open(path, "rb") as handle:
        payload = handle.read()
    packed = np.frombuffer(payload, dtype="<f8")
    if not np.array_equal(packed.reshape(upstream.shape), upstream):
        raise RuntimeError(
            "the packed Mallett 2019 basis differs from upstream; regenerate it "
            "with tools/pack_resources.py before generating fixtures"
        )
    return hashlib.sha256(payload).hexdigest(), upstream


def raw_cases() -> list[dict]:
    cases = []
    for film_name in FILMS:
        film = load_profile(film_name)
        sensitivity = np.nan_to_num(10 ** np.asarray(film.data.log_sensitivity))
        for colourspace, decode in (
            ("ProPhoto RGB", False),
            ("sRGB", False),
            ("sRGB", True),
        ):
            rgb = RGB_SAMPLES.reshape(1, len(RGB_SAMPLES), 3)
            raw = rgb_to_raw_mallett2019(
                rgb,
                sensitivity,
                color_space=colourspace,
                apply_cctf_decoding=decode,
                reference_illuminant=film.info.reference_illuminant,
            )
            cases.append(
                {
                    "film_profile": film_name,
                    "reference_illuminant": film.info.reference_illuminant,
                    "input_color_space": colourspace,
                    "apply_cctf_decoding": decode,
                    "raw": common.jsonable(raw[0]),
                }
            )
    return cases


def run_pipeline_case(case: dict, images: dict[str, np.ndarray]) -> dict:
    params = common._base_params(
        output_gamut_compress="cam16ucs",
        film_profile=case["film_profile"],
        print_profile=case["print_profile"],
    )
    params.settings.rgb_to_raw_method = "mallett2019"
    params.io.input_color_space = case["input_color_space"]
    params.io.input_cctf_decoding = case["apply_cctf_decoding"]
    params.camera.exposure_compensation_ev = case["camera_ev"]
    params = common.digest_params(params)

    image = images[case["input"]]
    pipeline = common.SimulationPipeline(params)
    taps = {}
    for tap in common.TAPS:
        taps[tap] = np.asarray(
            pipeline.process(image, inject="rgb_in", collect=tap), dtype=np.float64
        )

    service = pipeline._enlarger_service
    midgray_comp = service.density_spectral_midgray_comp
    return {
        "name": case["name"],
        "title": case["title"],
        "film_profile": case["film_profile"],
        "print_profile": case["print_profile"],
        "params": common.jsonable(common.params_to_json(params)),
        "input": {
            "size": list(image.shape[:2]),
            "data": common.jsonable(image),
        },
        "taps": common.jsonable(taps),
        "derived": {
            "print_balance": {
                "density_spectral_midgray": common.jsonable(
                    np.ravel(service.density_spectral_midgray)
                ),
                "density_spectral_midgray_comp": (
                    None if midgray_comp is None else common.jsonable(np.ravel(midgray_comp))
                ),
            }
        },
    }


def build() -> dict:
    basis_hash, basis = packed_basis_sha256()
    images = {
        "linear_prophoto": common.build_test_image(),
        "srgb_encoded": common.build_srgb_test_image(),
    }
    return {
        "upstream": {
            "project": common.UPSTREAM_PROJECT,
            "url": common.UPSTREAM_URL,
            "commit": common.UPSTREAM_COMMIT,
            "raw_function": "spektrafilm.utils.spectral_upsampling.rgb_to_raw_mallett2019",
            "pipeline": "spektrafilm.runtime.pipeline.SimulationPipeline",
            "basis_source": (
                "colour.recovery.MSDS_BASIS_FUNCTIONS_sRGB_MALLETT2019, "
                "aligned by spektrafilm to 380...780 nm / 5 nm"
            ),
            "basis_sha256": basis_hash,
            "basis_layout": "81 x 3 float64, little endian, C order",
            "citation": (
                "Mallett, I., & Yuksel, C. (2019), Spectral Primary Decomposition "
                "for Rendering with sRGB Reflectance, doi:10.2312/SR.20191216"
            ),
            "significant_digits": common.SIGNIFICANT_DIGITS,
            "basis_significant_digits": 17,
        },
        "basis": common.jsonable(basis, digits=17),
        # JSON number parsers are not required to round-trip every decimal at
        # the last bit on every Swift platform. These hexadecimal bit patterns
        # make the resource-identity assertion exact without a loose epsilon.
        "basis_f64_bits": [
            [f"0x{int(component):016x}" for component in row]
            for row in np.ascontiguousarray(basis, dtype="<f8").view(np.uint64)
        ],
        "rgb_samples": common.jsonable(RGB_SAMPLES),
        "raw_cases": raw_cases(),
        "pipeline_cases": [
            run_pipeline_case(case, images) for case in PIPELINE_CASES
        ],
    }


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", default=common.DEFAULT_OUT, help="fixture output directory")
    args = parser.parse_args(argv)
    os.makedirs(args.out, exist_ok=True)
    path = os.path.join(os.path.abspath(args.out), FIXTURE_NAME)
    common._write_json(path, build())
    size = os.path.getsize(path)
    if size >= MAX_FIXTURE_BYTES:
        raise RuntimeError(f"fixture is {size} bytes; the limit is {MAX_FIXTURE_BYTES}")
    print(f"wrote {path}: {size} bytes ({size / 1024:.1f} KiB)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

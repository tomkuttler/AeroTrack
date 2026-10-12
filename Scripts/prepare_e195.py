#!/usr/bin/env python3
"""Derive the white first-generation E195 from the bundled E195-E2."""

from prepare_e190 import convert


if __name__ == "__main__":
    # The E195's longer cabin retains more of the donor on both sides of the
    # wing. The small aft reduction is spread across the original window row.
    convert("E195.usdz", 38.66, (268, 319, 279.3, 1.34), (91, 152, None, 0.49))

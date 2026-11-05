"""Build the bundled airport catalog from the public-domain OurAirports CSVs."""

import argparse
import csv
import json
import math
from collections import defaultdict
from pathlib import Path


AIRPORT_SIZES = {"large_airport": 0, "medium_airport": 1, "small_airport": 2}


def optional_int(value):
    try:
        return int(value)
    except ValueError:
        return None


def build_catalog(airports_path, runways_path):
    runways_by_airport = defaultdict(list)
    with runways_path.open(encoding="utf-8-sig", newline="") as source:
        for row in csv.DictReader(source):
            if row["closed"] == "1":
                continue
            runway = {
                "id": int(row["id"]),
                "ends": "/".join(end for end in (row["le_ident"], row["he_ident"]) if end),
                "lengthFeet": optional_int(row["length_ft"]),
                "surface": row["surface"] or None,
            }
            runways_by_airport[int(row["airport_ref"])].append(
                {key: value for key, value in runway.items() if value is not None}
            )

    airports = []
    with airports_path.open(encoding="utf-8-sig", newline="") as source:
        for row in csv.DictReader(source):
            size = AIRPORT_SIZES.get(row["type"])
            if size is None:
                continue
            try:
                latitude = float(row["latitude_deg"])
                longitude = float(row["longitude_deg"])
            except ValueError:
                continue
            if not (math.isfinite(latitude) and math.isfinite(longitude)
                    and -90 <= latitude <= 90 and -180 <= longitude <= 180):
                continue
            airport_id = int(row["id"])
            airport = {
                "id": airport_id,
                "identifier": row["ident"],
                "name": row["name"],
                "latitude": round(latitude, 6),
                "longitude": round(longitude, 6),
                "size": size,
                "iata": row["iata_code"] or None,
                "icao": row["icao_code"] or None,
                "municipality": row["municipality"] or None,
                "country": row["iso_country"],
                "elevationFeet": optional_int(row["elevation_ft"]),
                "runways": runways_by_airport.get(airport_id),
            }
            airports.append({key: value for key, value in airport.items() if value is not None})
    if not airports:
        raise ValueError("No active land airports found in the source CSV.")
    return sorted(airports, key=lambda airport: airport["id"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("airports", type=Path)
    parser.add_argument("runways", type=Path)
    parser.add_argument("output", type=Path, nargs="?", default=Path("AeroTrack/Supporting/Airports.json"))
    args = parser.parse_args()
    airports = build_catalog(args.airports, args.runways)
    with args.output.open("w", encoding="utf-8") as output:
        output.write("[\n")
        output.write(",\n".join(json.dumps(airport, ensure_ascii=False, separators=(",", ":")) for airport in airports))
        output.write("\n]\n")
    print(f"Wrote {len(airports):,} airports to {args.output}")


if __name__ == "__main__":
    main()

"""Judges one package's coverage report against its floor. Called by scripts/coverage.sh.

    coverage_report.py --json J --root R --package P --floors F [--file-threshold N]
    coverage_report.py --check-floors --root R --floors F

Exit code: 0 at or above the floor, 1 below it, 2 the report or the floors file is wrong.
The last line of a package's output is its summary, unless the exit code is 2.
"""
import argparse
import glob
import json
import os
import sys

METRICS = ("lines", "functions", "regions")


class ConfigError(Exception):
    pass


def read_floors(path):
    """{package: (lines, regions)}; both are None for a '-' line."""
    floors = {}
    with open(path, encoding="utf-8") as handle:
        for number, line in enumerate(handle, 1):
            fields = line.split("#", 1)[0].split()
            if not fields:
                continue
            bad = ConfigError("%s:%d: malformed line: %s" % (path, number, line.strip()))
            if len(fields) != 3 or fields[0] in floors:
                raise bad
            name, values = fields[0], fields[1:]
            if values == ["-", "-"]:
                floors[name] = (None, None)
                continue
            try:
                lines, regions = float(values[0]), float(values[1])
            except ValueError:
                raise bad
            # Also refuses "nan", which no percentage would ever be below.
            if not (0 <= lines <= 100 and 0 <= regions <= 100):
                raise bad
            floors[name] = (lines, regions)
    return floors


def check_floors(root, path):
    stale = [name for name in read_floors(path)
             if not os.path.isfile(os.path.join(root, "Packages", name, "Package.swift"))]
    if stale:
        raise ConfigError("floor lines for packages that do not exist: " + ", ".join(stale))
    return 0


def percent(pair):
    covered, count = pair
    return covered * 100.0 / count if count else None


def shown(value):
    return "-" if value is None else "%.2f" % value


def judge(report, root, package, floors_path, threshold):
    floors = read_floors(floors_path)
    if package not in floors:
        raise ConfigError("%s has no floor line in %s" % (package, floors_path))

    package_dir = os.path.join(os.path.realpath(root), "Packages", package)
    sources = os.path.realpath(os.path.join(package_dir, "Sources")) + "/"
    with open(report, encoding="utf-8") as handle:
        data = json.load(handle)

    # A report also lists dependencies' sources and the test files, so its totals are not used.
    totals = {metric: [0, 0] for metric in METRICS}
    seen = set()
    low = []
    for export in data["data"]:
        for entry in export["files"]:
            path = os.path.realpath(entry["filename"])
            if not path.startswith(sources):
                continue
            seen.add(path)
            for metric in METRICS:
                totals[metric][0] += entry["summary"][metric]["covered"]
                totals[metric][1] += entry["summary"][metric]["count"]
            lines = entry["summary"]["lines"]
            value = percent((lines["covered"], lines["count"]))
            if value is not None and value < threshold:
                missed = lines["count"] - lines["covered"]
                low.append((missed, os.path.relpath(path, package_dir), lines["covered"], lines["count"]))

    for missed, path, covered, count in sorted(low, key=lambda item: (-item[0], item[1])):
        print("  %s  %d/%d  missed %d" % (path, covered, count, missed))

    on_disk = glob.glob(os.path.join(glob.escape(sources), "**", "*.swift"), recursive=True)
    absent = sorted(os.path.relpath(path, package_dir)
                    for path in on_disk if os.path.realpath(path) not in seen)
    if absent:
        print("  not in the report: " + ", ".join(absent))

    line_floor, region_floor = floors[package]
    executable = totals["lines"][1] > 0
    if line_floor is None:
        if executable:
            raise ConfigError("%s now has executable lines: set a floor" % package)
        print("%s  no executable lines  ok" % package)
        return 0
    if not executable:
        raise ConfigError("%s has a numeric floor but no executable lines" % package)

    values = {metric: percent(totals[metric]) for metric in METRICS}
    below = False
    for metric, floor in (("lines", line_floor), ("regions", region_floor)):
        if values[metric] is not None and values[metric] < floor:
            below = True
            print("  %s: %s %.2f%% is below the floor of %s%%" % (package, metric, values[metric], floor))

    print("%s  lines %s  functions %s  regions %s  %s" % (
        package, shown(values["lines"]), shown(values["functions"]), shown(values["regions"]),
        "BELOW" if below else "ok"))
    return 1 if below else 0


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--check-floors", action="store_true")
    parser.add_argument("--json")
    parser.add_argument("--root", required=True)
    parser.add_argument("--package")
    parser.add_argument("--floors", required=True)
    parser.add_argument("--file-threshold", type=float, default=95.0)
    args = parser.parse_args()
    if args.check_floors:
        return check_floors(args.root, args.floors)
    if not args.json or not args.package:
        parser.error("--json and --package are required")
    return judge(args.json, args.root, args.package, args.floors, args.file_threshold)


if __name__ == "__main__":
    # An uncaught exception would exit with 1, which means "below the floor".
    try:
        sys.exit(main())
    except ConfigError as error:
        print("error: %s" % error, file=sys.stderr)
    except Exception as error:
        print("error: %s: %s" % (type(error).__name__, error), file=sys.stderr)
    sys.exit(2)

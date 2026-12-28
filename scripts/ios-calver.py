"""Read the checked-in iOS release identity, or advance it once before tagging.

python scripts/ios-calver.py --advance     # new release in Shanghai time
python scripts/ios-calver.py --rebuild     # same release, new upload build
python scripts/ios-calver.py --display     # e.g. 26.1225.2(138)

CI and local rebuilds read the same value. Rerunning CI never consumes a release.
"""

import argparse
from datetime import datetime, timedelta, timezone
from pathlib import Path
import re

PROJECT = Path(__file__).resolve().parents[1] / "src/ios/Psyche.xcodeproj/project.pbxproj"
SHANGHAI = timezone(timedelta(hours=8))


def read_setting(project: str, key: str) -> str:
    values = set(re.findall(rf"\b{key} = ([0-9.]+);", project))
    if len(values) != 1:
        raise SystemExit(f"Expected one consistent {key} for all configurations and extensions")
    return values.pop()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    change = parser.add_mutually_exclusive_group()
    change.add_argument("--advance", action="store_true")
    change.add_argument("--rebuild", action="store_true")
    output = parser.add_mutually_exclusive_group()
    output.add_argument("--display", action="store_true")
    output.add_argument("--build", action="store_true")
    args = parser.parse_args()

    project = PROJECT.read_bytes().decode("utf-8")
    version = read_setting(project, "MARKETING_VERSION")
    build = int(read_setting(project, "CURRENT_PROJECT_VERSION"))
    if not re.fullmatch(r"\d{2}\.\d{4}\.[1-9]\d*", version):
        raise SystemExit("Expected YY.MMDD.N in the Xcode project")
    if args.advance or args.rebuild:
        updated = version
        if args.advance:
            today = datetime.now(SHANGHAI).strftime("%y.%m%d")
            day, sequence = version.rsplit(".", 1)
            if day > today:
                raise SystemExit(f"The latest release date {day} is later than today {today}")
            updated = f"{today}.{int(sequence) + 1 if today == day else 1}"
        project = project.replace(f"MARKETING_VERSION = {version};", f"MARKETING_VERSION = {updated};")
        project = project.replace(f"CURRENT_PROJECT_VERSION = {build};", f"CURRENT_PROJECT_VERSION = {build + 1};")
        PROJECT.write_bytes(project.encode("utf-8"))
        version, build = updated, build + 1
    if args.build:
        print(build)
    elif args.display or args.advance or args.rebuild:
        print(f"{version}({build})")
    else:
        print(version)


if __name__ == "__main__":
    main()

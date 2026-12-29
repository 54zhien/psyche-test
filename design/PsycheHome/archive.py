"""Package one standalone SwiftUI target for Cloud or Xcode. No Git or network access."""
from hashlib import sha256
from pathlib import Path
from subprocess import run
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

source = Path(__file__).resolve().parent
run(["node", str(source / "sync.cjs")], cwd=source, check=True)

project = source / "PsycheHome.xcodeproj"
swift = sorted((source / "Sources").glob("*.swift"))
inputs = [
    project / "project.pbxproj",
    project / "xcshareddata/xcschemes/PsycheHome.xcscheme",
    source / "Bloub-LICENSE.txt",
    *swift,
]
target = source.parents[1] / "build/PsycheHome/PsycheHome.zip"
target.parent.mkdir(parents=True, exist_ok=True)
with ZipFile(target, "w") as archive:
    for path in inputs:
        entry = ZipInfo("PsycheHome/" + path.relative_to(source).as_posix())
        entry.compress_type = ZIP_DEFLATED
        entry.external_attr = 0o100644 << 16
        archive.writestr(entry, path.read_bytes())

with ZipFile(target) as archive:
    if len(archive.infolist()) != len(inputs):
        raise ValueError("Unexpected file count in source package")
    for path in inputs:
        name = "PsycheHome/" + path.relative_to(source).as_posix()
        if archive.read(name) != path.read_bytes():
            raise ValueError(f"Archive differs from {path.name}")
print(target)
print("SHA256", sha256(target.read_bytes()).hexdigest())

# An optional single attachment for clients with no folder upload. Retain
# each source verbatim so native and Cloud edits can be compared directly.
license_lines = (source / "Bloub-LICENSE.txt").read_text(encoding="utf-8").splitlines()
bundle = target.with_suffix(".swift")
with bundle.open("wb") as merged:
    merged.write(b"// PsycheHome / single-file export. Edit Sources/ in the project.\n")
    for line in license_lines:
        merged.write(("// " + line + "\n").encode("utf-8"))
    for path in swift:
        merged.write(("\n// MARK: - " + path.name + "\n\n").encode("utf-8"))
        merged.write(path.read_bytes())
        merged.write(b"\n")
print(bundle)
print("SHA256", sha256(bundle.read_bytes()).hexdigest())

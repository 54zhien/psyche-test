"""Offline gates for Swift UI code. Run from the repository root with unittest."""
from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[2]
IOS = ROOT / "src/ios"
VIEWS = IOS / "Views"
DESIGN = VIEWS / "DesignSystem"
RETIRED = (
    "design/PsycheCatalog",
    "design/PsycheHome",
    "design/PsycheLiquid",
    "src/ios/Views/DesignSystem/Catalog",
    "src/ios/Views/DesignSystem/PsycheDesignGallery.swift",
    "src/ios/Views/Chat/AIChatView/Support/ChatColors.swift",
)
MIGRATED = {"Settings", "ContentView", "MCP", "Skills", "Providers", "Rootfs", "Sync", "Alarms"}
LEGACY = re.compile(r"ChatColors|PsycheSettingsPalette|PsycheSettingsHairline|PsycheDesignGallery|PsycheCatalog")
MATERIAL = re.compile(r"\.\s*(?:ultraThin|thin|regular|thick)Material\b")
# Only a complete literal argument is forbidden. Keep expressions such as 12 * scale.
NUMBER = (r"[-+]?(?:0[xX][\da-fA-F_]+|0[bB][01_]+|0[oO][0-7_]+"
          r"|\d[\d_]*(?:\.[\d_]+)?(?:[eE][+-]?[\d_]+)?)\s*(?=[,)])")
RADIUS = re.compile(r"\bRoundedRectangle\s*\(\s*cornerRadius\s*:\s*" + NUMBER)
FONT = re.compile(r"\.\s*font\s*\(\s*\.\s*system\s*\(\s*size\s*:\s*" + NUMBER)


def swift_code(source):
    """Mask comments and literal text, keeping line numbers and interpolation code."""
    result = []
    tokens = re.compile(r'//[^\n]*|/\*|#*(?:"""|")|[()]')
    comment = re.compile(r"/\*|\*/")

    def mask(start, end):
        result.append(" " + "\n" * source.count("\n", start, end))

    def scan(start, depth=0):
        pos = start
        while match := tokens.search(source, pos):
            pos = match.end()
            token = match.group()
            if token in ("(", ")"):
                if depth:
                    depth += 1 if token == "(" else -1
                    if not depth:
                        result.append(source[start:pos])
                        return pos
                continue
            result.append(source[start:match.start()])
            if token == "/*":
                level = 1
                while level and (part := comment.search(source, pos)):
                    level += 1 if part.group() == "/*" else -1
                    pos = part.end()
                mask(match.start(), pos)
            elif token.startswith("//"):
                mask(match.start(), pos)
            else:
                # Keep a placeholder so .modifier("title") still has one argument.
                result.append('""')
                hashes = token.rstrip('"')
                end = token[len(hashes):] + hashes
                marker = re.compile(re.escape("\\" + hashes) + r"(.)|" + re.escape(end), re.S)
                literal = match.start()
                while part := marker.search(source, pos):
                    pos = part.end()
                    if part.group() == end:
                        break
                    if part[1] == "(":
                        mask(literal, pos - 1)
                        result.append("(")
                        pos = literal = scan(pos, 1)
                mask(literal, pos)
            start = pos
        result.append(source[start:])
        return len(source)

    scan(0)
    return "".join(result)


def blocks(code):
    """Yield headers and bodies at this brace depth only."""
    start = depth = 0
    for brace in re.finditer(r"[{}]", code):
        if brace.group() == "{":
            if not depth:
                opening = brace.start()
            depth += 1
        else:
            depth -= 1
            if not depth:
                yield code[start:opening], code[opening + 1:brace.start()]
                start = brace.end()


DECL = re.compile(
    r"\b(?:(private|fileprivate)\s+)?"
    r"(?:(?:final|static|nonisolated|mutating|indirect|@\w+(?:\([^)]*\))?)\s+)*"
    r"(struct|enum|class|protocol|extension|func)\s+(?:SwiftUI\.)?`?(\w+)`?"
)


def design_symbols(sources):
    types, methods = {}, {}
    for path, code in sources.items():
        for header, body in blocks(code):
            decl = DECL.search(header)
            if not decl or decl[1]:
                continue
            kind, name = decl[2], decl[3]
            if kind == "extension" and name == "View":
                for signature, implementation in blocks(body):
                    method = DECL.search(signature)
                    if method and not method[1] and method[2] == "func":
                        params = tuple(arguments(signature[method.end():].split("(", 1)[1]))
                        methods[method[3], params] = (path, signature + implementation)
            elif kind not in ("extension", "func"):
                types[name] = (path, header[decl.end():] + "\n" + body)
    return types, methods


def arguments(text, start=0):
    """Split a Swift parameter or argument list without splitting nested calls."""
    depth = 0
    for item in re.compile(r"[,(){}\[\]]").finditer(text, start):
        token = item.group()
        if not depth and token in ",)":
            arg = text[start:item.start()].strip()
            if arg:
                yield arg
            if token == ")":
                return
            start = item.end()
        if token in "([{":
            depth += 1
        elif token in ")]}":
            depth -= 1


def view_calls(code, methods, *, implicit=False):
    """Use argument labels so one overload cannot keep another alive."""
    calls = set()
    prefix = r"(?<![\w.])" if implicit else r"\.\s*"
    for key in methods:
        name, params = key
        labels = []
        for param in params:
            label = re.sub(r"@\w+\s+", "", param.split(":")[0]).split()[0]
            labels.append((label, "=" in param))
        for call in re.finditer(prefix + r"`?" + re.escape(name) + r"`?\s*([({])", code):
            if call[1] == "{":
                if labels and "->" in params[-1] and all(optional for _, optional in labels[:-1]):
                    calls.add(key)
                    break
                continue
            actual = [m[1] if (m := re.match(r"(\w+)\s*:", arg)) else "_"
                      for arg in arguments(code, call.end())]
            index = 0
            for label, optional in labels:
                if index < len(actual) and actual[index] == label:
                    index += 1
                elif not optional:
                    break
            else:
                if index == len(actual):
                    calls.add(key)
                    break
    return calls


def live_symbols(production, types, methods):
    """Follow type dependencies from production roots, never from a dead island."""
    # Constructors, static members, conformances, annotated / generic types and casts.
    # A declaration, a matching argument label or an enum case alone is not a use.
    type_use = re.compile(
        r"(?<![\w.])(\w+)\b(?=\s*[.({<])"
        r"|(?:[:<\[,&=\\]|->|\b(?:as[?!]?|is|some|any|inout)\s)\s*(\w+)\b(?!\s*:)"
    )

    def references(code):
        code = re.sub(r"\b(?:struct|enum|class|protocol|extension|func|typealias|var|let|case)\s+\w+", "", code)
        return types.keys() & {m[1] or m[2] for m in type_use.finditer(code)}

    calls = view_calls(production, methods)
    if missing := methods.keys() - calls:
        # A View can invoke its own modifiers without an explicit self.
        # Ignore declarations and unrelated free functions with the same name.
        view_context = re.compile(r"\bextension\s+(?:SwiftUI\.)?View\b"
                                  r"|\b(?:struct|class|enum|extension)\s+\w+[^{}]*:\s*(?:SwiftUI\.)?View\b")
        bodies = "\n".join(body for header, body in blocks(production) if view_context.search(header))
        calls.update(view_calls(re.sub(r"\bfunc\s+`?\w+`?", "", bodies), missing, implicit=True))
    direct = references(production)
    live = direct.copy()
    pending = [types[name][1] for name in direct] + [methods[key][1] for key in calls]
    while pending:
        dependencies = references(pending.pop()) - live
        live.update(dependencies)
        pending.extend(types[name][1] for name in dependencies)
    return direct, live, calls


class DesignSystemHygieneTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.sources = {
            p: swift_code(p.read_text(encoding="utf-8"))
            for p in sorted(IOS.rglob("*.swift"))
            if p.relative_to(IOS).parts[0] not in {"PsycheTests", "PsycheUITests", "PsycheTestHost"}
        }
        cls.ui = {p: code for p, code in cls.sources.items()
                  if p.relative_to(IOS).parts[0] in ("Views", "Agent")}
        cls.migrated = {p: code for p, code in cls.ui.items()
                        if VIEWS in p.parents and (p.relative_to(VIEWS).parts[0] in MIGRATED
                                                  or p.match("Views/Chat/ToolLiveSheet*.swift"))}

    def test_production_references(self):
        types, methods = design_symbols({p: s for p, s in self.ui.items() if DESIGN in p.parents})
        self.assertTrue(types, "No DesignSystem types discovered")
        self.assertTrue(methods, "No View extension methods discovered")
        production = "\n".join(s for p, s in self.sources.items() if DESIGN not in p.parents)
        _, live, calls = live_symbols(production, types, methods)
        unused = [f"{types[t][0].relative_to(ROOT)}: {t}" for t in types.keys() - live]
        for key in methods.keys() - calls:
            unused.append(f"{methods[key][0].relative_to(ROOT)}: View.{key[0]}({', '.join(key[1])})")
        self.assertFalse(unused, "Unreachable DesignSystem API:\n" + "\n".join(sorted(unused)))

    def test_retired_paths_stay_deleted(self):
        for path in RETIRED:
            with self.subTest(path=path):
                self.assertFalse((ROOT / path).exists(), path)

    def assert_clean(self, sources, pattern):
        self.assertTrue(sources, "Empty scan scope")
        hits = [f"{p.relative_to(ROOT)}:{code.count(chr(10), 0, match.start()) + 1}: {match.group()}"
                for p, code in sources.items() for match in pattern.finditer(code)]
        self.assertFalse(hits, "\n" + "\n".join(hits))

    def test_no_legacy_names(self):
        # Retired names must disappear even from comments and Objective-C sources.
        self.assert_clean({p: p.read_text(encoding="utf-8")
                           for root in (VIEWS, IOS / "Agent") for p in root.rglob("*")
                           if p.is_file() and p.suffix in {".swift", ".h", ".m", ".mm", ".metal", ".txt"}}, LEGACY)

    def test_materials_stay_in_design_system(self):
        self.assert_clean({p: s for p, s in self.ui.items() if DESIGN not in p.parents}, MATERIAL)

    def test_no_literal_corner_radius(self):
        self.assert_clean(self.migrated, RADIUS)

    def test_no_literal_font_size(self):
        self.assert_clean(self.migrated, FONT)


class SwiftScannerTests(unittest.TestCase):
    def test_only_production_roots_and_their_dependencies_count(self):
        source = swift_code("""
            struct Card { struct Nested {} }
            final class Model { let badge = Badge() }
            enum Badge {}
            protocol Orphan {}
            struct Left { var peer: Right }
            struct Right { var peer: Left }
            private struct Storage {}
            fileprivate final class Cache {}
            private extension View { func hidden() {} }
            extension View {
                private func helper() {}
                func decorate(in shape: Shape) { Model() }
                func decorate(radius: CGFloat = 2) {}
            }
        """)
        types, methods = design_symbols({"fixture.swift": source})
        self.assertEqual(set(types), {"Card", "Model", "Badge", "Orphan", "Left", "Right"})
        self.assertEqual(len(methods), 2)
        production = swift_code(r'''
            // Left()
            /* outer /* Right() */ Orphan.self */
            let text = #"""Orphan.self and .decorate(radius: 2)"""#
            let escaped = "quote \" Left()"
            let real = "\(Card().decorate(in: Shape(x: 1, y: 2)))"
            func decorate(radius: CGFloat) {}
        ''')
        direct, live, calls = live_symbols(production, types, methods)
        self.assertEqual(direct, {"Card"})
        self.assertEqual(live, {"Card", "Model", "Badge"})
        self.assertEqual(calls, {("decorate", ("in shape: Shape",))})

    def test_implicit_view_call_requires_a_view_context(self):
        _, methods = design_symbols({"style.swift": "extension View { func style() {} }"})
        ordinary = "func style() {} \nstruct Other { func run() { style() } }"
        self.assertFalse(live_symbols(ordinary, {}, methods)[2])
        for header in ("extension View", "struct Example: SwiftUI.View"):
            _, _, calls = live_symbols(header + " { var body: some View { style() } }", {}, methods)
            self.assertEqual(calls, {("style", ())})

    def test_literal_arguments_and_dynamic_expressions(self):
        for pattern, prefix in ((RADIUS, "RoundedRectangle(\ncornerRadius: "),
                                (FONT, ".font( .system(\nsize: ")):
            self.assertRegex(swift_code(prefix + "/* note */ 12.5, style: .continuous)"), pattern)
            self.assertNotRegex(prefix + "12 * scale)", pattern)
            self.assertNotRegex(prefix + "FontSettings.scaled(12))", pattern)
        self.assertRegex(swift_code("fill(.\n regularMaterial)"), MATERIAL)
        self.assertNotRegex(swift_code('Text(".thinMaterial") // .thickMaterial'), MATERIAL)


if __name__ == "__main__":
    unittest.main()

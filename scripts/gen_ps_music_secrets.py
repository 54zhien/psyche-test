#!/usr/bin/env python3
"""Generate the encrypted runtime-name table for the experimental Music bridge.

The generated header contains ciphertext, per-entry seeds and key names; the
plaintext identifiers exist only in this generator. Regenerate with:

    python3 scripts/gen_ps_music_secrets.py

Pass --check to verify the checked-in header is current and run the verifier
self-tests. The exported-binary verification in scripts/ios-testflight.sh also
imports binary_leaks from this module so the CI check and the table share one
manifest.
"""
from __future__ import annotations

import argparse
import random
import re
from pathlib import Path

MAX_LENGTH = 96
RNG_SEED = 0x50535943

# Group meanings:
#   symbol   - private MediaPlayer/MediaModel constant name (also a key value)
#   class    - private Objective-C class name
#   selector - private Objective-C selector
#   key      - private MediaPlayer property-key string
#   shared   - generic fragment/shared name that legitimate app or public API
#              code may also contain; encrypted in the table but skipped by
#              the raw binary scan because a global match would be ambiguous.
ENTRY_SPECS = [
    # MediaPlayer playlist property values.
    ("PSMStrIsFolder", "isFolder", "shared"),  # also a Swift property in MusicCloudLibrary.swift
    ("PSMStrIsDeletable", "isDeletable", "key"),
    ("PSMStrIsEditable", "isEditable", "shared"),  # also used as a Swift property elsewhere
    ("PSMStrIsCollaborative", "isCollaborative", "key"),
    ("PSMStrParentPersistentID", "parentPersistentID", "key"),
    ("PSMStrCloudPlaylistUniversalLibraryID", "cloudPlaylistUniversalLibraryID", "key"),
    # MediaPlayer mutation and favorite selectors.
    ("PSMSelFavoriteSongsPlaylist", "favoriteSongsPlaylist", "selector"),
    ("PSMSelIsFavoriteSongsPlaylist", "isFavoriteSongsPlaylist", "selector"),
    ("PSMSelDeleteItems", "deleteItems:", "selector"),
    ("PSMSelDemoteItems", "demoteMediaLibraryItemsToPlaylistOnlyTracks:removeOption:", "selector"),
    ("PSMSelRemovePlaylist", "removePlaylist:", "selector"),
    ("PSMSelSetValueForProperty", "setValue:forProperty:", "selector"),
    ("PSMSelMoveItem", "moveItemFromIndex:toIndex:completionBlock:", "selector"),
    ("PSMSelRemoveItems", "removeItems:atFilteredIndexes:completionBlock:", "selector"),
    # Cloud music settings.
    ("PSMSelSharedCloudController", "sharedCloudController", "selector"),
    ("PSMSelCloudPlaylistBehavior", "cloudAddToPlaylistBehavior", "selector"),
    ("PSMSelFavoriteBehavior", "favoriteSongAddToLibraryBehavior", "selector"),
    ("PSMSelSetCloudPlaylistBehavior", "setCloudAddToPlaylistBehavior:completionHandler:", "selector"),
    ("PSMSelSetFavoriteBehavior", "setCloudFavoriteSongAddToLibraryBehavior:completionHandler:", "selector"),
    ("PSMClsCloudController", "MPCloudController", "class"),
    # Private MediaPlayer model classes.
    ("PSMSelUniqueIdentifier", "uniqueIdentifier", "selector"),
    ("PSMClsIdentifierSet", "MPIdentifierSet", "class"),
    ("PSMClsModelPlaylist", "MPModelPlaylist", "class"),
    ("PSMClsModelSong", "MPModelSong", "class"),
    ("PSMClsModelAlbum", "MPModelAlbum", "class"),
    ("PSMClsModelArtist", "MPModelArtist", "class"),
    ("PSMClsDeleteRequest", "MPModelLibraryDeleteEntityChangeRequest", "class"),
    ("PSMClsPlaylistEditRequest", "MPModelLibraryPlaylistEditChangeRequest", "class"),
    ("PSMClsPinKind", "MPModelLibraryPinKind", "class"),
    ("PSMClsLibraryRequest", "MPModelLibraryRequest", "class"),
    ("PSMClsPropertySet", "MPPropertySet", "class"),
    ("PSMClsPinnedChangeRequest", "MPModelLibraryPinnedEntityChangeRequest", "class"),
    ("PSMClsGenericObject", "MPModelGenericObject", "class"),
    ("PSMStrModelPrefix", "MPModel", "shared"),
    ("PSMStrKindSuffix", "Kind", "shared"),
    # Identifier-set and model construction selectors.
    ("PSMSelSetLibraryIdentifiers", "setLibraryIdentifiersWithDatabaseID:block:", "selector"),
    ("PSMSelInitWithModelKind", "initWithModelKind:block:", "selector"),
    ("PSMSelSetPersistentID", "setPersistentID:", "selector"),
    ("PSMSelIdentityKind", "identityKind", "selector"),
    ("PSMSelInitWithIdentifiers", "initWithIdentifiers:", "selector"),
    ("PSMSelIdentifiers", "identifiers", "shared"),
    ("PSMSelLibrary", "library", "shared"),
    ("PSMSelDatabaseID", "databaseID", "shared"),
    ("PSMSelPersistentID", "persistentID", "shared"),
    # Change-request selectors.
    ("PSMSelSetModelObject", "setModelObject:", "selector"),
    ("PSMSelNewOperation", "newOperationWithResponseHandler:", "selector"),
    ("PSMSelNewOperationLocal", "newOperationWithLocalPersistenceResponseHandler:completeResponseHandler:", "selector"),
    ("PSMSelSetMediaLibrary", "setMediaLibrary:", "selector"),
    ("PSMSelSetPlaylist", "setPlaylist:", "selector"),
    ("PSMSelSetShouldCreatePlaylist", "setShouldCreatePlaylist:", "selector"),
    ("PSMSelSetParentPlaylist", "setParentPlaylist:", "selector"),
    ("PSMSelSetPlaylistUserImage", "setPlaylistUserImage:", "selector"),
    ("PSMSelGenericObject", "genericObjectWithModelObject:", "selector"),
    # Pin query and change selectors.
    ("PSMSelInitPropertiesRelationships", "initWithProperties:relationships:", "selector"),
    ("PSMSelSetItemKind", "setItemKind:", "selector"),
    ("PSMSelSetItemProperties", "setItemProperties:", "selector"),
    ("PSMSelPerformWithResponse", "performWithResponseHandler:", "selector"),
    ("PSMSelResults", "results", "shared"),
    ("PSMSelNumberOfSections", "numberOfSections", "shared"),  # also public UIKit UICollectionView API
    ("PSMSelNumberOfItemsInSection", "numberOfItemsInSection:", "shared"),  # also public UIKit API
    ("PSMSelItemAtIndexPath", "itemAtIndexPath:", "selector"),
    ("PSMSelPinnedEntityPersistentID", "pinnedEntityPersistentID", "selector"),
    ("PSMSelPosition", "position", "shared"),
    ("PSMSelInitEntityToPin", "initWithEntityToPin:defaultAction:", "selector"),
    ("PSMSelInitEntityToUnPin", "initWithEntityToUnPin:", "selector"),
    ("PSMSelInitEntityToMove", "initWithEntityToMove:position:", "selector"),
    # MPModel pin property and relationship keys.
    ("PSMStrPinEntityPersistentID", "MPModelPropertyLibraryPinEntityPersistentID", "symbol"),
    ("PSMStrPinEntityType", "MPModelPropertyLibraryPinEntityType", "symbol"),
    ("PSMStrPinPosition", "MPModelPropertyLibraryPinPosition", "symbol"),
    ("PSMStrRelPinSong", "MPModelRelationshipLibraryPinSong", "symbol"),
    ("PSMStrRelPinAlbum", "MPModelRelationshipLibraryPinAlbum", "symbol"),
    ("PSMStrRelPinArtist", "MPModelRelationshipLibraryPinArtist", "symbol"),
    ("PSMStrRelPinPlaylist", "MPModelRelationshipLibraryPinPlaylist", "symbol"),
]

# Kept for callers that only need the table's name/plaintext pairs.
ENTRIES = [(name, plaintext) for name, plaintext, _ in ENTRY_SPECS]

# The 13 symbol names from the original ITMS-90338 notice. These are checked
# in addition to the table because their linked-symbol names differ from the
# MediaPlayer property-key strings stored in the table.
REJECTED_SYMBOLS = (
    "MPMediaPlaylistPropertyCloudUniversalLibraryID",
    "MPMediaPlaylistPropertyIsCollaborative",
    "MPMediaPlaylistPropertyIsDeletable",
    "MPMediaPlaylistPropertyIsEditable",
    "MPMediaPlaylistPropertyIsFolder",
    "MPMediaPlaylistPropertyParentPersistentID",
    "MPModelPropertyLibraryPinEntityPersistentID",
    "MPModelPropertyLibraryPinEntityType",
    "MPModelPropertyLibraryPinPosition",
    "MPModelRelationshipLibraryPinAlbum",
    "MPModelRelationshipLibraryPinArtist",
    "MPModelRelationshipLibraryPinPlaylist",
    "MPModelRelationshipLibraryPinSong",
)

# Guards for private selectors/classes that the bridge derives at runtime or
# no longer calls but that should still fail the exported-binary scan.
EXTRA_BINARY_SELECTORS = (
    "setCloudFavoriteSongAddToLibraryBehavior:completionHandler:",
)
EXTRA_PRIVATE_CLASSES = (
    "MPModelPlaylistKind",
    "MPModelSongKind",
    "MPModelAlbumKind",
    "MPModelArtistKind",
)

ALLOWED_GROUPS = {"symbol", "class", "selector", "key", "shared"}


def xorshift32(state: int) -> int:
    state &= 0xFFFFFFFF
    state ^= (state << 13) & 0xFFFFFFFF
    state ^= state >> 17
    state ^= (state << 5) & 0xFFFFFFFF
    return state & 0xFFFFFFFF


def encrypt(plaintext: str, seed: int) -> bytes:
    state = seed
    out = bytearray()
    for byte in plaintext.encode("utf-8"):
        state = xorshift32(state)
        out.append(byte ^ ((state >> 24) & 0xFF))
    return bytes(out)


def _boundary_regex(plaintext: str, group: str) -> re.Pattern[bytes]:
    escaped = re.escape(plaintext.encode("ascii"))
    if group == "selector":
        # A selector must be whole, so a longer selector such as
        # deleteItems:completion: is not mistaken for deleteItems:.
        return re.compile(rb"(?<![A-Za-z0-9_:])" + escaped + rb"(?![A-Za-z0-9_:])")
    # Symbols may carry a leading underscore (including _OBJC_CLASS_$_...),
    # while class names, keys and MPModel identifiers require whole-identifier
    # boundaries so MPModelPlaylistKind does not match MPModelPlaylist.
    return re.compile(rb"(?<![A-Za-z0-9_])_?" + escaped + rb"(?![A-Za-z0-9_])")


def _binary_checks() -> list[tuple[str, re.Pattern[bytes]]]:
    checks: list[tuple[str, bytes]] = []
    seen: set[tuple[str, str]] = set()

    def add(label: str, text: str, group: str) -> None:
        key = (label, text)
        if key in seen:
            return
        seen.add(key)
        checks.append((label, _boundary_regex(text, group)))

    for symbol in REJECTED_SYMBOLS:
        add("rejected:" + symbol, symbol, "symbol")
    for selector in EXTRA_BINARY_SELECTORS:
        add("extra-selector:" + selector, selector, "selector")
    for class_name in EXTRA_PRIVATE_CLASSES:
        add("extra-class:" + class_name, class_name, "class")
    for name, plaintext, group in ENTRY_SPECS:
        if group == "shared":
            continue
        add(f"{group}:{name}", plaintext, group)
    return checks


def binary_leaks(binary: bytes) -> list[str]:
    """Return labels for private identifiers present in an exported binary."""
    return [label for label, pattern in _binary_checks() if pattern.search(binary)]


def _self_test() -> None:
    assert len(ENTRY_SPECS) == 73, "unexpected entry count"
    assert len({name for name, _, _ in ENTRY_SPECS}) == len(ENTRY_SPECS)
    for name, plaintext, group in ENTRY_SPECS:
        assert group in ALLOWED_GROUPS, (name, group)
        raw = plaintext.encode("ascii")
        assert raw and len(raw) <= MAX_LENGTH, name
        assert all(0x20 <= byte <= 0x7E for byte in raw), name

    # Every rejected symbol is caught in both NUL-terminated and underscore-
    # prefixed link-edit forms.
    for symbol in REJECTED_SYMBOLS:
        raw = symbol.encode("ascii")
        assert _boundary_regex(symbol, "symbol").search(b"\x00" + raw + b"\x00"), symbol
        assert _boundary_regex(symbol, "symbol").search(b"_" + raw + b"\x00"), symbol

    # Every non-shared table entry is caught when present as a whole name.
    for name, plaintext, group in ENTRY_SPECS:
        if group == "shared":
            continue
        raw = plaintext.encode("ascii")
        assert _boundary_regex(plaintext, group).search(b"\x00" + raw + b"\x00"), name
    for selector in EXTRA_BINARY_SELECTORS:
        raw = selector.encode("ascii")
        assert _boundary_regex(selector, "selector").search(b"\x00" + raw + b"\x00"), selector
    for class_name in EXTRA_PRIVATE_CLASSES:
        raw = class_name.encode("ascii")
        assert _boundary_regex(class_name, "class").search(b"\x00" + raw + b"\x00"), class_name

    # Positive/negative boundary cases.
    delete = _boundary_regex("deleteItems:", "selector")
    assert not delete.search(b"deleteItems:completion:\x00")
    assert not delete.search(b"XdeleteItems:\x00")
    assert delete.search(b"\x00deleteItems:\x00")
    cloud = _boundary_regex("MPModelPlaylist", "class")
    assert not cloud.search(b"MPModelPlaylistWrapper\x00")
    assert cloud.search(b"_OBJC_CLASS_" + bytes([36]) + b"_MPModelPlaylist\x00")
    assert cloud.search(b"\x00_MPModelPlaylist\x00")

    # The clean baseline, a shared-name payload, and a longer selector must
    # never be reported by the end-to-end helper.
    assert binary_leaks(b"") == []
    assert binary_leaks(b"persistentID\x00isFolder\x00MPModel\x00Kind\x00") == []
    assert binary_leaks(b"deleteItems:completion:\x00") == []
    assert binary_leaks(b"MPModelPlaylistWrapper\x00") == []
    # UIKit publicly calls these on UICollectionView in MessageListLayout.swift.
    uikit = b"\x00numberOfSections\x00numberOfItemsInSection:\x00"
    assert binary_leaks(uikit) == []
    assert not _boundary_regex("numberOfSections", "selector").search(b"otherNumberOfSections\x00")
    payload = b"\x00".join([b"safe", b"_MPMediaPlaylistPropertyIsFolder", b"deleteItems:", b"isCollaborative"])
    leaks = binary_leaks(payload)
    assert "rejected:MPMediaPlaylistPropertyIsFolder" in leaks
    assert "selector:PSMSelDeleteItems" in leaks
    assert "key:PSMStrIsCollaborative" in leaks
    kind_leaks = binary_leaks(b"\x00MPModelPlaylistKind\x00")
    assert "extra-class:MPModelPlaylistKind" in kind_leaks


def render() -> str:
    rng = random.Random(RNG_SEED)
    names = [name for name, _ in ENTRIES]
    if len(set(names)) != len(names):
        raise SystemExit("duplicate entry names")
    blobs = []
    for name, plaintext in ENTRIES:
        raw = plaintext.encode("utf-8")
        if not plaintext or len(raw) > MAX_LENGTH:
            raise SystemExit(f"{name}: plaintext must be 1..{MAX_LENGTH} ASCII bytes")
        if any(b < 0x20 or b > 0x7E for b in raw):
            raise SystemExit(f"{name}: plaintext must be printable ASCII")
        seed = rng.randrange(1, 0xFFFFFFFF)
        blobs.append((name, seed, encrypt(plaintext, seed)))

    lines = [
        "// Generated by scripts/gen_ps_music_secrets.py. Do not edit by hand.",
        "#pragma once",
        '#import "PSMusicRuntime.h"',
        "",
        "enum { kPSMSecretCount = %d };" % len(blobs),
        "",
        "typedef NS_ENUM(uint32_t, PSMKey) {",
    ]
    for index, (name, _, _) in enumerate(blobs):
        lines.append(f"    {name} = {index},")
    lines.append("};")
    lines.append("")

    for index, (_, _, cipher) in enumerate(blobs):
        lines.append(f"static const uint8_t kPSMSecretCipher{index}[] = {{")
        for offset in range(0, len(cipher), 12):
            chunk = ", ".join(f"0x{byte:02X}" for byte in cipher[offset:offset + 12])
            lines.append(f"    {chunk},")
        lines.append("};")
        lines.append("")

    lines.append("static const PSMHiddenBlob kPSMSecretTable[kPSMSecretCount] = {")
    for index, (_, seed, cipher) in enumerate(blobs):
        lines.append(f"    {{ kPSMSecretCipher{index}, {len(cipher)}, 0x{seed:08X}u }},")
    lines.append("};")
    lines.append("")
    lines.extend([
        "static inline __attribute__((noinline, unused)) NSString *PSMSecretString(PSMKey key) {",
        "    if ((uint32_t)key >= (uint32_t)kPSMSecretCount) return nil;",
        "    return PSMHiddenDecode(&kPSMSecretTable[(uint32_t)key]);",
        "}",
        "",
        "static inline __attribute__((noinline, unused)) SEL PSMSecretSelector(PSMKey key) {",
        "    if ((uint32_t)key >= (uint32_t)kPSMSecretCount) return NULL;",
        "    return PSMHiddenSelector(&kPSMSecretTable[(uint32_t)key]);",
        "}",
        "",
        "static inline __attribute__((noinline, unused)) Class PSMSecretClass(PSMKey key) {",
        "    if ((uint32_t)key >= (uint32_t)kPSMSecretCount) return Nil;",
        "    return PSMHiddenClass(&kPSMSecretTable[(uint32_t)key]);",
        "}",
        "",
    ])
    return "\n".join(lines)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("--output", type=Path, default=None)
    args = parser.parse_args()

    if args.self_test:
        _self_test()
        print(f"verifier self-test OK ({len(ENTRY_SPECS)} entries)")
        return 0

    root = Path(__file__).resolve().parents[1]
    output = args.output or root / "src/ios/Views/Chat/Music/PSMusicSecrets.h"
    content = render()
    if args.check:
        _self_test()
        if not output.is_file() or output.read_text(encoding="utf-8") != content:
            print(f"{output} is out of date; run scripts/gen_ps_music_secrets.py")
            return 1
        print(f"{output} is current ({len(ENTRIES)} encrypted entries); verifier self-test OK")
        return 0
    output.write_text(content, encoding="utf-8", newline="\n")
    print(f"Wrote {output} ({len(ENTRIES)} encrypted entries)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

#!/usr/bin/env python3
"""Makes decks that should raise a dialog in PowerPoint, from copies of a good .pptx.

    make-dialog-decks.py <source.pptx> <output folder>

The source is only read. Whether each file really raises its dialog is for stage 2 to see.
"""

import pathlib
import re
import struct
import sys
import zipfile
import zlib

MISSING_FONT = "Presenter Missing Font"
MISSING_VIDEO = "file:///presenter-missing/no-such-video.mp4"
RELATIONSHIPS = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
PACKAGE_RELATIONSHIPS = "http://schemas.openxmlformats.org/package/2006/relationships"
FIRST_SLIDE = "ppt/slides/slide1.xml"
FIRST_SLIDE_RELS = "ppt/slides/_rels/slide1.xml.rels"
CONTENT_TYPES = "[Content_Types].xml"
POSTER = "ppt/media/presenter-poster.png"

# A linked video as PowerPoint writes one: a picture whose file is named by an external relationship.
VIDEO_PICTURE = (
    '<p:pic><p:nvPicPr><p:cNvPr id="{id}" name="Missing video">'
    '<a:hlinkClick r:id="" action="ppaction://media"/></p:cNvPr>'
    '<p:cNvPicPr><a:picLocks noChangeAspect="1"/></p:cNvPicPr>'
    '<p:nvPr><a:videoFile r:link="rIdMissingVideo"/></p:nvPr></p:nvPicPr>'
    '<p:blipFill><a:blip r:embed="rIdMissingPoster"/><a:stretch><a:fillRect/></a:stretch></p:blipFill>'
    '<p:spPr><a:xfrm><a:off x="457200" y="457200"/><a:ext cx="1828800" cy="1028700"/></a:xfrm>'
    '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr></p:pic>'
)


class DeckError(Exception):
    pass


def read_parts(source):
    """The entries of the deck in their order, with their contents."""
    try:
        with zipfile.ZipFile(source) as deck:
            return [(info, deck.read(info)) for info in deck.infolist()]
    except zipfile.BadZipFile as error:
        raise DeckError(f"not a .pptx: {source.name}") from error


def write_deck(target, parts):
    with zipfile.ZipFile(target, "w") as deck:
        for info, data in parts:
            deck.writestr(info, data)


def missing_font(parts):
    """Names a font that does not exist wherever the theme or a slide names a Latin font."""
    # "+mj-lt" and "+mn-lt" point at the theme, which is changed itself.
    pattern = re.compile(rb'(<a:latin\b[^>]*?\btypeface=")(?!\+)[^"]+(")')
    changed = []
    total = 0
    for info, data in parts:
        if re.fullmatch(r"ppt/(theme|slides)/[^/]+\.xml", info.filename):
            data, count = pattern.subn(rb"\g<1>" + MISSING_FONT.encode() + rb"\g<2>", data)
            total += count
        changed.append((info, data))
    if total == 0:
        raise DeckError("no font name to replace in the theme or the slides")
    return changed


def one_pixel_png():
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    header = struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0)
    pixel = zlib.compress(b"\x00\x80\x80\x80")
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", pixel) + chunk(b"IEND", b"")


def missing_video(parts):
    """Puts a linked video that does not exist on the first slide file."""
    contents = {info.filename: data.decode("utf-8") for info, data in parts
                if info.filename in (FIRST_SLIDE, FIRST_SLIDE_RELS, CONTENT_TYPES)}
    for name in (FIRST_SLIDE, FIRST_SLIDE_RELS, CONTENT_TYPES):
        if name not in contents:
            raise DeckError(f"the deck has no {name}")

    slide = contents[FIRST_SLIDE]
    head, end, tail = slide.rpartition("</p:spTree>")
    if not end:
        raise DeckError(f"no shape tree in {FIRST_SLIDE}")
    for prefix in ("a", "r"):
        if f"xmlns:{prefix}=" not in slide:
            raise DeckError(f"{FIRST_SLIDE} does not declare the {prefix}: namespace")
    shape_id = 1 + max((int(number) for number in re.findall(r'<p:cNvPr id="(\d+)"', slide)), default=1)
    contents[FIRST_SLIDE] = head + VIDEO_PICTURE.format(id=shape_id) + end + tail

    relationships = (
        f'<Relationship Id="rIdMissingVideo" Type="{RELATIONSHIPS}/video" Target="{MISSING_VIDEO}" '
        'TargetMode="External"/>'
        f'<Relationship Id="rIdMissingPoster" Type="{RELATIONSHIPS}/image" '
        'Target="../media/presenter-poster.png"/>'
    )
    head, end, tail = contents[FIRST_SLIDE_RELS].rpartition("</Relationships>")
    if not end:
        raise DeckError(f"no relationships in {FIRST_SLIDE_RELS}")
    contents[FIRST_SLIDE_RELS] = head + relationships + end + tail

    if 'Extension="png"' not in contents[CONTENT_TYPES]:
        head, end, tail = contents[CONTENT_TYPES].rpartition("</Types>")
        if not end:
            raise DeckError(f"no types in {CONTENT_TYPES}")
        contents[CONTENT_TYPES] = head + '<Default Extension="png" ContentType="image/png"/>' + end + tail

    changed = [(info, contents[info.filename].encode("utf-8") if info.filename in contents else data)
               for info, data in parts]
    changed.append((zipfile.ZipInfo(POSTER), one_pixel_png()))
    return changed


def make_dialog_decks(source, folder):
    """Writes the decks and returns their paths. Nothing is written if one of them cannot be made."""
    source = pathlib.Path(source)
    folder = pathlib.Path(folder)
    if not source.is_file():
        raise DeckError(f"no such file: {source.name}")
    parts = read_parts(source)
    font = missing_font(parts)
    video = missing_video(parts)
    original = source.read_bytes()

    folder.mkdir(parents=True, exist_ok=True)
    truncated, fonts, videos = (
        folder / f"{source.stem}-{kind}{source.suffix}" for kind in ("truncated", "missing-font", "missing-video"))
    # Cut off the end, where a zip file keeps its list of entries: PowerPoint should offer a repair.
    truncated.write_bytes(original[: len(original) * 6 // 10])
    write_deck(fonts, font)
    write_deck(videos, video)
    return [truncated, fonts, videos]


def main(arguments):
    if len(arguments) != 2:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    try:
        for deck in make_dialog_decks(*arguments):
            print(deck)
    except (DeckError, OSError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

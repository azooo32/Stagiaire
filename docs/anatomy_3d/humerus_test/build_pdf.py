"""Build the humerus test PDF used to develop the 3D widget feature.

Usage (from this folder):
    python build_pdf.py

Outputs:
    humerus_test.pdf  - 3-page A4 lecture about the humerus
    widgets.json      - rects of the figure boxes (PDF points, top-left origin)
                        ready to become rows of `pdf_3d_widgets`.

Requires: reportlab, pymupdf, pillow.
"""

import json
from pathlib import Path

import pymupdf
from reportlab.lib.colors import HexColor, white
from reportlab.lib.enums import TA_LEFT
from reportlab.lib.pagesizes import A4
from reportlab.lib.styles import ParagraphStyle
from reportlab.platypus import Paragraph, Table, TableStyle
from reportlab.pdfgen import canvas

HERE = Path(__file__).resolve().parent
ASSETS = HERE / "assets"
OUT_PDF = HERE / "humerus_test.pdf"
OUT_TMP = HERE / "_humerus_test_raster.pdf"
OUT_JSON = HERE / "widgets.json"

PAGE_W, PAGE_H = A4  # 595.28 x 841.89 pt

BRAND = HexColor("#5B35F5")
BRAND_SOFT = HexColor("#F1EDFF")
INK = HexColor("#1F1B2E")
MUTED = HexColor("#6B6880")
LINE = HexColor("#D9D4F2")

H1 = ParagraphStyle("h1", fontName="Helvetica-Bold", fontSize=13, leading=16,
                    textColor=BRAND, spaceAfter=4)
BODY = ParagraphStyle("body", fontName="Helvetica", fontSize=9.6, leading=13.2,
                      textColor=INK, alignment=TA_LEFT)
BULLET = ParagraphStyle("bullet", parent=BODY, leftIndent=10, bulletIndent=0,
                        spaceAfter=3)
SMALL = ParagraphStyle("small", parent=BODY, fontSize=7.6, leading=9.6,
                       textColor=MUTED)
CAPTION = ParagraphStyle("caption", parent=BODY, fontSize=8, leading=10,
                         textColor=MUTED)
CELL = ParagraphStyle("cell", parent=BODY, fontSize=8.4, leading=10.6)
CELL_B = ParagraphStyle("cellb", parent=CELL, fontName="Helvetica-Bold")

# Widget boxes, top-left origin, PDF points: (x, y, w, h).
BOX_FIG1 = (350.0, 88.0, 205.0, 392.0)   # page 1, anterior (Gray 207)
BOX_FIG2 = (40.0, 78.0, 150.0, 476.0)    # page 2, posterior (Gray 208)
BOX_FIG3 = (40.0, 78.0, 150.0, 344.0)    # page 3, muscles anterior (SVG)
BOX_FIG4 = (200.0, 78.0, 150.0, 344.0)   # page 3, muscles posterior (SVG)


def rl_y(top: float, height: float = 0.0) -> float:
    """Top-left y (PDF points) -> reportlab bottom-left y of the item's bottom."""
    return PAGE_H - top - height


def header(c: canvas.Canvas, title: str, subtitle: str, big: bool) -> None:
    h = 68 if big else 52
    c.setFillColor(BRAND)
    c.rect(0, PAGE_H - h, PAGE_W, h, stroke=0, fill=1)
    c.setFillColor(white)
    c.setFont("Helvetica-Bold", 24 if big else 16)
    c.drawString(40, PAGE_H - (38 if big else 30), title)
    c.setFont("Helvetica", 9.5)
    c.drawString(40, PAGE_H - (55 if big else 44), subtitle)


def footer(c: canvas.Canvas, page: int, total: int) -> None:
    c.setStrokeColor(LINE)
    c.setLineWidth(0.6)
    c.line(40, 34, PAGE_W - 40, 34)
    c.setFillColor(MUTED)
    c.setFont("Helvetica", 7.5)
    c.drawString(40, 22, "Stagiaire - Humerus test lecture (3D widget development)")
    c.drawRightString(PAGE_W - 40, 22, f"{page} / {total}")


def figure_box(c: canvas.Canvas, box, caption: str) -> None:
    """Rounded frame for a figure. The 3D widget will cover exactly this rect."""
    x, y, w, h = box
    c.setFillColor(HexColor("#FFFFFF"))
    c.setStrokeColor(LINE)
    c.setLineWidth(1)
    c.roundRect(x, rl_y(y, h), w, h, 10, stroke=1, fill=1)
    # small "3D" marker in the corner, so the box is identifiable on paper too
    c.setFillColor(BRAND_SOFT)
    c.roundRect(x + w - 34, rl_y(y + 8, 15), 26, 15, 7, stroke=0, fill=1)
    c.setFillColor(BRAND)
    c.setFont("Helvetica-Bold", 7.5)
    c.drawCentredString(x + w - 21, rl_y(y + 8, 15) + 4.3, "3D")
    p = Paragraph(caption, CAPTION)
    _, ph = p.wrap(w, 40)
    p.drawOn(c, x, rl_y(y + h + 4, ph))


def fit_rect(box, img_w: float, img_h: float, pad: float = 10.0):
    """Fit an image (aspect preserved) inside the box, centered. Top-left coords."""
    x, y, w, h = box
    aw, ah = w - 2 * pad, h - 2 * pad - 10  # keep room for the 3D marker
    s = min(aw / img_w, ah / img_h)
    dw, dh = img_w * s, img_h * s
    return (x + (w - dw) / 2, y + 10 + pad + (ah - dh) / 2, dw, dh)


def draw_image(c: canvas.Canvas, path: Path, box, pad: float = 10.0) -> None:
    from PIL import Image

    with Image.open(path) as im:
        iw, ih = im.size
    ix, iy, iw2, ih2 = fit_rect(box, iw, ih, pad)
    c.drawImage(str(path), ix, rl_y(iy, ih2), iw2, ih2, mask="auto")


def flow(c: canvas.Canvas, items, x: float, top: float, width: float) -> float:
    """Draw paragraphs top-down. Returns the new top (y after the last item)."""
    y = top
    for it in items:
        _, h = it.wrap(width, 2000)
        it.drawOn(c, x, rl_y(y, h))
        y += h + getattr(it.style, "spaceAfter", 0) if hasattr(it, "style") else h
    return y


def bullets(texts):
    return [Paragraph(t, BULLET, bulletText="•") for t in texts]


def page1(c: canvas.Canvas) -> None:
    header(c, "THE HUMERUS",
           "Upper limb osteology  -  test lecture for interactive 3D boxes", big=True)

    figure_box(c, BOX_FIG1,
               "<b>Fig. 1</b> - Left humerus, anterior view. "
               "In the app this box switches between 2D and 3D.")
    draw_image(c, ASSETS / "gray207_anterior.png", BOX_FIG1)

    items = [
        Paragraph("Overview", H1),
        Paragraph(
            "The humerus is the longest and largest bone of the upper limb. "
            "Proximally it articulates with the <b>glenoid cavity</b> of the scapula "
            "(glenohumeral / shoulder joint). Distally it articulates with the "
            "<b>radius</b> and <b>ulna</b> (elbow joint). It has a proximal end, "
            "a shaft and a distal end.", BODY),
        Paragraph("&nbsp;", BODY),
        Paragraph("Proximal end", H1),
        *bullets([
            "<b>Head</b> - smooth, about one third of a sphere; faces medially, "
            "upward and backward to meet the glenoid cavity.",
            "<b>Anatomical neck</b> - slight constriction around the head; gives "
            "attachment to the capsule of the shoulder joint.",
            "<b>Greater tubercle</b> - on the lateral side; three facets for "
            "<b>supraspinatus</b>, <b>infraspinatus</b> and <b>teres minor</b>.",
            "<b>Lesser tubercle</b> - on the anterior surface; insertion of "
            "<b>subscapularis</b>.",
            "<b>Intertubercular (bicipital) groove</b> - between the tubercles; "
            "carries the tendon of the long head of biceps. Lateral lip: pectoralis "
            "major. Floor: latissimus dorsi. Medial lip: teres major.",
            "<b>Surgical neck</b> - narrow part just below the tubercles; a common "
            "fracture site, closely related to the <b>axillary nerve</b> and the "
            "posterior circumflex humeral vessels.",
        ]),
    ]
    flow(c, items, 40, 92, 292)

    # "Where is it?" panel
    top, h = 528, 248
    c.setFillColor(BRAND_SOFT)
    c.roundRect(40, rl_y(top, h), PAGE_W - 80, h, 12, stroke=0, fill=1)
    orient = (52, top + 12, 170, h - 24)
    draw_image(c, ASSETS / "bp3d_orientation.jpg", orient, pad=0)
    items = [
        Paragraph("Where is it?", H1),
        Paragraph(
            "The humerus forms the skeleton of the arm, between the shoulder and "
            "the elbow (left humerus shown in red).", BODY),
        Paragraph("&nbsp;", BODY),
        Paragraph("How to tell the side", H1),
        *bullets([
            "The <b>head</b> faces <b>medially</b>.",
            "The <b>lesser tubercle</b> and the intertubercular groove face "
            "<b>anteriorly</b>.",
            "The deep <b>olecranon fossa</b> is on the <b>posterior</b> surface "
            "of the distal end.",
        ]),
    ]
    flow(c, items, 238, top + 16, PAGE_W - 40 - 238 - 14)
    footer(c, 1, 3)


def page2(c: canvas.Canvas) -> None:
    header(c, "THE HUMERUS  -  Shaft & Distal End",
           "Posterior view, borders, fossae and nerve relations", big=False)

    figure_box(c, BOX_FIG2, "<b>Fig. 2</b> - Left humerus, posterior view.")
    draw_image(c, ASSETS / "gray208_posterior.png", BOX_FIG2)

    x, w = 210, PAGE_W - 40 - 210
    items = [
        Paragraph("Shaft", H1),
        *bullets([
            "Three borders (anterior, lateral, medial) and three surfaces "
            "(anterolateral, anteromedial, posterior).",
            "<b>Deltoid tuberosity</b> - rough area on the middle of the lateral "
            "surface; insertion of <b>deltoid</b>.",
            "<b>Radial (spiral) groove</b> - runs obliquely across the posterior "
            "surface; lodges the <b>radial nerve</b> and the profunda brachii "
            "vessels. Lateral head of triceps arises above it, medial head below it.",
            "<b>Nutrient foramen</b> - near the middle of the anteromedial surface; "
            "the canal is directed toward the elbow.",
        ]),
        Paragraph("&nbsp;", BODY),
        Paragraph("Distal end", H1),
        *bullets([
            "<b>Capitulum</b> - rounded lateral articular surface for the head of "
            "the radius.",
            "<b>Trochlea</b> - pulley-shaped medial articular surface for the "
            "trochlear notch of the ulna.",
            "<b>Coronoid fossa</b> (anterior, above the trochlea) receives the "
            "coronoid process of the ulna in full flexion. <b>Radial fossa</b> "
            "(anterior, above the capitulum) receives the head of the radius.",
            "<b>Olecranon fossa</b> (posterior) receives the olecranon of the ulna "
            "in extension.",
            "<b>Medial epicondyle</b> - prominent; common flexor origin. The "
            "<b>ulnar nerve</b> runs in a groove behind it.",
            "<b>Lateral epicondyle</b> - common extensor origin.",
            "<b>Supracondylar ridges</b> - the lateral ridge gives origin to "
            "brachioradialis and extensor carpi radialis longus.",
        ]),
    ]
    flow(c, items, x, 78, w)

    # Nerve table across the bottom
    rows = [
        [Paragraph("Region of humerus", CELL_B), Paragraph("Nerve at risk", CELL_B),
         Paragraph("Typical deficit after injury", CELL_B)],
        [Paragraph("Surgical neck", CELL), Paragraph("Axillary", CELL),
         Paragraph("Weak deltoid and teres minor; sensory loss over the "
                   "\"regimental badge\" area", CELL)],
        [Paragraph("Radial groove (mid-shaft)", CELL), Paragraph("Radial", CELL),
         Paragraph("Wrist drop; sensory loss on the lateral dorsum of the hand",
                   CELL)],
        [Paragraph("Supracondylar region", CELL),
         Paragraph("Median (with brachial artery)", CELL),
         Paragraph("Weak forearm flexors and thenar muscles; risk of Volkmann "
                   "ischaemic contracture", CELL)],
        [Paragraph("Behind medial epicondyle", CELL), Paragraph("Ulnar", CELL),
         Paragraph("Weak intrinsic hand muscles; claw hand", CELL)],
    ]
    t = Table(rows, colWidths=[125, 110, PAGE_W - 80 - 235])
    t.setStyle(TableStyle([
        ("BACKGROUND", (0, 0), (-1, 0), BRAND_SOFT),
        ("LINEBELOW", (0, 0), (-1, -1), 0.5, LINE),
        ("VALIGN", (0, 0), (-1, -1), "TOP"),
        ("TOPPADDING", (0, 0), (-1, -1), 4),
        ("BOTTOMPADDING", (0, 0), (-1, -1), 4),
    ]))
    title = Paragraph("Nerves in direct contact with the humerus", H1)
    _, th = title.wrap(PAGE_W - 80, 100)
    top = 600
    title.drawOn(c, 40, rl_y(top, th))
    _, tbh = t.wrap(PAGE_W - 80, 400)
    t.drawOn(c, 40, rl_y(top + th + 6, tbh))
    footer(c, 2, 3)


def page3(c: canvas.Canvas) -> None:
    header(c, "THE HUMERUS  -  Muscle Attachments",
           "Origins in blue, insertions in red", big=False)

    figure_box(c, BOX_FIG3, "<b>Fig. 3</b> - Anterior view.")
    figure_box(c, BOX_FIG4, "<b>Fig. 4</b> - Posterior view.")
    # The SVG figures are placed later as vectors (see place_vectors()).

    x, w = 366, PAGE_W - 40 - 366
    def legend(pairs):
        return [Paragraph(f"<b>{k}</b>&nbsp;&nbsp;{v}", CELL) for k, v in pairs]

    items = [
        Paragraph("Fig. 3 - anterior", H1),
        *legend([
            ("A", "Supraspinatus"), ("B", "Latissimus dorsi"),
            ("C", "Pectoralis major"), ("D", "Deltoid"), ("E", "Brachioradialis"),
            ("F", "Extensor carpi radialis longus"), ("G", "Common extensor tendon"),
            ("H", "Subscapularis"), ("I", "Teres major"), ("J", "Coracobrachialis"),
            ("K", "Brachialis"), ("L", "Pronator teres"),
            ("M", "Common flexor tendon"),
        ]),
        Paragraph("&nbsp;", BODY),
        Paragraph("Fig. 4 - posterior", H1),
        *legend([
            ("N", "Infraspinatus"), ("O", "Teres minor"),
            ("P1", "Triceps, lateral head"), ("P2", "Triceps, medial head"),
            ("Q", "Anconeus"), ("R", "Common flexor tendon / flexor carpi ulnaris"),
        ]),
    ]
    flow(c, items, x, 80, w)

    items = [
        Paragraph("Quick self-test", H1),
        Paragraph("1. Which muscle inserts into the lesser tubercle?", BODY),
        Paragraph("2. Which nerve is at risk in a fracture of the surgical neck?", BODY),
        Paragraph("3. What lies in the radial groove?", BODY),
        Paragraph("4. Which part of the humerus articulates with the head of the "
                  "radius?", BODY),
        Paragraph("5. Which fossa receives the olecranon in extension?", BODY),
        Paragraph("&nbsp;", BODY),
        Paragraph("<i>Answers: 1 subscapularis - 2 axillary nerve - 3 radial nerve "
                  "and profunda brachii vessels - 4 capitulum - 5 olecranon "
                  "fossa.</i>", SMALL),
    ]
    flow(c, items, 40, 452, PAGE_W - 80)

    credits = [
        Paragraph("Credits and licences", H1),
        Paragraph(
            "Fig. 1 and Fig. 2: H. Gray, <i>Anatomy of the Human Body</i> (1918), "
            "public domain, via Wikimedia Commons. "
            "Orientation figure (page 1): \"Left humerus - anterior view\" by "
            "Anatomography (BodyParts3D, DBCLS), CC BY-SA 2.1 JP. "
            "Fig. 3: \"Human left humerus - anterior view - muscles Ori Ins\", "
            "originally by Addicted04, modified by was_a_bee and jppialasse, "
            "CC BY-SA 3.0. Fig. 4: \"Human left humerus - posterior view - muscles "
            "Ori Ins\", originally by BDB, modified by jppialasse, CC BY-SA 3.0. "
            "3D model in the app: Z-Anatomy (CC BY-SA 4.0), derived from "
            "BodyParts3D (CC BY-SA 2.1 JP).", SMALL),
    ]
    flow(c, credits, 40, 640, PAGE_W - 80)
    footer(c, 3, 3)


def place_vectors() -> None:
    """Overlay the two SVG figures as vectors (crisp at any zoom)."""
    doc = pymupdf.open(OUT_TMP)
    page = doc[2]
    for svg, box in (("muscles_anterior.svg", BOX_FIG3),
                     ("muscles_posterior.svg", BOX_FIG4)):
        src = pymupdf.open(ASSETS / svg)
        pdf_bytes = src.convert_to_pdf()
        src.close()
        vec = pymupdf.open("pdf", pdf_bytes)
        r = vec[0].rect
        ix, iy, iw, ih = fit_rect(box, r.width, r.height)
        page.show_pdf_page(pymupdf.Rect(ix, iy, ix + iw, iy + ih), vec, 0)
        vec.close()
    doc.set_metadata({
        "title": "The Humerus - test lecture",
        "author": "Stagiaire",
        "subject": "Humerus osteology; test document for 3D widgets",
    })
    doc.save(OUT_PDF, garbage=3, deflate=True)
    doc.close()
    OUT_TMP.unlink()


def write_widgets_json() -> None:
    def w(page, box, view, figure, image_from_pdf=True):
        x, y, bw, bh = box
        return {
            "page_number": page,
            "x": x, "y": y, "w": bw, "h": bh,
            "figure": figure,
            "model_slug": "humerus-left",
            "default_mode": "2d",
            "image_url": None if image_from_pdf else "",
            "config": {"start_view": view},
        }

    data = {
        "coordinate_system": "PDF points, origin top-left, page size 595.28 x 841.89",
        "pdf": OUT_PDF.name,
        "widgets": [
            w(1, BOX_FIG1, "anterior", "Fig. 1 - anterior (Gray 207)"),
            w(2, BOX_FIG2, "posterior", "Fig. 2 - posterior (Gray 208)"),
            w(3, BOX_FIG3, "anterior", "Fig. 3 - muscle attachments, anterior"),
            w(3, BOX_FIG4, "posterior", "Fig. 4 - muscle attachments, posterior"),
        ],
    }
    OUT_JSON.write_text(json.dumps(data, indent=2), encoding="utf-8")


def main() -> None:
    c = canvas.Canvas(str(OUT_TMP), pagesize=A4)
    for build in (page1, page2, page3):
        build(c)
        c.showPage()
    c.save()
    place_vectors()
    write_widgets_json()
    print(f"wrote {OUT_PDF.name} ({OUT_PDF.stat().st_size // 1024} KB) and {OUT_JSON.name}")


if __name__ == "__main__":
    main()

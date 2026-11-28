# Writes a small PDF with real text on each page (for the screenshot test of search inside PDFs).
#   python3 make-test-pdf.py out.pdf "Page one text" "Page two text" ...
import sys

args = sys.argv[1:]
# --wide makes 16:9 slide pages (960 x 540) instead of Letter pages.
wide = args[0] == "--wide"
if wide:
    args = args[1:]
out_path, pages = args[0], args[1:]
box = "0 0 960 540" if wide else "0 0 612 792"
top = 440 if wide else 680
n = len(pages)
objs = [
    "<< /Type /Catalog /Pages 2 0 R >>",
    "<< /Type /Pages /Kids [%s] /Count %d >>" % (" ".join("%d 0 R" % (4 + 2 * i) for i in range(n)), n),
    "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
]
for i, text in enumerate(pages):
    stream = "BT /F1 40 Tf 60 %d Td (%s) Tj ET" % (top, text)
    objs.append("<< /Type /Page /Parent 2 0 R /MediaBox [%s] "
                "/Resources << /Font << /F1 3 0 R >> >> /Contents %d 0 R >>" % (box, 5 + 2 * i))
    objs.append("<< /Length %d >>\nstream\n%s\nendstream" % (len(stream), stream))

data = b"%PDF-1.4\n"
offsets = []
for k, o in enumerate(objs):
    offsets.append(len(data))
    data += ("%d 0 obj\n%s\nendobj\n" % (k + 1, o)).encode()
xref = len(data)
data += ("xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1)).encode()
for o in offsets:
    data += ("%010d 00000 n \n" % o).encode()
data += ("trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, xref)).encode()
open(out_path, "wb").write(data)

# Makes the PDFs in a folder smaller by re-saving big pictures inside them at screen quality
# (text and drawings stay sharp). A file is only replaced when it really gets smaller.
#   python shrink-pdfs.py <folder>
import os
import sys
import pymupdf

folder = sys.argv[1]
before = after = 0
for root, _, files in os.walk(folder):
    for name in files:
        if not name.lower().endswith(".pdf"):
            continue
        path = os.path.join(root, name)
        size = os.path.getsize(path)
        before += size
        tmp = path + ".shrink"
        try:
            doc = pymupdf.open(path)
            if doc.needs_pass:
                after += size
                continue
            # Pictures above 220 dpi are re-saved at 170 dpi as JPEG quality 75.
            doc.rewrite_images(dpi_threshold=220, dpi_target=170, quality=75)
            doc.save(tmp, garbage=3, deflate=True)
            doc.close()
            new = os.path.getsize(tmp)
            if new < size * 0.95:
                os.replace(tmp, path)
                after += new
            else:
                os.remove(tmp)
                after += size
        except Exception as e:  # keep the original if anything goes wrong
            print("kept", name, "-", e)
            if os.path.exists(tmp):
                os.remove(tmp)
            after += size
print("PDFs: %.0f MB -> %.0f MB" % (before / 1048576, after / 1048576))

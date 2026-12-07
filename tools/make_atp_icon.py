"""Render the ATP lettermark for the app header and Windows icon resources."""

import struct
from pathlib import Path

from PySide6.QtCore import QBuffer, QIODevice, QRectF, Qt
from PySide6.QtGui import QColor, QImage, QLinearGradient, QPainter, QPainterPath


STATIC = Path(__file__).resolve().parent.parent / "server" / "static"


def polygon(path, points):
    path.moveTo(*points[0])
    for point in points[1:]:
        path.lineTo(*point)
    path.closeSubpath()


def draw_logo(size):
    image = QImage(size, size, QImage.Format.Format_ARGB32_Premultiplied)
    image.fill(Qt.GlobalColor.transparent)
    with QPainter(image) as painter:
        painter.setRenderHint(QPainter.RenderHint.Antialiasing)
        painter.scale(size / 32, size / 32)
        painter.setPen(Qt.PenStyle.NoPen)

        amber = QLinearGradient(3, 0, 26, 32)
        amber.setColorAt(0.0, QColor("#ffcb69"))
        amber.setColorAt(1.0, QColor("#ed982b"))
        painter.setBrush(amber)
        painter.drawRoundedRect(QRectF(0.75, 0.75, 30.5, 30.5), 6.25, 6.25)

        letters = QPainterPath()
        # A and P use cutouts so their counters show the same amber as the tile.
        polygon(letters, [(3, 22), (6.3, 10), (8.9, 10), (12.2, 22), (9.7, 22),
                          (9.1, 19.7), (6, 19.7), (5.4, 22)])
        polygon(letters, [(6.6, 17.5), (8.5, 17.5), (7.55, 13.5)])
        polygon(letters, [(11.3, 10), (20.5, 10), (20.5, 12.4), (17.15, 12.4),
                          (17.15, 22), (14.65, 22), (14.65, 12.4), (11.3, 12.4)])
        polygon(letters, [(21.65, 10), (27.1, 10), (29, 11.9), (29, 16.1), (27.1, 18),
                          (24.1, 18), (24.1, 22), (21.65, 22)])
        polygon(letters, [(24.1, 12.3), (26.1, 12.3), (26.6, 12.8), (26.6, 15.2),
                          (26.1, 15.7), (24.1, 15.7)])
        painter.fillPath(letters, QColor("#161318"))
    return image


def png_bytes(image):
    buffer = QBuffer()
    buffer.open(QIODevice.OpenModeFlag.WriteOnly)
    if not image.save(buffer, "PNG"):
        raise OSError("Could not encode the ATP logo")
    return bytes(buffer.data())


def main():
    (STATIC / "atp.png").write_bytes(png_bytes(draw_logo(128)))
    sizes = (16, 20, 24, 32, 40, 48, 64, 96, 128, 256)
    images = [png_bytes(draw_logo(size)) for size in sizes]
    offset = 6 + 16 * len(sizes)
    directory = bytearray(struct.pack("<HHH", 0, 1, len(sizes)))
    for size, image in zip(sizes, images):
        dimension = size % 256
        directory.extend(struct.pack("<BBBBHHII", dimension, dimension, 0, 0, 1, 32, len(image), offset))
        offset += len(image)
    (STATIC / "atp.ico").write_bytes(directory + b"".join(images))


if __name__ == "__main__":
    main()

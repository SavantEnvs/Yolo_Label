// Fuzzes Yolo_Label's per-image YOLO label file (.txt next to each image in the dataset dir) as the
// label_img widget consumes it: loadLabelData() parses it, then showImage() draws every box with the
// class colour/name looked up by label index, and the interactions the GUI offers (zoom/pan, mouse
// drag/draw/remove/relabel, move/resize, undo/redo, gamma) run on the parsed boxes.
//
// Input layout:
//   byte 0      number of classes in the class-names list (0..15), mirroring
//               MainWindow::load_label_list_data (one BOX_COLORS[i % 10] per class)
//   bytes 1-2   widget width/height (odd sizes reach the RGB888 stride path in gammaTransform)
//   byte 3      bit0: show class names; bits 1-3: focused class index
//   bytes 4-27  12 (op, param) pairs driving the widget
//   rest        the label .txt file contents
// Missing header bytes read as 0. State: one QApplication per process (Qt allows only one); a fresh
// widget and a fresh label file per input, so each result depends only on that input.
#include "qt_offscreen.h"
#include "label_img.h"

#include <QImage>
#include <QMouseEvent>
#include <QPointF>

static std::string g_image;

extern "C" int LLVMFuzzerInitialize(int *argc, char ***argv) {
    qt_offscreen_init(argc, argv);
    // A fixed dataset image for the labels to sit on (MainWindow opens the image, then its .txt).
    QImage img(64, 48, QImage::Format_RGB32);
    for (int y = 0; y < img.height(); ++y)
        for (int x = 0; x < img.width(); ++x)
            img.setPixel(x, y, qRgb(x * 4, y * 5, (x ^ y) * 8));
    g_image = g_scratch + "/image.png";
    if (!img.save(QString::fromStdString(g_image), "PNG")) abort();
    return 0;
}

static void send_mouse(label_img &w, QEvent::Type type, QPointF pos, Qt::MouseButton button,
                       Qt::KeyboardModifiers mods) {
    Qt::MouseButtons buttons = (type == QEvent::MouseButtonRelease) ? Qt::NoButton : Qt::MouseButtons(button);
    QMouseEvent ev(type, pos, pos, button, buttons, mods);
    if (type == QEvent::MouseButtonPress) w.mousePressEvent(&ev);
    else if (type == QEvent::MouseButtonRelease) w.mouseReleaseEvent(&ev);
    else w.mouseMoveEvent(&ev);
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
    const size_t kHeader = 28;
    uint8_t hdr[kHeader] = {0};
    memcpy(hdr, data, size < kHeader ? size : kHeader);
    const uint8_t *body = size > kHeader ? data + kHeader : data + size;
    size_t body_size = size > kHeader ? size - kHeader : 0;

    int nclasses = hdr[0] % 16;
    int width = 33 + hdr[1];
    int height = 17 + hdr[2];

    label_img w;
    w.resize(width, height);
    w.m_bVisualizeClassName = hdr[3] & 1;
    for (int i = 0; i < nclasses; ++i) {
        w.m_objList << QString("class_%1").arg(i);
        w.m_drawObjectBoxColor.push_back(label_img::BOX_COLORS[i % 10]);
    }
    w.setFocusObjectLabel((hdr[3] >> 1) & 7);
    w.setContrastGamma(1.0f);

    bool ok = false;
    w.openImage(QString::fromStdString(g_image), ok);
    if (!ok) abort();  // the fixed image must always open

    std::string label = write_scratch(body, body_size, ".txt");
    w.loadLabelData(QString::fromStdString(label));
    unlink(label.c_str());
    w.showImage();

    for (size_t k = 0; k < 12; ++k) {
        uint8_t op = hdr[4 + 2 * k], p = hdr[5 + 2 * k];
        QPointF pos((p & 15) * (width + 20) / 15.0 - 10, (p >> 4) * (height + 20) / 15.0 - 10);
        double d = ((int)p - 128) / 256.0;
        switch (op % 16) {
        case 0: break;
        case 1: w.zoomIn(pos.toPoint()); break;
        case 2: w.zoomOut(pos.toPoint()); break;
        case 3: w.resetZoom(); break;
        case 4: w.moveBox(op >> 4, d, -d / 2); break;
        case 5: w.resizeBox(op >> 4, d, d / 3); break;
        case 6: w.undo(); break;
        case 7: w.redo(); break;
        case 8: w.setContrastGamma(0.1f + (p / 64.0f)); break;
        case 9: send_mouse(w, QEvent::MouseButtonPress, pos, Qt::LeftButton, Qt::NoModifier); break;
        case 10: send_mouse(w, QEvent::MouseMove, pos, Qt::NoButton, Qt::NoModifier); break;
        case 11: send_mouse(w, QEvent::MouseButtonRelease, pos, Qt::LeftButton, Qt::NoModifier); break;
        case 12: send_mouse(w, QEvent::MouseButtonPress, pos, Qt::RightButton, Qt::NoModifier); break;
        case 13:
            w.setFocusObjectLabel(op >> 4);
            send_mouse(w, QEvent::MouseButtonPress, pos, Qt::LeftButton, Qt::AltModifier);
            break;
        case 14: send_mouse(w, QEvent::MouseButtonPress, pos, Qt::LeftButton, Qt::ControlModifier); break;
        case 15:
            if (op & 0x10) w.clearAllBoxes();
            else (void)w.findBoxUnderCursor(QPointF(p / 255.0, (255 - p) / 255.0));
            break;
        }
    }
    w.showImage();
    return 0;
}

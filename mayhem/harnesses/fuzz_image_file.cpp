// Fuzzes the dataset image as Yolo_Label opens it: label_img::openImage() reads the file through
// QImageReader (allocation limit disabled, EXIF auto-transform), scales it to the widget and converts
// it to RGB888; showImage() then gamma-transforms and paints it, also through the zoomed/cropped path.
// The whole input is the image file. State: one QApplication per process; a fresh widget and file
// per input.
#include "qt_offscreen.h"
#include "label_img.h"

#include <QImage>

extern "C" int LLVMFuzzerInitialize(int *argc, char ***argv) {
    qt_offscreen_init(argc, argv);
    return 0;
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
    label_img w;
    w.resize(203, 151);  // width not divisible by 4: RGB888 rows are padded
    w.m_bVisualizeClassName = true;
    for (int i = 0; i < 3; ++i) {
        w.m_objList << QString("class_%1").arg(i);
        w.m_drawObjectBoxColor.push_back(label_img::BOX_COLORS[i]);
    }
    w.setContrastGamma(0.7f);

    std::string path = write_scratch(data, size, "");
    bool ok = false;
    w.openImage(QString::fromStdString(path), ok);
    unlink(path.c_str());
    if (!ok) return 0;

    ObjectLabelingBox box;
    box.label = 1;
    box.box = QRectF(0.25, 0.25, 0.5, 0.4);
    w.m_objBoundingBoxes.push_back(box);

    w.showImage();
    for (int i = 0; i < 3; ++i) w.zoomIn(QPoint(150, 40));
    w.zoomOut(QPoint(10, 140));
    w.setContrastGamma(1.6f);
    w.resetZoom();
    (void)w.getInputImage();
    return 0;
}

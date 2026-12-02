// Shared setup for the label_img harnesses: one offscreen QApplication per process and a
// per-process scratch directory under $TMPDIR (Mayhem mounts the image read-only).
#pragma once
#include <QApplication>
#include <QString>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <unistd.h>

static QApplication *g_app = nullptr;
static std::string g_scratch;

static void qt_offscreen_init(int *argc, char ***argv) {
    setenv("QT_QPA_PLATFORM", "offscreen", 1);
    // Keep stderr readable: Qt warns about every unreadable image and offscreen grabs.
    setenv("QT_LOGGING_RULES", "*.debug=false;*.warning=false", 1);
    const char *tmp = getenv("TMPDIR");
    std::string tmpl = std::string(tmp && *tmp ? tmp : "/tmp") + "/yololabel-XXXXXX";
    std::string buf = tmpl;
    if (!mkdtemp(&buf[0])) { perror("mkdtemp"); abort(); }
    g_scratch = buf;
    static int s_argc = 1;
    static char s_name[] = "fuzz";
    static char *s_argv[] = {s_name, nullptr};
    (void)argc; (void)argv;
    g_app = new QApplication(s_argc, s_argv);
}

// Writes data to a fresh file in the scratch dir; returns its path (caller unlinks).
static std::string write_scratch(const uint8_t *data, size_t size, const char *suffix) {
    std::string path = g_scratch + "/inputXXXXXX" + suffix;
    int fd = mkstemps(&path[0], (int)strlen(suffix));
    if (fd < 0) { perror("mkstemps"); abort(); }
    size_t off = 0;
    while (off < size) {
        ssize_t n = write(fd, data + off, size - off);
        if (n <= 0) { perror("write"); abort(); }
        off += (size_t)n;
    }
    close(fd);
    return path;
}

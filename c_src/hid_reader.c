#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <unistd.h>
#include <sys/select.h>
#if __has_include(<hidapi/hidapi.h>)
#  include <hidapi/hidapi.h>
#elif __has_include(<hidapi.h>)
#  include <hidapi.h>
#else
#  error "hidapi not found — install it with: brew install hidapi"
#endif

static volatile int running = 1;

static void handle_signal(int sig) {
    (void)sig;
    running = 0;
}

int main(int argc, char *argv[]) {
    if (argc < 3) {
        fprintf(stderr, "Usage: hid_reader <vendor_id_hex> <product_id_hex>\n");
        return 1;
    }

    unsigned short vid = (unsigned short)strtol(argv[1], NULL, 16);
    unsigned short pid = (unsigned short)strtol(argv[2], NULL, 16);

    signal(SIGTERM, handle_signal);
    signal(SIGINT, handle_signal);

    if (hid_init() != 0) {
        fprintf(stderr, "hid_init failed\n");
        return 1;
    }

    hid_device *dev = hid_open(vid, pid, NULL);
    if (!dev) {
        const wchar_t *err = hid_error(NULL);
        if (err) {
            fprintf(stderr, "hid_open failed: %ls\n", err);
        } else {
            fprintf(stderr, "hid_open failed: unknown error\n");
        }
        hid_exit();
        return 1;
    }

    unsigned char buf[64];

    while (running) {
        /* Check if stdin has been closed (Elixir closed the port) */
        fd_set rfds;
        struct timeval tv;
        FD_ZERO(&rfds);
        FD_SET(0, &rfds);
        tv.tv_sec = 0;
        tv.tv_usec = 0;
        int sel = select(1, &rfds, NULL, NULL, &tv);
        if (sel > 0) {
            /* stdin readable — check for EOF */
            char tmp[1];
            int n = read(0, tmp, sizeof(tmp));
            if (n == 0) {
                /* EOF: Elixir closed the port */
                break;
            }
        }

        int res = hid_read_timeout(dev, buf, sizeof(buf), 100);
        if (res < 0) {
            fprintf(stderr, "hid_read_timeout error\n");
            break;
        }
        if (res == 0) {
            /* timeout, no data */
            continue;
        }

        /* Write 2-byte big-endian length header then report bytes */
        unsigned char header[2];
        header[0] = (unsigned char)((res >> 8) & 0xFF);
        header[1] = (unsigned char)(res & 0xFF);

        if (fwrite(header, 1, 2, stdout) != 2) break;
        if (fwrite(buf, 1, res, stdout) != (size_t)res) break;
        fflush(stdout);
    }

    hid_close(dev);
    hid_exit();
    return 0;
}

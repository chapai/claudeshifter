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

/* Non-blocking check: has Elixir closed the port (stdin EOF)? */
static int stdin_closed(void) {
    fd_set rfds;
    struct timeval tv;
    FD_ZERO(&rfds);
    FD_SET(0, &rfds);
    tv.tv_sec = 0;
    tv.tv_usec = 0;
    if (select(1, &rfds, NULL, NULL, &tv) > 0) {
        char tmp[1];
        if (read(0, tmp, sizeof(tmp)) == 0) return 1;
    }
    return 0;
}

enum { TAG_REPORT = 0, TAG_STATUS = 1 };
enum { STATUS_WAITING = 0, STATUS_CONNECTED = 1, STATUS_DISCONNECTED = 2 };

/* Wire format: 2-byte big-endian length (of tag+payload), then tag byte, then payload. */
static int write_packet(unsigned char tag, const unsigned char *payload, size_t len) {
    unsigned char header[2];
    size_t total = len + 1;
    header[0] = (unsigned char)((total >> 8) & 0xFF);
    header[1] = (unsigned char)(total & 0xFF);
    if (fwrite(header, 1, 2, stdout) != 2) return -1;
    if (fwrite(&tag, 1, 1, stdout) != 1) return -1;
    if (len > 0 && fwrite(payload, 1, len, stdout) != len) return -1;
    if (fflush(stdout) != 0) return -1;
    return 0;
}

static int send_status(unsigned char status) {
    return write_packet(TAG_STATUS, &status, 1);
}

/* Polls for the device every 500ms until it opens, stdin closes, or we're
 * signaled to stop. Only announces "waiting" if the device isn't already
 * there on the first try, so the happy path stays quiet. */
static hid_device *wait_for_device(unsigned short vid, unsigned short pid) {
    hid_device *dev = hid_open(vid, pid, NULL);
    if (dev) return dev;

    send_status(STATUS_WAITING);

    while (running) {
        if (stdin_closed()) return NULL;

        usleep(500 * 1000);

        dev = hid_open(vid, pid, NULL);
        if (dev) return dev;
    }

    return NULL;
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
    /* Writing after Elixir closes the port should fail with EPIPE (handled via
     * write_packet's return value), not kill us with SIGPIPE. */
    signal(SIGPIPE, SIG_IGN);

    if (hid_init() != 0) {
        fprintf(stderr, "hid_init failed\n");
        return 1;
    }

    unsigned char buf[64];

    while (running) {
        hid_device *dev = wait_for_device(vid, pid);
        if (!dev) break; /* shutting down */

        send_status(STATUS_CONNECTED);

        int disconnected = 0;
        while (running && !disconnected) {
            if (stdin_closed()) {
                hid_close(dev);
                hid_exit();
                return 0;
            }

            int res = hid_read_timeout(dev, buf, sizeof(buf), 100);
            if (res < 0) {
                /* Device unplugged mid-read */
                disconnected = 1;
                break;
            }
            if (res == 0) continue; /* timeout, no data */

            if (write_packet(TAG_REPORT, buf, (size_t)res) != 0) {
                /* Elixir side is gone */
                hid_close(dev);
                hid_exit();
                return 0;
            }
        }

        hid_close(dev);
        if (disconnected) send_status(STATUS_DISCONNECTED);
    }

    hid_exit();
    return 0;
}

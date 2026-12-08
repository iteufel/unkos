#include <errno.h>
#include <fcntl.h>
#include <linux/uinput.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

/* The worker sends nine little-endian 16-bit values over kwtty. */
static const unsigned short buttons[] = {
    BTN_SOUTH, BTN_EAST, BTN_WEST, BTN_NORTH, BTN_TL, BTN_TR,
    BTN_SELECT, BTN_START, BTN_MODE, BTN_THUMBL, BTN_THUMBR,
};
static const unsigned short axes[] = {
    ABS_X, ABS_Y, ABS_RX, ABS_RY, ABS_Z, ABS_RZ, ABS_HAT0X, ABS_HAT0Y,
};

#define COUNT(array) (sizeof(array) / sizeof((array)[0]))

static int make_gamepad(int fd)
{
    struct uinput_setup setup = { .id = { .bustype = BUS_VIRTUAL }, .name = "unkos Gamepad" };
    if (ioctl(fd, UI_SET_EVBIT, EV_KEY) < 0 || ioctl(fd, UI_SET_EVBIT, EV_ABS) < 0)
        return -1;
    for (size_t i = 0; i < COUNT(buttons); ++i) {
        if (ioctl(fd, UI_SET_KEYBIT, buttons[i]) < 0)
            return -1;
    }
    for (size_t i = 0; i < COUNT(axes); ++i) {
        struct uinput_abs_setup axis = { .code = axes[i] };
        if (i < 4) {
            axis.absinfo.minimum = -32767;
            axis.absinfo.maximum = 32767;
            axis.absinfo.flat = 2048;
        } else if (i < 6) {
            axis.absinfo.maximum = 32767;
        } else {
            axis.absinfo.minimum = -1;
            axis.absinfo.maximum = 1;
        }
        if (ioctl(fd, UI_ABS_SETUP, &axis) < 0)
            return -1;
    }
    return ioctl(fd, UI_DEV_SETUP, &setup) < 0 ? -1 : ioctl(fd, UI_DEV_CREATE);
}

static int send_gamepad(int fd, const int16_t *state, const int16_t *previous)
{
    struct input_event events[COUNT(buttons) + COUNT(axes) + 1] = {0};
    size_t count = 0;
    for (size_t i = 0; i < COUNT(buttons); ++i) {
        const unsigned int bit = 1u << i;
        if ((state[0] ^ previous[0]) & bit) {
            events[count++] = (struct input_event){
                .type = EV_KEY, .code = buttons[i], .value = !!(state[0] & bit),
            };
        }
    }
    for (size_t i = 0; i < COUNT(axes); ++i) {
        if (state[i + 1] != previous[i + 1]) {
            events[count++] = (struct input_event){
                .type = EV_ABS, .code = axes[i], .value = state[i + 1],
            };
        }
    }
    if (!count)
        return 0;
    events[count++] = (struct input_event){ .type = EV_SYN, .code = SYN_REPORT };
    const size_t size = count * sizeof(*events);
    ssize_t written;
    do {
        written = write(fd, events, size);
    } while (written < 0 && errno == EINTR);
    if (written == (ssize_t)size)
        return 0;
    if (written >= 0)
        errno = EIO;
    return -1;
}

int main(void)
{
    const int fd = open("/dev/uinput", O_WRONLY | O_CLOEXEC);
    if (fd < 0 || make_gamepad(fd) < 0) {
        perror("unkos gamepad setup");
        return 1;
    }
    int16_t previous[1 + COUNT(axes)] = {0}, state[1 + COUNT(axes)];
    int status = 0;
    while (fread(state, 1, sizeof(state), stdin) == sizeof(state)) {
        if (send_gamepad(fd, state, previous) < 0) {
            perror("unkos gamepad input");
            status = 1;
            break;
        }
        memcpy(previous, state, sizeof(previous));
    }
    if (ferror(stdin)) {
        perror("unkos gamepad stream");
        status = 1;
    }
    ioctl(fd, UI_DEV_DESTROY);
    close(fd);
    return status;
}

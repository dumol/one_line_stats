/* Gives the first sound card the "Master" controls of a typical real card,
 * which virtual cards don't have, for as long as this runs. */

#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

#include <sound/asound.h>

static void add(int card, const char *name, int type, long max) {
    struct snd_ctl_elem_info info;
    memset(&info, 0, sizeof info);
    info.id.iface = SNDRV_CTL_ELEM_IFACE_MIXER;
    strcpy((char *)info.id.name, name);
    info.type = type;
    info.count = 2;
    info.access = SNDRV_CTL_ELEM_ACCESS_READWRITE;
    info.value.integer.max = max;
    /* A new control is locked, so that only this program could change it. */
    if (ioctl(card, SNDRV_CTL_IOCTL_ELEM_ADD, &info) || ioctl(card, SNDRV_CTL_IOCTL_ELEM_UNLOCK, &info.id)) {
        perror(name);
        exit(1);
    }
}

int main(void) {
    int card = open("/dev/snd/controlC0", O_RDWR);
    if (card < 0) {
        perror("/dev/snd/controlC0");
        return 1;
    }
    add(card, "Master Playback Volume", SNDRV_CTL_ELEM_TYPE_INTEGER, 87);
    add(card, "Master Playback Switch", SNDRV_CTL_ELEM_TYPE_BOOLEAN, 1);
    add(card, "Master Capture Volume", SNDRV_CTL_ELEM_TYPE_INTEGER, 31);
    add(card, "Master Capture Switch", SNDRV_CTL_ELEM_TYPE_BOOLEAN, 1);
    pause();
}

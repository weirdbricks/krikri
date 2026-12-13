#include <sys/ioctl.h>

void FromDevice::selected(int fd, int mask)
{
    p->timestamp_anno().set_timeval_ioctl(fd, SIOCGSTAMP);
}

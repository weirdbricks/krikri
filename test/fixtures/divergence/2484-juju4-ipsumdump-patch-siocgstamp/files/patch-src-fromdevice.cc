--- src/fromdevice.cc.orig	2021-07-04 00:06:48.987000000 +0000
+++ src/fromdevice.cc	2021-07-04 00:07:40.366000000 +0000
@@ -3,6 +3,6 @@
 void FromDevice::selected(int fd, int mask)
 {
-    p->timestamp_anno().set_timeval_ioctl(fd, SIOCGSTAMP);
+    p->timestamp_anno().set_timeval_ioctl(fd, SIOCGSTAMP_OLD);
 }
 

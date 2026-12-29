# 3618-filter-zip-product-kwargs

Issue: https://github.com/weirdbricks/krikri/issues/3618

Class: zip/zip_longest/product kwargs

What diverged: zip accepted fillvalue=/unknown kwargs and product accepted unknown kwargs instead of raising Python's unexpected keyword argument errors.

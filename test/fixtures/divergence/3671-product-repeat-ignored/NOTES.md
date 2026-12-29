# 3671-product-repeat-ignored

Issue: https://github.com/weirdbricks/krikri/issues/3671

Class: product filter repeat= kwarg ignored

What diverged: product accepted repeat= in its signature but dropped the kwarg, returning the single-pool product [[1], [2]] instead of itertools.product's repeated-pool [[1, 1], [1, 2], [2, 1], [2, 2]].

# 3618-filter-to-json-options

Issue: https://github.com/weirdbricks/krikri/issues/3618

Class: to_json kwargs forwarding

What diverged: to_json dropped json.dumps kwargs (separators were ignored, unknown kwargs did not raise `JSONEncoder.__init__() got an unexpected keyword argument ...`, and string/float indent behaved unlike json.dumps).

require "../minitest_helper"
require "../../src/krikri/plugin_helpers/facts_gatherer"

# LibC::Statvfs is declared by hand, once per platform (issue #3572). This
# pins the Linux layout; the Darwin one is pinned by a compile-time check next
# to the declaration, which the darwin type check in CI evaluates.
describe "LibC::Statvfs layout (libc_statvfs_layout_test.cr)" do
  it "matches glibc's struct statvfs" do
    sizeof(LibC::Statvfs).must_equal(112)
    offsetof(LibC::Statvfs, @f_blocks).must_equal(16)
    offsetof(LibC::Statvfs, @f_bavail).must_equal(32)
    offsetof(LibC::Statvfs, @f_files).must_equal(40)
    offsetof(LibC::Statvfs, @f_namemax).must_equal(80)
  end
end

describe "divergence corpus" do
  it "replays 2644-stat-symlink-selinux-shape" do
    expected, actual, report = divergence_transcripts(2644, "stat-symlink-selinux-shape")
    assert_equal(expected, actual, report)
  end
end

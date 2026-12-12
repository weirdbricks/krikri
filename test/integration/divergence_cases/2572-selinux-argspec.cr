describe "divergence corpus" do
  it "replays 2572-selinux-argspec" do
    expected, actual, report = divergence_transcripts(2572, "selinux-argspec")
    assert_equal(expected, actual, report)
  end
end

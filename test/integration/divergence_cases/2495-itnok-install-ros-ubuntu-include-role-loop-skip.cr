describe "divergence corpus" do
  it "replays 2495-itnok-install-ros-ubuntu-include-role-loop-skip" do
    expected, actual, report = divergence_transcripts(2495, "itnok-install-ros-ubuntu-include-role-loop-skip")
    assert_equal(expected, actual, report)
  end
end

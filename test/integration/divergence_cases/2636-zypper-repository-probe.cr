describe "divergence corpus" do
  it "replays 2636-zypper-repository-probe" do
    expected, actual, report = divergence_transcripts(2636, "zypper-repository-probe")
    assert_equal(expected, actual, report)
  end
end

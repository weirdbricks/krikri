describe "divergence corpus" do
  it "replays 2976-remote-library-module-argspec" do
    expected, actual, report = divergence_transcripts(2976, "remote-library-module-argspec")
    assert_equal(expected, actual, report)
  end
end

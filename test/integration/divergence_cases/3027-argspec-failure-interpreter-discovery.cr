describe "divergence corpus" do
  it "replays 3027-argspec-failure-interpreter-discovery" do
    expected, actual, report = divergence_transcripts(3027, "argspec-failure-interpreter-discovery")
    assert_equal(expected, actual, report)
  end
end

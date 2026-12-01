describe "divergence corpus" do
  it "replays 2176-nephelaiio-pip-sorted-get" do
    expected, actual, report = divergence_transcripts(2176, "nephelaiio-pip-sorted-get")
    assert_equal(expected, actual, report)
  end
end

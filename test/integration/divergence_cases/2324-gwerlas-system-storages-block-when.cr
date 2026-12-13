describe "divergence corpus" do
  it "replays 2324-gwerlas-system-storages-block-when" do
    expected, actual, report = divergence_transcripts(2324, "gwerlas-system-storages-block-when")
    assert_equal(expected, actual, report)
  end
end

describe "divergence corpus" do
  it "replays 3948-deferred-dict-key-only" do
    expected, actual, report = divergence_transcripts(3948, "deferred-dict-key-only")
    assert_equal(expected, actual, report)
  end
end

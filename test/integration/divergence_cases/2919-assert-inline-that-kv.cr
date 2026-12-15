describe "divergence corpus" do
  it "replays 2919-assert-inline-that-kv" do
    expected, actual, report = divergence_transcripts(2919, "assert-inline-that-kv")
    assert_equal(expected, actual, report)
  end
end

describe "divergence corpus" do
  it "replays 3616-extra-vars-kv-escapes" do
    expected, actual, report = divergence_transcripts(3616, "extra-vars-kv-escapes")
    assert_equal(expected, actual, report)
  end
end

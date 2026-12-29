describe "divergence corpus" do
  it "replays 3622-omit-none-sentinels" do
    expected, actual, report = divergence_transcripts(3622, "omit-none-sentinels")
    assert_equal(expected, actual, report)
  end
end

describe "divergence corpus" do
  it "replays 2742-lookup-file-rstrip-lstrip" do
    expected, actual, report = divergence_transcripts(2742, "lookup-file-rstrip-lstrip")
    assert_equal(expected, actual, report)
  end
end

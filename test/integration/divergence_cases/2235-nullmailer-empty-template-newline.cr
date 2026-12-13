describe "divergence corpus" do
  it "replays 2235-nullmailer-empty-template-newline" do
    expected, actual, report = divergence_transcripts(2235, "nullmailer-empty-template-newline")
    assert_equal(expected, actual, report)
  end
end

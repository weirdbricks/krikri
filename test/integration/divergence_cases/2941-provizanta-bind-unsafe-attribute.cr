describe "divergence corpus" do
  it "replays 2941-provizanta-bind-unsafe-attribute" do
    expected, actual, report = divergence_transcripts(2941, "provizanta-bind-unsafe-attribute")
    assert_equal(expected, actual, report)
  end
end

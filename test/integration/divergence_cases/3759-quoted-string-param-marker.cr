describe "divergence corpus" do
  it "replays 3759-quoted-string-param-marker" do
    expected, actual, report = divergence_transcripts(3759, "quoted-string-param-marker")
    assert_equal(expected, actual, report)
  end
end

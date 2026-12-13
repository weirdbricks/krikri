describe "divergence corpus" do
  it "replays 2559-script-quoted-path" do
    expected, actual, report = divergence_transcripts(2559, "script-quoted-path")
    assert_equal(expected, actual, report)
  end
end

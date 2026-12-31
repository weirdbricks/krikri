describe "divergence corpus" do
  it "replays 3761-fetch-nonregular-src-over-ssh" do
    expected, actual, report = divergence_transcripts(3761, "fetch-nonregular-src-over-ssh")
    assert_equal(expected, actual, report)
  end
end

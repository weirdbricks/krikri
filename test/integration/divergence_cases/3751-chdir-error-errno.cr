describe "divergence corpus" do
  it "replays 3751-chdir-error-errno" do
    expected, actual, report = divergence_transcripts(3751, "chdir-error-errno")
    assert_equal(expected, actual, report)
  end
end

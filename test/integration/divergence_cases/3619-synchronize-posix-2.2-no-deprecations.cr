describe "divergence corpus" do
  it "replays 3619-synchronize-posix-2.2-no-deprecations" do
    expected, actual, report = divergence_transcripts(3619, "synchronize-posix-2.2-no-deprecations")
    assert_equal(expected, actual, report)
  end
end

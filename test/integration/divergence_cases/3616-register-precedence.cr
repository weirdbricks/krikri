describe "divergence corpus" do
  it "replays 3616-register-precedence" do
    expected, actual, report = divergence_transcripts(3616, "register-precedence")
    assert_equal(expected, actual, report)
  end
end

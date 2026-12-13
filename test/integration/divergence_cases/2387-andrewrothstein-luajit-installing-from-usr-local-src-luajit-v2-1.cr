describe "divergence corpus" do
  it "replays 2387-andrewrothstein-luajit-installing-from-usr-local-src-luajit-v2-1" do
    expected, actual, report = divergence_transcripts(2387, "andrewrothstein-luajit-installing-from-usr-local-src-luajit-v2-1")
    assert_equal(expected, actual, report)
  end
end

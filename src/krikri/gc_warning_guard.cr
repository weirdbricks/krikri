# Boehm GC prints "GC Warning: Finalization cycle involving ..." on stderr
# when finalizable objects form an unreachable cycle - e.g. a fiber waiting
# on a pipe whose closure also captures that pipe, which is what Crystal's
# Process copy/drain fibers create. Finalizer order is not observable in
# Crystal (all its finalizers just release OS resources), so the cycle is
# harmless, but the warning is written mid-run on the engine's stderr and
# makes a run's transcript diverge from ansible's byte for byte.
#
# Crystal's own warn proc already drops the repeated-large-block warning for
# the same "of limited use and pollutes program output" reason; keep that
# filter and drop the finalization-cycle line too. Anything else Boehm warns
# about still reaches stderr unchanged.
module Krikri
  module GCWarningGuard
    REPEATED_LARGE_BLOCK = "GC Warning: Repeated allocation of very large block"
    FINALIZATION_CYCLE   = "GC Warning: Finalization cycle involving"

    private def self.prefixed?(msg : LibC::Char*, prefix : String) : Bool
      length = LibC.strlen(msg)
      return false if length < prefix.bytesize
      Slice.new(msg, prefix.bytesize) == prefix.to_slice
    end

    def self.silenced?(msg : LibC::Char*) : Bool
      prefixed?(msg, REPEATED_LARGE_BLOCK) || prefixed?(msg, FINALIZATION_CYCLE)
    end

    def self.install : Nil
      LibGC.set_warn_proc ->(msg : LibC::Char*, v : LibGC::Word) do
        unless silenced?(msg)
          Crystal::System.print_error msg, v
        end
      end
    end
  end
end

{% unless flag?(:gc_none) || flag?(:wasm32) %}
  Krikri::GCWarningGuard.install
{% end %}

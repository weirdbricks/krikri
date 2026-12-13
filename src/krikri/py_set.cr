require "./python_set_order"

module Krikri
  # The set members PySet reproduces CPython's table order for: the value kinds
  # Ansible's set filters actually see (integers and strings).
  alias PySetKey = Int64 | String

  # CPython's `hash()` for the value kinds Ansible's set filters see, so that
  # `list(set(a) OP set(b))` - the list union/intersect/difference/
  # symmetric_difference return - can be reproduced in CPython's own table order
  # (PySet). Integers hash deterministically, so their order always is. Strings
  # hash with a per-process secret CPython randomizes unless PYTHONHASHSEED
  # fixes it, and the only seed krikri reproduces is 0 (the one
  # krikri-role-tester exports for both engines and a corpus case pins in its
  # env.txt), which zeroes the secret - see PythonSetOrder. Under any other
  # seed two ansible runs disagree with each other, so there is no order to
  # match and callers must keep their own.
  module PyHash
    HASH_MOD = (1_u64 << 61) - 1

    # True when PYTHONHASHSEED pins the string hash secret krikri reproduces.
    def self.fixed_seed? : Bool
      ENV["PYTHONHASHSEED"]? == "0"
    end

    # CPython hash(int): |n| mod (2**61 - 1) with the sign restored, -1 -> -2,
    # reinterpreted as an unsigned 64-bit value.
    def self.py_hash(n : Int64) : UInt64
      negative = n < 0
      magnitude = negative ? (0_u64 &- n.to_u64!) : n.to_u64
      h = magnitude % HASH_MOD
      return (-2_i64).to_u64! if negative && h == 1
      negative ? (0_u64 &- h) : h
    end

    # CPython hash(str) with the zeroed secret of PYTHONHASHSEED=0. Callers must
    # check `fixed_seed?` first: with a random secret no order is reproducible.
    def self.py_hash(key : String) : UInt64
      PythonSetOrder.string_hash(key)
    end
  end

  # Emulation of CPython 3.13's `set` iteration order for INT and STRING
  # elements (the order Ansible's `union` / `intersect` / `difference` /
  # `symmetric_difference` filters return, since they are
  # `list(set(a) OP set(b))`). It is the open-addressing table order of
  # Objects/setobject.c (linear probing of 9 slots, then the perturbed jump,
  # growth x4 at 3/5 load) over the element hashes from PyHash. Integer hashes
  # are always reproducible; string hashes only under PYTHONHASHSEED=0, which
  # is the caller's to check (PyHash.fixed_seed?).
  class PySet(T)
    LINEAR_PROBES = 9
    PERTURB_SHIFT = 5
    MINSIZE       = 8
    # setobject.c stores a deleted entry as key=<dummy>, hash=-1; no integer
    # hash can collide with it (int hashes are |n| mod 2**61-1, so they never
    # reach 2**64-1), which makes this a safe marker for a tombstone slot.
    DUMMY_HASH = ~0_u64

    @keys : Array(T?)
    @hashes : Array(UInt64)
    @dummies : Array(Bool)
    @mask : UInt64
    @fill = 0
    @used = 0

    def initialize
      @mask = (MINSIZE - 1).to_u64
      @keys = Array(T?).new(MINSIZE, nil)
      @hashes = Array(UInt64).new(MINSIZE, 0_u64)
      @dummies = Array(Bool).new(MINSIZE, false)
    end

    protected getter used
    protected getter fill
    protected getter mask
    protected getter keys
    protected getter hashes
    protected getter dummies

    def self.from(list : Array(T)) : PySet(T)
      set = PySet(T).new
      list.each { |key| set.add(key) }
      set
    end

    def add(key : T) : Nil
      add_entry(key, PyHash.py_hash(key))
    end

    # setobject.c set_add_entry: an unused slot terminates the probe, a
    # DUMMY slot does not (probing must step over it) but is remembered as
    # `freeslot` so a new key reuses it instead of growing `fill`. Reusing a
    # dummy bumps `used` only - no resize check, exactly as CPython does.
    protected def add_entry(key : T, hash : UInt64) : Nil
      mask = @mask
      i = hash & mask
      freeslot = -1
      perturb = hash
      loop do
        probes = (i + LINEAR_PROBES <= mask) ? LINEAR_PROBES : 0
        j = i
        (probes + 1).times do
          slot = j.to_i
          if @keys[slot].nil?
            if freeslot < 0
              @keys[slot] = key
              @hashes[slot] = hash
              @fill += 1
              @used += 1
              resize(@used > 50_000 ? @used * 2 : @used * 4) if @fill * 5 >= mask * 3
            else
              @keys[freeslot] = key
              @hashes[freeslot] = hash
              @dummies[freeslot] = false
              @used += 1
            end
            return
          end
          return if @hashes[slot] == hash && @keys[slot] == key
          freeslot = slot if @dummies[slot]
          j += 1
        end
        perturb >>= PERTURB_SHIFT
        i = (i &* 5 &+ 1 &+ perturb) & mask
      end
    end

    private def resize(minused : Int) : Nil
      newsize = MINSIZE.to_u64
      while newsize <= minused
        newsize <<= 1
      end
      old_keys = @keys
      old_hashes = @hashes
      old_dummies = @dummies
      @mask = newsize - 1
      @keys = Array(T?).new(newsize.to_i, nil)
      @hashes = Array(UInt64).new(newsize.to_i, 0_u64)
      @dummies = Array(Bool).new(newsize.to_i, false)
      old_keys.each_with_index do |key, idx|
        next if key.nil? || old_dummies[idx]
        insert_clean(key, old_hashes[idx])
      end
      @fill = @used
    end

    private def insert_clean(key : T, hash : UInt64) : Nil
      mask = @mask
      i = hash & mask
      perturb = hash
      loop do
        probes = (i + LINEAR_PROBES <= mask) ? LINEAR_PROBES : 0
        j = i
        (probes + 1).times do
          slot = j.to_i
          if @keys[slot].nil?
            @keys[slot] = key
            @hashes[slot] = hash
            return
          end
          j += 1
        end
        perturb >>= PERTURB_SHIFT
        i = (i &* 5 &+ 1 &+ perturb) & mask
      end
    end

    # setobject.c set_merge: self |= other (used for copies and union).
    protected def merge(other : PySet(T)) : Nil
      if (@fill + other.used) * 5 >= @mask * 3
        resize((@used + other.used) * 2)
      end
      if @fill == 0 && @mask == other.mask && other.fill == other.used
        @keys = other.keys.dup
        @hashes = other.hashes.dup
        @dummies = other.dummies.dup
        @fill = other.fill
        @used = other.used
        return
      end
      if @fill == 0
        other.keys.each_with_index do |key, idx|
          next if key.nil? || other.dummies[idx]
          insert_clean(key, other.hashes[idx])
          @fill += 1
          @used += 1
        end
        return
      end
      other.keys.each_with_index do |key, idx|
        next if key.nil? || other.dummies[idx]
        add_entry(key, other.hashes[idx])
      end
    end

    def copy : PySet(T)
      result = PySet(T).new
      result.merge(self)
      result
    end

    def to_a : Array(T)
      result = Array(T).new(@used)
      @keys.each_with_index do |key, idx|
        result << key unless key.nil? || @dummies[idx]
      end
      result
    end

    protected def includes?(key : T) : Bool
      @keys.includes?(key)
    end

    # setobject.c set_intersection for set & set: iterate the SMALLER set (b
    # when the sizes are equal) in table order, adding hits to a fresh set.
    # list(set(a) & set(b))
    def self.intersect(a : Array(T), b : Array(T)) : Array(T)
      sa = PySet(T).from(a)
      sb = PySet(T).from(b)
      big, small = sb.used > sa.used ? {sb, sa} : {sa, sb}
      result = PySet(T).new
      small.keys.each_with_index do |key, idx|
        next if key.nil?
        result.add_entry(key, small.hashes[idx]) if big.includes?(key)
      end
      result.to_a
    end

    # setobject.c set_difference: when len(a)>>2 > len(b) it copies a and
    # discards b's members (entries keep their slots); otherwise it iterates a
    # in table order adding the elements not in b to a fresh set.
    # list(set(a) - set(b))
    def self.difference(a : Array(T), b : Array(T)) : Array(T)
      sa = PySet(T).from(a)
      sb = PySet(T).from(b)
      if (sa.used >> 2) > sb.used
        result = sa.copy
        result.discard_all(sb)
        return result.to_a
      end
      result = PySet(T).new
      sa.keys.each_with_index do |key, idx|
        next if key.nil?
        result.add_entry(key, sa.hashes[idx]) unless sb.includes?(key)
      end
      result.to_a
    end

    protected def discard_all(other : PySet(T)) : Nil
      other.keys.each do |key|
        next if key.nil?
        @keys.each_index do |slot|
          next if @dummies[slot]
          if @keys[slot] == key
            @keys[slot] = nil
            break
          end
        end
      end
    end

    # setobject.c set_lookkey: the probe returns the slot holding the key, or
    # the unused slot it stopped at ({slot, false}).
    private def lookkey(key : T, hash : UInt64) : {Int32, Bool}
      mask = @mask
      i = hash & mask
      perturb = hash
      loop do
        probes = (i + LINEAR_PROBES <= mask) ? LINEAR_PROBES : 0
        j = i
        (probes + 1).times do
          slot = j.to_i
          return {slot.to_i32, false} if @keys[slot].nil?
          return {slot.to_i32, true} if @hashes[slot] == hash && @keys[slot] == key
          j += 1
        end
        perturb >>= PERTURB_SHIFT
        i = (i &* 5 &+ 1 &+ perturb) & mask
      end
    end

    # setobject.c set_discard_entry: tombstone the slot (still occupied for
    # probing, skipped by iteration) and decrement `used` - `fill` is NOT
    # decremented. Returns false when the key was absent (DISCARD_NOTFOUND).
    protected def discard_entry(key : T) : Bool
      slot, found = lookkey(key, PyHash.py_hash(key))
      return false unless found
      @dummies[slot] = true
      @hashes[slot] = DUMMY_HASH
      @used -= 1
      true
    end

    # setobject.c set_symmetric_difference for `set(a) ^ set(b)`: the result
    # starts as a copy of set(b), then every entry of set(a) - in set(a)'s
    # own table order - is either tombstoned in the result (when it is also a
    # member of b) or added to it. That leaves the result's iteration order
    # shaped by where the tombstones and the fresh inserts landed, which is
    # why this cannot be derived from the other three operations.
    # list(set(a) ^ set(b))
    def self.symmetric_difference(a : Array(T), b : Array(T)) : Array(T)
      sa = PySet(T).from(a)
      result = PySet(T).from(b).copy
      sa.keys.each_with_index do |key, idx|
        next if key.nil?
        result.add_entry(key, sa.hashes[idx]) unless result.discard_entry(key)
      end
      result.to_a
    end

    # list(set(a) | set(b))
    def self.union(a : Array(T), b : Array(T)) : Array(T)
      result = PySet(T).from(a).copy
      result.merge(PySet(T).from(b))
      result.to_a
    end
  end
end

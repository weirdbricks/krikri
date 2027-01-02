require "big"
require "random/secure"
require "krikri-jinja/krikri_jinja"
require "./plugin_failure"
require "./python_keyword_suggestion"
require "./py_random"

module Krikri
  # ansible.builtin.random (ansible-core's plugins/filter/core.py `rand`):
  # an int operand is the exclusive upper bound of `randrange(start, end,
  # step)`, anything else must be a sequence for `choice`. Python ints are
  # unbounded, so the range arithmetic runs in BigInt while the draws come
  # from Krikri::PyRandom's CPython-compatible Mersenne Twister.
  module RandomFilter
    extend self

    PLUGIN_NAME = "ansible.builtin.random"

    def call(value : KrikriJinja::AnyValue,
             args : Array(KrikriJinja::AnyValue),
             kwargs : Hash(String, KrikriJinja::AnyValue),
             _ctx : KrikriJinja::Context) : KrikriJinja::AnyValue
      reject_unknown_kwargs(kwargs)
      return value if value.raw.is_a?(KrikriJinja::Undefined)
      start_arg, step_arg, seed_arg = positional_arguments(args, kwargs)
      if integer_operand?(value)
        random_integer(value, start_arg, step_arg, seed_arg)
      elsif sequence_operand?(value)
        random_choice(value, start_arg, step_arg, seed_arg)
      else
        raise failure("random can only be used on sequences and integers")
      end
    end

    private def self.reject_unknown_kwargs(kwargs) : Nil
      if unknown = kwargs.keys.find { |key| !%w[start step seed].includes?(key) }
        raise failure("random " + PythonKeywordSuggestion.keyword_detail(unknown,
          ["environment", "end", "start", "step", "seed"]))
      end
    end

    private def self.positional_arguments(args, kwargs) : {KrikriJinja::AnyValue?, KrikriJinja::AnyValue?, KrikriJinja::AnyValue?}
      raise failure("random takes at most 3 positional arguments") if args.size > 3
      start = if args.size >= 1
                raise failure("random got multiple values for argument 'start'") if kwargs.has_key?("start")
                args[0]
              else
                kwargs["start"]?
              end
      step = if args.size >= 2
               raise failure("random got multiple values for argument 'step'") if kwargs.has_key?("step")
               args[1]
             else
               kwargs["step"]?
             end
      seed = if args.size >= 3
               raise failure("random got multiple values for argument 'seed'") if kwargs.has_key?("seed")
               args[2]
             else
               kwargs["seed"]?
             end
      {start, step, seed}
    end

    private def self.integer_operand?(value : KrikriJinja::AnyValue) : Bool
      raw = value.raw
      raw.is_a?(Int64) || raw.is_a?(Bool) || raw.is_a?(KrikriJinja::BigIntValue)
    end

    private def self.sequence_operand?(value : KrikriJinja::AnyValue) : Bool
      raw = value.raw
      raw.is_a?(Array) || raw.is_a?(KrikriJinja::TupleValue) ||
        raw.is_a?(String) || raw.is_a?(KrikriJinja::Markup) ||
        raw.is_a?(Hash) || raw.is_a?(KrikriJinja::GeneratorValue) ||
        raw.is_a?(KrikriJinja::Undefined)
    end

    private def self.random_choice(value : KrikriJinja::AnyValue,
                                   start_arg : KrikriJinja::AnyValue?,
                                   step_arg : KrikriJinja::AnyValue?,
                                   seed_arg : KrikriJinja::AnyValue?) : KrikriJinja::AnyValue
      if truthy_arg?(start_arg) || truthy_arg?(step_arg)
        raise failure("start and step can only be used with integer values")
      end
      items = KrikriJinja.to_iterable(value)
      raise failure("Cannot choose from an empty sequence") if items.empty?
      rng = build_random(seed_arg)
      index = randbelow(rng, BigInt.new(items.size))
      items[index.to_i]
    end

    private def self.random_integer(end_value : KrikriJinja::AnyValue,
                                    start_arg : KrikriJinja::AnyValue?,
                                    step_arg : KrikriJinja::AnyValue?,
                                    seed_arg : KrikriJinja::AnyValue?) : KrikriJinja::AnyValue
      stop = to_bigint(end_value)
      start = defaulted_integer(start_arg, 0)
      step = defaulted_integer(step_arg, 1)
      rng = build_random(seed_arg)
      bigint_any(randrange(start, stop, step, rng))
    end

    private def self.defaulted_integer(arg : KrikriJinja::AnyValue?, default : Int32) : BigInt
      if (value = arg) && truthy_arg?(value)
        to_bigint(value)
      else
        BigInt.new(default)
      end
    end

    private def self.truthy_arg?(arg : KrikriJinja::AnyValue?) : Bool
      return false if arg.nil?
      KrikriJinja.truthy?(arg)
    end

    private def self.to_bigint(value : KrikriJinja::AnyValue) : BigInt
      case raw = value.raw
      when Int64                    then BigInt.new(raw)
      when Bool                     then BigInt.new(raw ? 1 : 0)
      when KrikriJinja::BigIntValue then BigInt.new(raw.value)
      else
        raise failure("'#{KrikriJinja.type_label(value)}' object cannot be interpreted as an integer")
      end
    end

    private def self.build_random(seed_arg : KrikriJinja::AnyValue?) : PyRandom?
      return nil if seed_arg.nil?
      case raw = seed_arg.raw
      when Nil                      then nil
      when Int64                    then PyRandom.new(raw)
      when Bool                     then PyRandom.new(raw ? 1_i64 : 0_i64)
      when KrikriJinja::BigIntValue then PyRandom.new(BigInt.new(raw.value))
      when String                   then PyRandom.new(raw)
      when KrikriJinja::Markup      then PyRandom.new(raw.value)
      else
        raise failure("random seed must be an integer or string")
      end
    end

    private def self.randrange(start : BigInt, stop : BigInt, step : BigInt, rng : PyRandom?) : BigInt
      width = stop - start
      if step == 1
        return start + randbelow(rng, width) if width > 0
        raise failure("empty range in randrange(#{start}, #{stop})")
      end
      raise failure("zero step for randrange()") if step == 0
      count = if step > 0
                (width + step - 1).unsafe_floored_div(step)
              else
                (width + step + 1).unsafe_floored_div(step)
              end
      raise failure("empty range in randrange(#{start}, #{stop}, #{step})") if count <= 0
      start + step * randbelow(rng, count)
    end

    private def self.randbelow(rng : PyRandom?, limit : BigInt) : BigInt
      return rng.randbelow_big(limit) if rng
      secure_randbelow(limit)
    end

    private def self.secure_randbelow(limit : BigInt) : BigInt
      bits = limit.bit_length
      byte_count = (bits + 7) // 8
      padding = byte_count * 8 - bits
      loop do
        bytes = Random::Secure.random_bytes(byte_count)
        value = BigInt.new(0)
        bytes.each { |byte| value = (value << 8) + byte }
        value >>= padding if padding > 0
        return value if value < limit
      end
    end

    private def self.bigint_any(value : BigInt) : KrikriJinja::AnyValue
      text = value.to_s
      if small = text.to_i64?
        KrikriJinja::AnyValue.new(small)
      else
        KrikriJinja::AnyValue.new(KrikriJinja::BigIntValue.new(text))
      end
    end

    private def self.failure(detail : String) : KrikriJinja::TemplateError
      KrikriJinja::TemplateError.new(
        PluginFailure.message("filter", PLUGIN_NAME, detail), 0,
        kind: KrikriJinja::ErrorKind::Type)
    end
  end
end

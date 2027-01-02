require "krikri-jinja/krikri_jinja"

# krikri-jinja v1.5.1's parse_test duplicates the call-argument loop from
# parse_call_args_until_close but drops its `elsif !kwargs.empty?` guard, so a
# test call like `1 is eq(a=1, 2)` parses instead of failing at compile time.
# Ansible/Jinja (CPython grammar) rejects a positional argument after a keyword
# argument before any test lookup runs. Keep the engine's parse_test body in
# sync until the fix is released in the shard.
module KrikriJinja
  class Parser
    private def parse_test(left : ExprNode) : ExprNode
      negated = !!accept_ident("not")
      name = parse_test_name
      args = [] of ExprNode
      kwargs = [] of Tuple(String, ExprNode)
      # a single trailing argument without parens is allowed: `is divisibleby 3`;
      # it binds as a primary/postfix chain, so `1 is eq 1 + 1` is (1 is eq 1) + 1
      if !at_block_or_var_end && !at_filter_or_paren_end && test_arg_start?
        args << parse_postfix_no_filter
      end
      parse_test_paren_args(args, kwargs) if accept_op("(")
      node = Nodes::TestNode.new(name, args, kwargs, left, negated, left.line)
      @features << node
      node
    end

    private def parse_test_name : String
      name = expect_name
      # jinja reads a dotted test name as one name, like a filter's
      while accept_op(".")
        name += ".#{expect_name}"
      end
      if current.type == TokenType::Ident && current.value == "is"
        fail("You cannot chain multiple tests with is", current.line)
      end
      name
    end

    private def parse_test_paren_args(args : Array(ExprNode), kwargs : Array(Tuple(String, ExprNode))) : Nil
      loop do
        break if accept_op(")")
        if current.type == TokenType::Ident && peek(1).type == TokenType::Op &&
           peek(1).value == "="
          k = current.value
          advance
          advance
          kwargs << {k, parse_expression}
        elsif !kwargs.empty?
          fail("invalid syntax for function call expression", current.line)
        else
          args << parse_expression
        end
        unless expect_separator(")")
          expect_op(")")
          break
        end
        break if accept_op(")")
      end
    end
  end
end

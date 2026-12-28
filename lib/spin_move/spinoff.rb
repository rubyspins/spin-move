# frozen_string_literal: true

require_relative "../spin_move"

class SpinMove
  # Optional Spinoff transaction helper.
  #
  # Runs the block inside `db.transaction`. If the block evaluates to a failure Result,
  # the transaction (or nested savepoint) is rolled back and that failure Result is
  # returned to the caller. Success results and other values commit normally.
  # Unexpected exceptions roll back and propagate untouched.
  #
  # Use `next failure(...)` (not `return`) to exit the transaction block early with a
  # failure result, so the block returns the result to the transaction helper.
  module Spinoff
    EMPTY_BACKTRACE = [].freeze

    # Internal rollback signal carrying the failure Result across db.transaction.
    # Subclasses Exception (like Road's halt) so Spinoff rolls back cleanly and user
    # `rescue StandardError` blocks cannot intercept it.
    class Rollback < Exception # rubocop:disable Lint/InheritException
      attr_reader :result

      def initialize(result)
        @result = result
        super("spin-move rollback")
      end
    end

    # Direct yield (no &block capture) so Spinel inlines the block with zero Proc allocation.
    def transaction(db, immediate: false, rollback: false, isolation: nil)
      db.transaction(immediate: immediate, rollback: rollback, isolation: isolation) do
        result = yield
        if result.instance_of?(SpinMove::Result) && result.failure?
          if RUBY_ENGINE == "spinel"
            raise Rollback.new(result)
          else
            raise Rollback.new(result), "spin-move rollback", EMPTY_BACKTRACE
          end
        end

        result
      end
    rescue Rollback => e
      e.result
    end

    module_function :transaction
    public :transaction
  end
end

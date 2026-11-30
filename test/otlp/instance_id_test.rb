require_relative "../test_helper"
require_relative "../forked_child_helper"
require_relative "../signal_trap_helper"

module SemanticLogger
  module Otlp
    class InstanceIdTest < Minitest::Test
      UUID_V4 = /\A\h{8}-\h{4}-4\h{3}-[89ab]\h{3}-\h{12}\z/

      describe InstanceId do
        include ForkedChildHelper
        include SignalTrapHelper

        it "is a random UUID, the same for the life of the process" do
          id = InstanceId.current

          assert_match UUID_V4, id
          assert_predicate id, :frozen?
          assert_same id, InstanceId.current
        end

        it "is a new one in a forked child, on which its threads agree" do
          parent = InstanceId.current
          ids    = in_forked_child do
            Array.new(10) { Thread.new { InstanceId.current } }.map(&:value).uniq.join(",")
          end

          assert_match UUID_V4, ids
          refute_equal parent, ids
          assert_equal parent, InstanceId.current
        end

        it "is a new one in each forked child" do
          refute_equal(in_forked_child { InstanceId.current }, in_forked_child { InstanceId.current })
        end

        it "is a new one in a signal trap of a forked child" do
          id = in_forked_child do
            in_trap = in_signal_trap { InstanceId.current }

            assert_equal in_trap, InstanceId.current
            in_trap
          end

          assert_match UUID_V4, id
          refute_equal InstanceId.current, id
        end

        it "is kept by a process started by Process.daemon" do
          id = in_forked_child do
            SemanticLogger::CoreExt::Process.daemonized
            InstanceId.current
          end

          assert_equal InstanceId.current, id
        end

        it "reports once in each process that it shares an id" do
          messages = in_forked_child do
            logger = Minitest::Mock.new
            logger.expect(:warn, nil) { |message| message.include?("service.instance.id") }
            2.times { InstanceId.report_shared(logger) }
            logger.verify.to_s
          end

          assert_equal "true", messages
        end
      end
    end
  end
end

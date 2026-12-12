module SemanticLogger
  class QueueProcessor
    # Names a worker thread after its appender, such as "SL File", short enough for tools that list
    # threads, such as `top -H`, to tell the workers apart: Linux keeps only the first 15 bytes.
    module WorkerName
      # Names the calling thread after the appender: the last part of the name of its class, or what
      # the class answers to .semantic_logger_worker_name, as the writer of the main processor's appenders does
      # ("SL Appenders"). The name is only a label, so when Ruby rejects it, for example for a class
      # given a temporary name with a NUL byte, the thread carries on without one.
      def self.apply(appender)
        klass = appender.class
        label =
          if klass.respond_to?(:semantic_logger_worker_name)
            klass.semantic_logger_worker_name
          else
            klass.name&.split("::")&.last
          end
        Thread.current.name = ["SL", label].compact.join(" ")
      rescue StandardError
        nil
      end
    end
  end
end

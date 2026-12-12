module SemanticLogger
  module JRuby
    class GarbageCollectionLogger
      include Java::JavaxManagement::NotificationListener

      # Only log the garbage collection if it took at least this number of microseconds.
      def initialize(min_microseconds = 10_000)
        @min_microseconds = min_microseconds
      end

      # Must leave the method name as-is so that it can be found by Java
      def handleNotification(notification, _)
        # Only care about GARBAGE_COLLECTION_NOTIFICATION notifications
        unless notification.get_type == Java::ComSunManagement::GarbageCollectionNotificationInfo::GARBAGE_COLLECTION_NOTIFICATION
          return
        end

        info    = Java::ComSunManagement::GarbageCollectionNotificationInfo.from(notification.user_data)
        gc_info = info.gc_info
        # In milliseconds (see com.sun.management.GcInfo#getDuration).
        duration_ms = gc_info.duration

        return unless duration_ms * 1_000 >= @min_microseconds

        SemanticLogger["GarbageCollector"].measure_warn(
          "Garbage Collection completed: #{info.gc_name} ##{gc_info.id}",
          duration: duration_ms.to_f
        )
      end
    end
  end
end

require "logger"

module Symphony
  module Logging
    def self.logger
      @logger ||= build_logger
    end

    def self.logger=(new_logger)
      @logger = new_logger
    end

    def self.build_logger
      l = Logger.new($stderr)
      l.formatter = method(:format_structured)
      l.level = Logger::INFO
      l
    end

    def self.format_structured(_severity, time, _progname, msg)
      if msg.is_a?(Hash)
        parts = [time.utc.strftime("%Y-%m-%dT%H:%M:%S.%3NZ")]
        parts << "level=#{msg.delete(:level) || "info"}"
        msg.each { |k, v| parts << "#{k}=#{quote_value(v)}" unless v.nil? }
        "#{parts.join(" ")}\n"
      else
        "#{time.utc.strftime("%Y-%m-%dT%H:%M:%S.%3NZ")} level=info msg=#{quote_value(msg)}\n"
      end
    end

    def self.quote_value(v)
      s = v.to_s
      s.match?(/[\s"=]/) ? "\"#{s.gsub("\"", '\\"')}\"" : s
    end

    def self.info(msg = nil, **fields)
      logger.info(fields.merge(level: "info", msg: msg))
    end

    def self.warn(msg = nil, **fields)
      logger.warn(fields.merge(level: "warn", msg: msg))
    end

    def self.error(msg = nil, **fields)
      logger.error(fields.merge(level: "error", msg: msg))
    end

    def self.debug(msg = nil, **fields)
      logger.debug(fields.merge(level: "debug", msg: msg))
    end
  end
end

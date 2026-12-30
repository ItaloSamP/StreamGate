require "delegate"
require "net/http"

module SafeHttp
  # Net::HTTP reads headers and chunk lines without any size limit. Counting at the socket covers
  # them together with the body.
  class Connection < Net::HTTP
    attr_accessor :max_bytes

    class LimitedIO < SimpleDelegator
      def initialize(io, max_bytes)
        super(io)
        @remaining = max_bytes
      end

      def read_nonblock(...)
        chunk = __getobj__.read_nonblock(...)
        @remaining -= chunk.bytesize if chunk.is_a?(String)
        raise Error.new(:response_too_large) if @remaining.negative?

        chunk
      end
    end

    private

    def connect
      super
      @socket = Net::BufferedIO.new(
        LimitedIO.new(@socket.io, max_bytes),
        read_timeout: read_timeout, write_timeout: write_timeout, continue_timeout: continue_timeout
      )
    end
  end
end

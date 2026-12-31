module SafeHttp
  # The message is safe to store and show: it never carries an address, a URL or a response body.
  class Error < StandardError
    KINDS = %i[blocked_destination dns connect tls timeout response_too_large too_many_redirects invalid_response].freeze

    attr_reader :kind

    def initialize(kind)
      raise ArgumentError, "unknown kind" unless KINDS.include?(kind)

      @kind = kind
      super(kind.to_s)
    end
  end
end

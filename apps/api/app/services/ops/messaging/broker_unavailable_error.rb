module Messaging
  # No connection to the broker: nothing else can be published now.
  class BrokerUnavailableError < PublishError; end
end

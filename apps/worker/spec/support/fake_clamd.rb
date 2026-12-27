# frozen_string_literal: true

require "socket"

# Speaks the clamd INSTREAM protocol and answers from the bytes it receives.
class FakeClamd
  attr_reader :streams

  def initialize(&reply)
    @reply = reply
    @streams = []
  end

  def connect
    @buffer = +"".b
    self
  end

  def write(data)
    @buffer << data.b
  end

  def read
    @streams << stream_body
    @reply.call(@streams.last)
  end

  def close
    @closed = true
  end

  def closed?
    @closed
  end

  private

  def stream_body
    rest = @buffer.delete_prefix("zINSTREAM\0")
    body = +"".b
    until (size = rest.unpack1("N")).zero?
      body << rest.byteslice(4, size)
      rest = rest.byteslice((4 + size)..)
    end
    body
  end
end

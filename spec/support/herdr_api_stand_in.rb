# frozen_string_literal: true

require "json"
require "socket"

# herdr's API socket, played by a spec, so no spec reaches a real herdr. Each connection carries 1
# newline-delimited JSON request, kept in `requests`. The block answers it: a Hash is sent as the
# reply's line, a String is written raw and the connection then held open, `:silent` holds it
# open without a word, and `:hangup` closes it without one. An exception while serving a client is
# kept and raised again by `#close`, so a broken answer fails the example rather than a thread no
# one reads.
class HerdrApiStandIn
  attr_reader :requests, :path

  # @param path [String] where the socket is bound
  def initialize(path, &answer)
    @path = path
    @answer = answer
    @requests = []
    @held = []
    @failures = []
    @server = UNIXServer.new(path)
    @thread = Thread.new { loop { serve(@server.accept) } }
  end

  # @return [Array<String>] the methods asked, in order
  def methods_asked = @requests.map { |request| request["method"] }

  # @raise [StandardError] the first exception raised while serving a client
  def close
    @thread.kill.join
    @held.each(&:close)
    @server.close
    raise @failures.first if @failures.any?
  end

  private

  # A client that hung up before sending a line is let go without an answer.
  def serve(client)
    line = client.gets
    return unless line

    request = JSON.parse(line)
    @requests << request
    reply = @answer.call(request)
    reply.is_a?(Hash) ? client.write("#{JSON.generate({ "id" => request["id"], **reply })}\n") : hold(client, reply)
  rescue StandardError => e
    @failures << e
  ensure
    client.close unless @held.include?(client)
  end

  def hold(client, reply)
    return if reply == :hangup

    @held << client
    client.write(reply) if reply.is_a?(String)
  end
end

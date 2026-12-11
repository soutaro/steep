module Steep
  module Server
    class WorkDoneProgress
      attr_reader :sender, :guid, :percentage

      def initialize(guid, &block)
        @sender = block
        @guid = guid
        @percentage = 0
      end

      def begin(title, message = nil, request_id:)
        sender.call(
          {
            id: request_id,
            method: "window/workDoneProgress/create",
            params: { token: guid }
          }
        )

        value = { kind: "begin", cancellable: false, title: title, percentage: percentage }
        value[:message] = message if message

        sender.call(
          {
            method: "$/progress",
            params: { token: guid, value: value }
          }
        )

        self
      end

      # Reports the message with the last percentage when `percentage` is `nil`
      #
      # The percentage is always sent, because VS Code ignores the reports without percentages of a progress that began
      # with a percentage.
      #
      def report(percentage, message = nil)
        @percentage = percentage if percentage
        value = { kind: "report", percentage: self.percentage }
        value[:message] = message if message

        sender.call(
          {
            method: "$/progress",
            params: { token: guid, value: value }
          }
        )

        self
      end

      def end(message = nil)
        value = { kind: "end" }
        value[:message] = message if message

        sender.call(
          {
            method: "$/progress",
            params: { token: guid, value: value }
          }
        )

        self
      end
    end
  end
end

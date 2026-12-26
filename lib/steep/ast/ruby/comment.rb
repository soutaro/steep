module Steep
  module AST
    module Ruby
      class Comment
        attr_reader :location

        def initialize(location:, inline:)
          @location = location
          @inline = inline
        end

        def inline?
          @inline
        end

        def text
          location.source
        end
      end
    end
  end
end

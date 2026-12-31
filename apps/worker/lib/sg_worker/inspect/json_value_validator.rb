# frozen_string_literal: true

require "strscan"

module SgWorker
  module Processing
    # Counts before parsing: an empty object takes 2 bytes in the file and dozens of times that in memory.
    class JsonValueValidator
      def initialize(max_values:, max_number_digits:)
        @max_values = max_values
        @max_number_digits = max_number_digits
        # One digit past the limit is enough to know: a run without bound takes memory for each digit matched.
        @tokens = Regexp.new("[\"\\[{,/]|\\d{1,#{max_number_digits + 1}}", Regexp::NOENCODING)
      end

      def validate!(content)
        scanner = StringScanner.new(content.b)
        count = 0
        while scanner.skip_until(@tokens)
          case scanner.string.getbyte(scanner.pos - 1)
          when 34 then skip_string(scanner)
          # JSON has no comments, but the parser accepts them. A quote inside one would hide the values after it.
          when 47 then raise SgWorker::TerminalProcessingError, "invalid_json: comments are not allowed"
          when 48..57
            limit!("value_size_limit_exceeded") if scanner.matched_size > @max_number_digits
          else
            count += 1
            limit!("cell_limit_exceeded") if count > @max_values
          end
        end
      end

      private

      def skip_string(scanner)
        while scanner.skip_until(/["\\]/n)
          return if scanner.string.getbyte(scanner.pos - 1) == 34

          scanner.skip(/./mn)
        end
        scanner.terminate
      end

      def limit!(code)
        raise SgWorker::ProcessingLimitError, code
      end
    end
  end
end

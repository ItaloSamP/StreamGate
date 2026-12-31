# frozen_string_literal: true

module SgWorker
  module Processing
    # The CSV library reads a whole record before returning it, so each record is measured first.
    # A record ends at the first line break outside quotes.
    class CsvRecordValidator
      def initialize(max_rows:, max_columns:, max_header_bytes:, max_record_bytes:, max_line_separators:)
        @max_rows = max_rows
        @max_columns = max_columns
        @max_header_bytes = max_header_bytes
        @max_record_bytes = max_record_bytes
        @max_line_separators = max_line_separators
      end

      def validate!(text, row_sep:, col_sep:)
        records = 0
        record_bytes = 0
        separators = 0
        quoted = false
        text.each_line(row_sep) do |line|
          record_bytes += line.bytesize
          check_size!(record_bytes, header: records.zero?)
          limit!("column_limit_exceeded") if line.count(col_sep) > @max_line_separators

          found, quoted = count_separators(line, col_sep, quoted)
          separators += found
          limit!("column_limit_exceeded") if separators >= @max_columns
          next if quoted

          records += 1
          limit!("row_limit_exceeded") if records > @max_rows + 1
          record_bytes = 0
          separators = 0
        end
      end

      private

      def check_size!(bytes, header:)
        limit!("csv_header_limit_exceeded") if header && bytes > @max_header_bytes
        limit!("csv_record_limit_exceeded") if bytes > @max_record_bytes
      end

      # Returns the separators outside quotes and whether the line ends inside quotes.
      def count_separators(line, col_sep, quoted)
        return [quoted ? 0 : line.count(col_sep), quoted] unless line.include?('"')

        line = line.b
        separators = 0
        position = 0
        while (quote = line.index('"', position))
          separators += line.byteslice(position, quote - position).count(col_sep) if !quoted && quote > position
          quoted = !quoted
          position = quote + 1
        end
        separators += line.byteslice(position..).count(col_sep) unless quoted
        [separators, quoted]
      end

      def limit!(code)
        raise SgWorker::ProcessingLimitError, code
      end
    end
  end
end

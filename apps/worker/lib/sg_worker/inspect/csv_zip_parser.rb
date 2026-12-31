# frozen_string_literal: true

require "csv"
require "json"
require "pathname"
require "zip"
require "stringio"
require "tempfile"
require_relative "csv_record_validator"
require_relative "json_value_validator"
require_relative "xlsx_archive_validator"
require_relative "xlsx_minimal_reader"
require_relative "xlsx_shared_strings"
require_relative "xlsx_sheet_reader"

module SgWorker
  module Processing
    class CsvZipParser
      ParseResult = Struct.new(:input_rows, :valid_rows, :invalid_rows, :invalid_records, :valid_records, keyword_init: true)
      XLSX_CONTENT_TYPE = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
      PARQUET_CONTENT_TYPE = "application/vnd.apache.parquet"
      MAX_ZIP_ENTRIES = 50
      MAX_XLSX_ENTRIES = 1_000
      MAX_ZIP_EXPANSION_RATIO = 100
      # A guard for the memory of the worker, not a product limit: the product limits bytes. See context/DECISIONS.md.
      MAX_ROWS = 500_000
      MAX_CELLS = 4_000_000
      MAX_COLUMNS = 16_384
      MAX_JSON_BYTES = 50 * 1024 * 1024
      MAX_CSV_HEADER_BYTES = 1 * 1024 * 1024
      MAX_NDJSON_LINE_BYTES = 1 * 1024 * 1024
      MAX_XLSX_NON_SHEET_BYTES = 32 * 1024 * 1024
      # Elements and attributes of the parts that Roo loads as a tree: workbook, styles and relationships.
      MAX_XLSX_TREE_NODES = 1_000_000
      # Values of a JSON file, nested ones included. Enough for MAX_CELLS in MAX_ROWS objects.
      MAX_JSON_VALUES = MAX_ROWS + MAX_CELLS
      # A longer number is refused.
      MAX_JSON_NUMBER_DIGITS = 1_000
      # What is kept of a record that is not an object.
      MAX_INVALID_RECORD_BYTES = 4 * 1024
      # The CSV library matches a quoted value with a regular expression, whose memory grows with the value.
      MAX_CSV_RECORD_BYTES = 8 * 1024 * 1024
      # Separators in one line of a CSV file, even inside quotes: the CSV library splits the line before it looks at the quotes.
      MAX_CSV_LINE_SEPARATORS = 1_000_000
      # A file can repeat one long text or one long column name in many records.
      MAX_VALUE_BYTES = 150 * 1024 * 1024
      # The quality report holds the names of every quarantined record at once.
      MAX_QUARANTINED_KEY_BYTES = 64 * 1024 * 1024
      # The names of all records go to ClickHouse a few at a time, so this bounds the traffic and the time, not the memory.
      MAX_KEY_BYTES = 256 * 1024 * 1024

      def parse(content_type:, raw_content:)
        raw_content = read_content(raw_content)

        case content_type
        when "text/csv"
          parse_csv(raw_content)
        when "application/json"
          parse_json(raw_content)
        when "application/x-ndjson", "application/ndjson"
          parse_ndjson(raw_content)
        when "application/zip"
          parse_zip(raw_content)
        when XLSX_CONTENT_TYPE
          parse_xlsx(raw_content)
        when PARQUET_CONTENT_TYPE
          parse_parquet(raw_content)
        else
          raise SgWorker::TerminalProcessingError, "unsupported content_type=#{content_type}"
        end
      end

      # Yields every content that parsing this file reads out of an archive.
      def each_archived_content(content_type:, raw_content:, &block)
        case content_type
        when "application/zip"
          entry_content, entry_type = read_zip_entry(raw_content)
          block.call(entry_content)
          each_archived_content(content_type: entry_type, raw_content: entry_content, &block)
        when XLSX_CONTENT_TYPE
          open_archive(raw_content) do |zip_file|
            check_archive_limits!(zip_file.entries, raw_content.bytesize, MAX_XLSX_ENTRIES)
            zip_file.entries.each { |entry| block.call(read_archive_entry(entry)) }
          end
        end
      end

      private

      def read_content(raw_content)
        return raw_content.read if raw_content.respond_to?(:read)

        raw_content.to_s
      end

      def parse_zip(raw_content)
        entry_content, content_type = read_zip_entry(raw_content)
        parse(content_type: content_type, raw_content: entry_content)
      end

      def read_zip_entry(raw_content)
        open_archive(raw_content) do |zip_file|
          entries = zip_file.entries.reject(&:directory?)
          check_archive_limits!(entries, raw_content.bytesize, MAX_ZIP_ENTRIES)
          entries.each { |entry| validate_zip_entry!(entry.name) }

          supported_entries = entries.filter_map { |entry| zip_supported_entry(entry) }
          raise SgWorker::FileNotClearedError, "zip_without_supported_file" if supported_entries.empty?
          raise SgWorker::FileNotClearedError, zip_multiple_supported_reason(supported_entries) if supported_entries.size > 1

          entry, content_type = supported_entries.first
          return [read_archive_entry(entry), content_type]
        end
      end

      def open_archive(raw_content, &block)
        Zip::File.open_buffer(StringIO.new(raw_content), &block)
      rescue Zip::Error, Zlib::Error
        raise SgWorker::FileNotClearedError, "invalid_archive"
      end

      def check_archive_limits!(entries, archive_size, max_entries)
        raise SgWorker::FileNotClearedError, "zip_too_many_entries" if entries.size > max_entries
        raise SgWorker::FileNotClearedError, "archive_encrypted" if entries.any?(&:encrypted?)

        # The limit for one scan also bounds the whole archive, so it covers each entry and the memory used to extract them.
        expanded_size = entries.sum { |entry| entry.size.to_i }
        Runtime::MalwareScanner.check_size!(expanded_size)
        raise SgWorker::FileNotClearedError, "zip_bomb_suspected" if expanded_size / [archive_size, 1].max > MAX_ZIP_EXPANSION_RATIO
      end

      # The size limits use the declared sizes, so an entry may not expand past its own.
      def read_archive_entry(entry)
        declared_size = entry.size.to_i
        content = entry.get_input_stream.read(declared_size + 1).to_s
        raise SgWorker::FileNotClearedError, "zip_bomb_suspected" if content.bytesize > declared_size

        content
      end

      def zip_multiple_supported_reason(supported_entries)
        return "zip_with_multiple_csv_entries" if supported_entries.all? { |(_, content_type)| content_type == "text/csv" }

        "zip_with_multiple_supported_files"
      end

      def zip_supported_entry(entry)
        name = entry.name.downcase
        content_type = if name.end_with?(".csv")
                         "text/csv"
                       elsif name.end_with?(".json")
                         "application/json"
                       elsif name.end_with?(".ndjson", ".jsonl")
                         "application/x-ndjson"
                       elsif name.end_with?(".xlsx")
                         XLSX_CONTENT_TYPE
                       elsif name.end_with?(".parquet")
                         PARQUET_CONTENT_TYPE
                       end
        content_type ? [entry, content_type] : nil
      end

      def validate_zip_entry!(name)
        normalized = name.to_s.tr("\\", "/")
        path = Pathname.new(normalized)
        return unless normalized.start_with?("/") || path.absolute? || normalized.split("/").include?("..")

        raise SgWorker::FileNotClearedError, "zip_entry_unsafe"
      end

      def parse_json(raw_content)
        content = raw_content.to_s
        raise SgWorker::ProcessingLimitError, "json_size_limit_exceeded" if content.bytesize > MAX_JSON_BYTES

        check_utf8!(content, "invalid_json")
        check_json_values!(content)
        payload = JSON.parse(content)
        records = if payload.is_a?(Array)
                    payload
                  elsif payload.is_a?(Hash) && payload["records"].is_a?(Array)
                    payload["records"]
                  else
                    raise SgWorker::TerminalProcessingError, "json_records_required"
                  end

        parse_records(records)
      rescue JSON::ParserError => e
        # Only the position goes to the log, never the content of the file.
        raise SgWorker::TerminalProcessingError, "invalid_json: #{e.message[/line \d+ column \d+/]}"
      end

      def check_utf8!(content, code)
        return if content.dup.force_encoding(Encoding::UTF_8).valid_encoding?

        raise SgWorker::TerminalProcessingError, "#{code}: utf-8 required"
      end

      def check_json_values!(content)
        JsonValueValidator.new(max_values: MAX_JSON_VALUES, max_number_digits: MAX_JSON_NUMBER_DIGITS).validate!(content)
      end

      def parse_ndjson(raw_content)
        io = raw_content.respond_to?(:gets) ? raw_content : StringIO.new(raw_content.to_s)
        line_number = 0
        records = Enumerator.new do |yielder|
          while (line = io.gets("\n", MAX_NDJSON_LINE_BYTES + 1))
            line_number += 1
            raise SgWorker::ProcessingLimitError, "ndjson_line_limit_exceeded" if line.chomp.bytesize > MAX_NDJSON_LINE_BYTES

            check_utf8!(line, "invalid_ndjson")
            stripped = line.strip
            next if stripped.empty?

            check_json_values!(stripped)
            yielder << JSON.parse(stripped)
          end
        end

        parse_records(records.lazy)
      rescue JSON::ParserError
        raise SgWorker::TerminalProcessingError, "invalid_ndjson: line #{line_number}"
      end

      def parse_xlsx(raw_content)
        validate_xlsx_limits!(raw_content)
        if roo_available?
          begin
            return parse_xlsx_with_roo(raw_content)
          rescue SgWorker::ProcessingError
            raise
          rescue StandardError
            # Some generated/minimal XLSX files omit optional workbook parts
            # that Roo expects. Fall back to a conservative XML reader.
          end
        end

        parse_xlsx_minimal(raw_content)
      end

      def validate_xlsx_limits!(raw_content)
        XlsxArchiveValidator.new(
          max_rows: MAX_ROWS,
          max_cells: MAX_CELLS,
          max_columns: MAX_COLUMNS,
          max_entries: MAX_XLSX_ENTRIES,
          max_expansion_ratio: MAX_ZIP_EXPANSION_RATIO,
          max_non_sheet_bytes: MAX_XLSX_NON_SHEET_BYTES,
          max_tree_nodes: MAX_XLSX_TREE_NODES
        ).validate!(raw_content)
      end

      def parse_xlsx_with_roo(raw_content)
        require "roo" unless defined?(Roo)
        with_tempfile(raw_content, ".xlsx") do |file|
          workbook = Roo::Spreadsheet.open(file.path)
          sheet = XlsxSheetReader.new(workbook, XlsxSharedStrings.read(Zip::File.open_buffer(StringIO.new(raw_content))))
          raise SgWorker::TerminalProcessingError, "xlsx_header_required" if sheet.empty?

          headers = sheet.row(1).map { |header| header.to_s.strip }
          raise SgWorker::TerminalProcessingError, "xlsx_header_required" if headers.any?(&:empty?)

          check_column_limit!(headers.size)
          data_rows = sheet.last_row - 1
          check_row_limit!(data_rows)
          check_cell_limit!(data_rows * headers.size)

          # One row at a time, so that the size of the values is checked before all of them are copied.
          records = (2..sheet.last_row).lazy.map { |row_number| headers.zip(sheet.take_row(row_number)).to_h }
          parse_records(records, first_row_number: 2)
        end
      end

      def parse_xlsx_minimal(raw_content)
        zip = Zip::File.open_buffer(StringIO.new(raw_content))
        headers, rows = XlsxMinimalReader.new(max_columns: MAX_COLUMNS, max_cells: MAX_CELLS).read(zip)
        raise SgWorker::TerminalProcessingError, "xlsx_header_required" if headers.empty? || headers.any?(&:empty?)

        parse_records(rows.lazy.map { |row| headers.each_with_index.to_h { |header, index| [header, row[index]] } }, first_row_number: 2)
      rescue Zip::Error => e
        raise SgWorker::TerminalProcessingError, "invalid_xlsx: #{e.message}"
      end

      def parse_parquet(raw_content)
        require "parquet" unless defined?(Parquet)

        with_tempfile(raw_content, ".parquet") do |file|
          records = Enumerator.new do |yielder|
            Parquet.each_row(file.path) { |row| yielder << row }
          end
          parse_records(records.lazy)
        end
      rescue LoadError => e
        raise SgWorker::TerminalProcessingError, "parquet_runtime_unavailable: #{e.message}"
      rescue SgWorker::ProcessingLimitError
        raise
      rescue StandardError => e
        raise SgWorker::TerminalProcessingError, "invalid_parquet: #{e.message}"
      end

      def invalid_record(index, code, payload)
        {
          row_number: index + 1,
          code: code,
          message: "Registro invalido no arquivo.",
          payload: payload
        }
      end

      def parse_records(records, first_row_number: 1)
        row_count = 0
        cell_count = 0
        value_bytes = 0
        key_bytes = 0
        quarantined_key_bytes = 0
        invalid_records = []
        valid_records = []

        records.each_with_index do |record, index|
          row_count += 1
          check_row_limit!(row_count)

          row_number = first_row_number + index
          unless record.is_a?(Hash)
            cell_count += nested_value_count(record)
            check_cell_limit!(cell_count)
            text = json_text(record)
            value_bytes += text.bytesize
            check_value_limit!(value_bytes)
            kept = text.bytesize > MAX_INVALID_RECORD_BYTES ? text.byteslice(0, MAX_INVALID_RECORD_BYTES).scrub("") : record
            invalid_records << invalid_record(row_number - 1, "invalid_record", kept)
            next
          end

          check_column_limit!(record.size)
          cell_count += record.size
          check_cell_limit!(cell_count)
          value_bytes += record.each_value.sum { |value| value.to_s.bytesize }
          check_value_limit!(value_bytes)

          record_key_bytes = key_size(record.keys)
          key_bytes += record_key_bytes
          check_key_limit!(key_bytes)

          normalized = record.transform_keys(&:to_s).transform_values { |value| stripped(value) }
          if normalized.empty? || normalized.values.all?(&:empty?)
            quarantined_key_bytes += record_key_bytes
            check_quarantined_key_limit!(quarantined_key_bytes)
            invalid_records << invalid_record(row_number - 1, "empty_record", normalized)
            next
          end

          valid_records << { row_number: row_number, payload: normalized }
        end

        ParseResult.new(
          input_rows: valid_records.size + invalid_records.size,
          valid_rows: valid_records.size,
          invalid_rows: invalid_records.size,
          invalid_records: invalid_records,
          valid_records: valid_records
        )
      end

      # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
      def parse_csv(raw_content)
        # Contents read from an archive have no text encoding set.
        text = String.new(raw_content.to_s, encoding: Encoding::UTF_8)
        raise SgWorker::TerminalProcessingError, "invalid_csv: utf-8 required" unless text.valid_encoding?

        normalized_content = text.sub(/\A\xEF\xBB\xBF/, "")
        row_sep = normalized_content[/\r\n|\n|\r/] || "\n"
        col_sep = detect_delimiter(normalized_content)
        CsvRecordValidator.new(
          max_rows: MAX_ROWS,
          max_columns: MAX_COLUMNS,
          max_header_bytes: MAX_CSV_HEADER_BYTES,
          max_record_bytes: MAX_CSV_RECORD_BYTES,
          max_line_separators: MAX_CSV_LINE_SEPARATORS
        ).validate!(normalized_content, row_sep: row_sep, col_sep: col_sep)
        csv = CSV.new(StringIO.new(normalized_content), headers: true, col_sep: col_sep, row_sep: row_sep, encoding: Encoding::UTF_8)

        first_row = csv.shift
        headers = csv.headers.is_a?(Array) ? csv.headers.map { |header| header.to_s.strip } : []
        raise SgWorker::TerminalProcessingError, "csv_header_required" if headers.empty? || headers.any?(&:empty?)

        check_column_limit!(headers.size)
        header_bytes = key_size(headers)

        row_count = 0
        cell_count = 0
        invalid_records = []
        valid_records = []

        process_csv_row = lambda do |row, index|
          row_count += 1
          check_row_limit!(row_count)
          check_column_limit!(row.length)
          cell_count += row.length
          check_cell_limit!(cell_count)
          check_key_limit!(row_count * header_bytes)

          # CSV::Row#to_h looks up each header one by one, which never ends on a file with thousands of columns.
          normalized = {}
          row.each { |header, value| normalized[header] = value.to_s.strip unless normalized.key?(header) }
          if normalized.values.all?(&:empty?)
            check_quarantined_key_limit!((invalid_records.size + 1) * header_bytes)
            invalid_records << {
              row_number: index + 2,
              code: "empty_row",
              message: "Linha vazia no arquivo.",
              payload: normalized
            }
          else
            valid_records << { row_number: index + 2, payload: normalized }
          end
        end

        process_csv_row.call(first_row, 0) if first_row

        csv.each.with_index(1) do |row, index|
          process_csv_row.call(row, index)
        end

        ParseResult.new(
          input_rows: valid_records.size + invalid_records.size,
          valid_rows: valid_records.size,
          invalid_rows: invalid_records.size,
          invalid_records: invalid_records,
          valid_records: valid_records
        )
      rescue CSV::MalformedCSVError => e
        raise SgWorker::TerminalProcessingError, "invalid_csv: #{e.message}"
      end
      # rubocop:enable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity

      def detect_delimiter(raw_content)
        first_line = raw_content.byteslice(0, MAX_CSV_HEADER_BYTES).b.each_line.first.to_s
        semicolon_count = first_line.count(";")
        comma_count = first_line.count(",")
        semicolon_count > comma_count ? ";" : ","
      end

      def roo_available?
        require "roo"
        true
      rescue LoadError
        false
      end

      def with_tempfile(raw_content, extension)
        tempfile = Tempfile.new(["streamgate-parser-", extension], binmode: true)
        tempfile.write(raw_content)
        tempfile.flush
        tempfile.rewind
        yield tempfile
      ensure
        tempfile&.close!
      end

      # Keeps the text it was given when there is nothing to remove, so that a repeated text stays in memory once.
      def stripped(value)
        text = value.to_s
        result = text.strip
        result.bytesize == text.bytesize ? text : result
      end

      def nested_value_count(value)
        case value
        when Array then 1 + value.sum { |item| nested_value_count(item) }
        when Hash then 1 + value.each_value.sum { |item| nested_value_count(item) }
        else 1
        end
      end

      # The names of the columns are written with every record, as JSON.
      def key_size(keys)
        keys.sum { |key| key.to_s.to_json.bytesize }
      end

      # A number too large for a float is read as infinity, which JSON cannot write.
      def json_text(record)
        JSON.generate(record)
      rescue JSON::GeneratorError
        raise SgWorker::TerminalProcessingError, "invalid_json: number out of range"
      end

      def check_value_limit!(bytes)
        raise SgWorker::ProcessingLimitError, "value_size_limit_exceeded" if bytes > MAX_VALUE_BYTES
      end

      def check_key_limit!(bytes)
        raise SgWorker::ProcessingLimitError, "value_size_limit_exceeded" if bytes > MAX_KEY_BYTES
      end

      def check_quarantined_key_limit!(bytes)
        raise SgWorker::ProcessingLimitError, "value_size_limit_exceeded" if bytes > MAX_QUARANTINED_KEY_BYTES
      end

      def check_row_limit!(count)
        raise SgWorker::ProcessingLimitError, "row_limit_exceeded" if count > MAX_ROWS
      end

      def check_cell_limit!(count)
        raise SgWorker::ProcessingLimitError, "cell_limit_exceeded" if count > MAX_CELLS
      end

      def check_column_limit!(count)
        raise SgWorker::ProcessingLimitError, "column_limit_exceeded" if count > MAX_COLUMNS
      end
    end
  end
end

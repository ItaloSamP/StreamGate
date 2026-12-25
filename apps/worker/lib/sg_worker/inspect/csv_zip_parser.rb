# frozen_string_literal: true

require "csv"
require "json"
require "pathname"
require "zip"
require "stringio"
require "tempfile"
require "rexml/document"

module SgWorker
  module Processing
    class CsvZipParser
      ParseResult = Struct.new(:input_rows, :valid_rows, :invalid_rows, :invalid_records, :valid_records, keyword_init: true)
      XLSX_CONTENT_TYPE = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
      PARQUET_CONTENT_TYPE = "application/vnd.apache.parquet"
      MAX_ZIP_ENTRIES = 50
      MAX_XLSX_ENTRIES = 1_000
      MAX_ZIP_EXPANSION_RATIO = 100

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
        payload = JSON.parse(raw_content.to_s)
        records = if payload.is_a?(Array)
                    payload
                  elsif payload.is_a?(Hash) && payload["records"].is_a?(Array)
                    payload["records"]
                  else
                    raise SgWorker::TerminalProcessingError, "json_records_required"
                  end

        invalid_records = []
        valid_records = []

        records.each_with_index do |record, index|
          unless record.is_a?(Hash)
            invalid_records << invalid_record(index, "invalid_record", record)
            next
          end

          normalized = record.transform_values { |value| value.to_s.strip }
          if normalized.empty? || normalized.values.all?(&:empty?)
            invalid_records << invalid_record(index, "empty_record", normalized)
            next
          end

          valid_records << { row_number: index + 1, payload: normalized }
        end

        ParseResult.new(
          input_rows: records.size,
          valid_rows: valid_records.size,
          invalid_rows: invalid_records.size,
          invalid_records: invalid_records,
          valid_records: valid_records
        )
      rescue JSON::ParserError => e
        raise SgWorker::TerminalProcessingError, "invalid_json: #{e.message}"
      end

      def parse_ndjson(raw_content)
        records = Enumerator.new do |yielder|
          if raw_content.respond_to?(:each_line)
            raw_content.each_line do |line|
              stripped = line.strip
              yielder << JSON.parse(stripped) unless stripped.empty?
            end
          else
            raw_content.to_s.each_line do |line|
              stripped = line.strip
              yielder << JSON.parse(stripped) unless stripped.empty?
            end
          end
        end

        parse_records(records.lazy)
      rescue JSON::ParserError => e
        raise SgWorker::TerminalProcessingError, "invalid_ndjson: #{e.message}"
      end

      def parse_xlsx(raw_content)
        if roo_available?
          begin
            return parse_xlsx_with_roo(raw_content)
          rescue StandardError
            # Some generated/minimal XLSX files omit optional workbook parts
            # that Roo expects. Fall back to a conservative XML reader.
          end
        end

        parse_xlsx_minimal(raw_content)
      end

      def parse_xlsx_with_roo(raw_content)
        require "roo" unless defined?(Roo)
        with_tempfile(raw_content, ".xlsx") do |file|
          sheet = Roo::Spreadsheet.open(file.path).sheet(0)
          headers = sheet.row(1).map { |header| header.to_s.strip }
          raise SgWorker::TerminalProcessingError, "xlsx_header_required" if headers.empty? || headers.any?(&:empty?)

          records = (2..sheet.last_row).map do |row_number|
            values = sheet.row(row_number)
            headers.each_with_index.to_h { |header, index| [header, values[index].to_s.strip] }
          end
          parse_records(records, first_row_number: 2)
        end
      end

      def parse_xlsx_minimal(raw_content)
        rows = []
        Zip::File.open_buffer(StringIO.new(raw_content)) do |zip|
          rows = read_xlsx_rows(zip, read_xlsx_shared_strings(zip))
        end

        parse_xlsx_rows(rows)
      rescue Zip::Error, REXML::ParseException => e
        raise SgWorker::TerminalProcessingError, "invalid_xlsx: #{e.message}"
      end

      def read_xlsx_shared_strings(zip)
        shared_entry = zip.find_entry("xl/sharedStrings.xml")
        return [] if shared_entry.nil?

        doc = REXML::Document.new(shared_entry.get_input_stream.read)
        REXML::XPath.each(doc, "//*[local-name()='si']").map do |si|
          si.get_elements(".//*[local-name()='t']").map(&:text).join
        end
      end

      def read_xlsx_rows(zip, shared_strings)
        sheet_entry = zip.find_entry("xl/worksheets/sheet1.xml")
        raise SgWorker::TerminalProcessingError, "xlsx_sheet_required" if sheet_entry.nil?

        doc = REXML::Document.new(sheet_entry.get_input_stream.read)
        REXML::XPath.each(doc, "//*[local-name()='row']").map do |row|
          xlsx_row_values(row, shared_strings)
        end
      end

      def xlsx_row_values(row, shared_strings)
        values = []
        REXML::XPath.each(row, "*[local-name()='c']") do |cell|
          index = column_index(cell.attributes["r"])
          values[index] = xlsx_cell_value(cell, shared_strings)
        end
        values
      end

      def parse_xlsx_rows(rows)
        headers = Array(rows.shift).map { |header| header.to_s.strip }
        raise SgWorker::TerminalProcessingError, "xlsx_header_required" if headers.empty? || headers.any?(&:empty?)

        records = rows.map do |row|
          headers.each_with_index.to_h { |header, index| [header, row[index].to_s.strip] }
        end
        parse_records(records, first_row_number: 2)
      end

      def parse_parquet(raw_content)
        require "parquet" unless defined?(Parquet)

        records = []
        with_tempfile(raw_content, ".parquet") do |file|
          Parquet.each_row(file.path) do |row|
            records << row
          end
        end
        parse_records(records)
      rescue LoadError => e
        raise SgWorker::TerminalProcessingError, "parquet_runtime_unavailable: #{e.message}"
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
        invalid_records = []
        valid_records = []

        records.each_with_index do |record, index|
          row_number = first_row_number + index
          unless record.is_a?(Hash)
            invalid_records << invalid_record(row_number - 1, "invalid_record", record)
            next
          end

          normalized = record.transform_keys(&:to_s).transform_values { |value| value.to_s.strip }
          if normalized.empty? || normalized.values.all?(&:empty?)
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
        io = StringIO.new(normalized_content)
        csv = CSV.new(io, headers: true, col_sep: detect_delimiter(normalized_content), encoding: Encoding::UTF_8)

        # Le a primeira linha para carregar os headers
        first_row = csv.shift
        headers = csv.headers&.map { |header| header.to_s.strip }
        raise SgWorker::TerminalProcessingError, "csv_header_required" if headers.nil? || headers.empty? || headers.any?(&:empty?)

        invalid_records = []
        valid_records = []

        process_csv_row = lambda do |row, index|
          normalized = row.to_h.transform_values { |value| value.to_s.strip }
          if normalized.values.all?(&:empty?)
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
        first_line = raw_content.to_s.each_line.first.to_s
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

      def column_index(reference)
        letters = reference.to_s[/[A-Z]+/].to_s
        letters.chars.reduce(0) { |sum, char| sum * 26 + char.ord - "A".ord + 1 } - 1
      end

      def xlsx_cell_value(cell, shared_strings)
        value = cell.get_elements("*[local-name()='v']").first&.text.to_s
        cell.attributes["t"] == "s" ? shared_strings[value.to_i].to_s : value
      end
    end
  end
end

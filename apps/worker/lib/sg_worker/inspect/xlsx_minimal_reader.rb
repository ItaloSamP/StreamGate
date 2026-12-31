# frozen_string_literal: true

require "nokogiri"
require_relative "xlsx_shared_strings"

module SgWorker
  module Processing
    # Reads the first sheet of an XLSX file without the optional parts that Roo expects.
    # It keeps only the cells under a header, and refuses the file before they exceed the limit.
    class XlsxMinimalReader
      SHEET_PATH = "xl/worksheets/sheet1.xml"

      def initialize(max_columns:, max_cells:)
        @max_columns = max_columns
        @max_cells = max_cells
      end

      # Returns the headers and the other rows, each one an array of texts.
      def read(zip)
        sheet = zip.find_entry(SHEET_PATH)
        raise SgWorker::TerminalProcessingError, "xlsx_sheet_required" if sheet.nil?

        rows = Rows.new(XlsxSharedStrings.read(zip), max_columns: @max_columns, max_cells: @max_cells)
        Nokogiri::XML::SAX::Parser.new(rows).parse_memory(sheet.get_input_stream.read)
        rows.table
      end

      class Rows < Nokogiri::XML::SAX::Document
        def initialize(shared_strings, max_columns:, max_cells:)
          super()
          @shared_strings = shared_strings
          @max_columns = max_columns
          @max_cells = max_cells
          @rows = []
        end

        def table
          [@headers.to_a, @rows]
        end

        def start_element_namespace(name, attrs = [], *)
          case name
          when "row" then @row = []
          when "c" then start_cell(attrs)
          when "v" then @text = +"" if @index
          end
        end

        def characters(text)
          @text << text if @text
        end
        alias cdata_block characters

        def end_element_namespace(name, *)
          case name
          when "v" then finish_value
          when "c" then @index = nil
          when "row" then finish_row
          end
        end

        private

        def start_cell(attrs)
          values = attrs.to_h { |attr| [attr.localname, attr.value] }
          index = column_index(values["r"])
          raise SgWorker::ProcessingLimitError, "xlsx_cell_reference_out_of_bounds" if index.negative? || index >= @max_columns

          @shared = values["t"] == "s"
          @index = index if @row && (@headers.nil? || index < @headers.size)
        end

        def finish_value
          return unless @text

          @row[@index] = @shared ? @shared_strings[@text.to_i].to_s : @text
          @text = nil
        end

        def finish_row
          if @headers.nil?
            @headers = @row.map { |header| header.to_s.strip }
          else
            @rows << @row
            raise SgWorker::ProcessingLimitError, "cell_limit_exceeded" if @rows.size * @headers.size > @max_cells
          end
          @row = nil
        end

        def column_index(reference)
          letters = reference.to_s[/[A-Z]+/].to_s
          letters.each_byte.reduce(0) { |sum, byte| (sum * 26) + byte - 64 } - 1
        end
      end
    end
  end
end

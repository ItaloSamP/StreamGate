# frozen_string_literal: true

require "nokogiri"

module SgWorker
  module Processing
    # Reads the first sheet of a workbook opened by Roo in one pass. Roo itself loads the whole sheet as a tree
    # and keeps it between files, which takes many times the size of the sheet. The values are the ones Roo returns.
    class XlsxSheetReader
      attr_reader :last_row

      def initialize(workbook, shared_strings)
        @workbook = workbook
        @shared_strings = shared_strings
        @formats = {}
        @rows = {}
        @last_row = 0
        parse
      end

      # From the first to the last column that has a value in the sheet.
      def row(number)
        cells = @rows.fetch(number, {})
        (@first_column..@last_column).map { |column| cells[column] }
      end

      # The same as row, and drops it, so that a large sheet is not held twice while it becomes records.
      def take_row(number)
        row(number).tap { @rows.delete(number) }
      end

      def empty?
        @rows.empty?
      end

      private

      def parse
        # Roo takes the last of the sheets that share a name.
        index = @workbook.sheets.rindex(@workbook.sheets.first)
        document = Cells.new(method(:convert)) { |row, column, value| store(row, column, value) }
        Nokogiri::XML::SAX::Parser.new(document).parse_memory(File.binread(@workbook.sheet_files.fetch(index)))
      end

      def store(row, column, value)
        return if value.respond_to?(:empty?) && value.empty?

        (@rows[row] ||= {})[column] = value
        @last_row = row if row > @last_row
        @first_column = column if @first_column.nil? || column < @first_column
        @last_column = column if @last_column.nil? || column > @last_column
      end

      def convert(type, style, text)
        format = @formats.fetch(style) { @formats[style] = @workbook.styles.style_format(style).to_s }
        case type
        when "s" then @shared_strings[text.to_i].to_s
        when "str" then text
        when "b" then text.to_i == 1
        else typed_value(Roo::Excelx::Format.to_type(format), format, text)
        end
      end

      def typed_value(type, format, text)
        arguments = [nil, [:numeric_or_formula, format], nil, nil]
        case type
        when :time, :datetime
          number = text.to_f
          type = moment_type(number)
          base = type == :date ? @workbook.workbook.base_date : @workbook.workbook.base_timestamp
          Roo::Excelx::Cell.cell_class(type).new(number, *arguments, base, nil).value
        when :date
          Roo::Excelx::Cell::Date.new(text, *arguments, @workbook.workbook.base_date, nil).value
        else
          Roo::Excelx::Cell::Number.new(text, *arguments, nil).value
        end
      end

      def moment_type(number)
        return :time if number < 1.0

        (number - number.floor).abs > 0.000001 ? :datetime : :date
      end

      class Cells < Nokogiri::XML::SAX::Document
        PATH = %w[worksheet sheetData row c].freeze

        def initialize(convert, &store)
          super()
          @convert = convert
          @store = store
          @depth = 0
          @matched = 0
          @row = 0
        end

        def start_element_namespace(name, attrs = [], *)
          @matched += 1 if @matched == @depth && PATH[@matched] == name
          @depth += 1
          if @matched == @depth
            start_row if name == "row"
            start_cell(attrs) if name == "c"
          elsif @matched == PATH.size
            start_content(name)
          end
        end

        def characters(text)
          @text << text if @reading
        end
        alias cdata_block characters

        def end_element_namespace(name, *)
          if @matched == PATH.size
            finish_content(name) if @depth == PATH.size + 1
            @reading = false if name == "t" && @content == "is"
          end
          @depth -= 1
          @matched = @depth if @matched > @depth
        end

        private

        def start_row
          @row += 1
          @column = 0
        end

        def start_cell(attrs)
          values = attrs.to_h { |attr| [attr.localname, attr.value] }
          @column += 1
          @position = values["r"] ? Roo::Utils.extract_coordinate(values["r"]).to_a : [@row, @column]
          @type = values["t"]
          @style = values["s"].to_i
          @done = false
        end

        # A cell has its value in <v>, or in the <t> elements inside <is>.
        def start_content(name)
          if @depth == PATH.size + 1
            @content = name
            @text = +""
            @reading = name == "v"
          elsif @content == "is" && name == "t"
            @reading = true
          end
        end

        def finish_content(name)
          @reading = false
          return if @done || !%w[v is].include?(name) || (name == "is" && @text.empty?)

          @store.call(*@position, name == "v" ? @convert.call(@type, @style, @text) : @text)
          @done = true
        end
      end
    end
  end
end
